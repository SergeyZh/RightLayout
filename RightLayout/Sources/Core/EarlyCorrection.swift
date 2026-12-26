import Foundation

/// A word recognized as typed in the wrong layout from its start alone: "ghb" is "при"
/// long before "ghbdtn" is finished.
struct EarlyCorrection: Sendable, Equatable {
    /// The start of the word as typed.
    let typed: String
    let converted: String
    let source: Language
    let target: Language
    /// How many times likelier `converted` starts a word of `target` than `typed` one of
    /// `source`.
    let likelihood: Double

    var hypothesis: LanguageHypothesis? {
        LanguageHypothesis(rawValue: "\(target.rawValue)_from_\(source.rawValue)")
    }
}

/// How often words starting with given letters are used, from a frequency list.
struct WordPrefixIndex: Sendable {
    private let words: [String]
    /// `cumulative[i]` is the use of the words before `words[i]`.
    private let cumulative: [Double]

    init(counts: [String: Double]) {
        words = counts.keys.sorted()
        var cumulative = [0.0]
        cumulative.reserveCapacity(words.count + 1)
        for word in words {
            cumulative.append(cumulative[cumulative.count - 1] + (counts[word] ?? 0))
        }
        self.cumulative = cumulative
    }

    /// The share, 0…1, of the words used that start with `prefix` (lowercase). A word in
    /// `excluding` is left out, as if the list didn't know it.
    func share(of prefix: String, excluding word: String? = nil) -> Double {
        guard let total = cumulative.last, total > 0 else { return 0 }
        let start = firstIndex { $0 >= prefix }
        let end = firstIndex { $0 >= prefix && !$0.hasPrefix(prefix) }
        var use = cumulative[end] - cumulative[start]
        if let word, word.hasPrefix(prefix) {
            use -= count(of: word)
        }
        return max(0, use) / total
    }

    private func count(of word: String) -> Double {
        let index = firstIndex { $0 >= word }
        guard index < words.count, words[index] == word else { return 0 }
        return cumulative[index + 1] - cumulative[index]
    }

    /// The first word `condition` holds for; it holds for all the words after it.
    private func firstIndex(where condition: (String) -> Bool) -> Int {
        var low = 0
        var high = words.count
        while low < high {
            let middle = (low + high) / 2
            if condition(words[middle]) {
                high = middle
            } else {
                low = middle + 1
            }
        }
        return low
    }
}

/// Decides from the start of a word whether it is typed in the wrong layout, while it is
/// still being typed.
///
/// The share of words that start with the typed letters in their own language is compared
/// with the share that start with the converted ones in the other: 1 English word in
/// 300,000 starts with "ghb", 1 Russian word in 70 with "при". `EarlyCorrectionTests`
/// measures how often this is wrong.
struct EarlyCorrectionRule: Sendable {
    /// Built from the frequency lists on first use, which takes a moment: not from the
    /// event tap.
    static let shared = EarlyCorrectionRule()

    /// A start more common than this in its own language is left for the end of the word,
    /// however likely the other language is: "еру" is "the", and starts "ерунда".
    static let maxSourceShare = 5e-6
    /// Added to the typed start's share: a start no known word has isn't impossible.
    static let unseenShare = 1e-7
    /// How many times likelier the winner must be than a third language.
    static let runnerUpMargin = 100.0

    private let indexes: [Language: WordPrefixIndex]
    /// Starts of the words of the built-in lexicon and of the whitelists.
    private let lexiconStarts: [Language: Set<String>]
    private let whitelistStarts: [Language: Set<String>]

    private init() {
        var indexes: [Language: WordPrefixIndex] = [:]
        for language in Language.allCases {
            indexes[language] = WordFrequencyModel.shared(language.rawValue)?.prefixIndex()
        }
        self.indexes = indexes

        let data = LanguageDataConfig.shared
        lexiconStarts = [
            .english: Self.starts(of: data.lexiconEnglish.union(data.zeroInterference)),
            .russian: Self.starts(of: data.lexiconRussian),
            .hebrew: Self.starts(of: data.lexiconHebrew)
        ]
        whitelistStarts = [
            .english: Self.starts(of: data.whitelistEnglish),
            .russian: Self.starts(of: data.whitelistRussian),
            .hebrew: Self.starts(of: data.whitelistHebrew)
        ]
    }

    /// The correction `typed`, the start of a word, calls for by itself, if any.
    ///
    /// `unknownWord` is left out of the word lists, to measure the rule on words they
    /// don't have.
    func correction(
        for typed: String,
        languages: Set<Language>,
        activeLayouts: [String: String],
        unknownWord: String? = nil
    ) -> EarlyCorrection? {
        let pipeline = DecisionPipeline.current
        guard pipeline.isEnabled(.earlyCorrection), pipeline.isEnabled(.frequencyDictionaries),
              typed.count >= WordFrequencyModel.minimumWordLength,
              Double(typed.count) >= pipeline.value(.earlyMinimumLength),
              let source = Self.language(ofWordStart: typed),
              languages.contains(source),
              let sourceIndex = indexes[source] else {
            return nil
        }
        let start = typed.lowercased()
        if pipeline.isEnabled(.builtinLexicon), lexiconStarts[source]?.contains(start) == true { return nil }
        if pipeline.isEnabled(.whitelist), whitelistStarts[source]?.contains(start) == true { return nil }

        let sourceShare = sourceIndex.share(of: start, excluding: unknownWord)
        guard sourceShare <= Self.maxSourceShare else { return nil }

        var candidates: [(target: Language, converted: String, share: Double)] = []
        for target in languages where target != source {
            guard let converted = LayoutMapper.shared.convert(typed, from: source, to: target, activeLayouts: activeLayouts),
                  converted.count == typed.count,
                  Self.language(ofWordStart: converted) == target,
                  let share = indexes[target]?.share(of: converted.lowercased()), share > 0 else {
                continue
            }
            candidates.append((target, converted, share))
        }
        candidates.sort { $0.share > $1.share }
        guard let best = candidates.first else { return nil }
        let likelihood = best.share / (sourceShare + Self.unseenShare)
        guard likelihood >= pipeline.value(.earlyLikelihood) else { return nil }
        if candidates.count > 1, best.share < Self.runnerUpMargin * candidates[1].share { return nil }

        return EarlyCorrection(
            typed: typed,
            converted: best.converted,
            source: source,
            target: best.target,
            likelihood: likelihood
        )
    }

    /// The first start of `word` that calls for a correction, as it is typed letter by
    /// letter.
    func firstCorrection(
        in word: String,
        languages: Set<Language>,
        activeLayouts: [String: String],
        unknownWord: String? = nil
    ) -> EarlyCorrection? {
        guard word.count >= WordFrequencyModel.minimumWordLength else { return nil }
        for length in WordFrequencyModel.minimumWordLength...word.count {
            if let correction = correction(
                for: String(word.prefix(length)),
                languages: languages,
                activeLayouts: activeLayouts,
                unknownWord: unknownWord
            ) {
                return correction
            }
        }
        return nil
    }

    /// The language `text` is written in, if it can be the start of an ordinary word:
    /// letters of one alphabet, only the first of them maybe a capital. Not code, paths
    /// or numbers, and not "GHB" or "myVar".
    static func language(ofWordStart text: String) -> Language? {
        guard !text.dropFirst().contains(where: \.isUppercase) else { return nil }
        var found: Language?
        for scalar in text.unicodeScalars {
            let language: Language
            switch scalar.value {
            case 0x41...0x5A, 0x61...0x7A: language = .english
            case 0x0410...0x044F, 0x0401, 0x0451: language = .russian
            case 0x05D0...0x05EA: language = .hebrew
            default: return nil
            }
            guard found == nil || found == language else { return nil }
            found = language
        }
        return found
    }

    private static func starts(of words: Set<String>) -> Set<String> {
        var starts: Set<String> = []
        for word in words where word.count >= WordFrequencyModel.minimumWordLength {
            for length in WordFrequencyModel.minimumWordLength...word.count {
                starts.insert(String(word.prefix(length)))
            }
        }
        return starts
    }
}

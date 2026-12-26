import XCTest
@testable import RightLayout

/// Recognizing a word typed in the wrong layout from its start ("ghb" is "при").
final class EarlyCorrectionTests: XCTestCase {
    private static let layouts = ["en": "us", "ru": "russianwin", "he": "hebrew"]
    private static let everyLanguage: Set<Language> = [.english, .russian, .hebrew]
    private var originalPipeline = DecisionPipelineSettings.default

    @MainActor
    override func setUp() async throws {
        originalPipeline = SettingsManager.shared.decisionPipeline
        SettingsManager.shared.decisionPipeline = .default
    }

    @MainActor
    override func tearDown() async throws {
        SettingsManager.shared.decisionPipeline = originalPipeline
    }

    private func correction(_ typed: String, _ languages: Set<Language> = [.english, .russian]) -> EarlyCorrection? {
        EarlyCorrectionRule.shared.correction(for: typed, languages: languages, activeLayouts: Self.layouts)
    }

    // MARK: The rule

    func testAStartOfAWordFromAnotherLayoutIsRecognized() {
        XCTAssertEqual(correction("ghb")?.converted, "при")
        XCTAssertEqual(correction("Ghb")?.converted, "При")
        XCTAssertEqual(correction("ghbdtn")?.converted, "привет")
        XCTAssertEqual(correction("цщк")?.converted, "wor")
        XCTAssertEqual(correction("aku", Self.everyLanguage)?.converted, "שלו")
        XCTAssertEqual(correction("ghb")?.hypothesis, .ruFromEnLayout)
    }

    func testStartsOfRealWordsAreLeftAlone() {
        for start in ["the", "sys", "str", "pri", "gho", "gh", "при", "еру", "ерунда", "все", "ext", "руд"] {
            XCTAssertNil(correction(start), start)
            XCTAssertNil(correction(start, Self.everyLanguage), start)
        }
    }

    func testOnlyLettersOfOneAlphabetCount() {
        for text in ["ghb1", "gh/b", "ghb.", "hf,", "ghи", "GHB", "gHb", "ghB", "~/ghb", "ghb_"] {
            XCTAssertNil(correction(text), text)
        }
    }

    func testOnlyWorkingLanguagesAreConsidered() {
        XCTAssertNil(correction("ghb", [.english, .hebrew]))
        XCTAssertNil(correction("ghb", [.russian, .hebrew]))
    }

    @MainActor
    func testSwitchAndParameters() {
        let settings = SettingsManager.shared
        settings.setDecisionComponent(.earlyCorrection, enabled: false)
        XCTAssertNil(correction("ghb"))
        settings.setDecisionComponent(.earlyCorrection, enabled: true)

        settings.setDecisionParameter(.earlyMinimumLength, to: 4)
        XCTAssertNil(correction("ghb"))
        XCTAssertEqual(correction("ghbd")?.converted, "прив")
        settings.setDecisionParameter(.earlyMinimumLength, to: nil)

        settings.setDecisionParameter(.earlyLikelihood, to: 10_000)
        XCTAssertNil(correction("ghb"), "\"ghb\" is a word some people use")
        settings.setDecisionParameter(.earlyLikelihood, to: nil)
        XCTAssertNotNil(correction("ghb"))
    }

    func testPrefixIndexSharesUse() {
        let index = WordPrefixIndex(counts: ["при": 1, "привет": 3, "приз": 2, "про": 4])
        XCTAssertEqual(index.share(of: "при"), 0.6, accuracy: 0.0001)
        XCTAssertEqual(index.share(of: "п"), 1, accuracy: 0.0001)
        XCTAssertEqual(index.share(of: "приветы"), 0, accuracy: 0.0001)
        XCTAssertEqual(index.share(of: "ю"), 0, accuracy: 0.0001)
        XCTAssertEqual(index.share(of: "при", excluding: "привет"), 0.3, accuracy: 0.0001)
    }

    // MARK: What the engine adds

    @MainActor
    func testRulesStyleAndWordLengthLeaveAWordForItsEnd() async throws {
        let settings = SettingsManager.shared
        let saved = (settings.behaviorPreset, settings.minAutoCorrectWordLength, settings.isEnabled, settings.isLearningEnabled)
        defer {
            settings.behaviorPreset = saved.0
            settings.minAutoCorrectWordLength = saved.1
            settings.isEnabled = saved.2
            settings.isLearningEnabled = saved.3
        }
        settings.isEnabled = true
        settings.isLearningEnabled = false
        settings.behaviorPreset = .balanced
        settings.minAutoCorrectWordLength = 2
        let engine = CorrectionEngine(settings: settings)
        let early = try XCTUnwrap(correction("ghb"))

        let allowed = await engine.planEarlyCorrection(early, bundleId: nil)
        XCTAssertEqual(allowed?.replacement, "при")

        settings.minAutoCorrectWordLength = 4
        let tooShort = await engine.planEarlyCorrection(early, bundleId: nil)
        XCTAssertNil(tooShort)
        settings.minAutoCorrectWordLength = 2

        settings.behaviorPreset = .conservative
        let conservative = await engine.planEarlyCorrection(early, bundleId: nil)
        XCTAssertNil(conservative)
        settings.behaviorPreset = .balanced

        let rule = UserDictionaryRule(token: "ghbase", action: .keepAsIs, source: .manual)
        await UserDictionary.shared.addRule(rule)
        let kept = await engine.planEarlyCorrection(early, bundleId: nil)
        await UserDictionary.shared.removeRule(id: rule.id)
        XCTAssertNil(kept, "A word kept as typed starts with these letters")
    }

    // MARK: How often it is right

    private struct Word {
        let text: String
        let count: Double
    }

    /// The words of a language's frequency list with how often each is used.
    private func words(_ language: Language, limit: Int) throws -> [Word] {
        let url = try XCTUnwrap(
            Bundle.rightLayoutResources.url(forResource: "\(language.rawValue)_unigrams", withExtension: "tsv")
                ?? Bundle.rightLayoutResources.url(
                    forResource: "\(language.rawValue)_unigrams", withExtension: "tsv", subdirectory: "LanguageModels")
        )
        return try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n")
            .prefix(limit)
            .compactMap { line in
                let parts = line.split(separator: "\t")
                guard parts.count == 2, let count = Double(parts[1]),
                      EarlyCorrectionRule.language(ofWordStart: String(parts[0])) == language else { return nil }
                return Word(text: String(parts[0]), count: count)
            }
    }

    private func firstCorrection(_ typed: String, _ languages: Set<Language>, unknown: Bool = false) -> EarlyCorrection? {
        EarlyCorrectionRule.shared.firstCorrection(
            in: typed, languages: languages, activeLayouts: Self.layouts, unknownWord: unknown ? typed : nil)
    }

    /// Runs the starts of common words through the rule, typed right and typed in every
    /// other layout, and prints what it would do. The bars are a little above what the
    /// defaults give; a change of the rule or the word lists that crosses them has to be
    /// looked at.
    func testHowOftenUnfinishedWordsAreCorrected() throws {
        let sets: [(Set<Language>, name: String)] = [([.english, .russian], "en+ru"), (Self.everyLanguage, "en+ru+he")]
        for (languages, name) in sets {
            for language in Language.allCases where languages.contains(language) {
                let known = try words(language, limit: 30_000)
                let use = known.reduce(0) { $0 + $1.count }
                let wrong = known.filter { firstCorrection($0.text, languages) != nil }
                let wrongShare = wrong.reduce(0) { $0 + $1.count } / use
                // Rare words, as if the lists didn't have them: names, jargon, new words.
                let rare = stride(from: 2000, to: known.count, by: 4).map { known[$0] }
                let wrongRare = rare.filter { firstCorrection($0.text, languages, unknown: true) != nil }
                let wrongRareShare = Double(wrongRare.count) / Double(rare.count)
                print(
                    "EARLY \(name) \(language.rawValue) typed right: \(wrong.count) of \(known.count) words corrected by mistake,",
                    String(format: "%.0f per million used;", wrongShare * 1e6),
                    String(format: "words not in the lists %.2f%%;", wrongRareShare * 100),
                    wrong.prefix(8).map(\.text).joined(separator: " ")
                )
                XCTAssertLessThan(wrongShare, 0.0001, "\(name): \(language) words typed right")
                XCTAssertLessThan(wrongRareShare, 0.01, "\(name): \(language) words unknown to the lists")

                for source in Language.allCases where source != language && languages.contains(source) {
                    var caught = 0.0, long = 0.0, saved = 0.0, wrongTarget = 0.0
                    let common = known.prefix(5000)
                    for word in common where word.text.count > 3 {
                        long += word.count
                        guard let typed = LayoutMapper.shared.convert(
                            word.text, from: language, to: source, activeLayouts: Self.layouts),
                              let early = firstCorrection(typed, languages) else { continue }
                        if early.target != language {
                            wrongTarget += word.count
                        } else if early.typed.count < typed.count {
                            caught += word.count
                            saved += word.count * Double(typed.count - early.typed.count)
                        }
                    }
                    print(
                        "EARLY \(name) \(language.rawValue) typed on \(source.rawValue):",
                        String(format: "%.0f%% of words over 3 letters corrected before their end, %.1f letters early,", 100 * caught / long, saved / caught),
                        String(format: "%.3f%% to a wrong language", 100 * wrongTarget / long)
                    )
                    let isHebrew = language == .hebrew || source == .hebrew
                    XCTAssertGreaterThan(caught / long, isHebrew ? 0.4 : 0.7, "\(name): \(language) on \(source)")
                    XCTAssertLessThan(wrongTarget / long, 0.001, "\(name): \(language) on \(source)")
                }
            }
        }
    }

    /// Common Russian words typed on the English layout, corrected early and then checked
    /// whole: the end of the word must not undo what its start got right.
    @MainActor
    func testRightCorrectionsSurviveTheEndOfTheWord() async throws {
        let settings = SettingsManager.shared
        let saved = (settings.behaviorPreset, settings.isLearningEnabled, settings.customEnabledLanguages, settings.activeLayouts)
        defer {
            settings.behaviorPreset = saved.0
            settings.isLearningEnabled = saved.1
            settings.customEnabledLanguages = saved.2
            settings.activeLayouts = saved.3
        }
        settings.behaviorPreset = .balanced
        settings.isLearningEnabled = false
        settings.customEnabledLanguages = [.english, .russian]
        settings.activeLayouts = Self.layouts
        let engine = CorrectionEngine(settings: settings)

        for (language, source) in [(Language.russian, Language.english), (.english, .russian)] {
            var corrected = 0, putBack: [String] = []
            for word in try words(language, limit: 400) {
                let typed = try XCTUnwrap(LayoutMapper.shared.convert(word.text, from: language, to: source, activeLayouts: Self.layouts))
                guard let early = firstCorrection(typed, [.english, .russian]), early.target == language else { continue }
                corrected += 1
                let planned = await engine.planCorrection(typed)
                let settled = await engine.settleEarlyCorrection(early, original: typed, shown: word.text, planned: planned, bundleId: nil)
                if settled.result.corrected != word.text { putBack.append(word.text) }
            }
            print("EARLY right: \(corrected) common \(language.rawValue) words, put back at their end: \(putBack)")
            XCTAssertGreaterThan(corrected, 150)
            XCTAssertTrue(putBack.isEmpty, "\(putBack)")
        }
    }

    /// A word corrected by mistake is put back once it is finished, and one corrected
    /// rightly isn't, even if no dictionary has it.
    @MainActor
    func testMistakesArePutBackAtTheEndOfTheWord() async throws {
        let router = ConfidenceRouter(settings: SettingsManager.shared)
        let languages: Set<Language> = [.english, .russian]

        func stays(_ typed: String) async throws -> Bool? {
            guard let early = firstCorrection(typed, languages) else { return nil }
            let shown = try XCTUnwrap(LayoutMapper.shared.convert(
                typed, from: early.source, to: early.target, activeLayouts: Self.layouts))
            return await router.keepsEarlyCorrection(early, original: typed, shown: shown)
        }

        var mistakes = 0, kept: [String] = [], back: [String] = []
        for language in [Language.english, .russian] {
            for word in try words(language, limit: 60_000) {
                if let stays = try await stays(word.text) {
                    mistakes += 1
                    if stays { kept.append(word.text) } else { back.append(word.text) }
                }
            }
        }
        print("EARLY mistakes: \(mistakes) known words, \(kept.count) not put back: \(kept.joined(separator: " ")); put back: \(back)")
        // "dct" is "все" to the usual check too.
        XCTAssertLessThanOrEqual(kept.count, 1, "\(kept)")

        let jargon = ["jwt", "bcrypt", "hjkl", "cjdns", "fdupes", "dto", "ltr", "dht", "rjuna", "jgt", "hfc"]
        var jargonKept: [String] = []
        for word in jargon where try await stays(word) == true { jargonKept.append(word) }
        print("EARLY jargon not put back: \(jargonKept)")
        XCTAssertLessThanOrEqual(jargonKept.count, 2, "\(jargonKept)")

        // Common Russian words with two letters swapped: in no dictionary, but Russian.
        var typos = 0, typosPutBack: [String] = []
        for word in try words(.russian, limit: 3000) where word.text.count >= 7 {
            var letters = Array(word.text)
            letters.swapAt(4, 5)
            let typo = String(letters)
            guard typo != word.text, let typed = LayoutMapper.shared.convert(
                typo, from: .russian, to: .english, activeLayouts: Self.layouts),
                  let result = try await stays(typed) else { continue }
            typos += 1
            if !result { typosPutBack.append(typo) }
        }
        print("EARLY typos: \(typos), put back: \(typosPutBack.count) \(typosPutBack.prefix(20))")
        XCTAssertGreaterThan(typos, 1000)
        XCTAssertLessThan(Double(typosPutBack.count) / Double(typos), 0.02)
    }
}

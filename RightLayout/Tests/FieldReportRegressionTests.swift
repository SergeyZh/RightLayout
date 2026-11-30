import XCTest
@testable import RightLayout

/// Words from user reports: abbreviations and emoticons typed in the wrong layout,
/// and corrections that broke the text around them.
final class FieldReportRegressionTests: XCTestCase {
    private var engine: CorrectionEngine!
    private var originalLanguages: Set<Language>?
    private var originalLayouts: [String: String] = [:]
    private var originalLearning = true
    private let layouts = ["en": "us", "ru": "russianwin", "he": "hebrew"]
    private let enRu: Set<Language> = [.english, .russian]

    @MainActor
    override func setUp() async throws {
        let settings = SettingsManager.shared
        originalLayouts = settings.activeLayouts
        originalLearning = settings.isLearningEnabled
        settings.isEnabled = true
        settings.activeLayouts = layouts
        settings.isLearningEnabled = false
        originalLanguages = settings.customEnabledLanguages
        settings.customEnabledLanguages = [.english, .russian, .hebrew]
        engine = CorrectionEngine(settings: settings)
    }

    @MainActor
    override func tearDown() async throws {
        let settings = SettingsManager.shared
        settings.customEnabledLanguages = originalLanguages
        settings.activeLayouts = originalLayouts
        settings.isLearningEnabled = originalLearning
        engine = nil
    }

    // MARK: Abbreviations: "n/r/" is "т.к." on the Russian PC layout

    func testRussianAbbreviationsTypedOnTheEnglishLayout() {
        XCTAssertEqual(WrongLayoutShorthand.match("n/r/", enabledLanguages: enRu, activeLayouts: layouts)?.text, "т.к.")
        XCTAssertEqual(WrongLayoutShorthand.match("n/t/", enabledLanguages: enRu, activeLayouts: layouts)?.text, "т.е.")
        XCTAssertEqual(WrongLayoutShorthand.match("n/l/", enabledLanguages: enRu, activeLayouts: layouts)?.text, "т.д.")
        XCTAssertEqual(WrongLayoutShorthand.match("N/r/", enabledLanguages: enRu, activeLayouts: layouts)?.text, "Т.к.")
    }

    func testPathsAndEnglishShorthandAreNotAbbreviations() {
        for token in ["src/main", "n/a", "n/r", "a/b/", "and/or", "/usr/"] {
            XCTAssertNil(WrongLayoutShorthand.match(token, enabledLanguages: enRu, activeLayouts: layouts), token)
        }
    }

    func testAbbreviationIsCorrectedAutomatically() async {
        let planned = await engine.planCorrection("n/r/")
        guard case .autoReplace(let candidate) = planned.plan else {
            return XCTFail("Expected an automatic correction, got \(planned.plan)")
        }
        XCTAssertEqual(candidate.replacement, "т.к.")
        XCTAssertEqual(planned.result.targetLanguage, .russian)
    }

    func testAbbreviationIsTheFirstHotkeyCandidate() async {
        let corrected = await engine.correctLastWord("n/r/")
        XCTAssertEqual(corrected, "т.к.")
    }

    // MARK: Emoticons: Shift+; is "Ж" on the Russian layout

    func testEmoticonsTypedOnTheRussianLayout() {
        let expected = ["Ж-)": ":-)", "Ж)": ":)", "ж)": ";)", "Ж(": ":(", "Ж-(": ":-(", "ЖВ": ":D", "ЖЗ": ":P", "Ж))": ":))"]
        for (typed, emoticon) in expected {
            XCTAssertEqual(WrongLayoutShorthand.match(typed, enabledLanguages: enRu, activeLayouts: layouts)?.text, emoticon, typed)
        }
    }

    func testWordsAreNotEmoticons() {
        for token in ["Ж", "ЖБ", "Ж.", "жук", "привет", ":-)", "hello"] {
            XCTAssertNil(WrongLayoutShorthand.match(token, enabledLanguages: enRu, activeLayouts: layouts), token)
        }
    }

    func testEmoticonIsCorrectedWithoutSwitchingTheLayout() async {
        let planned = await engine.planCorrection("Ж-)")
        guard case .autoReplace(let candidate) = planned.plan else {
            return XCTFail("Expected an automatic correction, got \(planned.plan)")
        }
        XCTAssertEqual(candidate.replacement, ":-)")
        XCTAssertNil(planned.result.targetLanguage, "An emoticon must not switch the layout")
    }

    func testEmoticonIsTheFirstHotkeyCandidate() async {
        let corrected = await engine.correctLastWord("Ж-)")
        XCTAssertEqual(corrected, ":-)")
    }

    func testNoShorthandWithoutTheLanguages() {
        XCTAssertNil(WrongLayoutShorthand.match("Ж-)", enabledLanguages: [.russian, .hebrew], activeLayouts: layouts))
        XCTAssertNil(WrongLayoutShorthand.match("n/r/", enabledLanguages: [.english, .hebrew], activeLayouts: layouts))
    }

    // MARK: "Yf;fk" was only converted by the hotkey in the Claude app

    func testWordWithPunctuationKeysIsCorrectedWhereTextCannotBeReadBack() async {
        // The reporter works in English and Russian.
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        for (typed, expected) in [("Yf;fk", "Нажал"), ("Drk.xbk", "Включил")] {
            let planned = await engine.planCorrection(typed, editingEnvironment: .nonAccessibility)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("\(typed): expected an automatic correction, got \(planned.plan)")
                continue
            }
            XCTAssertEqual(candidate.replacement, expected)
            XCTAssertEqual(planned.result.targetLanguage, .russian)
        }
    }

    // MARK: "Yf;fkb" became "Yf;али" in Telegram

    func testWordWithPunctuationKeysMissingFromTheListsIsConvertedWhole() async {
        // "нажали" is not in the frequency list, while "али" is: the split, which left
        // "Yf" as typed, outscored the whole word.
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        // In lowercase "yf" is converted on its own, and "на;али" was kept the same way.
        for (typed, expected) in [("Yf;fkb", "Нажали"), ("yf;fkb", "нажали")] {
            let planned = await engine.planCorrection(typed, editingEnvironment: .accessibility)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("\(typed): expected an automatic correction, got \(planned.plan)")
                continue
            }
            XCTAssertEqual(candidate.replacement, expected)
        }
    }

    // MARK: "Tcnm-kb" and "Vjue-kb" were only converted by the hotkey in the Claude app

    func testHyphenatedWordIsCorrectedWhereTextCannotBeReadBack() async {
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            for (typed, expected) in [("Tcnm-kb", "Есть-ли"), ("Vjue-kb", "Могу-ли")] {
                let planned = await engine.planCorrection(typed, editingEnvironment: environment)
                guard case .autoReplace(let candidate) = planned.plan else {
                    XCTFail("\(typed) (\(environment)): expected an automatic correction, got \(planned.plan)")
                    continue
                }
                XCTAssertEqual(candidate.replacement, expected)
            }
        }
    }

    func testHyphenatedWordParts() {
        XCTAssertEqual(CorrectionDecisionPolicy.hyphenatedParts(of: "Есть-ли")?.map(String.init), ["Есть", "ли"])
        XCTAssertEqual(CorrectionDecisionPolicy.hyphenatedParts(of: "кто-то,")?.map(String.init), ["кто", "то"])
        XCTAssertNil(CorrectionDecisionPolicy.hyphenatedParts(of: "привет"), "No hyphen")
        XCTAssertNil(CorrectionDecisionPolicy.hyphenatedParts(of: "a--b"), "An empty part")
        XCTAssertNil(CorrectionDecisionPolicy.hyphenatedParts(of: "v1-beta"), "Not only letters")

        XCTAssertTrue(CorrectionDecisionPolicy.isHyphenatedWord(original: "Tcnm-kb", converted: "Есть-ли"))
        // A key that is a hyphen only after conversion is not the hyphen that was typed.
        XCTAssertFalse(CorrectionDecisionPolicy.isHyphenatedWord(original: "Tcnm_kb", converted: "Есть-ли"))
    }

    func testWordWithPunctuationKeysIsNeverConvertedInPieces() async {
        // With Hebrew on too, "Yf;fk" was split at ";" and its end converted alone:
        // "Yf;כל".
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            for (typed, expected) in [("Yf;fk", "Нажал"), ("Drk.xbk", "Включил")] {
                let planned = await engine.planCorrection(typed, editingEnvironment: environment)
                if case .autoReplace(let candidate) = planned.plan {
                    XCTAssertEqual(candidate.replacement, expected, "\(typed) (\(environment))")
                }
            }
        }
    }

    // MARK: A "." after a Slack mention was held for the hotkey as "ю"

    func testLonePeriodIsLeftAlone() async {
        for token in [".", ","] {
            let planned = await engine.planCorrection(token)
            switch planned.plan {
            case .none:
                break
            default:
                XCTFail("\"\(token)\" must be left alone, got \(planned.plan)")
            }
        }
        let suggestion = await engine.applyPendingSuggestion()
        XCTAssertNil(suggestion, "Nothing may be waiting for the hotkey")
    }

    // MARK: Slack: ":-)" then "B", and the hotkey's first press did nothing

    func testSuggestionIsDroppedByTheNextWord() async {
        // ":-)" was held for the hotkey ("Ж-)"). The next word's correction didn't go
        // through, and the hotkey applied the suggestion for ":-)" instead of converting
        // "B"; the field didn't show what it looked for, so nothing happened.
        let emoticon = await engine.planCorrection(":-)", phraseBuffer: "Но я не провел параллелей.")
        guard case .hint = emoticon.plan else {
            return XCTFail("\":-)\" is expected to wait for the hotkey, got \(emoticon.plan)")
        }
        _ = await engine.planCorrection("B", phraseBuffer: "Но я не провел параллелей.")
        let suggestion = await engine.applyPendingSuggestion()
        XCTAssertNil(suggestion, "The suggestion was for the word before")
    }

    // MARK: "На всякийс лучай" became "На всякийc kexfq"

    func testTextStartingInsideAWordIsNotAWholeWord() {
        let text = "На всякийс лучай "
        let location = (text as NSString).range(of: "с лучай").location
        XCTAssertTrue(EventMonitor.continuesWordBefore(location: location, in: text))
        XCTAssertFalse(EventMonitor.continuesWordBefore(location: (text as NSString).range(of: "всякийс").location, in: text))
        XCTAssertFalse(EventMonitor.continuesWordBefore(location: 0, in: text))
        XCTAssertFalse(EventMonitor.continuesWordBefore(location: 1, in: "(ghbdtn"))
        XCTAssertTrue(EventMonitor.continuesWordBefore(location: 3, in: "abc1"))
    }

    func testSingleLetterBeforeAWordIsOnlyConvertedIntoAWord() async {
        let cyrillicS = await engine.contextualCascadeCorrection(for: "с", targetLanguage: .english)
        XCTAssertNil(cyrillicS, "A Russian \"с\" before an English word is not \"c\"")
        let cyrillicV = await engine.contextualCascadeCorrection(for: "в", targetLanguage: .english)
        XCTAssertNil(cyrillicV)
        let englishI = await engine.contextualCascadeCorrection(for: "Ш", targetLanguage: .english)
        XCTAssertEqual(englishI, "I")
        let russianU = await engine.contextualCascadeCorrection(for: "e", targetLanguage: .russian)
        XCTAssertEqual(russianU, "у")
    }

    func testMisspelledRussianWordStaysRussian() async {
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("лучай", editingEnvironment: environment)
            let evidence = planned.result.evidence
            XCTAssertNotEqual(
                planned.result.targetLanguage, .english,
                "\(environment): plan=\(planned.plan) corrected=\(planned.result.corrected ?? "nil") "
                    + "action=\(planned.result.action) hyp=\(String(describing: evidence?.decision.layoutHypothesis)) "
                    + "conf=\(String(describing: evidence?.confidence)) kind=\(String(describing: evidence?.tokenKind))"
            )
            if case .autoReplace = planned.plan {
                XCTFail("\(environment): \"лучай\" must not be replaced, got \(planned.result.corrected ?? "nil")")
            }
        }
    }

    // MARK: "ghbdtn tcnm" became "привет еcnm"

    func testLettersTypedAfterTheSwitchAreConverted() {
        XCTAssertEqual(
            EventMonitor.convertLettersTypedAfterSwitch("cnm", from: .english, to: .russian, activeLayouts: layouts),
            "сть"
        )
        XCTAssertEqual(
            EventMonitor.convertLettersTypedAfterSwitch("сть", from: .english, to: .russian, activeLayouts: layouts),
            "сть",
            "Letters already in the new layout stay"
        )
        XCTAssertEqual(
            EventMonitor.convertLettersTypedAfterSwitch("n,", from: .english, to: .russian, activeLayouts: layouts),
            "т,",
            "Punctuation stays"
        )
    }

    // MARK: "Cgfcb,j!" and "\"nj" were only suggested; "b" after "Прочитай" was left

    func testWordWithPunctuationKeysAndSentencePunctuationIsCorrected() async {
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("Cgfcb,j!", editingEnvironment: environment)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("Cgfcb,j! (\(environment)): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, "Спасибо!")
        }
    }

    func testWordStartingWithAQuoteKeyIsCorrectedWhereTextCannotBeReadBack() async {
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        let planned = await engine.planCorrection("\"nj", editingEnvironment: .nonAccessibility)
        guard case .autoReplace(let candidate) = planned.plan else {
            return XCTFail("\"nj: expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
        }
        XCTAssertEqual(candidate.replacement, "Это")
    }

    /// Slack: the automatic correction failed and the hotkey got "nj" without its quote,
    /// giving "\"то". With the quote the hotkey gives the whole word.
    func testHotkeyConvertsAWordStartingWithAQuoteKeyWhole() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
        let corrected = await engine.correctLastWord("\"nj", bundleId: "com.tinyspeck.slackmacgap")
        XCTAssertEqual(corrected, "Это")
    }

    /// The reporter's own settings: the aggressive preset, the ABC layout, learning on.
    func testWordStartingWithAQuoteKeyIsCorrectedWithTheReportersSettings() async {
        let saved = await MainActor.run { () -> (SettingsManager.BehaviorPreset, Int, Double) in
            let settings = SettingsManager.shared
            let saved = (settings.behaviorPreset, settings.minAutoCorrectWordLength, settings.blindAutoCorrectConfidence)
            settings.customEnabledLanguages = [.english, .russian]
            settings.activeLayouts = ["en": "abc", "he": "hebrew", "ru": "russianwin"]
            settings.behaviorPreset = .aggressive
            settings.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
            settings.blindAutoCorrectConfidence = AutoCorrectionLimits.default.blindConfidence
            settings.isLearningEnabled = true
            return saved
        }
        // As in the report: "Cgfcb,j!" was corrected to Russian just before "\"nj", so the
        // history's last language is Russian for the second word.
        for (typed, expected) in [("\"nj", "Это"), ("Cgfcb,j!", "Спасибо!"), ("\"nj", "Это")] {
            let planned = await engine.planCorrection(typed, editingEnvironment: .nonAccessibility)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("\(typed): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, expected)
        }

        // With a minimum word length of 3 the two-letter "Это" is left to the hotkey,
        // and the trail says so.
        await MainActor.run { SettingsManager.shared.minAutoCorrectWordLength = 3 }
        let limited = await engine.planCorrection("\"nj", editingEnvironment: .nonAccessibility)
        if case .autoReplace = limited.plan {
            XCTFail("\"nj must be left to the hotkey with a minimum word length of 3")
        }
        XCTAssertTrue(limited.trail?.contains("below_min_length") == true, limited.trail ?? "-")

        await MainActor.run {
            let settings = SettingsManager.shared
            settings.behaviorPreset = saved.0
            settings.minAutoCorrectWordLength = saved.1
            settings.blindAutoCorrectConfidence = saved.2
        }
    }

    func testDecisionSaysHowAWordWasDecided() async {
        let planned = await engine.planCorrection("Yf;fk", editingEnvironment: .accessibility)
        XCTAssertNotNil(planned.trail)
        XCTAssertTrue(planned.trail?.contains("policy=") == true, planned.trail ?? "-")
    }

    func testOneLetterRussianWordAfterARussianWordIsCorrected() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.minAutoCorrectWordLength = 2
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("b", phraseBuffer: "Прочитай", editingEnvironment: environment)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("b (\(environment)): expected an automatic correction, got \(planned.plan)")
                continue
            }
            XCTAssertEqual(candidate.replacement, "и")
            XCTAssertEqual(planned.result.targetLanguage, .russian)
        }
        XCTAssertTrue(EventMonitor.isOneLetterRussianWord(original: "b", replacement: "и"))
    }

    func testOneLetterIsLeftAloneWithoutARussianWordBeforeIt() async {
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        for (token, phrase) in [("b", ""), ("b", "plan"), ("B", "Прочитай"), ("a", "Прочитай")] {
            let planned = await engine.planCorrection(token, phraseBuffer: phrase, editingEnvironment: .nonAccessibility)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("\(token) after \"\(phrase)\" was replaced with \(candidate.replacement)")
            }
        }
    }

    // MARK: "Yj", "Z" and "E" starting a sentence were left as typed

    func testCapitalizedShortWordIsCorrectedLikeTheLowercaseOne() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            for (typed, expected) in [("yj", "но"), ("Yj", "Но")] {
                let planned = await engine.planCorrection(typed, editingEnvironment: environment)
                guard case .autoReplace(let candidate) = planned.plan else {
                    XCTFail("\(typed) (\(environment)): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                    continue
                }
                XCTAssertEqual(candidate.replacement, expected)
            }
        }
        XCTAssertEqual(ConfidenceRouter.lowercasedCapitalizedShortWord("Yj"), "yj")
        for token in ["YJ", "yJ", "yj", "Y", "Yjnj", "Y1"] {
            XCTAssertNil(ConfidenceRouter.lowercasedCapitalizedShortWord(token), token)
        }
    }

    func testCapitalizedEnglishWordsStayEnglish() async {
        await MainActor.run { SettingsManager.shared.customEnabledLanguages = [.english, .russian] }
        for word in ["Vs", "Ok", "No", "The", "Yes", "Hi"] {
            let planned = await engine.planCorrection(word, editingEnvironment: .accessibility)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("\(word) was replaced with \(candidate.replacement)")
            }
        }
    }

    func testCapitalOneLetterRussianWordStartingTheText() async {
        let saved = await MainActor.run { () -> (Int, Language) in
            let settings = SettingsManager.shared
            let saved = (settings.minAutoCorrectWordLength, settings.preferredLanguage)
            settings.customEnabledLanguages = [.english, .russian]
            settings.minAutoCorrectWordLength = 1
            settings.preferredLanguage = .russian
            return saved
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            for (typed, expected) in [("Z", "Я"), ("E", "У"), ("D", "В")] {
                let planned = await engine.planCorrection(typed, phraseBuffer: "", editingEnvironment: environment)
                guard case .autoReplace(let candidate) = planned.plan else {
                    XCTFail("\(typed) (\(environment)): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                    continue
                }
                XCTAssertEqual(candidate.replacement, expected)
                XCTAssertEqual(planned.result.targetLanguage, .russian)
            }
            // English one-letter words, and lowercase letters that may be anything.
            for typed in ["I", "A", "z", "e"] {
                let planned = await engine.planCorrection(typed, phraseBuffer: "", editingEnvironment: environment)
                if case .autoReplace(let candidate) = planned.plan {
                    XCTFail("\(typed) (\(environment)) was replaced with \(candidate.replacement)")
                }
            }
        }
        XCTAssertTrue(EventMonitor.isOneLetterRussianWord(original: "Z", replacement: "Я"))

        // Without the preference, or with the default length limit, nothing says the
        // letter is Russian.
        for (length, preferred) in [(1, Language.english), (AutoCorrectionLimits.default.minimumWordLength, .russian)] {
            await MainActor.run {
                SettingsManager.shared.minAutoCorrectWordLength = length
                SettingsManager.shared.preferredLanguage = preferred
            }
            let planned = await engine.planCorrection("Z", phraseBuffer: "", editingEnvironment: .accessibility)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("Z (length \(length), preferred \(preferred)) was replaced with \(candidate.replacement)")
            }
        }

        await MainActor.run {
            SettingsManager.shared.minAutoCorrectWordLength = saved.0
            SettingsManager.shared.preferredLanguage = saved.1
        }
    }

    func testCapitalOneLetterRussianWordStartingASentenceAfterARussianOne() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("Z", phraseBuffer: "Привет.", editingEnvironment: environment)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("Z (\(environment)): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, "Я")
        }
        // Inside a sentence a capital letter is meant: "поколение Z", "витамин E".
        for (typed, phrase) in [("Z", "поколение"), ("E", "витамин"), ("Z", "Hello.")] {
            let planned = await engine.planCorrection(typed, phraseBuffer: phrase, editingEnvironment: .accessibility)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("\(typed) after \"\(phrase)\" was replaced with \(candidate.replacement)")
            }
        }
    }

    // MARK: Slack: "\"nj ;t", "Cfvvfhb" and "Z" on a new line were left as typed

    func testWordWithOneLatinLetterAndAPunctuationKeyIsCorrected() async {
        // ";t" is "же": the single-letter safety counted only the "t", and the policy
        // took it for a one-letter word.
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
            SettingsManager.shared.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
        }
        for phrase in ["", "Это"] {
            let planned = await engine.planCorrection(";t", phraseBuffer: phrase, editingEnvironment: .accessibility)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("\";t\" after \"\(phrase)\": expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, "же")
        }
        // A lone letter is still kept.
        let planned = await engine.planCorrection("t", phraseBuffer: "Это", editingEnvironment: .accessibility)
        if case .autoReplace(let candidate) = planned.plan {
            XCTFail("\"t\" was replaced with \(candidate.replacement)")
        }
    }

    func testSummaryIsAKnownRussianWord() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
        let planned = await engine.planCorrection("Cfvvfhb", editingEnvironment: .accessibility)
        guard case .autoReplace(let candidate) = planned.plan else {
            return XCTFail("Expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
        }
        XCTAssertEqual(candidate.replacement, "Саммари")
    }

    func testCapitalOneLetterRussianWordStartingALine() async {
        let saved = await MainActor.run { () -> (Int, Language) in
            let settings = SettingsManager.shared
            let saved = (settings.minAutoCorrectWordLength, settings.preferredLanguage)
            settings.customEnabledLanguages = [.english, .russian]
            settings.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
            settings.preferredLanguage = .english
            return saved
        }
        // After a Russian line, as after a sentence.
        var planned = await engine.planCorrection("Z", phraseBuffer: "Саммари\n", editingEnvironment: .accessibility)
        if case .autoReplace(let candidate) = planned.plan {
            XCTAssertEqual(candidate.replacement, "Я")
        } else {
            XCTFail("Z after \"Саммари\" and a line break: got \(planned.plan), why \(planned.trail ?? "-")")
        }
        // Inside the line the capital is meant.
        planned = await engine.planCorrection("Z", phraseBuffer: "Саммари", editingEnvironment: .accessibility)
        if case .autoReplace(let candidate) = planned.plan {
            XCTFail("Z inside the line was replaced with \(candidate.replacement)")
        }

        // After any line, as at the start of the text.
        await MainActor.run {
            SettingsManager.shared.minAutoCorrectWordLength = 1
            SettingsManager.shared.preferredLanguage = .russian
        }
        planned = await engine.planCorrection("Z", phraseBuffer: "Hello\n", editingEnvironment: .accessibility)
        if case .autoReplace(let candidate) = planned.plan {
            XCTAssertEqual(candidate.replacement, "Я")
        } else {
            XCTFail("Z after \"Hello\" and a line break: got \(planned.plan), why \(planned.trail ?? "-")")
        }

        await MainActor.run {
            SettingsManager.shared.minAutoCorrectWordLength = saved.0
            SettingsManager.shared.preferredLanguage = saved.1
        }
    }

    // MARK: "Ye" was left instead of "Ну"

    /// The spell checker takes "ye" (and "kb", "pf", "bp") for English, and two letters
    /// are too short for the frequency lists, so the word as typed always won.
    func testTwoLetterRussianWordsOfTheLexiconBeatSpellCheckerOnlyWords() async {
        let savedMinimum = await MainActor.run { () -> Int in
            let settings = SettingsManager.shared
            let saved = settings.minAutoCorrectWordLength
            settings.customEnabledLanguages = [.english, .russian]
            settings.activeLayouts = ["en": "abc", "ru": "russianwin"]
            settings.minAutoCorrectWordLength = 1
            return saved
        }
        let cases: [(String, String, String)] = [
            ("Ye", "", "Ну"), ("ye", "Это верно", "ну"), ("Ye", "Hello", "Ну"),
            ("kb", "", "ли"), ("pf", "Это", "за"), ("bp", "", "из")
        ]
        for (typed, phrase, expected) in cases {
            let planned = await engine.planCorrection(typed, phraseBuffer: phrase, editingEnvironment: .accessibility)
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("\(typed) after \"\(phrase)\": expected \(expected), got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, expected)
        }
        // English words the lexicon or the whitelist knows stay.
        for typed in ["of", "is", "vs", "ok", "ha", "ta"] {
            let planned = await engine.planCorrection(typed, editingEnvironment: .accessibility)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("\(typed) was replaced with \(candidate.replacement)")
            }
        }
        await MainActor.run { SettingsManager.shared.minAutoCorrectWordLength = savedMinimum }
    }

    // MARK: "JetBrains" typed on the Russian layout was taken for code

    /// Telegram, layouts en=abc and ru=russianwin: "ОуеИкфшты" was left as typed with
    /// `why=intent=code`, because any word with a capital inside counted as an identifier.
    func testMixedCaseWordTypedOnTheRussianLayoutIsCorrected() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("ОуеИкфшты", editingEnvironment: environment)
            XCTAssertFalse(planned.trail?.contains("intent=code") == true, planned.trail ?? "-")
            guard case .autoReplace(let candidate) = planned.plan else {
                XCTFail("ОуеИкфшты (\(environment)): expected an automatic correction, got \(planned.plan), why \(planned.trail ?? "-")")
                continue
            }
            XCTAssertEqual(candidate.replacement, "JetBrains")
        }
    }

    func testMixedCaseRussianNameIsLeftAlone() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
        for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
            let planned = await engine.planCorrection("ВКонтакте", editingEnvironment: environment)
            if case .autoReplace(let candidate) = planned.plan {
                XCTFail("ВКонтакте (\(environment)) was replaced with \(candidate.replacement)")
            }
        }
    }

    // MARK: "беру" became ",the": "б" is the "," key on the English layout

    private func useReportersLayouts() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
    }

    func testRussianWordStartingWithBIsLeftAlone() async {
        await useReportersLayouts()
        for word in ["беру", "берут", "бери", "бег"] {
            for environment in [EditingEnvironment.accessibility, .nonAccessibility] {
                let planned = await engine.planCorrection(word, editingEnvironment: environment)
                if case .autoReplace(let candidate) = planned.plan {
                    XCTFail("\(word) (\(environment)) was replaced with \(candidate.replacement), why \(planned.trail ?? "-")")
                }
            }
        }
    }

    func testHotkeyTurnsCommaWordBackIntoTheRussianWord() async {
        await useReportersLayouts()
        let first = await engine.correctLastWord(",the")
        XCTAssertEqual(first, "беру")
    }

    // MARK: A word typed partly in each layout

    /// bb, layouts en=abc and ru=russianwin: the opening quote was typed on the Russian
    /// layout ("Э"), then `main"` on English. The hotkey converted the whole word and the
    /// closing quote, already right, became "@": `"main@`.
    func testHotkeyConvertsOnlyThePartTypedInTheWrongLayout() async {
        await MainActor.run {
            SettingsManager.shared.customEnabledLanguages = [.english, .russian]
            SettingsManager.shared.activeLayouts = ["en": "abc", "ru": "russianwin"]
        }
        let expected = [
            "Эmain\"": "\"main\"",
            "Эmain": "\"main",
        ]
        for (typed, converted) in expected {
            await engine.resetCycling()
            let corrected = await engine.correctLastWord(typed)
            XCTAssertEqual(corrected, converted, typed)
        }
    }

    func testMixedWordKeepsMarksTypedAfterTheRightLetters() async {
        let layouts = ["en": "abc", "ru": "russianwin"]
        let quoted = await engine.convertWrongLayoutPart(of: "Эmain\"", from: .russian, to: .english, activeLayouts: layouts)
        XCTAssertEqual(quoted, "\"main\"")
        let afterRussian = await engine.convertWrongLayoutPart(of: "мир,ghbdtn", from: .english, to: .russian, activeLayouts: layouts)
        XCTAssertEqual(afterRussian, "мир,привет")
        let oneAlphabet = await engine.convertWrongLayoutPart(of: "ghbdtn", from: .english, to: .russian, activeLayouts: layouts)
        XCTAssertNil(oneAlphabet)
    }
}

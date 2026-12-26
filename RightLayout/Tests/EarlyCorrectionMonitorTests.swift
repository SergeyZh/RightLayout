import XCTest
import CoreGraphics
import ApplicationServices
@testable import RightLayout

/// A word corrected while it is being typed: what the user sees in the field as the keys
/// go on, in the layout that was switched under their fingers.
final class EarlyCorrectionMonitorTests: XCTestCase {
    /// A keyboard whose layout the monitor switches.
    private final class Keyboard: CharacterEncoder {
        static let layouts = ["en": "us", "ru": "russianwin", "he": "hebrew"]
        static let keyCodes: [Character: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38,
            "k": 40, "n": 45, "m": 46, "/": 44, ".": 47, "-": 27, ";": 41, ",": 43, " ": 49, "\r": 36, "!": 18, "2": 19, "'": 39, "[": 33,
            // With Shift; any free codes will do.
            ":": 90, ")": 91, "Z": 92, "D": 93, "E": 94, "B": 95, "?": 96
        ]
        var layout = Language.english

        func encode(event: CGEvent) -> String? {
            character(CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)))
        }

        func character(_ keyCode: CGKeyCode) -> String? {
            guard let key = Self.keyCodes.first(where: { $0.value == keyCode })?.key else { return nil }
            guard layout != .english, !" \r-2!)".contains(key) else { return String(key) }
            return LayoutMapper.shared.convert(String(key), from: .english, to: layout, activeLayouts: Self.layouts)
        }
    }

    private static let backspace: CGKeyCode = 51

    private var engine: CorrectionEngine!
    private var settings: SettingsManager!
    private var monitor: EventMonitor!
    private var time: MockTimeProvider!
    private var keyboard: Keyboard!
    /// What the app shows.
    private var field = ""
    private var appliedReplacement: (deletedCount: Int, insertedText: String)?
    private var releasedKeysShown = 0
    private var restoreSettings: (@MainActor () -> Void)?

    @MainActor
    override func setUp() async throws {
        settings = SettingsManager.shared
        let settings = SettingsManager.shared
        let saved = (
            settings.isEnabled, settings.autoSwitchLayout, settings.activeLayouts, settings.customEnabledLanguages,
            settings.isLearningEnabled, settings.behaviorPreset, settings.decisionPipeline,
            settings.holdEnterForCorrection, settings.minAutoCorrectWordLength, settings.preferredLanguage
        )
        restoreSettings = {
            settings.isEnabled = saved.0
            settings.autoSwitchLayout = saved.1
            settings.activeLayouts = saved.2
            settings.customEnabledLanguages = saved.3
            settings.isLearningEnabled = saved.4
            settings.behaviorPreset = saved.5
            settings.decisionPipeline = saved.6
            settings.holdEnterForCorrection = saved.7
            settings.minAutoCorrectWordLength = saved.8
            settings.preferredLanguage = saved.9
        }
        settings.isEnabled = true
        settings.autoSwitchLayout = true
        settings.activeLayouts = Keyboard.layouts
        settings.customEnabledLanguages = [.english, .russian]
        settings.isLearningEnabled = false
        settings.behaviorPreset = .balanced
        settings.decisionPipeline = .default
        settings.minAutoCorrectWordLength = AutoCorrectionLimits.default.minimumWordLength
        settings.preferredLanguage = .english

        try await startOver()
    }

    /// An empty field, a new monitor and the English layout.
    @MainActor
    private func startOver() async throws {
        engine = CorrectionEngine(settings: settings)
        await engine.clearHistory()
        time = MockTimeProvider()
        keyboard = Keyboard()
        monitor = EventMonitor(engine: engine, timeProvider: time, charEncoder: keyboard)
        monitor.skipPIDCheck = true
        monitor.skipSecureInputCheck = true
        monitor.skipEventPosting = true
        monitor.layoutSwitchForTesting = { [keyboard] in keyboard?.layout = $0 }
        monitor.currentLayoutForTesting = { [keyboard] in keyboard?.layout ?? .english }
        monitor.activeAppForTesting = "com.apple.TextEdit"
        await monitor.prepareEarlyCorrection()
        field = ""
        appliedReplacement = nil
        releasedKeysShown = 0
    }

    @MainActor
    override func tearDown() async throws {
        await engine.clearHistory()
        restoreSettings?()
        monitor = nil
        engine = nil
    }

    // MARK: The keyboard and the field

    @MainActor
    private func press(_ keyCode: CGKeyCode) {
        let proxy = unsafeBitCast(Int(8), to: CGEventTapProxy.self)
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: true)!
        let shown = keyboard.character(keyCode)
        if monitor.handleEvent(proxy: proxy, type: .keyDown, event: event) != nil {
            show(keyCode, as: shown)
        }
        time.advance(by: 0.03)
    }

    private func show(_ keyCode: CGKeyCode, as character: String?) {
        if keyCode == Self.backspace {
            field = String(field.dropLast())
        } else {
            field += character ?? ""
        }
    }

    /// Presses the keys that give `keys` on the English layout, without waiting for the
    /// monitor in between.
    @MainActor
    private func type(_ keys: String) {
        for key in keys { press(Keyboard.keyCodes[key]!) }
    }

    /// Lets the monitor finish, and shows in the field what it did there.
    @MainActor
    private func settle() async throws {
        var idlePolls = 0
        for poll in 0..<100_000 where idlePolls < 4 {
            // Two replacements can follow each other at once ("z" with the word after it):
            // look in between, and only count time every so often.
            if poll % 100 == 99 {
                try await Task.sleep(nanoseconds: 5_000_000)
                idlePolls = monitor.isIdleForTesting ? idlePolls + 1 : 0
            } else {
                await Task.yield()
            }
            if let replacement = monitor.lastReplacement,
               appliedReplacement?.deletedCount != replacement.deletedCount
                || appliedReplacement?.insertedText != replacement.insertedText {
                appliedReplacement = replacement
                field = String(field.dropLast(replacement.deletedCount)) + replacement.insertedText
            }
            let released = monitor.releasedHeldKeysForTesting.filter { $0.type == .keyDown }
            for key in released.dropFirst(releasedKeysShown) {
                show(key.keyCode, as: keyboard.character(key.keyCode))
            }
            releasedKeysShown = released.count
        }
    }

    /// Types one key at a time, each after the monitor is done with the one before.
    @MainActor
    private func typeSlowly(_ keys: String) async throws {
        for key in keys {
            type(String(key))
            try await settle()
        }
    }

    // MARK: Going on with the word

    @MainActor
    func testAWordIsCorrectedAtItsThirdLetterAndTypedOn() async throws {
        type("gh")
        try await settle()
        XCTAssertEqual(field, "gh")

        type("b")
        try await settle()
        XCTAssertEqual(field, "при")
        XCTAssertEqual(keyboard.layout, .russian)
        XCTAssertEqual(monitor.typedTokenForTesting, "при")

        try await typeSlowly("dtn")
        XCTAssertEqual(field, "привет")
        XCTAssertEqual(monitor.typedTokenForTesting, "привет")

        type(" ")
        try await settle()
        XCTAssertEqual(field, "привет ")
        XCTAssertEqual(keyboard.layout, .russian)
        XCTAssertEqual(monitor.lastReplacement?.insertedText, "при", "Nothing is replaced at the end")
        XCTAssertTrue(monitor.phraseContextForTesting.hasSuffix("привет"), monitor.phraseContextForTesting)

        let history = await engine.getHistory()
        XCTAssertEqual(history.map(\.original), ["ghbdtn"], "Listed once, as a whole word")
        XCTAssertEqual(history.map(\.corrected), ["привет"])
    }

    @MainActor
    func testKeysTypedDuringTheReplacementFollowIt() async throws {
        // All of it arrives before the monitor gets to do anything.
        type("ghbdtn rfr ")
        XCTAssertEqual(field, "ghb", "The keys after the third letter wait")
        try await settle()
        XCTAssertEqual(field, "привет как ")
        XCTAssertEqual(keyboard.layout, .russian)
        let pressed = monitor.releasedHeldKeysForTesting.map(\.keyCode)
        XCTAssertEqual(pressed, "dtn rfr ".map { Keyboard.keyCodes[$0]! }, "In order, none lost")
    }

    @MainActor
    func testPunctuationAfterTheWordIsTypedInTheNewLayout() async throws {
        type("ghb")
        try await settle()
        type("dtn/ ") // "/" is "." on the Russian layout.
        try await settle()
        XCTAssertEqual(field, "привет. ")
    }

    @MainActor
    func testAWordTypedRightIsNotTouched() async throws {
        type("system ")
        try await settle()
        XCTAssertEqual(field, "system ")
        XCTAssertNil(monitor.lastReplacement)
        XCTAssertEqual(keyboard.layout, .english)
    }

    @MainActor
    func testAWordRightAsTypedIsPutBackAtItsEnd() async throws {
        type("bcr")
        try await settle()
        XCTAssertEqual(field, "иск", "Its start alone looks Russian")
        type("ypt ")
        try await settle()
        XCTAssertEqual(field, "bcrypt ")
        XCTAssertEqual(keyboard.layout, .english, "And the layout with it")
        let history = await engine.getHistory()
        XCTAssertTrue(history.isEmpty)
    }

    @MainActor
    func testAWordTypedInABurstIsStillPutBack() async throws {
        type("bcr")
        try await settle()
        XCTAssertEqual(field, "иск")
        type("ypt the ")
        try await settle()
        XCTAssertEqual(field, "bcrypt the ")
        XCTAssertEqual(keyboard.layout, .english)
    }

    @MainActor
    func testEnterGoesThroughAfterAWordPutBack() async throws {
        settings.holdEnterForCorrection = true
        type("bcrypt")
        try await settle()
        type("\r")
        try await settle()
        XCTAssertEqual(field, "bcrypt")
        XCTAssertEqual(monitor.releasedEnterCount, 1, "What is sent is what was typed")
    }

    @MainActor
    func testTheNextWordIsCheckedAloneAfterAWordPutBackAndEnter() async throws {
        settings.holdEnterForCorrection = true
        type("bcrypt")
        try await settle()
        type("\r")
        try await settle()
        XCTAssertEqual(monitor.typedTokenForTesting, "")
        type("ghbdtn ")
        try await settle()
        XCTAssertEqual(field, "bcryptпривет ", "The released Enter isn't shown in this field")
    }

    @MainActor
    func testKeysTypedAfterEnterFollowIt() async throws {
        settings.holdEnterForCorrection = true
        type("ghbdtn")
        try await settle()
        type("\rr")
        try await settle()
        XCTAssertEqual(field, "приветк")
        XCTAssertEqual(monitor.releasedEnterCount, 1)
    }

    // MARK: Who switches the layout, what follows, and how the word ends

    /// A step in typing a word: keys, named by the letters they give on the English layout,
    /// on a layout the user switched to by hand if it isn't the one that is on.
    private typealias Step = (layout: Language?, keys: String)

    @MainActor
    func testEveryWayAWordGoesOnUpToASpace() async throws {
        try await checkEveryWay(ending: " ", shown: " ")
    }

    @MainActor
    func testEveryWayAWordGoesOnUpToEnter() async throws {
        try await checkEveryWay(ending: "\r", shown: "")
    }

    @MainActor
    func testEveryWayAWordGoesOnUpToAMark() async throws {
        try await checkEveryWay(ending: "! ", shown: "! ")
    }

    /// Every way a word can go on after its start was corrected, ended in every way. The
    /// field must have one of the two readings of the keys or what the user made of it,
    /// never letters of two alphabets side by side.
    @MainActor
    private func checkEveryWay(ending: String, shown end: String) async throws {
        let en = Language.english, ru = Language.russian
        let cases: [(start: String, on: Language, steps: [Step], word: String, layout: Language)] = [
            // Nobody but us switched the layout.
            ("ghb", en, [(nil, "dtn")], "привет", ru),
            ("bcr", en, [(nil, "ypt")], "bcrypt", en),
            ("ghb", en, [(nil, ",sk")], "прибыл", ru),
            ("ghb", en, [(nil, "dtn-rfr")], "привет-как", ru),
            ("web", ru, [(nil, "-site")], "web-site", en),
            // The user switched it back, letter to letter: still one word.
            ("bcr", en, [(en, "ypt")], "bcrypt", en),
            ("ghb", en, [(en, "dtn")], "привет", ru),
            ("ghb", en, [(en, ",sk")], "прибыл", ru),
            ("hel", ru, [(ru, "lo")], "hello", en),
            ("ghb", en, [(en, "d"), (ru, "tn")], "привет", ru),
            ("ghb", en, [(en, ","), (ru, "sk")], "прибыл", ru),
            ("pyf", en, [(en, ".")], "знаю", ru),
            ("dct", en, [(en, ".")], "все.", en),
            // After a mark: a part of its own.
            ("web", ru, [(nil, "-"), (ru, "lbpfqy")], "web-дизайн", ru),
            ("web", ru, [(ru, "-lbpfqy")], "web-дизайн", ru),
            ("ghb", en, [(en, "-release")], "при-release", en),
            ("ghb", en, [(nil, "dtn"), (en, ".txt")], "привет.txt", en),
            ("ghb", en, [(nil, "dtn/"), (en, "txt")], "привет.txt", en),
            ("ghb", en, [(en, "-web-"), (ru, "rjl")], "при-web-код", ru),
            ("bcr", en, [(en, "ypt-"), (ru, "rjl")], "bcrypt-код", ru),
            ("bcr", en, [(nil, "ypt-"), (en, "ok")], "bcrypt-ok", en),
            // Switched there and back with nothing typed, or at the very end.
            ("ghb", en, [(en, ""), (ru, "dtn")], "привет", ru),
            ("ghb", en, [(nil, "dtn"), (en, "")], "привет", en),
            ("bcr", en, [(nil, "ypt"), (en, "")], "bcrypt", en)
        ]
        for testCase in cases {
            try await startOver()
            settings.holdEnterForCorrection = true
            keyboard.layout = testCase.on
            type(testCase.start)
            try await settle()
            for step in testCase.steps {
                if let layout = step.layout, layout != keyboard.layout {
                    keyboard.layout = layout
                    await monitor.handleLayoutChange()
                }
                type(step.keys)
                try await settle()
            }
            type(ending)
            try await settle()
            let name = "\(testCase.start) \(testCase.steps)"
            XCTAssertEqual(field, testCase.word + end, name)
            XCTAssertEqual(keyboard.layout, testCase.layout, name)
        }
    }

    @MainActor
    func testBackspaceOverWhereTheLayoutWasSwitched() async throws {
        let en = Language.english, ru = Language.russian
        func word(_ steps: [(layout: Language?, keys: String, erased: Int)]) async throws -> String {
            try await startOver()
            type("ghb")
            try await settle()
            for step in steps {
                if let layout = step.layout { keyboard.layout = layout }
                type(step.keys)
                for _ in 0..<step.erased { press(Self.backspace) }
                try await settle()
            }
            type(" ")
            try await settle()
            return field
        }
        var typed = try await word([(en, "-rel", 4), (ru, "dtn", 0)])
        XCTAssertEqual(typed, "привет ")
        typed = try await word([(en, "-rel", 4), (nil, "dtn", 0)])
        XCTAssertEqual(typed, "привет ", "Still on the layout switched to")
        typed = try await word([(en, "-rel", 3), (nil, "web", 0)])
        XCTAssertEqual(typed, "при-web ")
        typed = try await word([(en, "-rel", 5), (ru, "bdtn", 0)])
        XCTAssertEqual(typed, "привет ", "Into the corrected start")
    }

    @MainActor
    func testAClickLeavesTheWordAsItIs() async throws {
        type("bcr")
        try await settle()
        keyboard.layout = .english
        type("ypt")
        let proxy = unsafeBitCast(Int(8), to: CGEventTapProxy.self)
        let click = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)!
        _ = monitor.handleEvent(proxy: proxy, type: .leftMouseDown, event: click)
        type(" ")
        try await settle()
        XCTAssertEqual(field, "искypt ", "As any word left by a click")
        type("ghbdtn ")
        try await settle()
        XCTAssertTrue(field.hasSuffix("привет "), field)
    }

    @MainActor
    func testAPartInAThirdLanguageIsKept() async throws {
        type("ghb")
        try await settle()
        keyboard.layout = .hebrew
        type("aku ")
        try await settle()
        XCTAssertEqual(field, "при" + "שלו" + " ")
    }

    @MainActor
    func testLatinTextWithDigitsIsPutBack() async throws {
        type("dct")
        try await settle()
        XCTAssertEqual(field, "все")
        type("2 ")
        try await settle()
        XCTAssertEqual(field, "dct2 ")
    }

    // MARK: A word of two languages

    /// Types `start` on `first`'s layout by mistake, then switches by hand and types `end`.
    @MainActor
    private func typeWord(_ start: String, on first: Language, thenOn second: Language, _ end: String) async throws -> String {
        field = ""
        keyboard.layout = first
        type(start)
        try await settle()
        keyboard.layout = second
        await monitor.handleLayoutChange()
        type(end)
        try await settle()
        let beforeSpace = field
        type(" ")
        try await settle()
        XCTAssertEqual(field, beforeSpace + " ", "Right before the space already")
        XCTAssertEqual(keyboard.layout, second, "The layout is the one switched to by hand")
        return field
    }

    @MainActor
    func testLettersTypedAfterSwitchingByHandAreKept() async throws {
        // Keys are named by the letters they give on the English layout. The two words that
        // start with "при" are apart: `settle` can't tell the same replacement twice in a row.
        var word = try await typeWord("web-", on: .russian, thenOn: .russian, "lbpfqy")
        XCTAssertEqual(word, "web-дизайн ")
        word = try await typeWord("ghb-", on: .english, thenOn: .english, "release")
        XCTAssertEqual(word, "при-release ")
        word = try await typeWord("html-", on: .russian, thenOn: .russian, "rjl")
        XCTAssertEqual(word, "html-код ")
        word = try await typeWord("ghbdtn/", on: .english, thenOn: .english, "txt")
        XCTAssertEqual(word, "привет.txt ")
        word = try await typeWord("online-", on: .russian, thenOn: .russian, "irjkf")
        XCTAssertEqual(word, "online-школа ")
        word = try await typeWord("google-", on: .russian, thenOn: .russian, "nf,kbwf")
        XCTAssertEqual(word, "google-таблица ")
    }

    @MainActor
    func testLettersErasedAfterSwitchingByHandAreForgotten() async throws {
        type("ghb-")
        try await settle()
        keyboard.layout = .english
        type("rel")
        for _ in 0..<4 { press(Self.backspace) }
        XCTAssertEqual(field, "при")
        keyboard.layout = .russian
        type("dtn ")
        try await settle()
        XCTAssertEqual(field, "привет ")
    }

    @MainActor
    func testSwitchingByHandInTheWordSaysNothingAgainstTheCorrection() async throws {
        type("ghb-")
        try await settle()
        keyboard.layout = .english
        await monitor.handleLayoutChange()
        let signal = await engine.lastReportedSignal
        XCTAssertNil(signal)
    }

    // MARK: One-letter words and emoticons around it

    /// The keys give the same text as without the correction of unfinished words. "<" puts
    /// the layout back to English by hand.
    @MainActor
    private func checkAround(
        preferring preferred: Language = .russian,
        _ cases: [(keys: String, text: String)]
    ) async throws {
        settings.minAutoCorrectWordLength = 1
        settings.preferredLanguage = preferred
        // Held, an Enter after a correction isn't sent.
        settings.holdEnterForCorrection = false
        for (keys, text) in cases {
            for early in [true, false] {
                try await startOver()
                settings.setDecisionComponent(.earlyCorrection, enabled: early)
                await monitor.prepareEarlyCorrection()
                for key in keys {
                    if key == "<" {
                        keyboard.layout = .english
                        await monitor.handleLayoutChange()
                        continue
                    }
                    type(String(key))
                    if key == " " || key == "\r" { try await settle() }
                }
                XCTAssertEqual(field, text, "\(keys.debugDescription), early: \(early)")
            }
        }
    }

    @MainActor
    func testOneLetterWordsAfterIt() async throws {
        try await checkAround([
            ("ghbdtn! Z ", "привет! Я "), ("ghbdtn! <Z ", "привет! Я "),
            ("ghbdtn\r<Z ", "привет\rЯ "), ("ghbdtn\r- <Z ", "привет\r- Я "),
            ("ghbdtn <z ", "привет я "), ("ghbdtn <Z ", "привет Z "),
            ("bcrypt\rZ ", "bcrypt\rЯ "), ("bcrypt! Z ", "bcrypt! Я "), ("bcrypt Z ", "bcrypt Z ")
        ])
        // A sentence after an English word is only taken for Russian if that is preferred.
        try await checkAround(preferring: .english, [
            ("ghbdtn\r<Z ", "привет\rЯ "), ("bcrypt\rZ ", "bcrypt\rZ "), ("bcrypt! Z ", "bcrypt! Z ")
        ])
    }

    @MainActor
    func testOneLetterWordsBeforeIt() async throws {
        try await checkAround([
            ("z ghbdtn ", "я привет "), ("Z ghbdtn ", "Я привет "), ("- Z ghbdtn ", "- Я привет "),
            ("b\rghbdtn ", "и\rпривет "), ("ghbdtn <b ghbdtn ", "привет и привет ")
        ])
    }

    @MainActor
    func testEmoticonsAroundIt() async throws {
        try await checkAround([
            ("ghbdtn :-) ", "привет :-) "), ("ghbdtn! :-) Z ", "привет! :-) Я "),
            ("ghbdtn :-)\r<Z ", "привет :-)\rЯ "), ("ghbdtn:-) ", "ghbdtn:-) ")
        ])
    }

    /// The word is put back, and a new line starts after the held Enter.
    @MainActor
    func testAOneLetterWordAfterAHeldEnter() async throws {
        settings.holdEnterForCorrection = true
        settings.minAutoCorrectWordLength = 1
        settings.preferredLanguage = .russian
        for word in ["ghbdtn", "bcrypt"] {
            for mark in ["", "- "] {
                try await startOver()
                type(word)
                try await settle()
                type("\r")
                try await settle()
                XCTAssertEqual(monitor.releasedEnterCount, 1, word)
                keyboard.layout = .english
                field = ""
                type(mark + "Z ")
                try await settle()
                XCTAssertEqual(field, mark + "Я ", word)
            }
        }
    }

    // MARK: Taking it back

    @MainActor
    func testBackspaceErasesTheCorrectedLettersAndTypingGoesOn() async throws {
        type("ghb")
        try await settle()
        press(Self.backspace)
        XCTAssertEqual(field, "пр")
        XCTAssertEqual(monitor.typedTokenForTesting, "пр")
        type("jcnj ")
        try await settle()
        XCTAssertEqual(field, "просто ")
    }

    @MainActor
    func testAWordErasedAndTypedAgainStaysAsTyped() async throws {
        type("ghb")
        try await settle()
        for _ in 0..<3 { press(Self.backspace) }
        XCTAssertEqual(field, "")
        keyboard.layout = .english
        type("ghbdtn ")
        try await settle()
        XCTAssertEqual(field, "ghbdtn ")
        XCTAssertEqual(keyboard.layout, .english)
    }

    @MainActor
    func testTheHotkeyTakesTheCorrectionBackForGood() async throws {
        type("ghb")
        try await settle()
        XCTAssertEqual(field, "при")
        await monitor.handleHotkeyPress()
        try await settle()
        XCTAssertEqual(field, "ghb")
        keyboard.layout = .english
        type("dtn ")
        try await settle()
        XCTAssertEqual(field, "ghbdtn ", "Neither while typing nor at the end")
    }

    // MARK: Where it doesn't work

    @MainActor
    func testTerminalsAndSwitchesLeaveAWordForItsEnd() async throws {
        monitor.activeAppForTesting = "com.apple.Terminal"
        type("ghb")
        try await settle()
        XCTAssertEqual(field, "ghb")

        monitor.activeAppForTesting = "com.apple.TextEdit"
        settings.setDecisionComponent(.earlyCorrection, enabled: false)
        type("d")
        try await settle()
        XCTAssertEqual(field, "ghbd")

        settings.setDecisionComponent(.earlyCorrection, enabled: true)
        settings.autoSwitchLayout = false
        type("t")
        try await settle()
        XCTAssertEqual(field, "ghbdt")
    }

    // MARK: A field that lags (Slack, bb)

    private func snapshot(_ text: String, caret: Int? = nil, selectionLength: Int = 0) -> FocusedTextSnapshot {
        let location = caret ?? (text as NSString).length
        return FocusedTextSnapshot(
            element: AXUIElementCreateSystemWide(),
            bundleId: "com.tinyspeck.slackmacgap",
            pid: 0,
            fullText: text,
            selectedRange: NSRange(location: location, length: selectionLength),
            selectedText: "",
            caretLocation: location,
            supportsAXSelectedTextWrite: true,
            supportsAXValueWrite: true,
            supportsAXRangeWrite: true,
            capabilities: AppEditCapabilities(
                supportsSelectedTextWrite: true,
                supportsSelectedRangeWrite: true,
                supportsValueWrite: true,
                supportsSelectionRead: true,
                supportsFullTextRead: true,
                isSecureOrReadBlind: false,
                capabilityClass: .axFull,
                elementFingerprint: nil
            ),
            source: .accessibility,
            revision: 1
        )
    }

    private func check(_ text: String, caret: Int? = nil, selectionLength: Int = 0) -> String {
        switch EventMonitor.earlyFieldCheck("ghb", in: snapshot(text, caret: caret, selectionLength: selectionLength)) {
        case .ready(let context): return "ready \(context.verifiedText)"
        case .behind: return "behind"
        case .different: return "different"
        case .refused: return "refused"
        }
    }

    func testTheStartIsReplacedOnlyOnceTheFieldShowsIt() {
        XCTAssertEqual(check("Да, ghb"), "ready ghb")
        XCTAssertEqual(check("ghb"), "ready ghb")
        XCTAssertEqual(check("Да, ghb", caret: 6), "ready ghb", "A caret reported one letter behind")
        XCTAssertEqual(check("Да, ghb дальше", caret: 7), "ready ghb")
        XCTAssertEqual(check("Да, gh"), "behind")
        XCTAssertEqual(check("Да, xyz"), "different")
        XCTAssertEqual(check("абвghb"), "refused", "The end of another word")
        for before in ["site.", "a/", "-", "1", "a@", "_"] {
            XCTAssertEqual(check(before + "ghb"), "refused", before)
        }
        for before in ["(", "Да \"", "«", "“", "[", "\n", "\t"] {
            XCTAssertEqual(check(before + "ghb"), "ready ghb", before)
        }
        XCTAssertEqual(check("ghbабв", caret: 3), "refused", "Typed into a word")
        XCTAssertEqual(check("ghb", selectionLength: 0), "ready ghb")
        XCTAssertEqual(check("ghbxx", caret: 3, selectionLength: 2), "refused")
    }

    private let early = EarlyCorrection(typed: "ghb", converted: "при", source: .english, target: .russian, likelihood: 4000)

    func testAFinishedWordIsKnownInBothLayouts() async {
        let engine = self.engine!, early = self.early
        func word(_ token: String, _ parts: [EventMonitor.TypedPart] = []) async -> [String] {
            let word = await EventMonitor.finishedEarlyWord(
                token, correction: early, parts: parts, activeLayouts: Keyboard.layouts, engine: engine)
            return [word.original, word.shown] + (word.tail.isEmpty ? [] : [word.tail, word.originalWord])
        }
        func check(
            _ token: String, _ parts: [EventMonitor.TypedPart] = [], gives expected: [String], _ message: String = "", line: UInt = #line
        ) async {
            let result = await word(token, parts)
            XCTAssertEqual(result, expected, message, line: line)
        }
        await check("привет", gives: ["ghbdtn", "привет"])
        // Keys held during the switch, or taken by Slack before it noticed it.
        await check("приdtn", gives: ["ghbdtn", "привет"])
        await check("приdет", gives: ["ghbdtn", "привет"])
        await check("при,sk", gives: ["ghb,sk", "прибыл"])
        await check("при", gives: ["ghb", "при"])
        await check("пр", gives: ["gh", "пр"], "Shortened with Backspace")
        let ru = EventMonitor.TypedPart(start: 0, layout: .russian)
        await check("при-release", [ru, .init(start: 4, layout: .english)], gives: ["ghb-", "при-", "release", "ghb"])
        await check("приdtn.txt", [ru, .init(start: 7, layout: .english)], gives: ["ghbdtn/", "привет.", "txt", "ghbdtn"])
        await check("приdtn", [ru, .init(start: 3, layout: .english)], gives: ["ghbdtn", "привет"])
        await check("при.", [ru, .init(start: 3, layout: .english)], gives: ["ghb", "при", ".", "ghb"])
        await check("привіт", [ru, .init(start: 4, layout: nil)], gives: ["ghbd", "прив", "іт", "ghbd"], "A layout of another language")
    }

    func testLettersTheAppTookInTheOldLayoutAreFound() {
        func word(_ text: String, caret: Int? = nil, tail: String = "") -> String? {
            EventMonitor.earlyWord(.init(original: "ghbdtn", shown: "привет", tail: tail), in: snapshot(text, caret: caret))
        }
        XCTAssertEqual(word("Да, приdtn "), "приdtn")
        XCTAssertEqual(word("Да, привет "), "привет")
        XCTAssertEqual(word("Да, приdет к", caret: 9), "приdет")
        XCTAssertNil(word("Да, приdt"), "Not all of it is there yet")
        XCTAssertEqual(word("Да, приdtn-release ", tail: "-release"), "приdtn-release")
    }
}

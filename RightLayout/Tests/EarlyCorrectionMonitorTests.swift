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
            "k": 40, "n": 45, "m": 46, "/": 44, ".": 47, "-": 27, ";": 41, ",": 43, " ": 49, "\r": 36
        ]
        var layout = Language.english

        func encode(event: CGEvent) -> String? {
            character(CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode)))
        }

        func character(_ keyCode: CGKeyCode) -> String? {
            guard let key = Self.keyCodes.first(where: { $0.value == keyCode })?.key else { return nil }
            guard layout != .english, !" \r-".contains(key) else { return String(key) }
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
            settings.holdEnterForCorrection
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
        }
        settings.isEnabled = true
        settings.autoSwitchLayout = true
        settings.activeLayouts = Keyboard.layouts
        settings.customEnabledLanguages = [.english, .russian]
        settings.isLearningEnabled = false
        settings.behaviorPreset = .balanced
        settings.decisionPipeline = .default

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
        let proxy = unsafeBitCast(Int(0), to: CGEventTapProxy.self)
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
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 20_000_000)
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

    func testAFinishedWordIsKnownInBothLayouts() {
        func word(_ token: String, switchedByHandAt position: Int? = nil) -> [String] {
            let word = EventMonitor.finishedEarlyWord(
                token, correction: early, switchedByHandAt: position, activeLayouts: Keyboard.layouts)
            return [word.original, word.shown] + (word.tail.isEmpty ? [] : [word.tail, EventMonitor.checkedPart(of: word)])
        }
        XCTAssertEqual(word("привет"), ["ghbdtn", "привет"])
        // Keys held during the switch, or taken by Slack before it noticed it.
        XCTAssertEqual(word("приdtn"), ["ghbdtn", "привет"])
        XCTAssertEqual(word("приdет"), ["ghbdtn", "привет"])
        XCTAssertEqual(word("при"), ["ghb", "при"])
        XCTAssertEqual(word("пр"), ["gh", "пр"], "Shortened with Backspace")
        XCTAssertEqual(word("при-release", switchedByHandAt: 4), ["ghb-", "при-", "release", "ghb"])
        XCTAssertEqual(word("приdtn.txt", switchedByHandAt: 7), ["ghbdtn/", "привет.", "txt", "ghbdtn"])
    }

    func testLettersTheAppTookInTheOldLayoutAreFound() {
        func word(_ text: String, caret: Int? = nil, tail: String = "") -> String? {
            EventMonitor.earlyWord(.init(original: "ghbdtn", shown: "привет", tail: tail), in: snapshot(text, caret: caret), correction: early, activeLayouts: Keyboard.layouts)
        }
        XCTAssertEqual(word("Да, приdtn "), "приdtn")
        XCTAssertEqual(word("Да, привет "), "привет")
        XCTAssertEqual(word("Да, приdет к", caret: 9), "приdет")
        XCTAssertNil(word("Да, приdt"), "Not all of it is there yet")
        XCTAssertEqual(word("Да, приdtn-release ", tail: "-release"), "приdtn-release")
    }
}

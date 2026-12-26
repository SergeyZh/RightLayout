import XCTest
import CoreGraphics
@testable import RightLayout

/// From a report that "Z", "E" and "D" are "Я", "У" and "В" only some of the time: the
/// engine decides by what comes before the letter, and the event monitor lost it. Typed
/// here through the monitor, with the reporter's settings.
@MainActor
final class OneLetterWordContextTests: XCTestCase {
    private var engine: CorrectionEngine!
    private var settings: SettingsManager!
    private var restoreSettings: (() -> Void)?

    /// Arbitrary key codes standing for the characters typed.
    private static let keys: [Character: CGKeyCode] = {
        var keys: [Character: CGKeyCode] = [" ": 49, "\r": 36, "\u{8}": 51]
        let free = (0...100).map { CGKeyCode($0) }.filter {
            ![36, 49, 51, 76].contains($0) && !(54...63).contains($0)
        }
        for (character, code) in zip("ПокаHeloпланЗапустиbcryptan…FDBRJCEZfdbrjcezAIi.!?-", free) where keys[character] == nil {
            keys[character] = code
        }
        return keys
    }()

    override func setUp() async throws {
        let settings = SettingsManager.shared
        self.settings = settings
        let saved = (
            settings.minAutoCorrectWordLength, settings.preferredLanguage, settings.customEnabledLanguages,
            settings.activeLayouts, settings.behaviorPreset, settings.isLearningEnabled
        )
        let autoSwitch = settings.autoSwitchLayout
        restoreSettings = {
            settings.minAutoCorrectWordLength = saved.0
            settings.preferredLanguage = saved.1
            settings.customEnabledLanguages = saved.2
            settings.activeLayouts = saved.3
            settings.behaviorPreset = saved.4
            settings.isLearningEnabled = saved.5
            settings.autoSwitchLayout = autoSwitch
        }
        settings.isEnabled = true
        settings.minAutoCorrectWordLength = 1
        settings.preferredLanguage = .russian
        settings.customEnabledLanguages = [.english, .russian]
        settings.activeLayouts = ["en": "abc", "ru": "russianwin"]
        settings.behaviorPreset = .aggressive
        settings.isLearningEnabled = false
        // Keep the machine's input source untouched.
        settings.autoSwitchLayout = false

        engine = CorrectionEngine(settings: settings)
        // Warm up the models so a word is decided before the next one is typed.
        _ = await engine.correctText("hello", phraseBuffer: "", expectedLayout: nil)
    }

    override func tearDown() async throws {
        restoreSettings?()
        engine = nil
    }

    /// Types `text` ("↕" scrolls) and returns what its last word was replaced with.
    private func type(_ text: String) async throws -> String? {
        await engine.clearHistory()
        await engine.resetCycling()
        let encoder = MockCharacterEncoder()
        encoder.mapping = Dictionary(uniqueKeysWithValues: Self.keys.map { ($0.value, String($0.key)) })
        let time = MockTimeProvider()
        let monitor = EventMonitor(engine: engine, timeProvider: time, charEncoder: encoder)
        monitor.skipPIDCheck = true
        monitor.skipSecureInputCheck = true
        monitor.skipEventPosting = true

        let proxy = unsafeBitCast(Int(0), to: CGEventTapProxy.self)
        for character in text {
            if character == "↕" {
                let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0)!
                _ = monitor.handleEvent(proxy: proxy, type: .scrollWheel, event: scroll)
                continue
            }
            let code = try XCTUnwrap(Self.keys[character], "No key for \(character)")
            let (token, phrase) = (monitor.typedTokenForTesting, monitor.phraseContextForTesting)
            let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)!
            _ = monitor.handleEvent(proxy: proxy, type: .keyDown, event: event)
            time.advance(by: 0.03)
            guard character == " " || character == "\r" else { continue }
            // The word is decided on its own task, and then joins the phrase. A list
            // mark doesn't.
            let isWord = token.contains(where: \.isLetter)
            for _ in 0..<(isWord ? 200 : 5) where !isWord || monitor.phraseContextForTesting == phrase {
                try await Task.sleep(nanoseconds: 10_000_000)
            }
        }
        return monitor.lastReplacement?.insertedText.trimmingCharacters(in: .whitespaces)
    }

    func testCapitalAfterAnySentenceEnding() async throws {
        // The phrase kept the period of "Пока." (it may be a "ю") but not "!" and "?".
        for text in ["Пока. Z ", "Пока! Z ", "Пока? Z ", "Пока?! Z "] {
            let replaced = try await type(text)
            XCTAssertEqual(replaced, "Я", text)
        }
    }

    func testCapitalStartingALineAfterAScroll() async throws {
        // A scroll or a click forgets the last word, and the line break went with it.
        for text in ["Пока \r↕Z ", "Пока\r↕Z ", "Helo \r↕Z "] {
            let replaced = try await type(text)
            XCTAssertEqual(replaced, "Я", text.debugDescription)
        }
    }

    func testCapitalAfterAListMarkStartingALine() async throws {
        let replaced = try await type("Пока \r- Z ")
        XCTAssertEqual(replaced, "Я")
    }

    func testCapitalInsideASentenceIsStillLeftAlone() async throws {
        // The last one: the line break is erased, so the letter goes on the line before.
        for text in ["план B ", "Пока \rплан B ", "план - B ", "план ↕B ", "plan B ", "bcrypt Z ", "план \r\u{8}B "] {
            let replaced = try await type(text)
            XCTAssertNil(replaced, text.debugDescription)
        }
    }

    /// A sentence after an English word starts like a line does: the preferred language says
    /// what it is written in.
    func testCapitalStartingASentenceAfterAnEnglishWord() async throws {
        for (text, expected) in [
            ("Запусти bcrypt. Z ", "Я"), ("bcrypt! Z ", "Я"), ("bcrypt? Z ", "Я"), ("bcrypt… Z ", "Я"),
            ("Helo! B ", "И"), ("bcrypt. - Z ", "Я")
        ] {
            let replaced = try await type(text)
            XCTAssertEqual(replaced, expected, text)
        }
        let lowercase = try await type("bcrypt. z ")
        XCTAssertNil(lowercase)
    }

    func testCapitalAfterAnEnglishSentenceNeedsRussianPreferred() async throws {
        settings.preferredLanguage = .english
        let english = try await type("bcrypt. Z ")
        XCTAssertNil(english)
        settings.preferredLanguage = .russian
        settings.minAutoCorrectWordLength = 2
        let longerWords = try await type("bcrypt. Z ")
        XCTAssertNil(longerWords)
    }

    func testEveryOneLetterRussianWord() async throws {
        let letters: [(typed: String, expected: String)] = [
            ("F", "А"), ("D", "В"), ("B", "И"), ("R", "К"), ("J", "О"), ("C", "С"), ("E", "У"), ("Z", "Я")
        ]
        for (typed, expected) in letters {
            for before in ["", "Пока! ", "Пока \r↕"] {
                let replaced = try await type(before + typed + " ")
                XCTAssertEqual(replaced, expected, (before + typed).debugDescription)
            }
            let lowercase = try await type("Пока " + typed.lowercased() + " ")
            XCTAssertEqual(lowercase, expected.lowercased())
        }
    }

    func testEnglishOneLetterWordsAreLeftAlone() async throws {
        for before in ["", "Пока! ", "Пока \r↕", "Helo ", "bcrypt. "] {
            for letter in ["A", "I", "i"] {
                let replaced = try await type(before + letter + " ")
                XCTAssertNil(replaced, (before + letter).debugDescription)
            }
        }
    }

    /// A field read back after a click may show a list mark or an emoticon last.
    func testMarksBeforeTheLetterAreNotAWord() async {
        for (phrase, expected) in [("-", "Я"), (":-)", "Я"), ("Привет. :-)", "Я"), ("Привет! —", "Я")] {
            let planned = await engine.planCorrection("Z", phraseBuffer: phrase)
            XCTAssertEqual(planned.result.corrected, expected, phrase)
        }
        for phrase in ["план -", "Hello -", "5", "Привет. 5"] {
            let planned = await engine.planCorrection("B", phraseBuffer: phrase)
            XCTAssertNil(planned.result.corrected, phrase)
        }
    }
}

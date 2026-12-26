import XCTest
import CoreGraphics
import ApplicationServices
@testable import RightLayout

/// From a Slack field report: in a long message Slack showed the text before the caret
/// a keystroke or two late, and its caret behind its text for seconds. Words were glued
/// to the previous one ("canuse"), the hotkey needed two presses, and retyping from the
/// stale caret left stray letters ("СCrescent").
final class LaggingHostRegressionTests: XCTestCase {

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

    private func length(_ text: String) -> Int {
        (text as NSString).length
    }

    // MARK: A caret reported behind the text

    func testCaretLaggingInsideTheTypedTextIsAtTheEnd() {
        let text = "пропало его приложение для СкуысутеЖ"
        let end = length(text)
        XCTAssertEqual(
            FocusedTextContextService.laggingCaretLocation(
                fullText: text,
                selection: NSRange(location: end - 1, length: 0),
                typedTail: "СкуысутеЖ"
            ),
            end
        )
        XCTAssertEqual(
            FocusedTextContextService.laggingCaretLocation(
                fullText: text,
                selection: NSRange(location: end - 2, length: 0),
                typedTail: "СкуысутеЖ"
            ),
            end
        )
    }

    func testCaretIsTakenAsReportedOtherwise() {
        let text = "пропало его приложение для СкуысутеЖ"
        let end = length(text)
        // Already at the end.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: text, selection: NSRange(location: end, length: 0), typedTail: "СкуысутеЖ"))
        // Too far back to be lag.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: text, selection: NSRange(location: end - 7, length: 0), typedTail: "СкуысутеЖ"))
        // The field doesn't end with what was typed.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: text + "x", selection: NSRange(location: end, length: 0), typedTail: "СкуысутеЖ"))
        // Before what was typed.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: "ab", selection: NSRange(location: 0, length: 0), typedTail: "b"))
        // A selection.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: text, selection: NSRange(location: end - 1, length: 1), typedTail: "СкуысутеЖ"))
    }

    func testSuffixIsVerifiedDespiteALaggingCaret() {
        // selection={78, 0}/79, word_before_caret="кгв
        let text = "чистку приложений в Space? \"кгву"
        let end = length(text)
        guard case .verified(let context) = FocusedTextContextService.verifyExpectedSuffix(
            "\"кгву",
            in: snapshot(text, caret: end - 1)
        ) else {
            return XCTFail("A caret one character behind the typed word must not fail the check")
        }
        XCTAssertEqual(context.verifiedText, "\"кгву")
        XCTAssertEqual(context.verifiedRange, NSRange(location: end - 5, length: 5))
        XCTAssertEqual(context.snapshot.selectedRange, NSRange(location: end, length: 0))
    }

    func testBoundaryIsVerifiedDespiteALaggingCaret() {
        // selection={199, 0}/201, word_before_caret="n
        let text = "Crescent 69592f37-3017-4cae-9541-c9755d01c17d \"nj "
        let end = length(text)
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "\"nj",
            separator: " ",
            in: snapshot(text, caret: end - 2)
        ) else {
            return XCTFail("A caret two characters behind the separator must not fail the check")
        }
        XCTAssertEqual(context.verifiedText, "\"nj ")
        XCTAssertEqual(NSMaxRange(context.verifiedRange), end)
    }

    func testBoundaryWithTypedTailIsVerifiedDespiteALaggingCaret() {
        let text = "Hi ghbdtn rf"
        let end = length(text)
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "ghbdtn",
            separator: " ",
            trailingCharacterCount: 2,
            in: snapshot(text, caret: end - 1)
        ) else {
            return XCTFail("The word, its separator and the letters typed after it are all there")
        }
        XCTAssertEqual(context.verifiedText, "ghbdtn rf")
        XCTAssertEqual(NSMaxRange(context.verifiedRange), end)
    }

    // MARK: A caret behind the text, with more text after it (bb)

    // From a bb (getbb.app) report: in a note, bb reported the caret two to four
    // characters behind what was just typed, with the rest of the note after it. The
    // hotkey took the word before the stale caret and converted "T" of "Tdhj", "cx" of
    // "cxtne", or the word before ("Revolut:" for "Yf "), erasing from the real caret.

    func testSuffixIsVerifiedWithTextAfterALaggingCaret() {
        // selection={264, 0}/268, word_before_caret=T
        let text = "Main Account 15290,09 Tdhj\n"
        let end = length(text) - 1
        guard case .verified(let context) = FocusedTextContextService.verifyExpectedSuffix(
            "Tdhj",
            in: snapshot(text, caret: end - 3)
        ) else {
            return XCTFail("A caret three characters behind the typed word must not fail the check")
        }
        XCTAssertEqual(context.verifiedRange, NSRange(location: end - 4, length: 4))
        XCTAssertEqual(context.snapshot.selectedRange, NSRange(location: end, length: 0))
    }

    func testCaretFourCharactersBehindIsLag() {
        // selection={317, 0}/321, word_before_caret=cx
        let text = "C24 Smartkonto 0,16 cxtne "
        let end = length(text)
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "cxtne",
            separator: " ",
            in: snapshot(text, caret: end - 4)
        ) else {
            return XCTFail("A caret four characters behind the typed word must not fail the check")
        }
        XCTAssertEqual(context.verifiedText, "cxtne ")
        XCTAssertEqual(NSMaxRange(context.verifiedRange), end)
    }

    func testBoundaryIsVerifiedWithTheCaretBeforeTheWord() {
        // selection={311, 0}/316, word_before_caret=Revolut:
        let text = "Revolut: Yf \nnext line"
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "Yf",
            separator: " ",
            in: snapshot(text, caret: length("Revolut:"))
        ) else {
            return XCTFail("The caret on the space before the typed word lags behind it")
        }
        XCTAssertEqual(context.verifiedText, "Yf ")
        XCTAssertEqual(context.verifiedRange, NSRange(location: length("Revolut: "), length: 3))
    }

    func testTypedTextInsideALongerWordIsNotLag() {
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: "Tdhjk", selection: NSRange(location: 1, length: 0), typedTail: "Tdhj"))
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: "Revolut:xYf ", selection: NSRange(location: 8, length: 0), typedTail: "Yf "))
        // The caret is already right after the typed text; the same text follows.
        XCTAssertNil(FocusedTextContextService.laggingCaretLocation(
            fullText: "хаха ха", selection: NSRange(location: 4, length: 0), typedTail: "ха"))
    }

    func testRetypingStartsFromTheRealCaretBeforeMoreText() {
        let text = "Main Account 15290,09 Tdhj\n"
        let end = length(text) - 1
        let verifiedRange = NSRange(location: end - 4, length: 4)
        let selection = SelectionReplacementService.replaySelection(
            fullText: text,
            selection: NSRange(location: end - 3, length: 0),
            verifiedRange: verifiedRange,
            expectedOriginal: "Tdhj"
        )
        XCTAssertEqual(selection, NSRange(location: end, length: 0))
        let plan = SelectionReplacementService.verifiedReplayPlan(
            fullText: text,
            selection: selection,
            verifiedRange: verifiedRange,
            expectedOriginal: "Tdhj",
            unverifiedSuffix: ""
        )
        XCTAssertEqual(plan?.deleteCount, 4)
        XCTAssertEqual(plan?.tail, "")
    }

    func testCaretTrailingTheTypedText() {
        XCTAssertTrue(FocusedTextContextService.caretTrailsTypedText(
            snapshot("Main Account 15290,09 Tdhj\n", caret: length("Main Account 15290,09 T")), typedTail: "Tdhj"))
        XCTAssertTrue(FocusedTextContextService.caretTrailsTypedText(
            snapshot("Revolut: Yf \n", caret: length("Revolut:")), typedTail: "Yf "))
        // Further behind than a caret can lag, but the typed word is right there.
        XCTAssertTrue(FocusedTextContextService.caretTrailsTypedText(
            snapshot("Revolut:     Yf x", caret: length("Revolut:")), typedTail: "Yf "))
        XCTAssertFalse(FocusedTextContextService.caretTrailsTypedText(
            snapshot("hello world"), typedTail: "word"))
        XCTAssertFalse(FocusedTextContextService.caretTrailsTypedText(
            snapshot("hello world, more text", caret: length("hello")), typedTail: "word"))
        // The glued-word case: the caret is already at the field's word.
        XCTAssertFalse(FocusedTextContextService.caretTrailsTypedText(
            snapshot("timeline Pffghedmnt gj;fkeqcnf"), typedTail: "Pffghedmntgj;fkeqcnf"))
    }

    func testDifferentTextIsStillAMismatch() {
        guard case .mismatch = FocusedTextContextService.verifyExpectedSuffix("word", in: snapshot("hello world")) else {
            return XCTFail("Text that isn't there must not verify")
        }
        guard case .mismatch = FocusedTextContextService.verifyCommittedBoundary(
            token: "can",
            separator: " ",
            in: snapshot("You can use", caret: 9)
        ) else {
            return XCTFail("A caret before other text must not be moved")
        }
    }

    // MARK: Slack shows typed straight quotes as curly ones

    // From a Slack report: "\"nj " showed as "“nj " (word_before_caret=“nj), every check
    // failed, and "Это" was never put in.

    func testBoundaryIsVerifiedWithACurlyQuoteForAStraightOne() {
        let text = "Ок. \u{201C}nj "
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "\"nj",
            separator: " ",
            in: snapshot(text)
        ) else {
            return XCTFail("Slack's curly quote is the straight one that was typed")
        }
        XCTAssertEqual(context.verifiedRange, NSRange(location: 4, length: 4))

        // Before the space shows, and with letters typed after it.
        guard case .verified = FocusedTextContextService.verifyCommittedBoundary(
            token: "\"nj",
            separator: " ",
            in: snapshot("\u{201C}nj")
        ) else {
            return XCTFail("The word alone, with Slack's quote, must verify")
        }
        guard case .verified(let trailing) = FocusedTextContextService.verifyCommittedBoundary(
            token: "\"nj",
            separator: " ",
            trailingCharacterCount: 3,
            in: snapshot("\u{201C}nj dth")
        ) else {
            return XCTFail("The word, its space and what was typed after must verify")
        }
        XCTAssertEqual(trailing.verifiedRange, NSRange(location: 0, length: 7))
    }

    func testSuffixIsVerifiedWithCurlyQuotes() {
        for (typed, shown) in [("\"nj\"", "\u{201C}nj\u{201D}"), ("'nj", "\u{2018}nj"), ("ljy't", "ljy\u{2019}t")] {
            guard case .verified(let context) = FocusedTextContextService.verifyExpectedSuffix(typed, in: snapshot(shown)) else {
                XCTFail("\(shown) shows what was typed, \(typed)")
                continue
            }
            XCTAssertEqual(context.verifiedRange, NSRange(location: 0, length: length(shown)))
        }
        guard case .mismatch = FocusedTextContextService.verifyExpectedSuffix("\"nj", in: snapshot("\u{00AB}nj")) else {
            return XCTFail("A different quote is still different text")
        }
    }

    // MARK: The session's text differs from the field's, and the caret lags

    // From a bb report: the session missed a line break and took "этапе." and "Lkz" as one
    // word; bb showed "этапе.\nLkz " with its caret before the space. The hotkey took
    // "Lkz" from that caret and erased from the real one: "этапе.\nLДля".

    private let missedLineBreak = "на первом этапе.\nLkz "

    func testCaretBehindTheEndOfWhatWasTypedIsAtTheEnd() {
        let end = length(missedLineBreak)
        XCTAssertEqual(
            FocusedTextContextService.laggingCaretLocation(
                fullText: missedLineBreak,
                selection: NSRange(location: end - 1, length: 0),
                typedTail: "этапе.Lkz "
            ),
            end
        )
    }

    func testMismatchBehindTheEndOfWhatWasTypedTakesTheWordAtTheRealCaret() {
        let end = length(missedLineBreak)
        guard case .mismatch(let snapshot?, let seed?) = FocusedTextContextService.verifyExpectedSuffix(
            "этапе.Lkz ",
            in: snapshot(missedLineBreak, caret: end - 1)
        ) else {
            return XCTFail("The field doesn't show \"этапе.Lkz \"")
        }
        XCTAssertEqual(seed.typedToken, "", "Not \"Lkz\" at the stale caret")
        XCTAssertEqual(snapshot.selectedRange.location, end)
        let committed = FocusedTextContextService.committedWordBeforeCaret(in: snapshot)
        XCTAssertEqual(committed?.token, "Lkz")
        XCTAssertEqual(committed?.separator, " ")
    }

    func testFieldsWordIsRetypedWithItsSpace() {
        // What the hotkey then converts: "Lkz" before the stale caret, and the space,
        // which the field shows after it, is erased and typed again.
        let end = length(missedLineBreak)
        let caret = NSRange(location: end - 1, length: 0)
        guard case .verified(let context) = FocusedTextContextService.verifyCommittedBoundary(
            token: "Lkz",
            separator: " ",
            in: snapshot(missedLineBreak, caret: caret.location)
        ) else {
            return XCTFail("\"Lkz\" is before the caret")
        }
        let plan = SelectionReplacementService.verifiedReplayPlan(
            fullText: missedLineBreak,
            selection: SelectionReplacementService.replaySelection(
                fullText: missedLineBreak,
                selection: caret,
                verifiedRange: context.verifiedRange,
                expectedOriginal: context.verifiedText
            ),
            verifiedRange: context.verifiedRange,
            expectedOriginal: context.verifiedText,
            unverifiedSuffix: " "
        )
        XCTAssertEqual(plan?.deleteCount, 4, "\"Lkz \", not \"kz \"")
        XCTAssertEqual(plan?.tail, " ")
    }

    func testTextAfterTheCaretThatGoesOnIsNotTheEndOfWhatWasTyped() {
        let text = "на первом этапе.\nLkz abc"
        XCTAssertNil(
            FocusedTextContextService.laggingCaretLocation(
                fullText: text,
                selection: NSRange(location: length("на первом этапе.\nLkz"), length: 0),
                typedTail: "этапе.Lkz "
            ),
            "\"Lkz \" is followed by more of the word \"abc\""
        )
        XCTAssertNil(
            FocusedTextContextService.laggingCaretLocation(
                fullText: "на первом этапе.\nLkz Lkz",
                selection: NSRange(location: length("на первом этапе.\nLkz"), length: 0),
                typedTail: "этапе.Lkz "
            ),
            "\" Lkz\" after the caret is not what was typed last"
        )
    }

    func testFieldsWordAndSpaceBeforeTheCaret() {
        XCTAssertEqual(FocusedTextContextService.committedWordBeforeCaret(in: snapshot("one two  "))?.token, "two")
        XCTAssertEqual(FocusedTextContextService.committedWordBeforeCaret(in: snapshot("one two  "))?.separator, "  ")
        XCTAssertNil(FocusedTextContextService.committedWordBeforeCaret(in: snapshot("one two")))
        XCTAssertNil(FocusedTextContextService.committedWordBeforeCaret(in: snapshot("one two\n")))
    }

    // MARK: Text before the caret behind the keystrokes

    func testFieldThatDoesNotShowTheSeparatorYetLagsBehind() {
        XCTAssertTrue(FocusedTextContextService.lagsBehind(snapshot("Hello Anya, You can"), typedTail: "can "))
        XCTAssertTrue(FocusedTextContextService.lagsBehind(snapshot("Crescent \"n"), typedTail: "\"nj "))
        XCTAssertFalse(FocusedTextContextService.lagsBehind(snapshot("Hello Anya, You can "), typedTail: "can "))
        XCTAssertFalse(FocusedTextContextService.lagsBehind(snapshot("something else"), typedTail: "can "))
    }

    func testSeedingWaitsForAFieldThatLagsBehind() {
        // The deferred resync read "can" right after "can " and took it as the start of
        // the next word: "canuse", "usemy", "myGoogle".
        XCTAssertNil(FocusedTextContextService.seedSession(from: snapshot("Hello Anya, You can"), typedTail: "can "))
    }

    func testSeedingWaitsForAFieldThatDoesNotShowTheEnterYet() {
        // From a bb report: read before it showed the new line, "этапе." was taken as the
        // word being typed, and "Lkz" on the next line was glued to it.
        let text = "Выброси из требований необходимость работы MicroSD и firewall на первом этапе."
        XCTAssertNil(FocusedTextContextService.seedSession(from: snapshot(text), typedTail: "этапе.\r"))
        XCTAssertEqual(
            FocusedTextContextService.seedSession(from: snapshot(text + "\n"), typedTail: "этапе.\r")?.typedToken,
            ""
        )
    }

    func testSeedingFromALaggingCaretStartsANewWord() {
        let text = "Hello Anya, You can "
        let seed = FocusedTextContextService.seedSession(from: snapshot(text, caret: length(text) - 1), typedTail: "can ")
        XCTAssertEqual(seed?.typedToken, "")
        XCTAssertEqual(seed?.phraseContext, "Hello Anya, You can")
    }

    // MARK: "Z" on a new line, after a click

    func testSeedKnowsTheLineIsEmpty() {
        for (text, startsLine) in [
            ("Привет\n", true), ("Привет\n\n", true), ("Привет\n- ", true), ("Привет\nZ", true),
            ("Привет ", false), ("Привет\nплан ", false), ("Привет\nплан B", false), ("", false)
        ] {
            let seed = FocusedTextContextService.sessionSeed(from: snapshot(text))
            XCTAssertEqual(seed.phraseEndsLine, startsLine, text.debugDescription)
        }
    }

    func testSeedKeepsTheWordBeingTypedOutOfThePhrase() {
        let seed = FocusedTextContextService.sessionSeed(from: snapshot("Привет. Z"))
        XCTAssertEqual(seed.typedToken, "Z")
        XCTAssertEqual(seed.phraseContext, "Привет.")
    }

    // MARK: The session's text differs from the field's further back

    // From two Slack reports: after a paste, the session took the pasted text and the
    // next word as one ("accountHerfvb", "…/timelinePffghedmnt") where Slack showed a
    // space between them. The lag was then missed, and the field's word was read from
    // the stale caret without its last letters: the hotkey turned "Herfvb " into
    // "HeРукам" and "gj;fkeqcnf" into "gпожалуйст".

    func testSeedingFindsTheRealCaretAfterAGluedWord() {
        let text = "правами и доверием management account Herfvb "
        let seed = FocusedTextContextService.seedSession(from: snapshot(text, caret: length(text) - 2), typedTail: "accountHerfvb ")
        XCTAssertEqual(seed?.typedToken, "", "Not \"Herfv\": the caret was two characters behind")
    }

    func testSeedingFindsTheRealCaretAfterAPastedLink() {
        let text = "который просил @dariusz.piechota. jetbrains.team/p/clouds/…/timeline Pffghedmnt "
        let seed = FocusedTextContextService.seedSession(
            from: snapshot(text, caret: length(text) - 1),
            typedTail: "jetbrains.team/p/clouds/…/timelinePffghedmnt "
        )
        XCTAssertEqual(seed?.typedToken, "", "Not \"Pffghedmnt\", which the next word was then glued to")
    }

    func testFieldBehindAGluedWordLagsBehind() {
        XCTAssertTrue(FocusedTextContextService.lagsBehind(snapshot("management account Herfv"), typedTail: "accountHerfvb "))
    }

    func testMismatchAtALaggingCaretTakesTheWholeWord() {
        // selection={360, 0}/361, word_before_caret=gj;fkeqcn
        let text = "jetbrains.team/p/clouds/…/timeline Pffghedmnt gj;fkeqcnf"
        let end = length(text)
        guard case .mismatch(let snapshot?, let seed?) = FocusedTextContextService.verifyExpectedSuffix(
            "Pffghedmntgj;fkeqcnf",
            in: snapshot(text, caret: end - 1)
        ) else {
            return XCTFail("Glued words aren't in the field")
        }
        XCTAssertEqual(seed.typedToken, "gj;fkeqcnf")
        XCTAssertEqual(snapshot.selectedRange, NSRange(location: end, length: 0))

        guard case .verified(let context) = FocusedTextContextService.verifyExpectedSuffix(
            seed.typedToken,
            in: self.snapshot(text, caret: end - 1)
        ) else {
            return XCTFail("The field's word verifies")
        }
        XCTAssertEqual(NSMaxRange(context.verifiedRange), end)
    }

    func testSeedingFromChangedTextTakesTheField() {
        // An app's autocomplete replaced what was typed: the field is right.
        let seed = FocusedTextContextService.seedSession(from: snapshot("@Andrey.Kopysov"), typedTail: "@kopy")
        XCTAssertEqual(seed?.typedToken, "@Andrey.Kopysov")
    }

    // MARK: A session whose last word was read wrong from the field

    // From a bb report: after the arrow keys bb reported the caret where it was before
    // the last one, the session took "чтоб" for "чтобы" and "Codex" for "Codex,". The
    // lag check then compared the field with the wrong word, missed the lag after every
    // next space, and glued each word to the one before it: "Codex,xnj,s", "чтобы,skb",
    // ",skbdblys", "dblysyjdst", "yjdstdjpvj;yjcnb". None of them was a word in either
    // layout, so "чтобы были видны новые возможности", typed in the English layout, was
    // never corrected.

    func testFieldBehindTheSeparatorAfterAWrongWordLagsBehind() {
        let text = "плагина на провайдере Codex, чтобы "
        XCTAssertNil(
            FocusedTextContextService.seedSession(from: snapshot(text, caret: length(text) - 1), typedTail: "чтоб "),
            "Not \"чтобы\", which \",skb\" was then glued to"
        )
    }

    func testGluedWordsDoNotKeepGluingTheNextOnes() {
        for (text, typedTail) in [
            ("Codex, чтобы ,skb ", "чтобы,skb "),
            ("Codex, чтобы ,skb dblys ", ",skbdblys "),
            ("Codex, чтобы ,skb dblys yjdst ", "dblysyjdst "),
            ("провайдере Codex, ", "Codex "),
        ] {
            // Either wait for the field, or take it at the real caret, after the space.
            XCTAssertEqual(
                FocusedTextContextService.seedSession(from: snapshot(text, caret: length(text) - 1), typedTail: typedTail)?
                    .typedToken ?? "",
                "",
                "\(typedTail): the caret is behind the space"
            )
        }
    }

    func testFieldThatShowsTheSeparatorReseedsAWrongWord() {
        // Once the field catches up, the session takes its words: the next one starts afresh.
        let text = "плагина на провайдере Codex, чтобы "
        let seed = FocusedTextContextService.seedSession(from: snapshot(text), typedTail: "чтоб ")
        XCTAssertEqual(seed?.typedToken, "")
        XCTAssertEqual(seed?.phraseContext.hasSuffix("Codex, чтобы"), true)
    }

    /// From an IntelliJ terminal report: after "св " became "cd ", the terminal showed
    /// the line without its trailing space, and the next word was glued to "cd" ("cdorga").
    func testFieldWithoutTheTrailingSpaceAfterAReplacementStartsANewWord() {
        let text = "(venv) ➜ jetbrains-aws-organization-china git:(main) ✗ cd"
        XCTAssertNil(FocusedTextContextService.seedSession(from: snapshot(text), typedTail: "cd "))
        XCTAssertEqual(EventMonitor.trailingWord(of: "cd "), "", "The word being typed then starts afresh")
    }

    func testWordBeforeTheCaretIsTakenOnceTwoReadsAgree() {
        let text = "плагина на провайдере Codex, чтобы"
        let stale = EventMonitor.FieldRead(snapshot(text, caret: length(text) - 1))
        let current = EventMonitor.FieldRead(snapshot(text))

        XCTAssertFalse(EventMonitor.wordReadIsConfirmed(
            typedToken: "чтоб", read: stale, previousRead: nil, retry: 0, maxRetries: 3
        ), "One read right after the arrow keys can show the caret before the last one")
        XCTAssertFalse(EventMonitor.wordReadIsConfirmed(
            typedToken: "чтобы", read: current, previousRead: stale, retry: 1, maxRetries: 3
        ), "The caret moved between the reads")
        XCTAssertTrue(EventMonitor.wordReadIsConfirmed(
            typedToken: "чтобы", read: current, previousRead: current, retry: 2, maxRetries: 3
        ))
    }

    func testNoWordBeforeTheCaretNeedsNoSecondRead() {
        let text = "Codex, чтобы "
        XCTAssertTrue(EventMonitor.wordReadIsConfirmed(
            typedToken: "", read: EventMonitor.FieldRead(snapshot(text)), previousRead: nil, retry: 0, maxRetries: 3
        ))
    }

    func testFieldThatKeepsChangingIsTakenWhenRetriesRunOut() {
        let first = EventMonitor.FieldRead(snapshot("abc"))
        let second = EventMonitor.FieldRead(snapshot("abcd"))
        XCTAssertTrue(EventMonitor.wordReadIsConfirmed(
            typedToken: "abcd", read: second, previousRead: first, retry: 3, maxRetries: 3
        ))
    }

    // MARK: Retyping from a lagging caret

    func testRetypingStartsFromTheRealCaret() {
        let text = "пропало его приложение для СкуысутеЖ"
        let end = length(text)
        let verifiedRange = NSRange(location: end - 9, length: 9)
        let selection = SelectionReplacementService.replaySelection(
            fullText: text,
            selection: NSRange(location: end - 1, length: 0),
            verifiedRange: verifiedRange,
            expectedOriginal: "СкуысутеЖ"
        )
        XCTAssertEqual(selection, NSRange(location: end, length: 0))

        let plan = SelectionReplacementService.verifiedReplayPlan(
            fullText: text,
            selection: selection,
            verifiedRange: verifiedRange,
            expectedOriginal: "СкуысутеЖ",
            unverifiedSuffix: ""
        )
        XCTAssertEqual(plan?.deleteCount, 9, "Deleting from the stale caret left the word's first letter")
        XCTAssertEqual(plan?.tail, "")
    }

    func testOneLetterWordIsRetypedFromACaretAtItsStart() {
        // Slack, ":-)", Shift+Enter, "B ": the field showed "B" with the caret before it.
        // The word was verified at the field's end, but retyping took the caret where it
        // was reported, found it before the word and typed nothing.
        for text in [":-)\nB", ":-)\nB "] {
            let verifiedRange = NSRange(location: length(":-)\n"), length: 1)
            let selection = SelectionReplacementService.replaySelection(
                fullText: text,
                selection: NSRange(location: verifiedRange.location, length: 0),
                verifiedRange: verifiedRange,
                expectedOriginal: "B"
            )
            XCTAssertEqual(selection, NSRange(location: NSMaxRange(verifiedRange), length: 0), text)
            let plan = SelectionReplacementService.verifiedReplayPlan(
                fullText: text,
                selection: selection,
                verifiedRange: verifiedRange,
                expectedOriginal: "B",
                unverifiedSuffix: " "
            )
            XCTAssertEqual(plan?.deleteCount, 2, "\"B \", from the real caret (\(text.debugDescription))")
            XCTAssertEqual(plan?.tail, " ")
        }
    }

    func testRetypingKeepsACaretBeforeALetterThatGoesOn() {
        // "B" is the start of a longer word here, not the end of what was typed.
        let selection = NSRange(location: 0, length: 0)
        XCTAssertEqual(
            SelectionReplacementService.replaySelection(
                fullText: "Bx",
                selection: selection,
                verifiedRange: NSRange(location: 0, length: 1),
                expectedOriginal: "B"
            ),
            selection
        )
    }

    func testRetypingKeepsACaretThatIsNotLagging() {
        let text = "abc def"
        let selection = NSRange(location: 3, length: 0)
        XCTAssertEqual(
            SelectionReplacementService.replaySelection(
                fullText: text,
                selection: selection,
                verifiedRange: NSRange(location: 0, length: 3),
                expectedOriginal: "abc"
            ),
            selection
        )
    }

    func testRetypedTextIsFoundWhereItStarted() {
        // "Ghbdtn? " was retyped as "Привет, " and the user had already typed "Са".
        let text = "Привет, Са"
        XCTAssertTrue(SelectionReplacementService.showsRetypedText("Привет, ", at: 0, in: text))
        XCTAssertFalse(SelectionReplacementService.showsRetypedText("Привет, ", at: 1, in: text))
        XCTAssertFalse(SelectionReplacementService.showsRetypedText("Привет, Саша", at: 0, in: text))
        XCTAssertFalse(SelectionReplacementService.showsRetypedText("", at: 0, in: text))
    }

    func testTrailingWordOfAReplacement() {
        XCTAssertEqual(EventMonitor.trailingWord(of: "привет "), "")
        XCTAssertEqual(EventMonitor.trailingWord(of: "привет ка"), "ка")
        XCTAssertEqual(EventMonitor.trailingWord(of: "Саша!"), "Саша!")
    }
}

/// The event monitor keeps the user's keystrokes in order around a correction, and the
/// word being typed whole across a pause.
final class LaggingHostEventMonitorTests: XCTestCase {
    private var engine: CorrectionEngine!
    private var settings: SettingsManager!
    private var eventMonitor: EventMonitor!
    private var mockTime: MockTimeProvider!
    private var encoder: MockCharacterEncoder!
    private var originalAutoSwitchLayout = false

    @MainActor
    override func setUp() async throws {
        settings = SettingsManager.shared
        settings.isEnabled = true
        originalAutoSwitchLayout = settings.autoSwitchLayout
        settings.autoSwitchLayout = false

        engine = CorrectionEngine(settings: settings)
        await engine.clearHistory()
        mockTime = MockTimeProvider()
        encoder = MockCharacterEncoder()
        eventMonitor = EventMonitor(engine: engine, timeProvider: mockTime, charEncoder: encoder)
        eventMonitor.skipPIDCheck = true
        eventMonitor.skipSecureInputCheck = true
        eventMonitor.skipEventPosting = true
    }

    @MainActor
    override func tearDown() async throws {
        settings.autoSwitchLayout = originalAutoSwitchLayout
        eventMonitor = nil
        engine = nil
    }

    @MainActor
    @discardableResult
    private func press(_ keyCode: CGKeyCode) -> Bool {
        let proxy = unsafeBitCast(Int(0), to: CGEventTapProxy.self)
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: true)!
        let passed = eventMonitor.handleEvent(proxy: proxy, type: .keyDown, event: event) != nil
        mockTime.advance(by: 0.03)
        return passed
    }

    @MainActor
    func testKeysTypedDuringACorrectionWaitForItAndKeepTheirOrder() {
        press(5) // g
        eventMonitor.beginHoldingUserKeys()
        XCTAssertFalse(press(15), "A key typed while a word is retyped must not reach the app yet")
        XCTAssertFalse(press(3))
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "g")

        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "grf")
    }

    @MainActor
    func testNestedHoldsReleaseOnceAllAreDone() {
        eventMonitor.beginHoldingUserKeys()
        eventMonitor.beginHoldingUserKeys()
        press(15)
        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "")
        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "r")
    }

    @MainActor
    @discardableResult
    private func release(_ keyCode: CGKeyCode) -> Bool {
        let proxy = unsafeBitCast(Int(0), to: CGEventTapProxy.self)
        let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: keyCode, keyDown: false)!
        let passed = eventMonitor.handleEvent(proxy: proxy, type: .keyUp, event: event) != nil
        mockTime.advance(by: 0.03)
        return passed
    }

    @MainActor
    private func released() -> [String] {
        eventMonitor.releasedHeldKeysForTesting.map { "\($0.type == .keyUp ? "up" : "down") \($0.keyCode)" }
    }

    /// From a Slack report: "м" typed while "Crjkmrj" was retyped as "Сколько" went
    /// missing. Its press was held, its release wasn't, so Slack got the release first.
    @MainActor
    func testKeyReleaseWaitsForItsHeldPress() {
        eventMonitor.beginHoldingUserKeys()
        XCTAssertFalse(press(15))
        XCTAssertFalse(release(15), "The release must not reach the app before its press")
        XCTAssertFalse(press(3))
        XCTAssertFalse(release(3))

        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(released(), ["down 15", "up 15", "down 3", "up 3"])
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "rf")
    }

    @MainActor
    func testReleaseOfAKeyPressedBeforeTheHoldKeepsItsPlace() {
        press(5)
        eventMonitor.beginHoldingUserKeys()
        XCTAssertFalse(release(5))
        XCTAssertFalse(press(15))
        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(released(), ["up 5", "down 15"])
    }

    @MainActor
    func testKeyReleaseGoesStraightThroughOtherwise() {
        press(5)
        XCTAssertTrue(release(5))
        XCTAssertTrue(eventMonitor.releasedHeldKeysForTesting.isEmpty)
    }

    @MainActor
    func testKeysAreNotHeldForever() {
        eventMonitor.beginHoldingUserKeys()
        XCTAssertFalse(press(15))
        mockTime.advance(by: 1.5)
        XCTAssertTrue(press(3), "After a second keys go through again")
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "rf", "The held key comes first")
        eventMonitor.endHoldingUserKeys()
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "rf")
    }

    @MainActor
    func testPauseInsideAWordKeepsIt() {
        for code: CGKeyCode in [5, 4, 11] { press(code) } // "ghb"
        mockTime.advance(by: 2.5)
        for code: CGKeyCode in [2, 17, 45] { press(code) } // "dtn"
        XCTAssertEqual(eventMonitor.typedTokenForTesting, "ghbdtn")
    }

    /// "Прочитай b" with the "b" erased and "и" typed instead stayed "Прочитай b и".
    @MainActor
    func testErasedWordLeavesThePhrase() async throws {
        encoder.mapping[14] = "e"
        encoder.mapping[31] = "o"
        for code: CGKeyCode in [17, 4, 14, 49] { press(code) } // "the "
        try await Task.sleep(nanoseconds: 300_000_000)
        for code: CGKeyCode in [2, 31, 5, 49] { press(code) } // "dog "
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the dog")

        press(51) // the space
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the dog")
        press(51) // "g"
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the")
        for _ in 0..<3 { press(51) } // "o", "d" and the space
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the")
        press(51) // "e"
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "")
    }

    @MainActor
    func testBackspaceAfterTheCaretMovedLeavesThePhrase() async throws {
        encoder.mapping[14] = "e"
        encoder.mapping[31] = "o"
        for code: CGKeyCode in [17, 4, 14, 49] { press(code) } // "the "
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the")

        press(123) // Left arrow: what Backspace erases is no longer known
        for _ in 0..<3 { press(51) }
        XCTAssertEqual(eventMonitor.phraseContextForTesting, "the")
    }

    @MainActor
    func testCorrectedWordIsInThePhraseOnce() async throws {
        // "ghbdtn " (intended "привет ")
        for code: CGKeyCode in [5, 4, 11, 2, 17, 45, 49] { press(code) }
        try await Task.sleep(nanoseconds: 500_000_000)

        guard eventMonitor.lastReplacement != nil else {
            return XCTFail("Expected \"ghbdtn\" to be corrected")
        }
        let words = eventMonitor.phraseContextForTesting.split(separator: " ")
        XCTAssertEqual(words.filter { $0 == "привет" }.count, 1, "phrase: \(eventMonitor.phraseContextForTesting)")
    }
}

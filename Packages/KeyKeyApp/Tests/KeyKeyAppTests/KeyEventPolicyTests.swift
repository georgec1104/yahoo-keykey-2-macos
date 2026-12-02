import XCTest
import AppKit
import KeyKeyEngine
@testable import KeyKeyApp

// Locks issue #56: ⌘/⌃ combinations (⌘C copy, ⌘X cut, ⌘V paste, ⌃A …) are app/system
// shortcuts, never IME input. InputController.handle() must let the app process them instead
// of feeding the base letter to the engine (which would turn ⌘C into the radical "c" / 金 and
// swallow the copy). KeyEventPolicy is the pure decision it consults.
final class KeyEventPolicyTests: XCTestCase {
    // MARK: withoutCapsLock (中英切換鍵 = Shift ignores Caps Lock in 中文)

    private func key(_ chars: String, _ flags: NSEvent.ModifierFlags, keyCode: UInt16 = 0) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: chars,
                         charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
    }

    func testCapsLockIsDroppedAndTheLetterLowercased() {
        let e = KeyEventPolicy.withoutCapsLock(key("A", [.capsLock]))
        XCTAssertEqual(e.characters, "a")
        XCTAssertEqual(e.charactersIgnoringModifiers, "a")
        XCTAssertFalse(e.modifierFlags.contains(.capsLock))
        XCTAssertEqual(e.keyCode, 0)
        // Digits and punctuation are untouched; Shift keeps what it typed.
        XCTAssertEqual(KeyEventPolicy.withoutCapsLock(key("3", [.capsLock], keyCode: 20)).characters, "3")
        let shifted = KeyEventPolicy.withoutCapsLock(key("?", [.capsLock, .shift], keyCode: 44))
        XCTAssertEqual(shifted.characters, "?")
        XCTAssertTrue(shifted.modifierFlags.contains(.shift))
        // Without Caps Lock the event is returned as it is.
        let plain = key("a", [])
        XCTAssertTrue(KeyEventPolicy.withoutCapsLock(plain) === plain)
    }

    // MARK: smartCandidatePage (智慧注音 candidate paging keys)

    func testTabPagesForwardAndShiftTabBackWrappingRound() {
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 48, shift: false, page: 0, lastPage: 2), 1)
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 48, shift: false, page: 2, lastPage: 2), 0)
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 48, shift: true, page: 0, lastPage: 2), 2)
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 48, shift: true, page: 2, lastPage: 2), 1)
        // A single page: still a paging key, staying where it is.
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 48, shift: false, page: 0, lastPage: 0), 0)
    }

    func testPageDownAndPageUpClampAndOtherKeysAreNotPagingKeys() {
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 121, shift: false, page: 1, lastPage: 2), 2)
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 121, shift: false, page: 2, lastPage: 2), 2)
        XCTAssertEqual(KeyEventPolicy.smartCandidatePage(keyCode: 116, shift: false, page: 0, lastPage: 2), 0)
        XCTAssertNil(KeyEventPolicy.smartCandidatePage(keyCode: 49, shift: false, page: 0, lastPage: 2))
    }

    // MARK: ShiftTapDetector (中英切換鍵 = Shift)

    func testLoneShiftTapToggles() {
        var d = ShiftTapDetector()
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.shift], timestamp: 10.0))
        XCTAssertTrue(d.flagsChanged(keyCode: 56, modifierFlags: [], timestamp: 10.1))
        // Right Shift, with Caps Lock on: Caps Lock's state does not matter.
        XCTAssertFalse(d.flagsChanged(keyCode: 60, modifierFlags: [.shift, .capsLock], timestamp: 11.0))
        XCTAssertTrue(d.flagsChanged(keyCode: 60, modifierFlags: [.capsLock], timestamp: 11.2))
    }

    func testShiftUsedAsAModifierIsNotATap() {
        var d = ShiftTapDetector()
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.shift], timestamp: 10.0))
        d.keyDown()                                                    // Shift + A
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [], timestamp: 10.1))
    }

    func testLongHoldAndOtherModifiersAreNotATap() {
        var d = ShiftTapDetector()
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.shift], timestamp: 10.0))
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [], timestamp: 11.0))   // held 1 s
        // ⌘⇧: Shift goes down while ⌘ is held.
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.shift, .command], timestamp: 12.0))
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.command], timestamp: 12.1))
        // ⇧ then ⌘ pressed before Shift is released.
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.shift], timestamp: 13.0))
        XCTAssertFalse(d.flagsChanged(keyCode: 55, modifierFlags: [.shift, .command], timestamp: 13.1))
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [.command], timestamp: 13.2))
        // A release with no press seen.
        XCTAssertFalse(d.flagsChanged(keyCode: 56, modifierFlags: [], timestamp: 14.0))
    }

    func testCommandCombinationsAreSystemShortcuts() {
        XCTAssertTrue(KeyEventPolicy.isSystemShortcut([.command]))                 // ⌘C / ⌘X / ⌘V
        XCTAssertTrue(KeyEventPolicy.isSystemShortcut([.command, .shift]))         // ⌘⇧S
        XCTAssertTrue(KeyEventPolicy.isSystemShortcut([.command, .option]))        // ⌘⌥…
    }

    func testControlCombinationsAreSystemShortcuts() {
        XCTAssertTrue(KeyEventPolicy.isSystemShortcut([.control]))                 // ⌃A / ⌃E …
        XCTAssertTrue(KeyEventPolicy.isSystemShortcut([.control, .command]))
    }

    // MARK: spaceConfirmsStroke (issue #61)

    func testFirstSpaceConfirmsAnAutoCompletedCodeWhenEnabled() {
        // 速成 / 倉頡-with-`*`, option on, not yet confirmed: Space is the stroke confirmation.
        XCTAssertTrue(KeyEventPolicy.spaceConfirmsStroke(enabled: true, autoCompletedCode: true,
                                                        alreadyConfirmed: false))
    }

    func testSecondSpaceDoesNotConfirmAgain() {
        // Once confirmed, Space goes back to paging / committing for the rest of the composition.
        XCTAssertFalse(KeyEventPolicy.spaceConfirmsStroke(enabled: true, autoCompletedCode: true,
                                                         alreadyConfirmed: true))
    }

    func testPlainCangjieNeverNeedsConfirmation() {
        // A determinate 倉頡 code already treats Space as "confirm + commit"; nothing to change.
        XCTAssertFalse(KeyEventPolicy.spaceConfirmsStroke(enabled: true, autoCompletedCode: false,
                                                         alreadyConfirmed: false))
    }

    func testDisabledOptionLeavesSpaceUntouched() {
        // Default (off): existing users keep today's paging behaviour in every case.
        XCTAssertFalse(KeyEventPolicy.spaceConfirmsStroke(enabled: false, autoCompletedCode: true,
                                                         alreadyConfirmed: false))
        XCTAssertFalse(KeyEventPolicy.spaceConfirmsStroke(enabled: false, autoCompletedCode: false,
                                                         alreadyConfirmed: false))
    }

    // MARK: typesFullWidthSpace (issue #135)

    private static let space: UInt16 = 49

    func testShiftSpaceTypesFullWidthSpaceWhenEnabled() {
        XCTAssertTrue(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: Self.space,
                                                         modifierFlags: [.shift]))
        // Caps Lock is a state, not a chord — it must not stop the shortcut.
        XCTAssertTrue(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: Self.space,
                                                         modifierFlags: [.shift, .capsLock]))
    }

    func testDisabledOptionLeavesShiftSpaceAsSpace() {
        // Default (off): Shift + Space keeps behaving exactly like Space.
        XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: false, keyCode: Self.space,
                                                          modifierFlags: [.shift]))
    }

    func testPlainSpaceNeverTypesFullWidthSpace() {
        XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: Self.space,
                                                          modifierFlags: []))
        XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: Self.space,
                                                          modifierFlags: [.capsLock]))
    }

    func testOtherChordsWithShiftSpaceAreLeftAlone() {
        for extra: NSEvent.ModifierFlags in [.option, .control, .command] {
            XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: Self.space,
                                                              modifierFlags: [.shift, extra]),
                           "Shift + \(extra) + Space must not type a full-width space")
        }
    }

    func testShiftWithAnotherKeyIsNotFullWidthSpace() {
        // Shift + letter is 臨時英數, not this shortcut. Key code 0 is A; 36 is Return.
        XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: 0,
                                                          modifierFlags: [.shift]))
        XCTAssertFalse(KeyEventPolicy.typesFullWidthSpace(enabled: true, keyCode: 36,
                                                          modifierFlags: [.shift]))
    }

    func testFullWidthSpaceIsTheIdeographicSpace() {
        XCTAssertEqual(KeyEventPolicy.fullWidthSpace.unicodeScalars.map(\.value), [0x3000])
    }

    func testImeRelevantModifiersAreNotSystemShortcuts() {
        // ⇧+letter (臨時英數) and plain/⌥ typing stay with the IME.
        XCTAssertFalse(KeyEventPolicy.isSystemShortcut([]))
        XCTAssertFalse(KeyEventPolicy.isSystemShortcut([.shift]))
        XCTAssertFalse(KeyEventPolicy.isSystemShortcut([.capsLock]))
        XCTAssertFalse(KeyEventPolicy.isSystemShortcut([.option]))
        XCTAssertFalse(KeyEventPolicy.isSystemShortcut([.shift, .capsLock]))
    }

    // MARK: - AdaptiveCandidateOrder (issues #85, #130)

    private static let cangjieA = CandidateListKey.cangjie(tableVersion: "5", code: "a")

    func testCountIsTheStoredCountWhenEnabled() {
        XCTAssertEqual(AdaptiveCandidateOrder.count(of: "漏", in: Self.cangjieA, enabled: true,
                                                    stored: { c, _ in c == "漏" ? 7 : 0 }), 7)
    }

    func testCountIsAskedForTheGivenCandidateAndList() {
        // The gate must pass BOTH through untouched, or a count could be read from the wrong list.
        var seen: (String, CandidateListKey)?
        _ = AdaptiveCandidateOrder.count(of: "漏", in: Self.cangjieA, enabled: true,
                                         stored: { c, l in seen = (c, l); return 0 })
        XCTAssertEqual(seen?.0, "漏")
        XCTAssertEqual(seen?.1, Self.cangjieA)
    }

    func testCountIsZeroWhenDisabled() {
        // Zero is the whole mechanism: every consumer sorts on this count first and falls back to
        // the built-in order, so zero leaves the 倉頡/速成 sorts, the 拼音 walker's node
        // candidates and the 聯想 sort with exactly the order they had before any learning.
        XCTAssertEqual(AdaptiveCandidateOrder.count(of: "漏", in: Self.cangjieA, enabled: false,
                                                    stored: { _, _ in 999 }), 0)
    }

    func testStoredCountsAreNotEvenConsultedWhenDisabled() {
        // "Ignore existing usage counts" — the store is not read at all, so a user who turned the
        // setting off cannot see a list reordered by counts already on disk.
        var consulted = false
        _ = AdaptiveCandidateOrder.count(of: "漏", in: Self.cangjieA, enabled: false,
                                         stored: { _, _ in consulted = true; return 5 })
        XCTAssertFalse(consulted)
    }

    // MARK: usage recorded by a composition commit

    func testCommitUsageIsRecordedWhenEnabled() {
        let pending = [CandidateUsage(list: Self.cangjieA, candidate: "漏")]
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(pending, enabled: true), pending)
    }

    func testNothingIsRecordedFromACommitWhenDisabled() {
        // The setting pauses counting as well as ignoring counts — a user who turned it off is
        // not still being counted in the background.
        let pending = [CandidateUsage(list: Self.cangjieA, candidate: "漏")]
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(pending, enabled: false), [])
    }

    func testAnEmptyPendingUsageRecordsNothing() {
        // What an engine reports for a list with nothing to reorder, and for a commit made after
        // the engine has already reset.
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord([], enabled: true), [])
    }

    func testEveryPendingRecordIsKept() {
        // The gate passes the engine's whole report through, whatever it contains.
        let pending = [
            CandidateUsage(list: .simplex(tableVersion: "5", code: "a"), candidate: "曰"),
            CandidateUsage(list: .cangjieWildcard(tableVersion: "5", pattern: "h*i"), candidate: "龍"),
        ]
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(pending, enabled: true), pending)
    }

    // MARK: usage recorded by a 聯想 pick

    func testAssociationPickRecordsTheWholePhrase() {
        // 關係 inserts only the suffix 係, and a continuation-only display shows only 係 — but the
        // candidate the user picked is the phrase, so the phrase is what is counted.
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "關係", enabled: true),
                       [CandidateUsage(list: .association(trigger: "關"), candidate: "關係")])
    }

    func testAssociationKeyIsTheTriggerAloneSoModesShareOneList() {
        // 倉頡 and 速成 show the same list after the same character, so the record must be keyed
        // by the trigger and nothing else. The function takes ONLY the phrase — there is no mode
        // or code argument it could fold in — and the trigger it derives is the phrase's first
        // character, exactly how AssociatedPhrases buckets its lists. So a pick made after
        // entering 關 through either mode produces this one same record.
        let recorded = AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "關係", enabled: true)
        XCTAssertEqual(recorded.first?.list, .association(trigger: "關"))
        XCTAssertNotEqual(recorded.first?.list, .cangjie(tableVersion: "5", code: "a"))
        XCTAssertNotEqual(recorded.first?.list, .simplex(tableVersion: "5", code: "a"))
    }

    func testALongerAssociationPhraseIsCountedWhole() {
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "關係人", enabled: true),
                       [CandidateUsage(list: .association(trigger: "關"), candidate: "關係人")])
    }

    func testNothingIsRecordedFromAnAssociationWhenDisabled() {
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "關係", enabled: false), [])
    }

    func testAnEmptyOrSingleCharacterAssociationRecordsNothing() {
        // A one-character "phrase" inserts nothing and is not an association candidate.
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "", enabled: true), [])
        XCTAssertEqual(AdaptiveCandidateOrder.usageToRecord(forAssociationPhrase: "關", enabled: true), [])
    }

    // MARK: 拼音 — the per-character mechanism, out of scope for the per-list change

    func testBonusIsTheLearnedValueWhenEnabled() {
        XCTAssertEqual(AdaptiveCandidateOrder.bonus(for: "漏", enabled: true,
                                                    learned: { $0 == "漏" ? 7 : 0 }), 7)
    }

    func testBonusIsZeroWhenDisabled() {
        // The same setting gates both mechanisms, so 拼音 is paused by the toggle too.
        XCTAssertEqual(AdaptiveCandidateOrder.bonus(for: "漏", enabled: false,
                                                    learned: { _ in 999 }), 0)
    }

    func testSingleCharacterCommitIsStillLearnedPerCharacter() {
        // 拼音 ranks by this, and on the previous release every mode's single-character commits
        // fed it. That is kept, so 拼音's learning neither resets nor stops.
        XCTAssertEqual(AdaptiveCandidateOrder.characterToLearn(fromCommitted: "漏", enabled: true), "漏")
    }

    func testNothingIsLearnedPerCharacterWhenDisabled() {
        XCTAssertNil(AdaptiveCandidateOrder.characterToLearn(fromCommitted: "漏", enabled: false))
    }

    func testMultiCharacterCommitIsNotLearnedPerCharacter() {
        // UserFrequency counts characters, so a multi-character 拼音 commit has no single
        // character to attribute. Unchanged.
        XCTAssertNil(AdaptiveCandidateOrder.characterToLearn(fromCommitted: "今天", enabled: true))
    }

    func testEmptyCommitIsNotLearnedPerCharacter() {
        XCTAssertNil(AdaptiveCandidateOrder.characterToLearn(fromCommitted: "", enabled: true))
    }

    func testAssociationPickStillLearnsTheContinuationPerCharacter() {
        // No longer what orders the 聯想 list — the phrase count does — but still what feeds 拼音.
        XCTAssertEqual(AdaptiveCandidateOrder.characterToLearn(fromAssociationSuffix: "係",
                                                               enabled: true), "係")
        XCTAssertEqual(AdaptiveCandidateOrder.characterToLearn(fromAssociationSuffix: "係人",
                                                               enabled: true), "係")
        XCTAssertNil(AdaptiveCandidateOrder.characterToLearn(fromAssociationSuffix: "係",
                                                             enabled: false))
        XCTAssertNil(AdaptiveCandidateOrder.characterToLearn(fromAssociationSuffix: "", enabled: true))
    }

    // Merely showing or dismissing a 聯想 list must count nothing. Reading counts to ORDER a list
    // goes through `count(of:in:enabled:stored:)`, which takes a read-only `stored` closure and
    // therefore cannot record: showing a list is a pure read. Recording needs
    // `usageToRecord(forAssociationPhrase:enabled:)`, and the only place InputController calls it
    // is the digit-selection branch that commits a suggestion — `clearAssociations()`, Esc and
    // the any-other-key dismissal have nothing to call.
    func testOrderingAListIsAPureReadThatCannotRecord() {
        var reads = 0
        let count = AdaptiveCandidateOrder.count(of: "關係", in: .association(trigger: "關"),
                                                 enabled: true,
                                                 stored: { _, _ in reads += 1; return 3 })
        XCTAssertEqual(count, 3)
        XCTAssertEqual(reads, 1, "displaying a list reads its counts once and writes nothing")
    }

    // MARK: learning while secure input is on

    // Installed for all users, macOS keeps delivering keys to KeyKey while another app holds
    // secure input, so the two stores must not keep what is typed then. Only recording pauses:
    // the setting alone decides whether stored counts ORDER a list, so a lock does not reshuffle
    // candidates the user already knows.
    func testLearningIsRecordedOnlyWhenTheSettingIsOnAndSecureInputIsOff() {
        XCTAssertTrue(AdaptiveCandidateOrder.recordsLearning(enabled: true, secureEventInput: false))
        XCTAssertFalse(AdaptiveCandidateOrder.recordsLearning(enabled: true, secureEventInput: true))
        XCTAssertFalse(AdaptiveCandidateOrder.recordsLearning(enabled: false, secureEventInput: false))
        XCTAssertFalse(AdaptiveCandidateOrder.recordsLearning(enabled: false, secureEventInput: true))
    }

    // MARK: 聯想選字鍵 in 注音

    // This fork lets the 聯想選字鍵 setting govern 注音 too (upstream forced Shift there). With
    // 數字鍵 a bare `1` picks; with Shift + 數字 it does not (it types ㄅ) and Shift+`1` picks.
    func testAssociationPickFollowsTheConfiguredTrigger() {
        XCTAssertEqual(KeyEventPolicy.associationSelectionDigit(trigger: .number, characters: "1",
                                                               modifierFlags: [], keyCode: 18), 1)
        XCTAssertNil(KeyEventPolicy.associationSelectionDigit(trigger: .shift, characters: "1",
                                                             modifierFlags: [], keyCode: 18))
        XCTAssertEqual(KeyEventPolicy.associationSelectionDigit(trigger: .shift, characters: "!",
                                                               modifierFlags: [.shift], keyCode: 18), 1)
    }
}

import XCTest
@testable import KeyKeyEngine

// 智慧注音: whole sentences of 注音, walked by the language model.
final class SmartZhuyinEngineTests: XCTestCase {
    // 你好 is a phrase of its own; 是 and 事 share ㄕˋ so a tone-aware walk has a real choice.
    private let lm = """
    ㄋㄧˇ 你 -3.0
    ㄋㄧˇ 妳 -5.0
    ㄏㄠˇ 好 -3.0
    ㄋㄧˇ-ㄏㄠˇ 你好 -2.0
    ㄕˋ 是 -2.5
    ㄕˋ 事 -3.5
    ㄨㄛˇ 我 -2.0
    ㄨㄛˇ-ㄕˋ 我是 -2.0
    """

    private func engine(layout: ZhuyinKeyboardLayout = .hsu) -> SmartZhuyinEngine {
        SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: layout)
    }

    private func type(_ keys: String, into e: SmartZhuyinEngine) {
        for key in keys { _ = e.handleKey(key) }
    }

    // MARK: 自訂詞 (Shift + ←/→ marks, Return teaches)

    private func engine(phrases: UserPhraseStore) -> SmartZhuyinEngine {
        SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu,
                          userPhrases: phrases)
    }

    func testMarkingFromTheEndGrowsLeftOneCharacterAtATime() {
        let e = engine(phrases: UserPhraseStore())
        type("nefhwfcj", into: e)                  // 你好是
        XCTAssertEqual(e.composingText, "你好是")
        XCTAssertNil(e.markedRange)
        XCTAssertTrue(e.extendMarkLeft())
        XCTAssertEqual(e.markedText, "是")
        XCTAssertFalse(e.canAddMarkedPhrase, "one character is not a phrase")
        XCTAssertTrue(e.extendMarkLeft())
        XCTAssertEqual(e.markedText, "好是")
        XCTAssertTrue(e.canAddMarkedPhrase)
        XCTAssertTrue(e.candidates.isEmpty, "no picking while a stretch is marked")
        XCTAssertEqual(e.segments, [ComposingSegment(text: "你", isCursor: false),
                                    ComposingSegment(text: "好是", isCursor: true)])
        XCTAssertTrue(e.extendMarkRight())         // shrink back
        XCTAssertEqual(e.markedText, "是")
        e.clearMark()
        XCTAssertNil(e.markedRange)
        XCTAssertEqual(e.composingText, "你好是")
    }

    func testATaughtPhraseIsWhatItsReadingProducesFromThenOn() {
        let store = UserPhraseStore()
        let e = engine(phrases: store)
        type("nefhwf", into: e)
        XCTAssertEqual(e.composingText, "你好")
        XCTAssertTrue(e.moveCursorLeft())          // onto 你
        guard let pick = e.candidates.firstIndex(of: "妳") else { return XCTFail("妳 not offered") }
        e.selectCandidate(pick)
        XCTAssertEqual(e.composingText, "妳好")
        XCTAssertTrue(e.extendMarkRight())         // from 妳 over 好
        XCTAssertEqual(e.markedText, "妳好")
        XCTAssertEqual(e.addMarkedPhrase(), "妳好")
        XCTAssertNil(e.markedRange)
        XCTAssertEqual(e.commit(), "妳好")
        XCTAssertEqual(store.phrases(forKey: "ㄋㄧˇ-ㄏㄠˇ"), ["妳好"])

        let again = engine(phrases: store)
        type("nefhwfcj", into: again)
        XCTAssertEqual(again.composingText, "妳好是")
        // Even over a model word the user has picked many times before.
        let habit = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true),
                                      layout: .hsu, userPhrases: store,
                                      usageCount: { _, value in value == "你好" ? 9 : 0 })
        type("nefhwf", into: habit)
        XCTAssertEqual(habit.composingText, "妳好")
    }

    func testAUserPhraseCanBeForgottenFromTheCandidateList() {
        let store = UserPhraseStore()
        XCTAssertTrue(store.add(readings: ["ㄋㄧˇ", "ㄏㄠˇ"], value: "妳好"))
        let e = engine(phrases: store)
        type("nefhwf", into: e)
        XCTAssertEqual(e.composingText, "妳好")
        guard let taught = e.candidates.firstIndex(of: "妳好"),
              let model = e.candidates.firstIndex(of: "你好") else { return XCTFail("candidates missing") }
        XCTAssertTrue(e.isUserPhrase(candidateAt: taught))
        XCTAssertFalse(e.isUserPhrase(candidateAt: model))
        XCTAssertNil(e.removeUserPhrase(candidateAt: model), "a model word cannot be removed")
        XCTAssertEqual(e.removeUserPhrase(candidateAt: taught), "妳好")
        XCTAssertTrue(store.isEmpty)
        XCTAssertEqual(e.composingText, "你好")
        XCTAssertEqual(store.entries.count, 0)
    }

    func testAPhraseLongerThanAnyModelWordIsStillWalked() {
        let store = UserPhraseStore()
        XCTAssertTrue(store.add(readings: ["ㄕˋ", "ㄋㄧˇ", "ㄏㄠˇ"], value: "事妳好"))
        let e = engine(phrases: store)
        type("cjnefhwf", into: e)
        XCTAssertEqual(e.composingText, "事妳好")
    }

    func testUserPhraseStoreRoundTripsThroughItsFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("keykey-user-phrases-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = UserPhraseStore(fileURL: url)
        XCTAssertFalse(store.add(readings: ["ㄋㄧˇ"], value: "你"), "too short")
        XCTAssertFalse(store.add(readings: ["ㄋㄧˇ", "ㄏㄠˇ"], value: "你"), "one character per syllable")
        XCTAssertTrue(store.add(readings: ["ㄋㄧˇ", "ㄏㄠˇ"], value: "你好"))
        XCTAssertTrue(store.add(readings: ["ㄋㄧˇ", "ㄏㄠˇ"], value: "妳好"))
        XCTAssertTrue(store.add(readings: ["ㄋㄧˇ", "ㄏㄠˇ"], value: "你好"))   // again: moves to the front
        XCTAssertEqual(store.phrases(forKey: "ㄋㄧˇ-ㄏㄠˇ"), ["你好", "妳好"])

        let reread = UserPhraseStore(fileURL: url)
        XCTAssertEqual(reread.phrases(forKey: "ㄋㄧˇ-ㄏㄠˇ"), ["你好", "妳好"])
        XCTAssertEqual(reread.maxSpanLength, 2)

        // A hand edit — one line deleted — is picked up.
        try "ㄋㄧˇ-ㄏㄠˇ 妳好\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)],
                                              ofItemAtPath: url.path)
        reread.reloadIfChanged()
        XCTAssertEqual(reread.phrases(forKey: "ㄋㄧˇ-ㄏㄠˇ"), ["妳好"])
    }

    func testASentenceIsChosenWithoutPickingAnyCharacter() {
        let e = engine()
        type("nefhwf", into: e)                    // ㄋㄧˇ ㄏㄠˇ on 許氏
        XCTAssertEqual(e.composingText, "你好")
    }

    func testAToneEndsEachSyllableSoTheSentenceGrows() {
        let e = engine()
        type("nef", into: e)
        XCTAssertEqual(e.composingText, "你")
        type("hw", into: e)                        // ㄏㄠ still unfinished: shown as 注音
        XCTAssertEqual(e.composingText, "你ㄏㄠ")
        type("f", into: e)
        XCTAssertEqual(e.composingText, "你好")
    }

    func testSpaceIsTheFirstToneAndFinishesASyllable() {
        let lm = "ㄇ 媽 -3.0\nㄇㄚ 媽 -3.0"
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu)
        type("mm", into: e)                        // ㄇ then… a lone second m is ㄢ: ㄇㄢ
        XCTAssertTrue(e.applyFirstTone())
        XCTAssertFalse(e.applyFirstTone(), "nothing left to finish")
    }

    func testTonesDecideBetweenReadings() {
        let e = engine()
        type("cj", into: e)                        // ㄕˋ
        XCTAssertEqual(e.candidates, ["是", "事"])
        e.selectCandidate(1)
        XCTAssertEqual(e.composingText, "事")
    }

    func testPhraseBeatsItsCharacters() {
        let e = engine()
        type("xhfcj", into: e)                     // ㄨㄛˇ ㄕˋ
        XCTAssertEqual(e.composingText, "我是")
        XCTAssertEqual(e.cursorReading, "ㄕˋ", "the cursor is on a syllable, not a word")
        XCTAssertTrue(e.candidates.contains("我是"), "the word is still on offer from either syllable")
    }

    func testBackspaceReopensTheLastToneThenTheSyllable() {
        let e = engine()
        type("nefhwf", into: e)
        e.backspace()                              // takes the tone back off ㄏㄠˇ
        XCTAssertEqual(e.composingText, "你ㄏㄠ")
        e.backspace()                              // ㄏㄠ → the key `h` alone, which 許氏 reads as ㄛ
        XCTAssertEqual(e.composingText, "你ㄛ")
        e.backspace()
        XCTAssertEqual(e.composingText, "你")
    }

    func testCommitReturnsTheSentenceAndClears() {
        let e = engine()
        type("nefhwf", into: e)
        XCTAssertEqual(e.commit(), "你好")
        XCTAssertEqual(e.composingText, "")
    }

    func testAKeyOutsideTheLayoutIsNotConsumed() {
        let e = engine()
        XCTAssertFalse(e.handleKey("q"))
        XCTAssertFalse(e.handleKey("1"))
    }

    func testAnUnknownReadingStaysVisibleAsZhuyin() {
        let e = engine()
        type("bj", into: e)                        // ㄅˋ — not in this model
        XCTAssertEqual(e.composingText, "ㄅˋ")
    }

    func testEmptyModelOffersTheReadingAfterMultipleSyllables() {
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: "", keepTones: true),
                                  layout: .hsu)
        type("nefhwf", into: e)
        XCTAssertEqual(e.composingText, "ㄋㄧˇㄏㄠˇ")
        XCTAssertEqual(e.candidates, ["ㄏㄠˇ"])
        XCTAssertEqual(e.commit(), "ㄋㄧˇㄏㄠˇ")
    }

    func testSingleSyllableModelOffersCandidatesAfterMultipleSyllables() {
        let lm = "ㄋㄧˇ 你 -3.0\nㄏㄠˇ 好 -3.0"
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true),
                                  layout: .hsu)
        type("nefhwf", into: e)
        XCTAssertEqual(e.composingText, "你好")
        XCTAssertEqual(e.candidates, ["好"])
        XCTAssertEqual(e.commit(), "你好")
    }

    func testDachenWorksToo() {
        let e = engine(layout: .dachen)
        type("su3cl3", into: e)                    // ㄋㄧˇ ㄏㄠˇ → s u 3 / c l 3
        XCTAssertEqual(e.composingText, "你好")
    }

    func testTheCursorCharacterIsMarkedOnlyOnceTheUserMovesBackOntoIt() {
        let e = engine()
        type("xhfcj", into: e)                     // 我是 — one two-syllable word
        XCTAssertEqual(e.segments, [ComposingSegment(text: "我是", isCursor: false)],
                       "typing at the end marks nothing")
        XCTAssertTrue(e.moveCursorLeft())
        XCTAssertEqual(e.segments, [ComposingSegment(text: "我", isCursor: true),
                                    ComposingSegment(text: "是", isCursor: false)],
                       "inside a word, only the character under the cursor is marked")
        type("cj", into: e)                        // typing goes in at the cursor, after 我
        XCTAssertEqual(e.composingText.count, 3)
        XCTAssertEqual(e.caretOffset, 2)
    }

    // The reported case: the model joins 太長 into one word, but 長 must still be correctable to 常.
    func testACharacterInsideAWordCanBeChangedOnItsOwn() {
        let lm = """
        ㄊㄞˋ 太 -2.0
        ㄔㄤˊ 長 -2.8
        ㄔㄤˊ 常 -3.0
        ㄊㄞˋ-ㄔㄤˊ 太長 -3.5
        """
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu)
        // ㄊㄞˋ ㄔㄤˊ on 許氏: t i j / v k d
        type("tij", into: e); type("vkd", into: e)
        XCTAssertEqual(e.composingText, "太長")
        XCTAssertTrue(e.moveCursorLeft())
        XCTAssertTrue(e.moveCursorRight())         // back onto 長
        XCTAssertEqual(e.segments.first(where: \.isCursor)?.text, "長")
        let choices = e.candidates
        let index = try! XCTUnwrap(choices.firstIndex(of: "常"))
        e.selectCandidate(index)
        XCTAssertEqual(e.composingText, "太常")
    }

    func testAPinnedCharacterIsRememberedAndLeadsNextTime() {
        var counts: [String: Int] = [:]
        let lm = "ㄕˋ 是 -2.0\nㄕˋ 氏 -4.0"
        func make() -> SmartZhuyinEngine {
            SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu,
                              usageCount: { _, candidate in counts[candidate, default: 0] })
        }
        let first = make()
        type("cj", into: first)
        XCTAssertEqual(first.composingText, "是")
        first.selectCandidate(first.candidates.firstIndex(of: "氏")!)
        for usage in first.pendingUsage { counts[usage.candidate, default: 0] += 1 }
        XCTAssertEqual(first.pendingUsage.map(\.candidate), ["氏"])
        let second = make()
        type("cj", into: second)
        XCTAssertEqual(second.composingText, "氏", "what the user picked now leads")
    }

    func testAcceptingTheDefaultCountsAsMuchAsPickingIt() {
        var counts: [String: Int] = [:]
        let lm = "ㄕˋ 是 -2.0\nㄕˋ 氏 -4.0"
        func make() -> SmartZhuyinEngine {
            SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu,
                              usageCount: { _, candidate in counts[candidate, default: 0] })
        }
        func commitCrediting(_ e: SmartZhuyinEngine) {
            for usage in e.pendingUsage { counts[usage.candidate, default: 0] += 1 }
            e.commit()
        }
        for _ in 0..<3 {                                                   // 是, accepted as the default
            let e = make()
            type("cj", into: e)
            commitCrediting(e)
        }
        let picked = make()
        type("cj", into: picked)
        picked.selectCandidate(picked.candidates.firstIndex(of: "氏")!)   // 氏, once, by hand
        commitCrediting(picked)
        XCTAssertEqual(counts["是"], 3)
        XCTAssertEqual(counts["氏"], 1)
        let next = make()
        type("cj", into: next)
        XCTAssertEqual(next.composingText, "是", "three accepted 是 outweigh one picked 氏")
    }

    func testAReadingWithOneChoiceCreditsNothing() {
        let e = engine()
        type("nefhwf", into: e)                    // 你好: a single word, nothing to reorder
        XCTAssertTrue(e.pendingUsage.isEmpty)
    }

    func testOnlyTheCharacterJustFinishedGoesBackIntoZhuyin() {
        let e = engine()
        type("nefhwf", into: e)                    // 你好
        e.backspace()                              // 好 back to its 注音, tone off
        XCTAssertEqual(e.composingText, "你ㄏㄠ")
        e.backspace()                              // peel its symbols (許氏 reads a lone `h` as ㄛ)
        e.backspace()
        XCTAssertEqual(e.composingText, "你")
        e.backspace()                              // 你 is deleted whole, not reopened as ㄋㄧ
        XCTAssertEqual(e.composingText, "")
    }

    func testEarlierCharactersAreDeletedOneKeyEach() {
        let lm = "ㄋㄧˇ 你 -3.0\nㄏㄠˇ 好 -3.0\nㄨㄛˇ 我 -2.0"
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu)
        type("xhfnefhwf", into: e)                 // 我你好
        XCTAssertEqual(e.composingText, "我你好")
        type("n", into: e)                         // start another syllable, so 好 is no longer fresh
        e.backspace()
        XCTAssertEqual(e.composingText, "我你好", "only the unfinished syllable went")
        e.backspace()
        XCTAssertEqual(e.composingText, "我你", "好 is deleted whole")
        e.backspace()
        XCTAssertEqual(e.composingText, "我")
    }

    // MARK: Punctuation inside the sentence, and the bounded buffer

    func testAMarkJoinsTheSentenceInsteadOfEndingIt() {
        let e = engine()
        type("nefhwf", into: e)                    // 你好
        XCTAssertTrue(e.insertMark("，"))
        XCTAssertEqual(e.composingText, "你好，")
        XCTAssertTrue(e.candidates.isEmpty, "a mark has nothing to choose between")
        XCTAssertNil(e.cursorReading)
        type("xhfcj", into: e)                     // 我是 — walked on its own side of the mark
        XCTAssertEqual(e.composingText, "你好，我是")
        XCTAssertEqual(e.commit(), "你好，我是")
    }

    func testAMarkIsRefusedWhileASyllableIsUnfinished() {
        let e = engine()
        type("ne", into: e)                        // ㄋㄧ, no tone yet
        XCTAssertFalse(e.insertMark("，"))
        XCTAssertEqual(e.composingText, "ㄋㄧ")
    }

    func testBackspaceDeletesAMarkWhole() {
        let e = engine()
        type("nefhwf", into: e)
        e.insertMark("。")
        e.backspace()
        XCTAssertEqual(e.composingText, "你好")
        e.backspace()
        XCTAssertEqual(e.composingText, "你", "好 was not fresh any more: deleted whole")
    }

    func testAMarkCannotBePartOfATaughtPhrase() {
        let store = UserPhraseStore()
        let e = engine(phrases: store)
        type("nef", into: e)
        e.insertMark("，")
        XCTAssertTrue(e.extendMarkLeft())
        XCTAssertTrue(e.extendMarkLeft())
        XCTAssertEqual(e.markedText, "你，")
        XCTAssertFalse(e.canAddMarkedPhrase)
        XCTAssertNil(e.addMarkedPhrase())
        XCTAssertTrue(store.isEmpty)
    }

    func testTypingPastTheCapPushesTheOldestWordOutOfTheFront() {
        let e = engine()
        let cap = SmartZhuyinEngine.maxComposingSyllables
        for _ in 0..<cap { type("xhf", into: e) }  // 我 × cap
        XCTAssertNil(e.takeOverflow())
        XCTAssertEqual(e.composingText.count, cap)
        type("cj", into: e)                        // one more: 是
        guard let spill = e.takeOverflow() else { return XCTFail("nothing was pushed out") }
        XCTAssertFalse(spill.text.isEmpty)
        XCTAssertLessThanOrEqual(e.composingText.count, cap)
        XCTAssertEqual(spill.text + e.composingText, String(repeating: "我", count: cap - 1) + "我是")
        XCTAssertNil(e.takeOverflow(), "taken once")
    }

    func testEnglishAndSpacesJoinTheSentenceAndAnUnfinishedSyllableIsDropped() {
        let e = engine()
        type("nefhwfx", into: e)                   // 你好 + an unfinished ㄨ
        e.discardUnfinishedSyllable()
        XCTAssertEqual(e.composingText, "你好")
        for ch in " Mac " { XCTAssertTrue(e.insertMark(ch)) }
        type("xhfcj", into: e)                     // 我是
        XCTAssertEqual(e.composingText, "你好 Mac 我是")
        XCTAssertEqual(e.commit(), "你好 Mac 我是")
    }

    // MARK: Typing at the cursor

    func testTypingGoesInAfterTheCharacterTheCursorIsOn() {
        let lm = "ㄋㄧˇ 你 -3.0\nㄏㄠˇ 好 -3.0\nㄨㄛˇ 我 -2.0\nㄕˋ 是 -2.5"
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu)
        type("nefhwf", into: e)                    // 你好
        XCTAssertEqual(e.caretOffset, 2)
        XCTAssertTrue(e.moveCursorLeft())          // caret after 你
        XCTAssertEqual(e.caretOffset, 1)
        type("xh", into: e)                        // an unfinished ㄨㄛ shows where it will land
        XCTAssertEqual(e.composingText, "你ㄨㄛ好")
        type("f", into: e)
        XCTAssertEqual(e.composingText, "你我好")
        XCTAssertEqual(e.caretOffset, 2)
        type("cj", into: e)                        // typing carries on from there
        XCTAssertEqual(e.composingText, "你我是好")
        XCTAssertTrue(e.insertMark("，"))
        XCTAssertEqual(e.composingText, "你我是，好")
        e.backspace(); e.backspace()               // the mark, then 是 (no longer fresh: whole)
        XCTAssertEqual(e.composingText, "你我好")
        XCTAssertEqual(e.caretOffset, 2)
    }

    func testTheCaretCanGoToTheVeryFront() {
        let lm = "ㄋㄧˇ 你 -3.0\nㄏㄠˇ 好 -3.0\nㄨㄛˇ 我 -2.0"
        let e = SmartZhuyinEngine(index: TonelessLanguageModelIndex(text: lm, keepTones: true), layout: .hsu)
        type("nefhwf", into: e)                    // 你好
        XCTAssertTrue(e.moveCursorLeft())
        XCTAssertTrue(e.moveCursorLeft())          // past 你: the very front
        XCTAssertFalse(e.moveCursorLeft())
        XCTAssertEqual(e.caretOffset, 0)
        XCTAssertTrue(e.candidates.isEmpty)
        e.backspace()                              // nothing before the caret
        XCTAssertEqual(e.composingText, "你好")
        type("xhf", into: e)
        XCTAssertEqual(e.composingText, "我你好")
        XCTAssertEqual(e.caretOffset, 1)
        XCTAssertTrue(e.moveCursorRight())
        XCTAssertTrue(e.moveCursorRight())         // back on the last character: the end again
        type("xhf", into: e)
        XCTAssertEqual(e.composingText, "我你好我")
    }
}

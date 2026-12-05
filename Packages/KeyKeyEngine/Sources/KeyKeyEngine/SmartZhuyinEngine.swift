import Foundation

/// One stretch of the marked text, so the controller can underline the character the cursor is on.
public struct ComposingSegment: Equatable {
    public let text: String
    public let isCursor: Bool
    public init(text: String, isCursor: Bool) { self.text = text; self.isCursor = isCursor }
}

/// 智慧注音: type a whole sentence of 注音 and let the language model pick the characters.
///
/// The classic Yahoo! KeyKey 好打注音 behaviour, as opposed to the one-character-at-a-time ㄅ半
/// (`ZhuyinEngine`). Keys go through the same keyboard layout as ㄅ半 — including 許氏, whose keys
/// need a syllable's neighbours to be read — and a tone (or Space, the first tone) ends each
/// syllable. The finished readings are walked as a whole, so 你好 comes out from `ㄋㄧˇ ㄏㄠˇ`
/// without choosing either character.
///
/// The cursor sits on a SYLLABLE, not on a word: the model may have joined 太長 into one word, but
/// the cursor can still stop on 長 and offer 常. What the candidate list offers there, in order:
/// the choices for the word the walk currently uses, then every single character for that
/// syllable, then longer words that run through it. Picking one pins that stretch of the sentence
/// and the model walks the rest around it.
public final class SmartZhuyinEngine {
    /// Upper bound on characters held in one composition (keeps the per-keystroke walk cheap).
    /// Typing past it does not refuse the key: the oldest word leaves the front of the sentence
    /// as settled text (`takeOverflow()`), the way the classic Yahoo! KeyKey buffer did.
    public static let maxComposingSyllables = 40
    private static let maxCandidates = 120

    /// A candidate: `value` written over the syllables in `range`.
    private struct Pick: Equatable {
        let range: Range<Int>
        let value: String
    }

    /// One place in the sentence: a syllable, or a punctuation mark typed between them. A mark
    /// sits in the sentence like a character — it is deleted, walked past and committed with the
    /// rest — but it has one fixed reading of its own, so no word ever spans it.
    private enum Unit {
        case syllable(ZhuyinSyllable)
        case mark(Character)

        var reading: String? {
            switch self {
            case .syllable(let syllable): return syllable.reading
            case .mark(let mark): return String([SmartZhuyinEngine.markPrefix, mark])
            }
        }
        var isMark: Bool { if case .mark = self { return true } else { return false } }
    }
    // Leads the reading of a mark. No 注音 reading contains it, so it cannot collide with the model.
    private static let markPrefix: Character = "\u{1}"

    private let layout: ZhuyinKeyboardLayout
    private let index: TonelessLanguageModelIndex
    private let userPhrases: UserPhraseStore?
    private let userRank: (Character) -> Double
    private let usageCount: (CandidateListKey, String) -> Int

    private var finished: [Unit] = []             // syllables a tone has ended, and marks
    private var overflow: (text: String, usage: [CandidateUsage])?   // pushed out of the front
    private var current = ZhuyinSyllable()        // the syllable being typed
    private var overrides: [Pick] = []            // stretches the user has pinned
    private var nodes: [WalkNode] = []
    private var cursor = 0                        // index of a finished syllable
    private var cachedPicks: [Pick]?
    // True once the user has moved the cursor off the end to revisit a character. Only then is a
    // character marked: while typing at the end the cursor is the end, and marking is noise.
    private var browsing = false
    // True when the cursor has been moved past the first character: the caret sits at the very
    // front of the sentence, on no character, so what is typed next goes in before everything.
    private var atFront = false
    // True while the last finished syllable is the one just completed, with nothing typed since.
    // Only that one is taken back into 注音 by Backspace; the ones before it are deleted whole.
    private var freshTail = false
    // 自訂詞 marking (Shift + ←/→): the syllable the mark started on. The mark runs from here to
    // the cursor, whichever side it is on. Nil when nothing is marked.
    private var markAnchor: Int?

    /// `index` must be built with `keepTones: true`: its keys are full readings (ㄋㄧˇ-ㄏㄠˇ).
    public init(index: TonelessLanguageModelIndex, layout: ZhuyinKeyboardLayout,
                userPhrases: UserPhraseStore? = nil,
                userRank: @escaping (Character) -> Double = { _ in 0 },
                usageCount: @escaping (CandidateListKey, String) -> Int = { _, _ in 0 }) {
        self.layout = layout
        self.index = index
        self.userPhrases = userPhrases
        self.userRank = userRank
        self.usageCount = usageCount
    }

    // MARK: Input

    @discardableResult
    public func handleKey(_ key: Character) -> Bool {
        guard let next = layout.combine(key, into: current) else { return false }
        markAnchor = nil
        freshTail = false
        current = next
        endSyllableIfComplete()
        return true
    }

    /// Whether `key` is a 注音 key on the active layout. The controller asks before treating a
    /// digit as a candidate pick or a punctuation key as punctuation.
    public func mapsKey(_ key: Character) -> Bool { layout.claims(key) }

    /// The Space bar is the first tone — it finishes a syllable that has symbols but no tone.
    /// False when there is nothing to finish, leaving Space to commit the sentence.
    @discardableResult
    public func applyFirstTone() -> Bool {
        guard !current.isComplete, current.applyFirstTone() else { return false }
        markAnchor = nil
        endSyllableIfComplete()
        return true
    }

    /// Drop the syllable still being typed, keeping the finished sentence — what switching to
    /// English mid-syllable does, since raw 注音 cannot stay in the middle of a sentence.
    public func discardUnfinishedSyllable() {
        guard !current.isEmpty else { return }
        current = ZhuyinSyllable()
        freshTail = false
        rewalk()
    }

    /// A punctuation mark — or an English letter, digit or space — typed while composing: it joins the end of the sentence instead of
    /// ending it, so the sentence stays open until the user commits it. False — and nothing
    /// changes — while a syllable is still unfinished.
    @discardableResult
    public func insertMark(_ mark: Character) -> Bool {
        guard current.isEmpty, mark != Self.markPrefix else { return false }
        markAnchor = nil
        freshTail = false
        insert(.mark(mark))
        return true
    }

    /// The words that typing past `maxComposingSyllables` pushed out of the front of the sentence
    /// since the last call, with the usage they credit. The caller inserts the text as settled.
    public func takeOverflow() -> (text: String, usage: [CandidateUsage])? {
        defer { overflow = nil }
        return overflow
    }

    /// Takes back the last thing typed. The character just finished goes back into 注音 with its
    /// tone off, so a wrong tone is one key to fix; after that, and for every character before it,
    /// Backspace deletes the whole character — walking back through each one's 注音 would take
    /// several keys apiece for something already settled.
    ///
    /// With the cursor moved back into the sentence, it deletes the character the cursor is on —
    /// the one before the caret — and nothing when the caret is at the very front.
    public func backspace() {
        markAnchor = nil
        if !current.isEmpty {
            current = layout.backspaced(current)
            rewalk()
            return
        }
        guard !atFront, !finished.isEmpty else { return }
        let at = browsing ? min(max(0, cursor), finished.count - 1) : finished.count - 1
        let removed = finished.remove(at: at)
        overrides = overrides.compactMap { pin in
            if pin.range.upperBound <= at { return pin }
            if pin.range.lowerBound > at {
                return Pick(range: (pin.range.lowerBound - 1)..<(pin.range.upperBound - 1), value: pin.value)
            }
            return nil   // the pin ran through the deleted character
        }
        if freshTail, case .syllable(let syllable) = removed { current = layout.backspaced(syllable) }
        freshTail = false
        if finished.isEmpty {
            browsing = false
        } else if browsing {
            if at == 0 { atFront = true; cursor = 0 } else { cursor = at - 1 }
        } else {
            cursor = Int.max
        }
        rewalk()
    }

    // MARK: Cursor + candidates

    /// Candidates for the syllable under the cursor (empty if there is none, and while a stretch
    /// is marked for 自訂詞 — the keys then address the mark, not a pick).
    public var candidates: [String] { markAnchor == nil && !atFront ? picks.map(\.value) : [] }

    /// The 注音 reading of the syllable under the cursor, or nil.
    public var cursorReading: String? {
        guard !atFront, cursor >= 0, cursor < finished.count,
              case .syllable(let syllable) = finished[cursor] else { return nil }
        return syllable.reading
    }

    public func selectCandidate(_ index: Int) {
        let all = picks
        guard markAnchor == nil, index >= 0, index < all.count else { return }
        let pick = all[index]
        // The new stretch replaces any earlier pin it overlaps.
        overrides.removeAll { $0.range.overlaps(pick.range) }
        overrides.append(pick)
        // Rest on the stretch's last syllable, so moving right goes on to what follows it.
        cursor = pick.range.upperBound - 1
        rewalk()
    }

    /// The caret sits just after the character the cursor is on, and what is typed next goes in
    /// there. One more step left from the first character puts the caret at the very front.
    @discardableResult
    public func moveCursorLeft() -> Bool {
        markAnchor = nil
        freshTail = false
        guard !atFront, !finished.isEmpty else { return false }
        if cursor > 0 { cursor -= 1 } else { atFront = true }
        browsing = true
        cachedPicks = nil
        return true
    }

    @discardableResult
    public func moveCursorRight() -> Bool {
        markAnchor = nil
        freshTail = false
        if atFront {
            atFront = false
            cursor = 0
            browsing = true
            cachedPicks = nil
            return true
        }
        guard cursor < finished.count - 1 else { return false }
        cursor += 1
        browsing = true
        cachedPicks = nil
        return true
    }

    // MARK: 自訂詞 marking

    /// Shift + ← : start a mark, or move its free end one character left. Typing at the end of
    /// the sentence, the first press marks the last character; after the cursor has been moved
    /// back onto a character (already highlighted), it marks that one and the one before it.
    /// False when there is nothing to mark.
    @discardableResult
    public func extendMarkLeft() -> Bool { extendMark(by: -1) }

    /// Shift + → : the same, to the right.
    @discardableResult
    public func extendMarkRight() -> Bool { extendMark(by: 1) }

    private func extendMark(by step: Int) -> Bool {
        guard !finished.isEmpty, current.isEmpty else { return false }
        atFront = false
        freshTail = false
        if markAnchor == nil {
            markAnchor = cursor
            if browsing { cursor = min(max(0, cursor + step), finished.count - 1) }
        } else {
            cursor = min(max(0, cursor + step), finished.count - 1)
        }
        browsing = true
        cachedPicks = nil
        return true
    }

    /// The marked syllables, or nil when nothing is marked.
    public var markedRange: Range<Int>? {
        guard let anchor = markAnchor else { return nil }
        return min(anchor, cursor)..<(max(anchor, cursor) + 1)
    }

    /// The characters under the mark, as shown.
    public var markedText: String? {
        guard let range = markedRange, let chars = syllableCharacters else { return nil }
        return String(chars[range])
    }

    /// Whether Return would teach the marked stretch: long enough, not too long.
    public var canAddMarkedPhrase: Bool {
        guard let range = markedRange, syllableCharacters != nil,
              !finished[range].contains(where: \.isMark) else { return false }   // a phrase is characters only
        return (UserPhraseStore.minLength...UserPhraseStore.maxLength).contains(range.count)
    }

    /// Drop the mark and go back to typing at the end of the sentence.
    public func clearMark() {
        guard markAnchor != nil else { return }
        markAnchor = nil
        browsing = false
        atFront = false
        cursor = Int.max
        rewalk()
    }

    /// Teach the marked stretch as a 自訂詞 and drop the mark. Returns the phrase, or nil when the
    /// mark is not a valid phrase or there is no store (the mark is then left as it is).
    @discardableResult
    public func addMarkedPhrase() -> String? {
        guard canAddMarkedPhrase, let range = markedRange, let text = markedText, let userPhrases,
              userPhrases.add(readings: Array(finishedReadings[range]), value: text) else { return nil }
        // Pin it, so the sentence keeps reading exactly as the user saw it when they marked it.
        overrides.removeAll { $0.range.overlaps(range) }
        overrides.append(Pick(range: range, value: text))
        clearMark()
        return text
    }

    /// Whether the candidate at `index` (into `candidates`) is one of the user's 自訂詞.
    public func isUserPhrase(candidateAt index: Int) -> Bool {
        guard let userPhrases, markAnchor == nil, index >= 0, index < picks.count else { return false }
        let pick = picks[index]
        return userPhrases.contains(key: finishedReadings[pick.range].joined(separator: "-"),
                                    value: pick.value)
    }

    /// Forget the 自訂詞 at `index` and re-read the sentence without it. Returns the phrase, or
    /// nil if that candidate is not one.
    @discardableResult
    public func removeUserPhrase(candidateAt index: Int) -> String? {
        guard isUserPhrase(candidateAt: index), let userPhrases else { return nil }
        let pick = picks[index]
        userPhrases.remove(key: finishedReadings[pick.range].joined(separator: "-"), value: pick.value)
        overrides.removeAll { $0 == pick }
        rewalk()
        return pick.value
    }

    // One character per finished syllable, as displayed — nil if some word of the walk does not
    // line up one character to a syllable (a raw 注音 fallback), where a mark cannot be read off.
    private var syllableCharacters: [Character]? {
        var chars: [Character] = []
        for node in nodes {
            let text = Array(node.chosenText)
            guard text.count == node.readingRange.count else { return nil }
            chars.append(contentsOf: text)
        }
        return chars.count == finished.count ? chars : nil
    }

    // MARK: Output

    /// The sentence so far, then the 注音 of the syllable still being typed.
    public var composingText: String {
        var text = nodes.map(\.chosenText).joined()
        let offset = min(characterOffset(ofSyllable: insertionIndex), text.count)
        text.insert(contentsOf: current.displayText, at: text.index(text.startIndex, offsetBy: offset))
        return text
    }

    /// Where the caret sits in `composingText`, in characters: where the next key lands.
    public var caretOffset: Int {
        characterOffset(ofSyllable: insertionIndex) + current.displayText.count
    }

    // Where the next syllable or mark goes: after the character the cursor is on once the user
    // has moved back into the sentence, at the end otherwise.
    private var insertionIndex: Int {
        if atFront { return 0 }
        return browsing ? min(max(0, cursor) + 1, finished.count) : finished.count
    }

    // How many displayed characters come before the syllable at `index`.
    private func characterOffset(ofSyllable index: Int) -> Int {
        var offset = 0
        for node in nodes {
            if node.readingRange.upperBound <= index {
                offset += node.chosenText.count
            } else if node.readingRange.lowerBound < index {
                offset += index - node.readingRange.lowerBound   // inside a word: one character a syllable
            }
        }
        return offset
    }

    private func insert(_ unit: Unit) {
        let at = insertionIndex
        finished.insert(unit, at: at)
        // Pins after the new character move along; a pin it lands inside is split, so dropped.
        overrides = overrides.compactMap { pin in
            if pin.range.upperBound <= at { return pin }
            if pin.range.lowerBound >= at {
                return Pick(range: (pin.range.lowerBound + 1)..<(pin.range.upperBound + 1), value: pin.value)
            }
            return nil
        }
        atFront = false
        cursor = at
        if at >= finished.count - 1 { browsing = false }
        rewalk()
        spillOverflow()
    }

    /// The marked text split up, with the character under the cursor flagged once the user has
    /// moved back onto it. The last segment is the unfinished syllable, if any.
    public var segments: [ComposingSegment] {
        var result: [ComposingSegment] = []
        // A 自訂詞 mark: flag the whole marked stretch, across word boundaries.
        if let range = markedRange, let chars = syllableCharacters {
            if range.lowerBound > 0 {
                result.append(ComposingSegment(text: String(chars[..<range.lowerBound]), isCursor: false))
            }
            result.append(ComposingSegment(text: String(chars[range]), isCursor: true))
            if range.upperBound < chars.count {
                result.append(ComposingSegment(text: String(chars[range.upperBound...]), isCursor: false))
            }
            return result
        }
        for node in nodes {
            let text = node.chosenText
            guard browsing, !atFront, node.readingRange.contains(cursor) else {
                result.append(ComposingSegment(text: text, isCursor: false))
                continue
            }
            let chars = Array(text)
            let offset = cursor - node.readingRange.lowerBound
            if node.readingRange.count > 1, chars.count == node.readingRange.count {
                // One character per syllable: mark just the one the cursor is on.
                if offset > 0 { result.append(ComposingSegment(text: String(chars[..<offset]), isCursor: false)) }
                result.append(ComposingSegment(text: String(chars[offset]), isCursor: true))
                if offset + 1 < chars.count {
                    result.append(ComposingSegment(text: String(chars[(offset + 1)...]), isCursor: false))
                }
            } else {
                result.append(ComposingSegment(text: text, isCursor: true))
            }
        }
        guard !current.isEmpty else { return result }
        // The unfinished syllable shows where it will land: split the segment the caret is in.
        let typing = ComposingSegment(text: current.displayText, isCursor: false)
        var remaining = characterOffset(ofSyllable: insertionIndex)
        var placed: [ComposingSegment] = []
        var done = false
        for segment in result {
            if done || remaining >= segment.text.count {
                if !done { remaining -= segment.text.count }
                placed.append(segment)
                continue
            }
            let chars = Array(segment.text)
            if remaining > 0 {
                placed.append(ComposingSegment(text: String(chars[..<remaining]), isCursor: segment.isCursor))
            }
            placed.append(typing)
            placed.append(ComposingSegment(text: String(chars[remaining...]), isCursor: segment.isCursor))
            done = true
        }
        if !done { placed.append(typing) }
        return placed
    }

    /// What a commit right now would credit: every word of the sentence, in the list for its
    /// reading — the one the user picked by hand AND the one they simply accepted. Counting only
    /// hand picks made the character the user keeps taking as the default (是) fall behind one they
    /// had to pick (氏) a few times, which is backwards. A reading with a single choice has no list
    /// to reorder and credits nothing.
    public var pendingUsage: [CandidateUsage] { usage(of: nodes) }

    private func usage(of nodes: [WalkNode]) -> [CandidateUsage] {
        let readings = finishedReadings
        return nodes.compactMap { node in
            guard node.readingRange.upperBound <= readings.count else { return nil }
            let key = readings[node.readingRange].joined(separator: "-")
            guard unigrams(forKey: key).count > 1 else { return nil }
            return CandidateUsage(list: .zhuyin(reading: key), candidate: node.chosenText)
        }
    }

    @discardableResult
    public func commit() -> String {
        let text = composingText
        finished = []; current = ZhuyinSyllable(); overrides = []; nodes = []; markAnchor = nil
        cursor = 0; browsing = false; atFront = false; freshTail = false; cachedPicks = nil; overflow = nil
        return text
    }

    // MARK: Private

    private var finishedReadings: [String] { finished.compactMap(\.reading) }

    // The model's words for a reading with the user's own phrases laid over them: 自訂詞 first,
    // at a score no model entry reaches, then the model's, minus any the user already taught.
    private func unigrams(forKey key: String) -> [Unigram] {
        // A mark reads as itself and nothing else; a stretch with a mark in it is no word.
        if key.contains(Self.markPrefix) {
            guard key.count == 2, key.first == Self.markPrefix, let mark = key.last else { return [] }
            return [Unigram(value: String(mark), score: 0)]
        }
        let model = index.unigrams(forKey: key)
        guard let taught = userPhrases?.phrases(forKey: key), !taught.isEmpty else { return model }
        return taught.map { Unigram(value: $0, score: UserPhraseStore.score) }
            + model.filter { !taught.contains($0.value) }
    }

    // Longest word, in syllables, that the model or the user's phrases hold.
    private var maxSpanLength: Int { max(index.maxSpanLength, userPhrases?.maxSpanLength ?? 1) }

    private func endSyllableIfComplete() {
        if current.isComplete {
            let syllable = current
            current = ZhuyinSyllable()
            insert(.syllable(syllable))
            freshTail = true
        } else {
            rewalk()
        }
    }

    // Past the cap, the oldest words leave the front — whole words, as the walk has them — and
    // wait in `overflow` for the caller to insert. What stays is walked again around its pins.
    private func spillOverflow() {
        while finished.count > Self.maxComposingSyllables, let first = nodes.first {
            let length = first.readingRange.upperBound
            guard length > 0 else { break }
            overflow = ((overflow?.text ?? "") + first.chosenText,
                        (overflow?.usage ?? []) + usage(of: [first]))
            finished.removeFirst(length)
            overrides = overrides.compactMap { pin in
                pin.range.lowerBound < length ? nil
                    : Pick(range: (pin.range.lowerBound - length)..<(pin.range.upperBound - length),
                           value: pin.value)
            }
            cursor = browsing ? max(0, cursor - length) : Int.max
            rewalk()
        }
    }

    // The candidate list for the syllable under the cursor, in the order described on the type.
    private var picks: [Pick] {
        if let cachedPicks { return cachedPicks }
        let built = buildPicks()
        cachedPicks = built
        return built
    }

    private func buildPicks() -> [Pick] {
        let readings = finishedReadings
        let n = readings.count
        guard cursor >= 0, cursor < n, n == finished.count, !finished[cursor].isMark else { return [] }
        var result: [Pick] = []
        func add(_ pick: Pick) {
            if result.count < Self.maxCandidates, !result.contains(pick) { result.append(pick) }
        }
        func values(over range: Range<Int>) -> [String] {
            let key = readings[range].joined(separator: "-")
            let list = CandidateListKey.zhuyin(reading: key)
            return unigrams(forKey: key).map { gram in
                (gram, usageCount(list, gram.value))
            }.sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                let l = lhs.0.score + (lhs.0.value.first.map(userRank) ?? 0)
                let r = rhs.0.score + (rhs.0.value.first.map(userRank) ?? 0)
                return l != r ? l > r : lhs.0.value < rhs.0.value
            }.map { $0.0.value }.taughtFirst(userPhrases?.phrases(forKey: key))
        }

        // 1. The word the walk uses at the cursor: picking its first entry changes nothing.
        if let node = nodes.first(where: { $0.readingRange.contains(cursor) }) {
            if overrides.contains(where: { $0.range == node.readingRange }) {
                add(Pick(range: node.readingRange, value: node.chosenText))
            }
            for value in node.candidates { add(Pick(range: node.readingRange, value: value)) }
        }
        // 2. Every single character for this syllable, so a word can be corrected one character at a time.
        let here = cursor..<(cursor + 1)
        let singles = values(over: here)
        if singles.isEmpty { add(Pick(range: here, value: readings[cursor])) }
        for value in singles { add(Pick(range: here, value: value)) }
        // 3. Longer words through this syllable, shortest first.
        if n > 1, maxSpanLength > 1 {
            for length in 2...min(maxSpanLength, n) {
                for start in max(0, cursor - length + 1)...min(cursor, n - length) {
                    let range = start..<(start + length)
                    for value in values(over: range) { add(Pick(range: range, value: value)) }
                }
            }
        }
        return result
    }

    private func rewalk() {
        let readings = finishedReadings
        overrides.removeAll { $0.range.upperBound > readings.count }
        nodes = buildNodes(readings: readings)
        cursor = min(max(0, cursor), max(0, readings.count - 1))
        cachedPicks = nil
    }

    // The sentence as nodes: pinned stretches stay as they are, and the model walks what lies
    // between them.
    private func buildNodes(readings: [String]) -> [WalkNode] {
        var result: [WalkNode] = []
        var position = 0
        // Built per walk, not once: the user's phrases can change (and lengthen) at any time.
        let walker = Walker(maxSpanLength: maxSpanLength, lookup: unigrams(forKey:))
        func walkFree(_ range: Range<Int>) {
            guard !range.isEmpty else { return }
            let slice = Array(readings[range])
            for node in walker.walk(readings: slice, rawSyllables: slice, userBonus: userRank) {
                let shifted = (node.readingRange.lowerBound + range.lowerBound)
                    ..< (node.readingRange.upperBound + range.lowerBound)
                // What the user has picked before leads, as it does everywhere else.
                // A 自訂詞 leads even that: the user taught it outright, where a pick is only a habit.
                let key = readings[shifted].joined(separator: "-")
                let list = CandidateListKey.zhuyin(reading: key)
                let ordered = CandidateOrdering.ordered(node.candidates, rank: [:]) { usageCount(list, $0) }
                    .taughtFirst(userPhrases?.phrases(forKey: key))
                result.append(WalkNode(readingRange: shifted, candidates: ordered))
            }
        }
        for pin in overrides.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
            walkFree(position..<pin.range.lowerBound)
            result.append(WalkNode(readingRange: pin.range, candidates: [pin.value]))
            position = pin.range.upperBound
        }
        walkFree(position..<readings.count)
        return result
    }
}

private extension Array where Element == String {
    /// The same list with the user's taught phrases moved to the front, newest first.
    func taughtFirst(_ taught: [String]?) -> [String] {
        guard let taught, !taught.isEmpty else { return self }
        return taught.filter(contains) + filter { !taught.contains($0) }
    }
}

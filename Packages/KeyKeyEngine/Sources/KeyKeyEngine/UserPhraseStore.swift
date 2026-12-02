import Foundation

/// 自訂詞: phrases the user has taught 智慧注音, the classic Yahoo! KeyKey way — mark a stretch of
/// the sentence being composed with Shift + ←/→ and press Return.
///
/// A phrase is a reading (ㄋㄧˇ-ㄏㄠˇ, tones and all — the same key the language-model index uses)
/// and the characters to write for it. `SmartZhuyinEngine` lays these over the built-in model with
/// a score no model entry can reach, so a taught phrase is what its reading produces from then on.
///
/// Stored as plain text, one phrase per line — `<reading> <phrase>` — newest first, so the file can
/// be read and edited by hand (delete a line to forget a phrase). `reloadIfChanged()` picks up such
/// an edit. Main-thread only, like the engines that read it.
public final class UserPhraseStore {
    /// Shortest and longest phrase that can be taught, in syllables. One character is not a
    /// phrase — the candidate list already learns single characters.
    public static let minLength = 2
    public static let maxLength = 10
    /// The walk score of a taught phrase. Model scores are negative log-probabilities, so 0 beats
    /// every path of model words over the same syllables.
    public static let score = 0.0
    private static let maxPhrases = 5_000

    private let fileURL: URL?
    private var order: [(key: String, value: String)] = []   // newest first
    private var table: [String: [String]] = [:]
    private var loadedModificationDate: Date?
    /// Longest stored reading in syllables (1 when empty), so the walker can bound its spans.
    public private(set) var maxSpanLength = 1

    /// `fileURL` nil keeps the store in memory only (tests).
    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL
        load()
    }

    public static func defaultFileURL(directory: URL) -> URL {
        directory.appendingPathComponent("user-phrases.txt")
    }

    public var isEmpty: Bool { order.isEmpty }
    public var count: Int { order.count }

    /// The phrases taught for a reading, newest first. Empty if none.
    public func phrases(forKey key: String) -> [String] { table[key] ?? [] }

    /// Teach a phrase: `readings` one per syllable, `value` one character per syllable. Teaching
    /// one that is already known moves it to the front. False when it is not a valid phrase.
    @discardableResult
    public func add(readings: [String], value: String) -> Bool {
        guard (Self.minLength...Self.maxLength).contains(readings.count),
              value.count == readings.count,
              !readings.contains(where: { $0.isEmpty || $0.contains(" ") || $0.contains("-") }),
              !value.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        let key = readings.joined(separator: "-")
        order.removeAll { $0.key == key && $0.value == value }
        order.insert((key, value), at: 0)
        if order.count > Self.maxPhrases { order.removeLast(order.count - Self.maxPhrases) }
        rebuild()
        save()
        return true
    }

    /// Every phrase, newest first — for the Settings list.
    public var entries: [(key: String, value: String)] { order }

    public func contains(key: String, value: String) -> Bool {
        table[key]?.contains(value) ?? false
    }

    /// Forget a phrase. False if it was not there.
    @discardableResult
    public func remove(key: String, value: String) -> Bool {
        guard contains(key: key, value: value) else { return false }
        order.removeAll { $0.key == key && $0.value == value }
        rebuild()
        save()
        return true
    }

    /// Re-read the file if it was edited (or removed) since it was last read or written.
    public func reloadIfChanged() {
        guard fileURL != nil, modificationDate() != loadedModificationDate else { return }
        load()
    }

    // MARK: Private

    private func modificationDate() -> Date? {
        guard let fileURL else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func load() {
        order = []
        defer { rebuild(); loadedModificationDate = modificationDate() }
        guard let fileURL, let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return }
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]), value = String(parts[1])
            let span = key.split(separator: "-", omittingEmptySubsequences: false).count
            guard (Self.minLength...Self.maxLength).contains(span), value.count == span,
                  seen.insert(key + " " + value).inserted, order.count < Self.maxPhrases else { continue }
            order.append((key, value))
        }
    }

    private func rebuild() {
        table = [:]
        maxSpanLength = 1
        for entry in order {
            table[entry.key, default: []].append(entry.value)
            maxSpanLength = max(maxSpanLength, entry.key.split(separator: "-").count)
        }
    }

    private func save() {
        guard let fileURL else { return }
        let header = "# Yahoo! KeyKey 2 自訂詞 (user phrases). One per line: <reading> <phrase>. Newest first.\n"
            + "# Delete a line to forget a phrase.\n"
        let body = order.map { "\($0.key) \($0.value)\n" }.joined()
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try Data((header + body).utf8).write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            NSLog("YahooKeyKey: failed to persist user phrases: \(error)")
        }
        loadedModificationDate = modificationDate()
    }
}

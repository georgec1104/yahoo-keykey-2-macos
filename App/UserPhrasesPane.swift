import SwiftUI
import DragonKit
import KeyKeyEngine

// 自訂詞 settings pane (fork addition): the phrases the user has taught 智慧注音, newest first,
// each with its 注音 reading and a button to forget it. Phrases are ADDED while typing — Shift +
// ←/→ marks a stretch of the sentence, Return teaches it — because that is the one place the
// reading is known for certain; this pane is where they are reviewed and removed.
//
// It reads and writes the same `UserPhraseStore` the engines use (SharedResources), so a removal
// applies to the very next keystroke.
struct UserPhrasesPane: SettingsPane {
    let id = "userPhrases"
    let title = "keykey.pane.userPhrases"
    let systemImage = "text.badge.plus"

    var paneBody: some View { UserPhrasesPaneView() }
}

private struct UserPhraseRow: Identifiable, Equatable {
    let key: String     // ㄋㄧˇ-ㄏㄠˇ
    let value: String   // 你好
    var id: String { key + " " + value }
    var reading: String { key.replacingOccurrences(of: "-", with: " ") }
}

private struct UserPhrasesPaneView: View {
    @State private var rows: [UserPhraseRow] = []
    @State private var filter = ""
    @State private var confirmingClear = false

    private var store: UserPhraseStore { SharedResources.shared.userPhrases }

    private var shown: [UserPhraseRow] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return rows }
        return rows.filter { $0.value.contains(needle) || $0.reading.contains(needle) }
    }

    var body: some View {
        DragonForm {
            DragonSection(LocalizedStringKey(L("keykey.userPhrases.howTo"))) {
                Text(L("keykey.userPhrases.howToBody"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            DragonSection(LocalizedStringKey(String(format: L("keykey.userPhrases.listTitle"), rows.count))) {
                if rows.isEmpty {
                    Text(L("keykey.userPhrases.empty")).foregroundStyle(.secondary)
                } else {
                    TextField(L("keykey.userPhrases.search"), text: $filter)
                        .textFieldStyle(.roundedBorder)
                    ForEach(shown) { row in
                        HStack(spacing: 12) {
                            Text(row.value)
                            Text(row.reading).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.remove(key: row.key, value: row.value)
                                reload()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help(L("keykey.userPhrases.delete"))
                            .accessibilityLabel(Text(L("keykey.userPhrases.delete") + " " + row.value))
                        }
                    }
                    Button(L("keykey.userPhrases.deleteAll"), role: .destructive) { confirmingClear = true }
                        .alert(L("keykey.userPhrases.deleteAllConfirm"), isPresented: $confirmingClear) {
                            Button(L("keykey.userPhrases.deleteAll"), role: .destructive) {
                                for row in rows { store.remove(key: row.key, value: row.value) }
                                reload()
                            }
                            Button(L("DragonKit.cancel"), role: .cancel) {}
                        }
                }
            }
        }
        .onAppear(perform: reload)
        // Phrases taught while this window is open (or a hand edit of the file) show up on return.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            reload()
        }
    }

    private func reload() {
        store.reloadIfChanged()
        let fresh = store.entries.map { UserPhraseRow(key: $0.key, value: $0.value) }
        if fresh != rows { rows = fresh }
    }
}

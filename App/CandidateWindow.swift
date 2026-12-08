import Cocoa

// Borderless candidate list styled after the classic Yahoo! KeyKey picker: a rounded, bordered
// box with numbered two-column rows (1..9) and a "▼ page/total" footer. Display only — selection
// is by number key. Colours follow the system appearance (dark box in dark mode, light box in
// light mode); the geometry (border, spacing, font sizes) is mapped from the original app and
// scales with the live candidate font-size preference.
final class CandidateWindow {
    // Geometry mapped from the original app. Sizes that must track the candidate glyph are derived
    // from `fontSize` so the live font-size preference keeps the whole box proportional.
    private enum Style {
        static let cornerRadius: CGFloat = 12
        static let borderWidth: CGFloat = 1.5
        static let insetH: CGFloat = 14          // left/right padding inside the box
        static let insetV: CGFloat = 8           // top/bottom padding inside the box
        static let sectionSpacing: CGFloat = 6   // gaps between header / list / footer
        static func numberSize(_ f: CGFloat) -> CGFloat { max(11, (f * 0.6).rounded()) }
        static func chromeSize(_ f: CGFloat) -> CGFloat { max(11, (f * 0.6).rounded()) }
        static func rowGap(_ f: CGFloat) -> CGFloat { (f * 0.5).rounded() }   // between candidate rows
        static func numberColumn(_ f: CGFloat) -> CGFloat { (f * 1.4).rounded() } // glyph column x
        static let borderAlpha: CGFloat = 0.25
    }

    /// The colours of one 候選字視窗配色. `dark` picks the system appearance the box borrows for
    /// what it does not colour itself (the divider, the shadow).
    struct Palette {
        let background, text, secondary, tertiary, highlight: NSColor
        let dark: Bool

        private static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                    blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
        }

        /// Nil for `.system`: the window then uses the system's own colours, light or dark.
        static func of(_ theme: CandidateTheme) -> Palette? {
            switch theme {
            case .system: return nil
            case .paper:
                return Palette(background: hex(0xFAFAF7), text: hex(0x1F1F1F), secondary: hex(0x666666),
                               tertiary: hex(0x767676), highlight: hex(0x2F6FDE, alpha: 0.28), dark: false)
            case .sepia:
                return Palette(background: hex(0xF4ECD8), text: hex(0x3B2F20), secondary: hex(0x6E5E46),
                               tertiary: hex(0x7A6A52), highlight: hex(0xC98A2B, alpha: 0.35), dark: false)
            case .graphite:
                return Palette(background: hex(0x1E1E1E), text: hex(0xE0E0E0), secondary: hex(0xA6A6A6),
                               tertiary: hex(0x8C8C8C), highlight: hex(0x4C8DFF, alpha: 0.40), dark: true)
            case .amber:
                return Palette(background: hex(0x1F1B16), text: hex(0xF0DDB0), secondary: hex(0xB8A27A),
                               tertiary: hex(0x9A8763), highlight: hex(0xD98E2B, alpha: 0.40), dark: true)
            case .vivid:
                return Palette(background: hex(0x12233F), text: hex(0xFFE066), secondary: hex(0xA9C1E6),
                               tertiary: hex(0x8FA6CB), highlight: hex(0x3D8BFF, alpha: 0.55), dark: true)
            }
        }
    }

    private var palette: Palette?
    private let panel: NSPanel
    private let content = NSView()
    private let stack = NSStackView()
    private let candLabel = ClickableLabel(labelWithString: "")
    /// Called with the row (0-based, on the page shown) whose ✕ was clicked. Only rows passed as
    /// `deletable` to `show` carry a ✕.
    var onDeleteRow: ((Int) -> Void)?
    // Where each deletable row's ✕ sits in the label's attributed string, for hit-testing a click.
    private var deleteMarks: [(row: Int, range: NSRange)] = []
    private let divider = NSBox()
    private let footerRow = NSView()
    private let footerArrow = NSTextField(labelWithString: "▼")
    private let pageLabel = NSTextField(labelWithString: "")
    // The rows are runs inside ONE attributed string, so they cannot be exposed by annotating the
    // label; the box publishes a synthetic accessibility element per row instead (plus one for the
    // page indicator). Created once rather than per show so assistive technologies keep seeing the
    // same elements while the user types.
    private let rowElements = (0..<9).map { _ in NSAccessibilityElement() }
    private let pageElement = NSAccessibilityElement()
    // Page last shown, so a page turn — which changes nothing else an assistive technology can
    // observe — can be announced. Cleared on hide so a later list never announces against it.
    private var lastShownPage: Int?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = NSWindow.Level(Int(CGWindowLevelForKey(.popUpMenuWindow)))
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear

        // Rounded, bordered, layer-backed container; colours are set per-show so they follow the
        // current appearance. masksToBounds clips the children to the rounded corners.
        content.wantsLayer = true
        content.layer?.cornerRadius = Style.cornerRadius
        content.layer?.borderWidth = Style.borderWidth
        content.layer?.masksToBounds = true

        candLabel.maximumNumberOfLines = 0
        candLabel.onClick = { [weak self] point in self?.handleClick(at: point) }
        // Let the box widen to whichever row is widest (candidate list vs footer): the candidate
        // label hugs its text only weakly, so the equal-width constraints below resolve both rows
        // to the common maximum.
        candLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

        configureChrome(footerArrow)
        configureChrome(pageLabel)
        divider.boxType = .separator

        layoutChromeRow(footerRow, arrow: footerArrow, title: pageLabel)

        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = Style.sectionSpacing
        stack.edgeInsets = NSEdgeInsets(top: Style.insetV, left: Style.insetH,
                                        bottom: Style.insetV, right: Style.insetH)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in [candLabel, divider, footerRow] { stack.addArrangedSubview(v) }

        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            // Full-width rows match the candidate column; equal (not one-directional) so the
            // common width is the max of every row's intrinsic width.
            divider.widthAnchor.constraint(equalTo: candLabel.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: candLabel.widthAnchor),
        ])
        panel.contentView = content
        configureAccessibility()
    }

    // Static half of the accessibility exposure (roles, labels, what to ignore); the per-show half
    // is in updateAccessibility.
    private func configureAccessibility() {
        // The box is a list of numbered choices. The drawn views are hidden from assistive
        // technologies because neither reads usefully: the candidate label is one attributed blob,
        // and the footer would be spoken as the bare glyph "▼" plus "1/3". The synthetic elements
        // below stand in for both.
        content.setAccessibilityElement(true)
        content.setAccessibilityRole(.list)
        content.setAccessibilityLabel("候選字")
        for v in [candLabel, footerArrow, pageLabel] { v.setAccessibilityElement(false) }
        for (i, element) in rowElements.enumerated() {
            element.setAccessibilityRole(.staticText)
            element.setAccessibilityLabel("\(i + 1)")   // the digit that selects this candidate
            element.setAccessibilityParent(content)
        }
        pageElement.setAccessibilityRole(.staticText)
        pageElement.setAccessibilityLabel("頁數")
        pageElement.setAccessibilityParent(content)
    }

    private func configureChrome(_ field: NSTextField) {
        field.textColor = .secondaryLabelColor
        field.translatesAutoresizingMaskIntoConstraints = false
    }

    // A header/footer row: arrow pinned to the leading edge, title centred across the full width.
    private func layoutChromeRow(_ row: NSView, arrow: NSTextField, title: NSTextField) {
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(arrow)
        row.addSubview(title)
        NSLayoutConstraint.activate([
            arrow.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            arrow.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            title.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            title.topAnchor.constraint(equalTo: row.topAnchor),
            title.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            title.leadingAnchor.constraint(greaterThanOrEqualTo: arrow.trailingAnchor, constant: 6),
            title.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
        ])
    }

    // `pageCandidates` is the already-sliced set for the current page (≤9), each rendered as a
    // numbered two-column row. `fontSize` is read live from Preferences by the caller so size
    // changes apply without restarting the IME.
    // `hints`, when non-empty, is parallel to `pageCandidates`; a non-nil entry is drawn as a
    // dimmed 倉頡-code hint (反查/拆碼提示) after that row's glyph. An empty array (the default)
    // renders exactly as before.
    // `selected`, when non-nil, is the row (0-based, on this page) drawn highlighted: the candidate
    // the Up/Down arrows are on, which Space or Return then picks.
    func show(_ pageCandidates: [String], page: Int, pageCount: Int, fontSize: CGFloat,
              hints: [String?] = [], selected: Int? = nil, deletable: Set<Int> = [],
              theme: CandidateTheme = .system, near caret: NSRect) {
        deleteMarks = []
        palette = Palette.of(theme)
        // A fixed palette pins the matching system appearance; `.system` follows the Mac.
        content.appearance = palette.map { NSAppearance(named: $0.dark ? .darkAqua : .aqua) } ?? nil
        let textColor = palette?.text ?? .labelColor
        let secondaryColor = palette?.secondary ?? .secondaryLabelColor
        let tertiaryColor = palette?.tertiary ?? .tertiaryLabelColor
        let highlightColor = palette?.highlight ?? NSColor.controlAccentColor.withAlphaComponent(0.35)
        for f in [footerArrow, pageLabel] { f.textColor = secondaryColor }
        let glyphFont = NSFont.systemFont(ofSize: fontSize)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: Style.numberSize(fontSize), weight: .regular)
        let chromeFont = NSFont.systemFont(ofSize: Style.chromeSize(fontSize), weight: .medium)
        let hintFont = NSFont.systemFont(ofSize: Style.chromeSize(fontSize), weight: .regular)
        for f in [footerArrow, pageLabel] { f.font = chromeFont }

        let para = NSMutableParagraphStyle()
        para.tabStops = [NSTextTab(textAlignment: .left, location: Style.numberColumn(fontSize))]
        para.defaultTabInterval = Style.numberColumn(fontSize)
        para.headIndent = Style.numberColumn(fontSize)
        para.paragraphSpacing = Style.rowGap(fontSize)
        let out = NSMutableAttributedString()
        for (i, cand) in pageCandidates.prefix(9).enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "\n")) }
            let rowStart = out.length
            out.append(NSAttributedString(
                string: "\(i + 1)\t",
                attributes: [.font: numFont, .foregroundColor: secondaryColor]))
            out.append(NSAttributedString(
                string: cand,
                attributes: [.font: glyphFont, .foregroundColor: textColor]))
            // Optional dimmed 倉頡-code hint after the glyph (反查/拆碼提示).
            if i < hints.count, let hint = hints[i], !hint.isEmpty {
                out.append(NSAttributedString(
                    string: "  \(hint)",
                    attributes: [.font: hintFont, .foregroundColor: tertiaryColor]))
            }
            // A clickable ✕ after a row the user may remove (a 自訂詞).
            if deletable.contains(i) {
                out.append(NSAttributedString(string: "  ", attributes: [.font: hintFont]))
                deleteMarks.append((i, NSRange(location: out.length, length: 1)))
                out.append(NSAttributedString(
                    string: "✕",
                    attributes: [.font: hintFont, .foregroundColor: secondaryColor]))
            }
            if i == selected {
                out.addAttribute(.backgroundColor,
                                 value: highlightColor,
                                 range: NSRange(location: rowStart, length: out.length - rowStart))
            }
        }
        out.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: out.length))
        candLabel.attributedStringValue = out
        pageLabel.stringValue = "\(page + 1)/\(pageCount)"

        updateChromeColors()
        panel.setContentSize(stack.fittingSize)
        positionPanel(near: caret)
        panel.orderFront(nil)
        updateAccessibility(pageCandidates, page: page, pageCount: pageCount, hints: hints)
    }

    // Mirror what was just drawn into the synthetic elements. Purely additive: nothing here touches
    // the views, so drawing and layout are unaffected.
    private func updateAccessibility(_ pageCandidates: [String], page: Int, pageCount: Int,
                                     hints: [String?]) {
        // Row frames are derived from the label's frame, which is only final once the panel has
        // been resized and the stack has actually laid out.
        content.layoutSubtreeIfNeeded()
        let listFrame = content.convert(candLabel.bounds, from: candLabel)
        let visible = pageCandidates.prefix(9)
        let rowHeight = listFrame.height / CGFloat(max(1, visible.count))
        for (i, cand) in visible.enumerated() {
            let element = rowElements[i]
            if i < hints.count, let hint = hints[i], !hint.isEmpty {
                element.setAccessibilityValue("\(cand)，\(hint)")
            } else {
                element.setAccessibilityValue(cand)
            }
            // Rows run top-down inside the label and view coordinates are y-up, so row 0 is the
            // topmost slice. Equal slices ignore the inter-row paragraph gap — close enough to put
            // the VoiceOver cursor on the right row.
            element.setAccessibilityFrameInParentSpace(
                NSRect(x: listFrame.minX, y: listFrame.maxY - CGFloat(i + 1) * rowHeight,
                       width: listFrame.width, height: rowHeight))
        }
        pageElement.setAccessibilityValue("第 \(page + 1) 頁，共 \(pageCount) 頁")
        pageElement.setAccessibilityFrameInParentSpace(content.convert(footerRow.bounds, from: footerRow))
        content.setAccessibilityChildren(Array(rowElements.prefix(visible.count)) + [pageElement])

        // A page turn leaves the window, its position and its element set unchanged, so nothing
        // would be spoken on its own — announce the new position. Only on an actual change: every
        // keystroke re-shows page 1, and announcing that would talk over the typing.
        if let last = lastShownPage, last != page {
            NSAccessibility.post(element: panel, notification: .announcementRequested,
                                 userInfo: [.announcement: "第 \(page + 1) 頁，共 \(pageCount) 頁",
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        lastShownPage = page
    }

    // Layer colours are CGColors and don't auto-adapt to appearance, so resolve them against the
    // current effective appearance each show.
    private func updateChromeColors() {
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            content.layer?.backgroundColor = (palette?.background ?? .windowBackgroundColor).cgColor
            content.layer?.borderColor = (palette?.text ?? .labelColor)
                .withAlphaComponent(Style.borderAlpha).cgColor
        }
    }

    // Place the window just below the caret; flip above if it would run off the bottom; clamp
    // horizontally so the whole window stays on the caret's screen. The caret rect is in screen
    // coordinates (Cocoa, y-up): minY = caret bottom, maxY = caret top.
    private func positionPanel(near caret: NSRect) {
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(caret) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // Some clients report an empty (0,0) caret rect: fall back to screen centre.
        let anchor = (caret.width == 0 && caret.height == 0)
            ? NSRect(x: vf.midX, y: vf.midY, width: 1, height: 16) : caret
        let gap: CGFloat = 4
        var x = anchor.minX
        var top = anchor.minY - gap                      // window top just below the caret
        if top - size.height < vf.minY {                 // would run off the bottom -> flip above
            top = anchor.maxY + gap + size.height
        }
        if x + size.width > vf.maxX { x = vf.maxX - size.width }       // clamp right
        if x < vf.minX { x = vf.minX }                                // clamp left
        if top > vf.maxY { top = vf.maxY }                            // clamp top
        if top - size.height < vf.minY { top = vf.minY + size.height } // final bottom clamp
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
    }

    // A click in the candidate label: if it landed on a row's ✕, report that row. The label draws
    // one attributed string, so the ✕ is located by laying the same string out again at the
    // label's width; the hit area is the ✕ widened a little and as tall as its line.
    private func handleClick(at point: NSPoint) {
        guard !deleteMarks.isEmpty, let onDeleteRow else { return }
        let storage = NSTextStorage(attributedString: candLabel.attributedStringValue)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: candLabel.bounds.width,
                                                     height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2   // what a label's cell insets its text by
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        for mark in deleteMarks {
            let glyphs = layout.glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
            var hit = layout.boundingRect(forGlyphRange: glyphs, in: container)
            let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            hit.origin.y = line.minY
            hit.size.height = line.height
            if hit.insetBy(dx: -8, dy: 0).contains(point) {
                onDeleteRow(mark.row)
                return
            }
        }
    }

    func hide() {
        deleteMarks = []
        panel.orderOut(nil)
        lastShownPage = nil   // the next show starts a fresh list, not a page turn
    }
}

// The candidate label, taking clicks. The input method's process is never the active app, so
// every click on its panel is a "first mouse" — accepted here, or it would be swallowed. The
// point handed on is in the label's own flipped coordinates (origin top-left), as text lays out.
private final class ClickableLabel: NSTextField {
    var onClick: ((NSPoint) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        onClick?(convert(event.locationInWindow, from: nil))
    }
}

// A small 中 / 英 badge flashed beside the caret when a Shift tap switches language (中英切換鍵 =
// Shift). It takes no input and removes itself after a moment.
final class ModeIndicator {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 34, height: 34),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.level = NSWindow.Level(Int(CGWindowLevelForKey(.popUpMenuWindow)))
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true

        let box = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        box.wantsLayer = true
        box.layer?.cornerRadius = 8
        box.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
        label.font = .systemFont(ofSize: 18, weight: .medium)
        label.textColor = .white
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        panel.contentView = box
    }

    private var isHint = false

    /// Show `text` beside the caret until `hideHint()` — the 自訂詞 prompt while a stretch is marked.
    func showHint(_ text: String, near caret: NSRect) {
        flash(text, near: caret, for: nil)
        isHint = true
    }

    /// Take a hint down. A timed flash is left to run out on its own.
    func hideHint() {
        guard isHint else { return }
        isHint = false
        panel.orderOut(nil)
    }

    func flash(_ text: String, near caret: NSRect, for duration: TimeInterval? = 0.9) {
        isHint = false
        label.stringValue = text
        // One glyph (中 / 英) keeps the square badge; a sentence widens it to fit.
        let wanted = NSSize(width: max(34, ceil(label.intrinsicContentSize.width) + 20), height: 34)
        panel.setContentSize(wanted)
        panel.contentView?.frame = NSRect(origin: .zero, size: wanted)
        let size = panel.frame.size
        let screen = NSScreen.screens.first { $0.frame.intersects(caret) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let vf = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        // Some clients report an empty (0,0) caret rect: fall back to screen centre.
        let anchor = (caret.width == 0 && caret.height == 0)
            ? NSRect(x: vf.midX, y: vf.midY, width: 1, height: 16) : caret
        var x = anchor.minX
        var top = anchor.minY - 4
        if top - size.height < vf.minY { top = anchor.maxY + 4 + size.height }
        x = min(max(x, vf.minX), vf.maxX - size.width)
        top = min(top, vf.maxY)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
        panel.orderFrontRegardless()

        hideWork?.cancel()
        hideWork = nil
        guard let duration else { return }
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

// A second menu-bar icon that says which language the next key types (fork addition): a white 中 on
// black in 中文, a white A on black in English. macOS fixes an input source's own menu-bar icon, so
// this one sits beside it. It is shown only while this input method is the one receiving keys.
final class ModeStatusItem {
    private var item: NSStatusItem?
    private var hideWork: DispatchWorkItem?
    private var shownEnglish: Bool?

    private static func image(_ letter: String) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5).fill()
            let text = NSAttributedString(string: letter, attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .bold),
                .foregroundColor: NSColor.white,
            ])
            let bounds = text.size()
            text.draw(at: NSPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2))
            return true
        }
        image.isTemplate = false
        return image
    }
    private static let autosaveName = "KeyKeyMode"
    private static let chinese = image("中")
    private static let english = image("A")

    /// Show the icon for the mode (creating it on first use), cancelling any pending hide.
    func show(english: Bool) {
        hideWork?.cancel()
        hideWork = nil
        if item == nil {
            // A new status item is placed at the far left, where a crowded menu bar (or the
            // notch) hides it. Unless the user has since moved it, start it beside the input
            // menu — positions are measured from the screen's right edge.
            let positionKey = "NSStatusItem Preferred Position \(Self.autosaveName)"
            if UserDefaults.standard.object(forKey: positionKey) == nil {
                let inputMenu = UserDefaults(suiteName: "com.apple.TextInputMenuAgent")?
                    .double(forKey: "NSStatusItem Preferred Position Item-0") ?? 0
                UserDefaults.standard.set((inputMenu > 0 ? inputMenu : 300) + 20, forKey: positionKey)
            }
            let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            created.autosaveName = Self.autosaveName
            created.isVisible = true
            item = created
            shownEnglish = nil
            NSLog("YahooKeyKey: mode status item created (button: \(created.button != nil))")
        }
        guard shownEnglish != english, let button = item?.button else { return }
        shownEnglish = english
        button.image = english ? Self.english : Self.chinese
        button.toolTip = english ? "Yahoo! KeyKey：英文" : "Yahoo! KeyKey：中文"
        button.setAccessibilityLabel(english ? "英文輸入" : "中文輸入")
    }

    /// Take the icon down shortly — unless `show` is called first, as it is when focus only moves
    /// from one app to another with this input method still selected.
    func hideSoon() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let item = self.item else { return }
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
            self.shownEnglish = nil
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

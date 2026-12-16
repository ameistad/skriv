import AppKit

/// An auxiliary panel stays outside the document and tab lifecycle.
@MainActor
final class ShortcutsWindowController: NSWindowController {
    private final class ReferenceView: NSTextView {
        override func cancelOperation(_ sender: Any?) {
            window?.performClose(sender)
        }
    }

    private let reference = ReferenceView()

    init(mappings: [String: String]) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 590, height: 660),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        panel.title = "Keyboard Shortcuts"
        panel.tabbingMode = .disallowed
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 420, height: 240)
        panel.isReleasedWhenClosed = false
        panel.center()
        super.init(window: panel)

        let scroll = NSScrollView(frame: panel.contentView!.bounds)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = EditorTheme.background
        reference.frame = scroll.contentView.bounds
        reference.autoresizingMask = [.width]
        reference.isVerticallyResizable = true
        reference.isHorizontallyResizable = false
        reference.textContainerInset = NSSize(width: 22, height: 20)
        reference.textContainer?.widthTracksTextView = true
        reference.isEditable = false
        reference.isSelectable = true
        reference.usesFindBar = true
        reference.isIncrementalSearchingEnabled = true
        reference.backgroundColor = EditorTheme.background
        reference.setAccessibilityLabel("Skriv keyboard shortcuts")
        scroll.documentView = reference
        panel.contentView = scroll
        panel.initialFirstResponder = reference
        updateMappings(mappings)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic shortcuts window") }

    // AppKit localizes the bracket shortcuts, e.g. to Æ and Ø on Norwegian keyboards.
    private func indentKey(_ action: Selector, fallback: String) -> String {
        let edit = NSApp.mainMenu?.item(withTitle: "Edit")?.submenu
        let key = edit?.items.first { $0.action == action }?.keyEquivalent ?? fallback
        return "⌘" + key.uppercased()
    }

    func updateMappings(_ mappings: [String: String]) {
        let text = NSMutableAttributedString()
        let heading = NSMutableParagraphStyle()
        heading.paragraphSpacingBefore = 18
        heading.paragraphSpacing = 8
        let row = NSMutableParagraphStyle()
        row.headIndent = 172
        row.tabStops = [NSTextTab(textAlignment: .left, location: row.headIndent)]
        row.paragraphSpacing = 5
        let foreground = EditorTheme.foreground
        let accent = EditorTheme.markdownColor(.heading)
        func section(_ name: String, _ entries: [(String, String)]) {
            text.append(NSAttributedString(string: name + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: NSColor.white, .paragraphStyle: heading,
            ]))
            for (keys, action) in entries {
                text.append(NSAttributedString(string: keys + "\t", attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: accent, .paragraphStyle: row,
                ]))
                text.append(NSAttributedString(string: action + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 14), .foregroundColor: foreground, .paragraphStyle: row,
                ]))
            }
        }

        section("View and settings", [
            ("⌥⌘L", "Toggle Wrap Lines in the current tab"),
            ("⌘/   :help", "Show keyboard shortcuts"),
            ("⌘F", "Find a shortcut in this window"),
            ("Esc   ⌘W", "Close this window"),
            ("⌘,   ⇧⌘,", "Open or reload configuration"),
        ])
        section("Documents and tabs", [
            ("⌘N   ⌘T", "New document tab"),
            ("⇧⌘N", "New window"),
            ("⌘O", "Open a file"),
            ("⌘S   ⇧⌘S", "Save or Save As"),
            ("⌘W", "Close tab"),
            ("⌘D", "Don’t Save in the close dialog"),
            ("⌃Tab   ⌃⇧Tab", "Next or previous tab"),
            ("⌘1–⌘9", "Select tab by position"),
            ("⌘M   ⌘H   ⌘Q", "Minimize window, hide Skriv or quit"),
        ])
        let indent = indentKey(#selector(VimTextView.shiftRight(_:)), fallback: "]")
        let outdent = indentKey(#selector(VimTextView.shiftLeft(_:)), fallback: "[")
        section("Editing", [
            ("⌘X   ⌘C   ⌘V", "Cut, copy or paste"),
            ("⌘A", "Select all"),
            ("⌘Z   ⇧⌘Z", "Undo or redo"),
            ("\(indent)   \(outdent)", "Indent or outdent"),
            ("⌘J", "Join lines"),
        ])
        section("Find and replace", [
            ("⌘F   ⇧⌘F", "Find or open Find and Replace"),
            ("⌘G   ⇧⌘G", "Next or previous match"),
            ("⌘E", "Use selection for Find"),
        ])
        if !mappings.isEmpty {
            section("Your Normal mode mappings", mappings.sorted { $0.key < $1.key }.map { ($0.key, "Acts as " + $0.value) })
        }
        section("Vim modes", [
            ("Esc", "Return to Normal mode or cancel a prompt"),
            ("i   a", "Insert before or after the cursor"),
            ("I   A", "Insert at first nonblank or end of line"),
            ("o   O", "Open a line below or above"),
            ("v   V", "Select characters or lines in Visual mode"),
        ])
        section("Vim movement", [
            ("h   j   k   l", "Move left, down, up or right (also arrow keys)"),
            ("gj   gk   g↓   g↑", "Move down or up one displayed row"),
            ("w   b   e", "Next word, previous word or end of word"),
            ("W   B   E", "Same motions for whitespace-separated words"),
            ("0   ^   $", "Line start, first nonblank or line end"),
            ("gg   G", "First or last line"),
            ("12gg   12G", "Go to line 12"),
            ("3w   3gj", "Move three words or three displayed rows"),
        ])
        section("Normal mode editing", [
            ("d   c   y", "Delete, change or yank with a motion"),
            ("dd   cc   yy", "Delete, change or yank a line"),
            ("Y", "Yank a line"),
            ("x   X", "Delete under or before the cursor"),
            ("D   C", "Delete or change through end of line"),
            ("p   P", "Paste after or before"),
            ("J   3J", "Join with next line or join three lines"),
            ("2dd   d2w   3p", "Delete two lines, delete two words or paste three times"),
            ("u   ⌃R", "Undo or redo"),
        ])
        section("Visual mode", [
            ("o", "Switch the active end of the selection"),
            ("y   d   x   c", "Yank, delete (d or x) or change selection"),
            ("J", "Join selected lines"),
            ("v   V", "Switch selection type or repeat to exit Visual mode"),
        ])
        section("Normal mode search and commands", [
            ("/   ?", "Search forward or backward for literal text"),
            ("n   N", "Repeat search or reverse direction"),
            ("Return", "Run the search or command"),
            (":w   :write", "Save"),
            (":q   :quit", "Close if unchanged"),
            (":q!   :quit!", "Discard unsaved changes and close"),
            (":wq", "Save and close"),
            (":x   :xit   :exit", "Save if changed and close"),
            (":help", "Show keyboard shortcuts"),
        ])
        reference.textStorage?.setAttributedString(text)
    }
}

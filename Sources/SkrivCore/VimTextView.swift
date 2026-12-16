import AppKit

/// Keeps AppKit in charge of text storage, marked text, clipboard and undo.
/// The command engine only describes edits against the current native buffer.
@MainActor
final class VimTextView: NSTextView, NSLayoutManagerDelegate {
    private(set) var engine = VimEngine()
    var onModeChange: ((String) -> Void)?
    var onSearchRequest: ((Bool, Int) -> Void)?
    var onCommandRequest: (() -> Void)?
    var onSearchResult: ((String) -> Void)?
    private(set) var search = LiteralSearch()
    var normalKeyMappings: [String: String] = [:]
    var expandTab = false
    var tabWidth = 8
    var shiftWidth = 8
    private(set) var writingWidth = 72
    private(set) var wrapsToWritingColumn = false
    private var updatingWritingLayout = false
    /// Horizontal position kept across consecutive `gj`/`gk`, valid only at `caret`.
    private var displayColumn: (caret: Int, x: CGFloat)?
    private var exportedClipboardChangeCount: Int?
    private weak var commandStorage: NSTextStorage?
    private var commandSnapshot: String?
    private static let linewiseClipboardType = NSPasteboard.PasteboardType("no.skriv.linewise")

    /// Subscribe before using either motion chunks or the disposable search snapshot.
    /// Replacing storage invalidates both; edits update only affected motion chunks.
    private func observeCommandStorage() {
        if commandStorage !== textStorage {
            if let commandStorage {
                NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification,
                                                           object: commandStorage)
            }
            commandStorage = textStorage
            if let commandStorage {
                NotificationCenter.default.addObserver(self, selector: #selector(commandStorageChanged),
                    name: NSTextStorage.didProcessEditingNotification, object: commandStorage)
            }
            invalidateCommandText()
        }
    }

    private var textForCommands: String {
        observeCommandStorage()
        if let commandSnapshot { return commandSnapshot }
        var snapshot = string
        snapshot.makeContiguousUTF8()
        commandSnapshot = snapshot
        return snapshot
    }

    @objc private func commandStorageChanged(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        commandSnapshot = nil
        search.invalidateMatches()
        engine.textDidChange(storage.mutableString, editedRange: storage.editedRange, changeInLength: storage.changeInLength)
    }

    private func invalidateCommandText() {
        commandSnapshot = nil
        engine.invalidateTextCache()
        search.invalidateMatches()
    }

    /// Native selections use their start; Vim Visual selections retain a moving endpoint.
    var activeLineOffset: Int { engine.activeVisualCaret ?? selectedRange().location }

    func setWritingLayout(width: Int, wraps: Bool) {
        writingWidth = width
        wrapsToWritingColumn = wraps
        if wraps, let scroll = enclosingScrollView {
            // The clip view can extend underneath the line number ruler.
            let insets = scroll.contentView.contentInsets
            let available = max(0, scroll.contentSize.width - insets.left - insets.right)
            setFrameSize(NSSize(width: available, height: frame.height))
        } else {
            updateWritingLayout()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateWritingLayout()
    }

    /// Keep the native editor and scrollbar full-width with a left-aligned text column.
    /// Font-relative width preserves a readable measure when the configured font changes.
    private func updateWritingLayout() {
        guard !updatingWritingLayout, let container = textContainer else { return }
        updatingWritingLayout = true
        defer { updatingWritingLayout = false }
        container.widthTracksTextView = false
        let inset = NSSize(width: 24, height: 24)
        if textContainerInset != inset { textContainerInset = inset }
        let font = font ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let columnWidth = CGFloat(writingWidth) * advance + 2 * container.lineFragmentPadding
        let availableWidth = max(0, bounds.width - 2 * inset.width)
        let width = wrapsToWritingColumn ? min(columnWidth, availableWidth) : CGFloat.greatestFiniteMagnitude
        if container.containerSize.width != width {
            displayColumn = nil
            container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        }
    }

    // AppKit extends a selection to the fragment edge when it continues on
    // another row. Keep that cue for actual newlines only. The typesetter
    // already chose the break and included padding in the used rect.
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect fragment: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard textContainer.containerSize.width != .greatestFiniteMagnitude, used.pointee.maxX < fragment.pointee.maxX,
              let storage = layoutManager.textStorage else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let end = NSMaxRange(characters)
        guard characters.length > 0, end < storage.length else { return false }
        if let scalar = Unicode.Scalar(storage.mutableString.character(at: end - 1)),
           CharacterSet.newlines.contains(scalar) { return false }
        fragment.pointee.size.width = used.pointee.maxX - fragment.pointee.minX
        return true
    }

    override func keyDown(with event: NSEvent) {
        // Let the input manager finish/cancel composition before interpreting Vim keys.
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            super.keyDown(with: event)
            return
        }
        let key: String
        switch event.keyCode {
        case 53: key = "<Esc>"
        case 123: key = "<Left>"
        case 124: key = "<Right>"
        case 125: key = "<Down>"
        case 126: key = "<Up>"
        default:
            if flags.contains(.control), event.charactersIgnoringModifiers == "r" {
                key = "<C-r>"
            } else if engine.mode == .insert {
                super.keyDown(with: event)
                return
            } else {
                guard !flags.contains(.control), !flags.contains(.option),
                      let characters = event.characters, !characters.isEmpty else { return }
                key = characters
            }
        }
        if !handleVimKey(key) { super.keyDown(with: event) }
    }

    /// Also used by integration tests, without synthesizing system keyboard events.
    @discardableResult
    func handleVimKey(_ key: String) -> Bool {
        guard !hasMarkedText() else { return false }
        // Insert-mode keys belong to AppKit and do not need a command snapshot.
        guard engine.mode != .insert || key == "<Esc>" else { return false }
        let mapped = engine.canApplyNormalMapping ? normalKeyMappings[key] ?? key : key
        if engine.mode == .normal, mapped == "p" || mapped == "P" {
            let clipboard = NSPasteboard.general
            if exportedClipboardChangeCount != clipboard.changeCount {
                engine.setRegister(text: clipboard.string(forType: .string) ?? "",
                    linewise: clipboard.string(forType: Self.linewiseClipboardType) == "1")
            }
        }
        let oldGeneration = engine.registerGeneration
        let oldMode = engine.mode
        observeCommandStorage()
        guard let storage = textStorage else { return false }
        var usedDisplayColumn = false
        let effect = engine.handle(mapped, storage: storage.mutableString, caret: selectedRange().location) { [self] position, delta, allowLineEnd in
            usedDisplayColumn = true
            return displayLineTarget(from: position, delta: delta, allowLineEnd: allowLineEnd)
        }
        // Counts and the `g` prefix are still part of a pending display-line motion.
        if !usedDisplayColumn && effect != .handled { displayColumn = nil }
        if engine.registerGeneration != oldGeneration {
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            clipboard.setString(engine.register.text, forType: .string)
            clipboard.setString(engine.register.linewise ? "1" : "0", forType: Self.linewiseClipboardType)
            exportedClipboardChangeCount = clipboard.changeCount
        }
        switch effect {
        case .passThrough: return false
        case .handled: break
        case .move(let caret): setSelectedRange(NSRange(location: caret, length: 0))
        case .edit(let range, let replacement, let caret):
            breakUndoCoalescing()
            insertText(replacement, replacementRange: range)
            setSelectedRange(NSRange(location: min(caret, storage.length), length: 0))
            breakUndoCoalescing()
        case .undo:
            breakUndoCoalescing()
            undoManager?.undo()
            normalizeNormalCaret()
        case .redo:
            breakUndoCoalescing()
            undoManager?.redo()
            normalizeNormalCaret()
        case .select(let range, let caret):
            setSelectedRange(range)
            scrollRangeToVisible(NSRange(location: caret, length: 0))
        case .beginSearch(let forward, let count):
            onSearchRequest?(forward, count)
        case .beginCommand:
            onCommandRequest?()
        case .repeatSearch(let reverse, let count):
            showSearchMatch(search.repeatMatch(reverse: reverse, text: textForCommands, caret: selectedRange().location, count: count))
        }
        if oldMode != engine.mode {
            if engine.mode == .insert {
                commandSnapshot = nil
            }
            breakUndoCoalescing()
            onModeChange?(engine.mode.label)
        }
        if case .select = effect {} else { scrollRangeToVisible(selectedRange()) }
        // Visual `o` can move the active endpoint without changing the selected range.
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        return true
    }

    /// `gj`/`gk`: the character at the same horizontal position `delta` display lines away.
    private func displayLineTarget(from position: Int, delta: Int, allowLineEnd: Bool) -> Int {
        guard delta != 0, let layout = layoutManager, let container = textContainer,
              let text = textStorage?.mutableString else { return position }
        let length = text.length
        func isBreak(_ index: Int) -> Bool { text.character(at: index) == 10 || text.character(at: index) == 13 }
        func row(at index: Int) -> (range: NSRange, rect: NSRect) {
            var glyphs = NSRange()
            let rect = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: &glyphs)
            return (layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), rect)
        }
        // The empty line after a final line break, or an empty document, has no characters.
        let endsWithBreak = length > 0 && isBreak(length - 1)
        var current = position >= length && (length == 0 || endsWithBreak) ? nil : row(at: min(position, length - 1))

        let x: CGFloat
        if let displayColumn, displayColumn.caret == position {
            x = displayColumn.x
        } else if let current, position < length {
            // Just inside the leading edge, so the same point finds this character again.
            let glyph = layout.glyphIndexForCharacter(at: position)
            x = current.rect.minX + layout.location(forGlyphAt: glyph).x + 0.5
        } else {
            x = current.map { layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: $0.range.location), effectiveRange: nil).maxX }
                ?? container.lineFragmentPadding
        }

        var moved = false
        for _ in 0..<abs(delta) {
            if delta > 0 {
                guard let here = current else { break }
                if NSMaxRange(here.range) < length {
                    current = row(at: NSMaxRange(here.range))
                } else if endsWithBreak {
                    current = nil
                } else {
                    break
                }
            } else {
                let start = current?.range.location ?? length
                guard start > 0 else { break }
                current = row(at: start - 1)
            }
            moved = true
        }
        guard moved else { return position }
        guard let destination = current else {
            displayColumn = (length, x)
            return length
        }

        let range = destination.range
        let lastCharacter = text.rangeOfComposedCharacterSequence(at: NSMaxRange(range) - 1).location
        let upperBound: Int
        if isBreak(NSMaxRange(range) - 1) {
            upperBound = allowLineEnd || lastCharacter == range.location
                ? lastCharacter : text.rangeOfComposedCharacterSequence(at: lastCharacter - 1).location
        } else {
            upperBound = allowLineEnd && NSMaxRange(range) == length ? length : lastCharacter
        }
        let glyph = layout.glyphIndex(for: NSPoint(x: x, y: destination.rect.midY), in: container)
        var target = min(max(layout.characterIndexForGlyph(at: glyph), range.location), upperBound)
        if target < length { target = text.rangeOfComposedCharacterSequence(at: target).location }
        displayColumn = (target, x)
        return target
    }

    func submitSearch(_ query: String, forward: Bool, count: Int = 1) {
        showSearchMatch(search.submit(query, forward: forward, text: textForCommands, caret: selectedRange().location, count: count))
    }

    private func showSearchMatch(_ match: LiteralSearch.Match?) {
        guard let match else {
            onSearchResult?(search.query.isEmpty ? "No previous search" : "No match")
            return
        }
        setSelectedRange(NSRange(location: match.range.location, length: 0))
        scrollRangeToVisible(match.range)
        showFindIndicator(for: match.range)
        onSearchResult?(match.wrapped ? "Search wrapped" : "")
    }

    override func mouseDown(with event: NSEvent) {
        engine.reset(mode: engine.mode == .insert ? .insert : .normal)
        onModeChange?(engine.mode.label)
        super.mouseDown(with: event)
    }

    override func didChangeText() {
        super.didChangeText()
        // Character edits already updated the motion chunks in the storage
        // notification. Do not discard that work a second time here.
        commandSnapshot = nil
        search.invalidateMatches()
        // Native paste, cut, replacement and undo can invalidate a Visual anchor.
        if engine.mode.isVisual {
            engine.reset(mode: .normal)
            onModeChange?(engine.mode.label)
        }
    }

    override func performTextFinderAction(_ sender: Any?) {
        engine.reset(mode: engine.mode == .insert ? .insert : .normal)
        onModeChange?(engine.mode.label)
        super.performTextFinderAction(sender)
    }

    override func insertTab(_ sender: Any?) {
        guard expandTab, !hasMarkedText(), let text = textStorage?.mutableString else {
            super.insertTab(sender)
            return
        }
        let location = min(selectedRange().location, text.length)
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        let prefix = text.substring(with: NSRange(location: line.location, length: location - line.location))
        let width = max(1, tabWidth)
        let font = self.font ?? .monospacedSystemFont(ofSize: 16, weight: .regular)
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        let column = prefix.reduce(0) { column, character in
            if character == "\t" { return column + width - column % width }
            let glyphWidth = (String(character) as NSString).size(withAttributes: [.font: font]).width
            return column + max(1, Int((glyphWidth / max(1, spaceWidth)).rounded()))
        }
        insertText(String(repeating: " ", count: width - column % width), replacementRange: selectedRange())
    }

    @objc func shiftRight(_ sender: Any?) { shiftIndent(right: true) }
    @objc func shiftLeft(_ sender: Any?) { shiftIndent(right: false) }

    @objc func joinLines(_ sender: Any?) {
        guard isEditable, !hasMarkedText() else { return }
        observeCommandStorage()
        guard let storage = textStorage else { return }
        let oldMode = engine.mode
        let effect = engine.joinLines(storage: storage.mutableString, selection: selectedRange())
        if case .edit(let range, let replacement, let caret) = effect {
            breakUndoCoalescing()
            insertText(replacement, replacementRange: range)
            setSelectedRange(NSRange(location: caret, length: 0))
            breakUndoCoalescing()
            scrollRangeToVisible(selectedRange())
        }
        if oldMode != engine.mode { onModeChange?(engine.mode.label) }
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    private func shiftIndent(right: Bool) {
        guard !hasMarkedText(), let text = textStorage?.mutableString else { return }
        let selection = selectedRange()
        let covered = NSRange(location: selection.location, length: max(0, selection.length - (selection.length > 0 ? 1 : 0)))
        let range = text.lineRange(for: covered)
        let source = text.substring(with: range)
        var result = ""
        var cursor = source.startIndex
        var firstDelta = 0
        var firstLine = true
        while cursor < source.endIndex || firstLine {
            let end = source[cursor...].firstIndex(where: { $0.isNewline }) ?? source.endIndex
            let line = source[cursor..<end]
            let indentation = line.prefix(while: { $0 == " " || $0 == "\t" })
            let tab = max(1, tabWidth)
            let columns = indentation.reduce(0) { $1 == "\t" ? $0 + tab - $0 % tab : $0 + 1 }
            let target = max(0, columns + (right ? max(1, shiftWidth) : -max(1, shiftWidth)))
            let replacement = expandTab ? String(repeating: " ", count: target)
                : String(repeating: "\t", count: target / tab) + String(repeating: " ", count: target % tab)
            if firstLine { firstDelta = replacement.utf16.count - indentation.utf16.count }
            result += replacement + line.dropFirst(indentation.count)
            firstLine = false
            guard end < source.endIndex else { break }
            result.append(source[end])
            cursor = source.index(after: end)
        }
        guard result != source else { return }
        breakUndoCoalescing()
        insertText(result, replacementRange: range)
        if selection.length > 0 {
            setSelectedRange(NSRange(location: range.location, length: result.utf16.count))
        } else {
            let caret = max(range.location, min(text.length, selection.location + firstDelta))
            setSelectedRange(NSRange(location: caret, length: 0))
        }
        breakUndoCoalescing()
    }

    private func normalizeNormalCaret() {
        guard let text = textStorage?.mutableString else { return }
        var caret = min(selectedRange().location, text.length)
        if caret == text.length, caret > 0 {
            let previous = text.rangeOfComposedCharacterSequence(at: caret - 1)
            if !text.substring(with: previous).contains("\n") { caret = previous.location }
        } else if caret < text.length {
            caret = text.rangeOfComposedCharacterSequence(at: caret).location
        }
        setSelectedRange(NSRange(location: caret, length: 0))
    }
}

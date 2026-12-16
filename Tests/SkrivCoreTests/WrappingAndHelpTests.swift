import AppKit
import Testing
@testable import SkrivCore

@Suite(.serialized)
@MainActor
struct WrappingAndHelpTests {
    init() { _ = TestApplication.documents }

    private func editor() -> (SkrivDocument, DocumentWindowController) {
        let document = SkrivDocument()
        let controller = DocumentWindowController(document: document, settings: nil)
        document.addWindowController(controller)
        return (document, controller)
    }

    @Test func softWrapSelectionStopsAtTextButNewlinesFillTheColumn() throws {
        let (document, controller) = editor()
        defer { document.close() }
        let view = controller.textView
        let layout = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        controller.window?.setContentSize(NSSize(width: 1100, height: 480))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let identifier = "fmu1-382e43b6-49552d4bd9d2c96b5dde9ec8387f082e-0-b2c5e09db22f73asdkaljslfkja6"
        for line in [identifier, String(repeating: "Blåbær 👩🏽‍💻 and apples ", count: 8)] {
            let text = line + "\r\n\nend"
            view.string = text
            view.selectAll(nil)
            let all = layout.glyphRange(for: container)
            var selection: [NSRect] = []
            layout.enumerateEnclosingRects(forGlyphRange: all, withinSelectedGlyphRange: all, in: container) { rect, _ in
                selection.append(rect)
            }
            var softRows = 0
            var hardRows = 0
            layout.enumerateLineFragments(forGlyphRange: all) { rect, used, _, glyphs, _ in
                let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
                guard NSMaxRange(chars) < text.utf16.count else { return }
                let edge = selection.first { $0.minY <= rect.midY && rect.midY < $0.maxY }?.maxX ?? -1
                if (text as NSString).character(at: NSMaxRange(chars) - 1) == 10 {
                    hardRows += 1
                    #expect(abs(edge - (container.size.width - container.lineFragmentPadding)) < 1)
                } else {
                    softRows += 1
                    #expect(abs(edge - (used.maxX - container.lineFragmentPadding)) < 1)
                    if line == identifier {
                        #expect((text as NSString).substring(with: chars).hasSuffix("-"))
                        #expect(edge < container.size.width - 100)
                    }
                }
            }
            #expect(softRows > 0)
            #expect(hardRows == 2)
            #expect(view.string == text)
        }
    }

    @Test func togglePreservesVisualSelectionAndRestoresTheColumn() throws {
        let (document, controller) = editor()
        let (second, other) = editor()
        defer { document.close(); second.close() }
        var settings = EditorSettings()
        settings.number = true
        settings.writingWidth = 40
        controller.window?.setContentSize(NSSize(width: 500, height: 450))
        controller.applySettings(settings)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let view = controller.textView
        let scroll = try #require(view.enclosingScrollView)
        let container = try #require(view.textContainer)
        let layout = try #require(view.layoutManager)
        let text = String(repeating: "word ", count: 50)
        document.undoManager?.groupsByEvent = false
        document.undoManager?.beginUndoGrouping()
        view.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        document.undoManager?.endUndoGrouping()
        document.updateChangeCount(.changeCleared)
        view.setSelectedRange(NSRange(location: 0, length: 0))
        for key in ["v", "g", "j"] { view.handleVimKey(key) }
        let selection = view.selectedRange()
        let width = container.size.width
        #expect(selection.length > 1)
        let menuItem = NSMenuItem(title: "", action: #selector(DocumentWindowController.toggleWrapLines(_:)), keyEquivalent: "")
        controller.toggleWrapLines(nil)
        #expect(controller.validateMenuItem(menuItem))
        #expect(menuItem.state == .off)
        #expect(other.validateMenuItem(menuItem))
        #expect(menuItem.state == .on)
        #expect(scroll.hasHorizontalScroller)
        layout.ensureLayout(for: container)
        #expect(layout.lineFragmentRect(forGlyphAt: layout.numberOfGlyphs - 1, effectiveRange: nil).minY == 0)
        view.scrollRangeToVisible(NSRange(location: text.utf16.count, length: 0))
        #expect(view.visibleRect.minX > 0)
        controller.toggleWrapLines(nil)
        #expect(!scroll.hasHorizontalScroller)
        #expect(view.visibleRect.minX == -scroll.contentView.contentInsets.left)
        #expect(container.size.width == width)
        #expect(view.selectedRange() == selection)
        #expect(view.engine.mode == .visual)
        #expect(view.string == text)
        #expect(!document.isDocumentEdited)
        view.handleVimKey("g")
        view.handleVimKey("k")
        #expect(view.selectedRange() == NSRange(location: 0, length: 1))
        controller.toggleWrapLines(nil)
        controller.applySettings(settings)
        #expect(view.wrapsToWritingColumn)
        document.undoManager?.undo()
        #expect(view.string.isEmpty)
    }

    @Test func shortcutsWindowIsReusableSearchableAndIndependent() throws {
        let app = NSApplication.shared
        let oldWindows = app.windowsMenu
        let oldHelp = app.helpMenu
        let delegate = AppDelegate()
        defer {
            delegate.shortcuts?.close()
            app.windowsMenu = oldWindows
            app.helpMenu = oldHelp
        }
        let menu = delegate.makeMenu()
        let wrap = try #require(menu.item(withTitle: "View")?.submenu?.item(withTitle: "Wrap Lines"))
        #expect(wrap.action == #selector(DocumentWindowController.toggleWrapLines(_:)))
        #expect(wrap.target == nil && wrap.keyEquivalent == "l")
        #expect(wrap.keyEquivalentModifierMask == [.command, .option])
        let help = try #require(app.helpMenu?.item(withTitle: "Keyboard Shortcuts"))
        #expect(help.keyEquivalent == "/" && help.keyEquivalentModifierMask == [.command])
        #expect(!help.allowsAutomaticKeyEquivalentLocalization)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: [.command], timestamp: 0, windowNumber: 0, context: nil,
            characters: "/", charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44))
        #expect(menu.performKeyEquivalent(with: event))
        let controller = try #require(delegate.shortcuts)
        let panel = try #require(controller.window as? NSPanel)
        let scroll = try #require(panel.contentView as? NSScrollView)
        let text = try #require(scroll.documentView as? NSTextView)
        #expect(panel.isVisible && controller.document == nil)
        #expect(!text.isEditable && text.isSelectable && text.usesFindBar)
        #expect(text.string.contains("⌥⌘L") && text.string.contains("gj") && text.string.contains(":help"))
        controller.updateMappings(["H": "h"])
        #expect(text.string.contains("H\tActs as h"))
        controller.updateMappings([:])
        #expect(!text.string.contains("Acts as"))
        text.cancelOperation(nil)
        #expect(!panel.isVisible)
        delegate.showKeyboardShortcuts(nil)
        #expect(delegate.shortcuts?.window === panel)
        #expect(panel.isVisible)
    }
}

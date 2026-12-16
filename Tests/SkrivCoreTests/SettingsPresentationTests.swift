import AppKit
import Testing
@testable import SkrivCore

@Suite(.serialized)
@MainActor
struct SettingsPresentationTests {
    init() { _ = TestApplication.documents }

    @Test func newWindowUsesVisibleScreenFrameAndFocusesEditor() throws {
        let name = "SkrivTest-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        let (document, controller) = try editor(savedFrameName: name)
        defer { document.close() }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let window = try #require(controller.window)
        if let screen { #expect(window.frame == screen.visibleFrame) }
        #expect(window.initialFirstResponder === controller.textView)
        #expect(window.contentView?.subviews.contains(where: { $0 is NSScrollView }) == true)
    }

    @Test func windowFrameSurvivesClosingAndReopening() throws {
        let name = "SkrivTest-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        let (document, controller) = try editor(savedFrameName: name)
        defer { document.close() }
        let window = try #require(controller.window)
        window.orderFront(nil)
        window.setFrame(NSRect(x: 100, y: 150, width: 640, height: 480), display: false)
        let expected = window.frame
        document.close()

        let (reopened, restored) = try editor(savedFrameName: name)
        defer { reopened.close() }
        #expect(restored.window?.frame == expected)
    }

    @Test func multipleOpenWindowsCanUpdateTheRememberedFrame() throws {
        let name = "SkrivTest-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        let (first, firstController) = try editor(savedFrameName: name)
        defer { first.close() }
        let (second, secondController) = try editor(savedFrameName: name)
        defer { second.close() }
        let firstWindow = try #require(firstController.window)
        let secondWindow = try #require(secondController.window)
        firstWindow.orderFront(nil)
        secondWindow.orderFront(nil)
        firstWindow.setFrame(NSRect(x: 100, y: 150, width: 640, height: 480), display: false)
        secondWindow.setFrame(NSRect(x: 200, y: 200, width: 700, height: 500), display: false)

        let (third, thirdController) = try editor(savedFrameName: name)
        defer { third.close() }
        #expect(thirdController.window?.frame == secondWindow.frame)

        firstWindow.setFrameOrigin(NSPoint(x: 120, y: 180))
        let (fourth, fourthController) = try editor(savedFrameName: name)
        defer { fourth.close() }
        #expect(fourthController.window?.frame == firstWindow.frame)
    }

    @Test func fullScreenChangesPreserveTheRegularWindowFrame() throws {
        let name = "SkrivTest-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        let (document, controller) = try editor(savedFrameName: name)
        defer { document.close() }
        let window = try #require(controller.window)
        window.orderFront(nil)
        window.setFrame(NSRect(x: 100, y: 150, width: 640, height: 480), display: false)
        let regularFrame = window.frame
        controller.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        window.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 700), display: false)
        document.close()

        let (reopened, restored) = try editor(savedFrameName: name)
        defer { reopened.close() }
        #expect(restored.window?.frame == regularFrame)
    }

    @Test func addingAndClosingTabsInFullScreenPreservesTheRegularFrame() throws {
        let name = "SkrivTest-\(UUID().uuidString)"
        defer { NSWindow.removeFrame(usingName: name) }
        let (first, firstController) = try editor(savedFrameName: name)
        let (second, secondController) = try editor(savedFrameName: name)
        defer { first.close(); second.close() }
        let firstWindow = try #require(firstController.window)
        let secondWindow = try #require(secondController.window)
        firstController.showWindow(nil)
        firstWindow.setFrame(NSRect(x: 100, y: 150, width: 640, height: 480), display: false)
        let regularFrame = firstWindow.frame
        firstController.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification,
                                                               object: firstWindow))
        firstWindow.addTabbedWindow(secondWindow, ordered: .above)
        secondController.showWindow(nil)
        secondWindow.setFrame(NSRect(x: 0, y: 0, width: 1000, height: 700), display: false)
        second.close()
        first.close()

        let (reopened, restored) = try editor(savedFrameName: name)
        defer { reopened.close() }
        #expect(restored.window?.frame == regularFrame)
    }

    private func editor(savedFrameName: NSWindow.FrameAutosaveName = "SkrivDocument") throws -> (SkrivDocument, DocumentWindowController) {
        _ = NSApplication.shared
        let document = SkrivDocument()
        let controller = DocumentWindowController(document: document, settings: nil, savedFrameName: savedFrameName)
        document.addWindowController(controller)
        return (document, controller)
    }

    @Test func fontsUseSeparateFamilyAndSize() throws {
        #expect(EditorFont.resolve("SkrivDefinitelyMissingFont", size: 16) == nil)
        #expect(EditorFont.resolve("Menlo", size: 0) == nil)
        let installed = try #require(EditorFont.resolve("Menlo", size: 18))
        #expect(installed.pointSize == 18)
        #expect(installed.familyName == "Menlo")
        let generic = try #require(EditorFont.resolve("monospace", size: 14))
        #expect(generic.pointSize == 14)
    }

    @Test func presentationMatchesStorageAndFirstInsertionOnOpenAndReload() throws {
        for original in ["", "Æble\n👩🏽‍💻 end", "Æble\n👩🏽‍💻"] {
            let document = SkrivDocument()
            defer { document.close() }
            let storage = document.textStorage
            storage.mutableString.setString(original)
            var settings = EditorSettings()
            settings.fontSize = 21
            settings.foreground = 0xCCBB99
            settings.tabWidth = 3
            let controller = DocumentWindowController(document: document, settings: settings)
            document.addWindowController(controller)
            let view = controller.textView
            let undo = try #require(document.undoManager)
            undo.groupsByEvent = false
            #expect(view.textStorage === storage)
            #expect(view.layoutManager?.allowsNonContiguousLayout == true)
            for reload in [false, true] {
                if reload {
                    settings.fontSize = 14
                    settings.foreground = 0xABCDEF
                    settings.wordWrap = false
                    settings.tabWidth = 6
                    controller.applySettings(settings)
                }
                let font = try #require(EditorFont.resolve(settings.fontFamily, size: settings.fontSize))
                let color = EditorTheme.color(try #require(settings.foreground))
                let style = try #require(view.defaultParagraphStyle)
                #expect(style.lineBreakMode == (settings.wordWrap ? .byWordWrapping : .byCharWrapping))
                #expect(style.defaultTabInterval == CGFloat(settings.tabWidth) * (" " as NSString).size(withAttributes: [.font: font]).width)
                func check(_ attributes: [NSAttributedString.Key: Any]) {
                    #expect(attributes[.font] as? NSFont == font)
                    #expect(attributes[.foregroundColor] as? NSColor == color)
                    #expect(attributes[.paragraphStyle] as? NSParagraphStyle == style)
                }
                check(view.typingAttributes)
                if storage.length > 0 {
                    check(storage.attributes(at: 0, effectiveRange: nil))
                    // AppKit may substitute an emoji font for the final run.
                    if original.hasSuffix("end") { check(storage.attributes(at: storage.length - 1, effectiveRange: nil)) }
                }
                #expect(!document.isDocumentEdited)
                #expect(!undo.canUndo)
                view.setSelectedRange(NSRange(location: storage.length, length: 0))
                undo.beginUndoGrouping()
                view.insertText("x", replacementRange: view.selectedRange())
                view.breakUndoCoalescing()
                undo.endUndoGrouping()
                check(storage.attributes(at: storage.length - 1, effectiveRange: nil))
                undo.undo()
                #expect(storage.string == original)
            }
        }
    }

    @Test func wrapLinebreakTabSpacingAndFontFallbackCanBeRefreshed() throws {
        let (document, controller) = try editor()
        defer { document.close() }
        let view = controller.textView
        let scroll = try #require(view.enclosingScrollView)
        var settings = EditorSettings()
        settings.fontFamily = "SkrivDefinitelyMissingFont"
        settings.fontSize = 19
        settings.wordWrap = true
        settings.tabWidth = 4
        settings.indentWidth = 0
        settings.number = true
        controller.applySettings(settings)
        #expect(view.font?.pointSize == 19)
        #expect(view.defaultParagraphStyle?.lineBreakMode == .byWordWrapping)
        #expect(view.wrapsToWritingColumn)
        #expect(scroll.rulersVisible)
        #expect(view.shiftWidth == 4)
        let advance = (" " as NSString).size(withAttributes: [.font: try #require(view.font)]).width
        #expect(view.defaultParagraphStyle?.defaultTabInterval == advance * 4)

        settings.wrap = false
        settings.wordWrap = false
        settings.number = false
        controller.applySettings(settings)
        #expect(view.defaultParagraphStyle?.lineBreakMode == .byCharWrapping)
        #expect(view.textContainer?.widthTracksTextView == false)
        #expect(scroll.hasHorizontalScroller)
        #expect(!scroll.rulersVisible)

        controller.applySettings(nil)
        #expect(view.wrapsToWritingColumn)
        #expect(!scroll.hasHorizontalScroller)
        #expect(view.frame.width == scroll.contentSize.width)
    }

    @Test func emptyDocumentHasLayoutForItsFirstNumberedLine() throws {
        let (document, controller) = try editor()
        defer { document.close() }
        var settings = EditorSettings()
        settings.number = true
        controller.applySettings(settings)
        let layout = try #require(controller.textView.layoutManager)
        let container = try #require(controller.textView.textContainer)
        layout.ensureLayout(for: container)
        #expect(layout.extraLineFragmentTextContainer === container)
        #expect(layout.extraLineFragmentRect.height > 0)
        #expect(controller.textView.enclosingScrollView?.verticalRulerView is LineNumberRuler)
    }

    @Test func writingColumnReflowsOnResizeWithoutEditingText() throws {
        let (document, controller) = try editor()
        defer { document.close() }
        let view = controller.textView
        let window = try #require(controller.window)
        let container = try #require(view.textContainer)
        let layout = try #require(view.layoutManager)
        controller.applySettings(nil)
        let text = String(repeating: "Writing should be comfortable to read. ", count: 30)
        document.textStorage.mutableString.setString(text)
        document.updateChangeCount(.changeCleared)
        view.setSelectedRange(NSRange(location: 12, length: 5))

        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 600))
            window.contentView?.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)
        }
        resize(1400)
        let advance = ("0" as NSString).size(withAttributes: [.font: try #require(view.font)]).width
        let wideWidth = container.containerSize.width
        #expect(abs(wideWidth - 2 * container.lineFragmentPadding - 72 * advance) < 1)
        #expect(view.textContainerInset.width == 24)
        #expect(view.textContainerOrigin.x == 24)
        #expect(view.defaultParagraphStyle?.lineBreakMode == .byWordWrapping)
        var firstLine = NSRange()
        _ = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
        let firstCharacters = layout.characterRange(forGlyphRange: firstLine, actualGlyphRange: nil)
        #expect(firstCharacters.length < (text as NSString).length)
        #expect((text as NSString).substring(with: firstCharacters).hasSuffix(" "))

        resize(440)
        #expect(view.textContainerInset.width == 24)
        #expect(view.textContainerOrigin.x == 24)
        #expect(container.containerSize.width < wideWidth)
        #expect(view.enclosingScrollView?.hasHorizontalScroller == false)
        resize(1400)
        #expect(view.textContainerOrigin.x == 24)
        #expect(abs(container.containerSize.width - wideWidth) < 1)
        #expect(view.string == text)
        #expect(view.selectedRange() == NSRange(location: 12, length: 5))
        #expect(!document.isDocumentEdited)
    }

    @Test func writingColumnAdaptsToConfiguredFontAndUnwrappedMode() throws {
        let (document, controller) = try editor()
        defer { document.close() }
        let view = controller.textView
        controller.window?.setContentSize(NSSize(width: 1600, height: 600))
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        var settings = EditorSettings()
        settings.fontSize = 20
        settings.writingWidth = 60
        settings.number = true
        controller.applySettings(settings)
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        let container = try #require(view.textContainer)
        view.layoutManager?.ensureLayout(for: container)
        let advance = ("0" as NSString).size(withAttributes: [.font: try #require(view.font)]).width
        #expect(abs(container.containerSize.width - 2 * container.lineFragmentPadding - 60 * advance) < 1)

        settings.wrap = false
        controller.applySettings(settings)
        #expect(view.textContainerInset.width == 24)
        #expect(view.enclosingScrollView?.hasHorizontalScroller == true)
        controller.applySettings(nil)
        view.layoutManager?.ensureLayout(for: container)
        #expect(view.textContainerInset.width == 24)
        #expect(container.containerSize.width < 800)
        #expect(!document.isDocumentEdited)
    }
    @Test func parsedConfigurationUpdatesEveryOpenDocumentWithoutEditing() throws {
        let documents = TestApplication.documents
        let previousSettings = documents.currentSettings
        defer { documents.currentSettings = previousSettings }
        let (first, firstController) = try editor()
        let (second, secondController) = try editor()
        documents.addDocument(first)
        documents.addDocument(second)
        defer {
            for document in [first, second] {
                document.close()
                documents.removeDocument(document)
            }
        }
        for document in [first, second] {
            document.textStorage.mutableString.setString("Unchanged æøå 👩🏽‍💻")
            document.updateChangeCount(.changeCleared)
        }
        let parsed = try SkrivConfiguration.parse("""
        font-size = 22
        background = 123456
        foreground = abcdef
        line-numbers = both
        writing-width = 90
        tab-width = 4
        keybind = H=h
        """)
        documents.applySettings(parsed.editor)
        #expect(documents.currentSettings == parsed.editor, "Future documents use the same resolved settings.")
        for controller in [firstController, secondController] {
            #expect(controller.textView.font?.pointSize == 22)
            #expect(controller.textView.backgroundColor == EditorTheme.color(0x123456))
            #expect(controller.textView.textColor == EditorTheme.color(0xABCDEF))
            #expect(controller.textView.writingWidth == 90)
            #expect(controller.textView.tabWidth == 4)
            #expect(controller.textView.enclosingScrollView?.rulersVisible == true)
            #expect(controller.textView.normalKeyMappings == ["H": "h"])
        }
        for document in [first, second] {
            #expect(!document.isDocumentEdited)
            #expect(document.textStorage.string == "Unchanged æøå 👩🏽‍💻")
        }
    }

}

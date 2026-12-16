import AppKit

@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate, NSTextViewDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    private let savedFrameName: NSWindow.FrameAutosaveName
    private var isInFullScreen = false
    private var isAdjustingTabBar = false
    private(set) var isClosing = false
    let textView: VimTextView
    private let scrollView: NSScrollView
    private let modeLabel = NSTextField(labelWithString: "")
    private let tabShortcutLabel = NSTextField(labelWithString: "")
    private(set) var markdownHighlighter: MarkdownHighlighter?
    private weak var highlightingDocument: SkrivDocument?
    private var markdownHighlightingEnabled = true
    private var numberRuler: LineNumberRuler?
    private var editorBottom: NSLayoutConstraint?
    private var promptBottom: NSLayoutConstraint?
    private var promptBar: NSView?
    private var promptField: NSTextField?
    private var promptLabel: NSTextField?
    private enum Prompt {
        case search(forward: Bool, count: Int)
        case command
    }
    private var prompt: Prompt = .command
    private var closeAfterCommandSave: Bool?
    private var launchMeasurement: LaunchMetrics.Opening?
    var isOpeningComplete: Bool { launchMeasurement?.isFinished ?? true }

    @MainActor
    private struct TextPresentation {
        let font: NSFont
        let foreground: NSColor
        let style: NSParagraphStyle

        init(_ settings: EditorSettings) {
            font = EditorFont.resolve(settings.fontFamily, size: settings.fontSize)
                ?? .monospacedSystemFont(ofSize: settings.fontSize, weight: .regular)
            foreground = settings.foreground.map(EditorTheme.color) ?? EditorTheme.foreground
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = settings.wordWrap ? .byWordWrapping : .byCharWrapping
            paragraph.tabStops = []
            let advance = (" " as NSString).size(withAttributes: [.font: font]).width
            paragraph.defaultTabInterval = CGFloat(settings.tabWidth) * advance
            style = paragraph
        }

        var attributes: [NSAttributedString.Key: Any] {
            [.font: font, .foregroundColor: foreground, .paragraphStyle: style]
        }

        func apply(to storage: NSTextStorage) {
            guard storage.length > 0 else { return }
            // One attribute-only edit preserves characters and unrelated attributes.
            storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        }
    }

    init(document: SkrivDocument, settings: EditorSettings?,
         savedFrameName: NSWindow.FrameAutosaveName = "SkrivDocument") {
        self.savedFrameName = savedFrameName
        LaunchMetrics.shared.markStartupCheckpoint("controllerProperties")
        LaunchMetrics.shared.markPhase("beforeWindow")
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let frame = LaunchBenchmark.windowFrame ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 700)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let window = NSWindow(
            contentRect: NSWindow.contentRect(forFrameRect: frame, styleMask: style),
            styleMask: style,
            backing: .buffered,
            defer: true
        )
        window.minSize = NSSize(width: 400, height: 300)
        if !LaunchBenchmark.isRequested { window.setFrameUsingName(savedFrameName) }
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.tabbingIdentifier = "SkrivDocument"
        window.animationBehavior = .none
        window.backgroundColor = EditorTheme.background
        LaunchMetrics.shared.markPhase("window")

        scrollView = NSScrollView(frame: window.contentView!.bounds)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = EditorTheme.background

        // Style existing characters before attaching TextKit. The view and its
        // observers must see the document's real storage from the start.
        let configuration = settings ?? EditorSettings()
        let presentation = TextPresentation(configuration)
        presentation.apply(to: document.textStorage)
        let layout = EditorLayoutManager()
        layout.allowsNonContiguousLayout = true
        let container = NSTextContainer(containerSize: NSSize(width: scrollView.contentSize.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        document.textStorage.addLayoutManager(layout)
        textView = VimTextView(frame: scrollView.contentView.bounds, textContainer: container)
        layout.delegate = textView
        LaunchMetrics.shared.markPhase("textView")
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.textContainerInset = NSSize(width: 24, height: 24)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: scrollView.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.setAccessibilityLabel("Document")
        LaunchMetrics.shared.markPhase("editorConfiguration")

        // Installing the content view can already lay out a whole paragraph.
        // Use the final column here, then fit it to any ruler insets below.
        textView.setWritingLayout(width: configuration.writingWidth, wraps: configuration.wrap)
        scrollView.documentView = textView
        let content = NSView(frame: window.contentView!.bounds)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        modeLabel.translatesAutoresizingMaskIntoConstraints = false
        modeLabel.stringValue = textView.engine.mode.label
        modeLabel.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        modeLabel.textColor = .secondaryLabelColor
        modeLabel.setAccessibilityLabel("Editing mode")
        content.addSubview(scrollView)
        content.addSubview(modeLabel)
        let editorBottom = scrollView.bottomAnchor.constraint(equalTo: modeLabel.topAnchor, constant: -5)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            editorBottom,
            modeLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            modeLabel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
            modeLabel.heightAnchor.constraint(equalToConstant: 16),
        ])
        window.contentView = content
        LaunchMetrics.shared.markPhase("viewHierarchy")
        super.init(window: window)
        self.highlightingDocument = document
        self.editorBottom = editorBottom
        shouldCascadeWindows = false
        window.delegate = self
        tabShortcutLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        tabShortcutLabel.textColor = .secondaryLabelColor
        tabShortcutLabel.alignment = .right
        window.tab.accessoryView = tabShortcutLabel
        // Native drag reordering does not have a dedicated delegate callback.
        tabShortcutLabel.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(tabShortcutFrameDidChange(_:)),
                                               name: NSView.frameDidChangeNotification, object: tabShortcutLabel)
        textView.delegate = self
        window.initialFirstResponder = textView
        textView.onModeChange = { [weak self] mode in self?.modeLabel.stringValue = mode }
        textView.onSearchRequest = { [weak self] forward, count in self?.showPrompt(.search(forward: forward, count: count)) }
        textView.onCommandRequest = { [weak self] in self?.showPrompt(.command) }
        textView.onSearchResult = { [weak self] message in
            guard let self else { return }
            self.modeLabel.stringValue = self.textView.engine.mode.label + (message.isEmpty ? "" : " — " + message)
        }
        configureEditor(configuration, presentation: presentation)
        LaunchMetrics.shared.markPhase("settings")
    }

    // Explicit saving lets all document windows share one preference; AppKit's
    // automatic frame saving only accepts a name for one open window at a time.
    private func saveWindowFrame() {
        guard !LaunchBenchmark.isRequested, !isAdjustingTabBar,
              let window, window.isVisible, !isGroupInFullScreen,
              window.tabGroup?.selectedWindow == nil || window.tabGroup?.selectedWindow === window else { return }
        window.saveFrame(usingName: savedFrameName)
    }

    private var isGroupInFullScreen: Bool {
        guard let window else { return isInFullScreen }
        return isInFullScreen || (window.tabGroup?.windows ?? [window]).contains {
            $0.styleMask.contains(.fullScreen)
                || ($0.windowController as? DocumentWindowController)?.isInFullScreen == true
        }
    }

    func windowDidMove(_ notification: Notification) { saveWindowFrame() }
    func windowDidResize(_ notification: Notification) { saveWindowFrame() }
    func windowWillClose(_ notification: Notification) {
        saveWindowFrame()
        isClosing = true
        markdownHighlighter?.stop()
        let survivors = window?.tabGroup?.windows.filter { $0 !== window } ?? []
        // Wait until AppKit finishes removing the tab before updating the
        // surviving group's bar for its new document count.
        Task { @MainActor in
            for survivor in survivors where TabDestination.isOpen(survivor) {
                (survivor.windowController as? DocumentWindowController)?.updateTabBarVisibility()
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) { updateTabBarVisibility() }

    // Detaching a tab can change the group size without changing the key window.
    // Check after AppKit finishes updating the window, including native tab moves.
    func windowDidUpdate(_ notification: Notification) { updateTabBarVisibility() }

    func windowWillEnterFullScreen(_ notification: Notification) {
        saveWindowFrame()
        setGroupFullScreen(true)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        setGroupFullScreen(false)
        saveWindowFrame()
    }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) {
        setGroupFullScreen(false)
    }

    private func setGroupFullScreen(_ value: Bool) {
        isInFullScreen = value
        for member in window?.tabGroup?.windows ?? [] {
            (member.windowController as? DocumentWindowController)?.isInFullScreen = value
        }
    }

    private func updateTabBarVisibility() {
        guard !isClosing, !isAdjustingTabBar, let window,
              let group = window.tabGroup else { return }
        isAdjustingTabBar = true
        defer { isAdjustingTabBar = false }
        updateTabShortcutLabels()
        guard group.isTabBarVisible != (group.windows.count > 1) else { return }
        let frame = window.frame
        window.toggleTabBar(nil)
        if !isGroupInFullScreen { window.setFrame(frame, display: false) }
    }

    @objc private func tabShortcutFrameDidChange(_ notification: Notification) {
        updateTabShortcutLabels()
    }

    private func updateTabShortcutLabels() {
        guard !isClosing, let windows = window?.tabGroup?.windows else { return }
        for (index, member) in windows.enumerated() {
            guard let controller = member.windowController as? DocumentWindowController else { continue }
            let shortcut = windows.count > 1 && index < 9 ? "⌘\(index + 1)" : ""
            let label = controller.tabShortcutLabel
            guard label.stringValue != shortcut else { continue }
            label.stringValue = shortcut
            label.setAccessibilityLabel(shortcut.isEmpty ? "" : "Select tab \(index + 1), Command \(index + 1)")
            label.sizeToFit()
        }
    }

    override func newWindowForTab(_ sender: Any?) {
        (NSDocumentController.shared as? SkrivDocumentController)?.newTab(in: window)
    }

    @objc func nextTab(_ sender: Any?) { selectTab(offset: 1) }
    @objc func previousTab(_ sender: Any?) { selectTab(offset: -1) }

    @objc func selectNumberedTab(_ sender: NSMenuItem) {
        guard (1...9).contains(sender.tag), let group = window?.tabGroup,
              sender.tag <= group.windows.count,
              !group.windows.contains(where: { $0.attachedSheet != nil }) else { return }
        let target = group.windows[sender.tag - 1]
        group.selectedWindow = target
        target.makeKeyAndOrderFront(nil)
    }

    private func selectTab(offset: Int) {
        guard let window, let group = window.tabGroup, group.windows.count > 1,
              !group.windows.contains(where: { $0.attachedSheet != nil }),
              let index = group.windows.firstIndex(of: window) else { return }
        let target = group.windows[(index + offset + group.windows.count) % group.windows.count]
        group.selectedWindow = target
        target.makeKeyAndOrderFront(nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleWrapLines(_:)) {
            menuItem.state = textView.wrapsToWritingColumn ? .on : .off
            return window?.attachedSheet == nil
        }
        if menuItem.action == #selector(selectNumberedTab(_:)) {
            return (1...9).contains(menuItem.tag)
                && menuItem.tag <= (window?.tabGroup?.windows.count ?? 0)
                && !(window?.tabGroup?.windows.contains { $0.attachedSheet != nil } ?? false)
        }
        if menuItem.action == #selector(nextTab(_:)) || menuItem.action == #selector(previousTab(_:)) {
            return (window?.tabGroup?.windows.count ?? 0) > 1
                && !(window?.tabGroup?.windows.contains { $0.attachedSheet != nil } ?? false)
        }
        return true
    }

    private func showPrompt(_ prompt: Prompt) {
        guard let content = window?.contentView else { return }
        if promptBar == nil {
            let bar = NSView()
            let field = NSTextField()
            let direction = NSTextField(labelWithString: "/")
            field.isBordered = false
            field.isBezeled = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.usesSingleLineMode = true
            field.target = self
            field.action = #selector(submitPrompt(_:))
            field.delegate = self
            direction.setContentHuggingPriority(.required, for: .horizontal)
            direction.setContentCompressionResistancePriority(.required, for: .horizontal)
            for view in [direction, field] {
                view.translatesAutoresizingMaskIntoConstraints = false
                bar.addSubview(view)
            }
            bar.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
                bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
                bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
                bar.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
                direction.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
                direction.firstBaselineAnchor.constraint(equalTo: field.firstBaselineAnchor),
                field.leadingAnchor.constraint(equalTo: direction.trailingAnchor),
                field.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
                field.topAnchor.constraint(equalTo: bar.topAnchor, constant: 2),
                field.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -2),
            ])
            promptBottom = scrollView.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -4)
            promptBar = bar
            promptField = field
            promptLabel = direction
        }
        updatePromptAppearance()
        self.prompt = prompt
        switch prompt {
        case .search(let forward, _):
            promptLabel?.stringValue = forward ? "/" : "?"
            promptField?.setAccessibilityLabel("Vim literal search")
        case .command:
            promptLabel?.stringValue = ":"
            promptField?.setAccessibilityLabel("Vim command")
        }
        modeLabel.stringValue = textView.engine.mode.label
        promptField?.stringValue = ""
        promptBar?.isHidden = false
        modeLabel.isHidden = true
        editorBottom?.isActive = false
        promptBottom?.isActive = true
        window?.makeFirstResponder(promptField)
        updatePromptAppearance()
    }

    @objc private func submitPrompt(_ sender: Any?) {
        let input = promptField?.stringValue ?? ""
        closePrompt()
        switch prompt {
        case .search(let forward, let count):
            textView.submitSearch(input, forward: forward, count: count)
        case .command:
            executeCommand(input)
        }
    }

    private func closePrompt() {
        promptBottom?.isActive = false
        editorBottom?.isActive = true
        promptBar?.isHidden = true
        modeLabel.isHidden = false
        window?.makeFirstResponder(textView)
    }

    private func updatePromptAppearance() {
        for field in [promptField, promptLabel] {
            field?.font = textView.font
            field?.textColor = textView.textColor
        }
        // AppKit uses a shared text view while editing a text field.
        if let editor = promptField?.currentEditor() as? NSTextView {
            editor.backgroundColor = textView.backgroundColor
            editor.textColor = textView.textColor
            editor.insertionPointColor = textView.insertionPointColor
            editor.selectedTextAttributes = textView.selectedTextAttributes
            editor.font = textView.font
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.isContinuousSpellCheckingEnabled = false
        }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        updatePromptAppearance()
    }

    func executeCommand(_ input: String) {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        guard let command = ExCommand(input) else {
            showCommandResult("Unsupported command: :\(input)")
            return
        }
        guard let document = document as? NSDocument else { return }
        guard closeAfterCommandSave == nil, window?.attachedSheet == nil else {
            showCommandResult("Finish the current document operation first")
            return
        }
        switch command {
        case .help:
            NSApp.sendAction(#selector(AppDelegate.showKeyboardShortcuts(_:)), to: NSApp.delegate, from: self)
        case .quit(let force):
            guard force || !document.isDocumentEdited else {
                showCommandResult("Unsaved changes; use :w to save or :q! to discard")
                return
            }
            document.close()
        case .exit where !document.isDocumentEdited:
            document.close()
        case .write, .writeQuit, .exit:
            textView.breakUndoCoalescing()
            closeAfterCommandSave = command != .write
            document.save(withDelegate: self,
                          didSave: #selector(finishedCommandSave(_:didSave:contextInfo:)), contextInfo: nil)
        }
    }

    @objc private func finishedCommandSave(_ document: NSDocument, didSave: Bool,
                                          contextInfo: UnsafeMutableRawPointer?) {
        guard let shouldClose = closeAfterCommandSave else { return }
        closeAfterCommandSave = nil
        guard didSave else {
            showCommandResult("Save cancelled or failed; document remains open")
            return
        }
        // A save can complete asynchronously; never discard edits made during it.
        if shouldClose && !document.isDocumentEdited {
            document.close()
        } else {
            showCommandResult(document.isDocumentEdited ? "Unsaved changes remain" : "Saved")
        }
    }

    private func showCommandResult(_ message: String) {
        modeLabel.stringValue = textView.engine.mode.label + " — " + message
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            closePrompt()
            return true
        }
        return false
    }

    required init?(coder: NSCoder) {
        fatalError("Skriv creates windows programmatically.")
    }

    override func showWindow(_ sender: Any?) {
        // A new tab may join after its siblings received willEnterFullScreen.
        // Retain that protection even if AppKit removes it from the group before
        // delivering windowWillClose.
        isInFullScreen = isGroupInFullScreen
        // Suppress the system's automatic grouping only while ordering the window
        // front. Afterwards native tab UI is enabled, with the bar shown only
        // when this window contains multiple documents.
        window?.tabbingMode = .disallowed
        if let window { window.tabGroup?.selectedWindow = window }
        super.showWindow(sender)
        window?.tabbingMode = .automatic
        updateTabBarVisibility()
        window?.makeFirstResponder(textView)
        LaunchMetrics.shared.markPhase("showAndFocus")
        LaunchMetrics.shared.markInputReady()
        window?.displayIfNeeded()
        if let window {
            launchMeasurement = LaunchMetrics.shared.markDisplaySubmitted(window: window, editor: textView)
            launchMeasurement?.markInterfaceComplete()
        }
    }

    func updateMarkdownHighlighting() {
        guard !isClosing, let layout = textView.layoutManager else { return }
        let url = highlightingDocument?.fileURL
        let eligible = markdownHighlightingEnabled && ["md", "markdown"].contains(url?.pathExtension.lowercased() ?? "")
        if eligible && markdownHighlighter == nil { markdownHighlighter = MarkdownHighlighter(layout: layout) }
        markdownHighlighter?.configure(enabled: markdownHighlightingEnabled, fileURL: url)
    }

    @objc func toggleWrapLines(_ sender: Any?) {
        applyWrapping(!textView.wrapsToWritingColumn, writingWidth: textView.writingWidth)
        textView.scrollRangeToVisible(NSRange(location: textView.activeLineOffset, length: 0))
    }

    private func applyWrapping(_ enabled: Bool, writingWidth: Int) {
        scrollView.hasHorizontalScroller = !enabled
        textView.isHorizontallyResizable = !enabled
        textView.autoresizingMask = enabled ? [.width] : []
        textView.setWritingLayout(width: writingWidth, wraps: enabled)
        textView.needsDisplay = true
        numberRuler?.needsDisplay = true
    }

    func applySettings(_ configuration: EditorSettings?) {
        let settings = configuration ?? EditorSettings()
        let presentation = TextPresentation(settings)
        if let storage = textView.textStorage { presentation.apply(to: storage) }
        configureEditor(settings, presentation: presentation)
    }

    private func configureEditor(_ settings: EditorSettings, presentation: TextPresentation) {
        markdownHighlightingEnabled = settings.markdownHighlighting
        let background = settings.background.map(EditorTheme.color) ?? EditorTheme.background
        window?.backgroundColor = background
        scrollView.backgroundColor = background
        textView.backgroundColor = background
        textView.insertionPointColor = settings.cursorColor.map(EditorTheme.color) ?? EditorTheme.cursor
        textView.selectedTextAttributes = [
            .backgroundColor: settings.selectionBackground.map(EditorTheme.color) ?? EditorTheme.selectionBackground,
            .foregroundColor: settings.selectionForeground.map(EditorTheme.color) ?? presentation.foreground,
        ]
        textView.defaultParagraphStyle = presentation.style
        textView.typingAttributes.merge(presentation.attributes) { _, new in new }
        textView.normalKeyMappings = settings.normalKeyMappings
        textView.expandTab = settings.expandTabs
        textView.tabWidth = settings.tabWidth
        textView.shiftWidth = settings.indentWidth == 0 ? settings.tabWidth : settings.indentWidth
        let showNumbers = settings.number || settings.relativeNumber
        if showNumbers, numberRuler == nil {
            numberRuler = LineNumberRuler(scrollView: scrollView, editor: textView)
            scrollView.verticalRulerView = numberRuler
        }
        numberRuler?.relative = settings.relativeNumber
        numberRuler?.absolute = settings.number
        numberRuler?.numberColor = settings.lineNumberForeground.map(EditorTheme.color) ?? .secondaryLabelColor
        numberRuler?.editorBackground = settings.lineNumberBackground.map(EditorTheme.color) ?? background
        scrollView.hasVerticalRuler = showNumbers
        scrollView.rulersVisible = showNumbers
        applyWrapping(settings.wrap, writingWidth: settings.writingWidth)
        updatePromptAppearance()
        updateMarkdownHighlighting()
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        (document as? NSDocument)?.undoManager
    }

    @objc func discardChanges(_ sender: Any?) {
        guard let document = document as? NSDocument, let window else { return }
        guard document.isDocumentEdited else {
            document.close()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Discard changes to this document?"
        alert.informativeText = "Unsaved text will be lost. Any previously saved file will remain."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn {
                document.close()
            }
        }
    }
}

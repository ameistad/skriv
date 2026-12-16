import AppKit

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // Construct this before anyone requests NSDocumentController.shared.
    private let documents = SkrivDocumentController()
    private let configuration = ConfigurationController()
    private var startupConfigurationError: Error?
    private(set) var shortcuts: ShortcutsWindowController?

    public func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchMetrics.shared.markStartupCheckpoint("launchDispatch")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        do { try loadConfiguration() }
        catch {
            startupConfigurationError = error
        }
        LaunchMetrics.shared.markStartupCheckpoint("configuration")
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchMetrics.shared.markStartupCheckpoint("finishLaunching")
        NSApp.mainMenu = makeMenu()
        LaunchMetrics.shared.markStartupCheckpoint("menu")
        if documents.documents.isEmpty {
            documents.openInitialDocument()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let error = startupConfigurationError {
            showConfigurationError(error, keepingDefaults: true)
        }
        LaunchBenchmark.startIfRequested { [weak self] in self?.newDocument() }
    }

    public func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        false
    }

    public func application(_ sender: NSApplication, openFiles filenames: [String]) {
        documents.openDocuments(at: filenames.map { URL(fileURLWithPath: $0) }) { success in
            sender.reply(toOpenOrPrint: success ? .success : .failure)
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The launch driver closes its last document between warm invocations
        // and explicitly terminates after recording the final memory sample.
        !LaunchBenchmark.isRequested
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            newDocument()
        }
        return true
    }

    private func newDocument() {
        LaunchMetrics.shared.begin(.warmInvocation)
        NSApp.activate(ignoringOtherApps: true)
        documents.openInitialDocument()
    }

    private func loadConfiguration() throws {
        try configuration.reload()
        documents.applySettings(configuration.current.editor)
        shortcuts?.updateMappings(configuration.current.editor.normalKeyMappings)
    }

    @objc func showKeyboardShortcuts(_ sender: Any?) {
        if shortcuts == nil {
            shortcuts = ShortcutsWindowController(mappings: configuration.current.editor.normalKeyMappings)
        }
        shortcuts?.showWindow(sender)
    }

    @objc private func openConfiguration(_ sender: Any?) {
        do {
            try configuration.createIfMissing()
            try documents.openConfiguration(at: configuration.url)
        } catch { NSAlert(error: error).runModal() }
    }

    @objc private func reloadConfiguration(_ sender: Any?) {
        do { try loadConfiguration() }
        catch { showConfigurationError(error) }
    }

    @objc private func showAbout(_ sender: Any?) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(string: "View on GitHub", attributes: [
            .link: URL(string: "https://github.com/ameistad/skriv")!,
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .paragraphStyle: paragraph,
        ])
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private func showConfigurationError(_ error: Error, keepingDefaults: Bool = false) {
        let alert = NSAlert()
        alert.messageText = "Could Not Load Configuration"
        alert.informativeText = "\(configuration.url.path)\n\n\(error.localizedDescription)\n\n"
            + (keepingDefaults ? "Using built-in settings." : "The last working configuration is still active.")
            + " Save your changes, then choose Skriv → Reload Configuration."
        alert.runModal()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let appMenu = submenu("Skriv", in: menu)
        appMenu.addItem(withTitle: "About Skriv", action: #selector(showAbout(_:)), keyEquivalent: "").target = self
        appMenu.addItem(withTitle: "Open Configuration…", action: #selector(openConfiguration(_:)), keyEquivalent: ",").target = self
        let reload = appMenu.addItem(withTitle: "Reload Configuration", action: #selector(reloadConfiguration(_:)), keyEquivalent: ",")
        reload.keyEquivalentModifierMask = [.command, .shift]
        reload.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Skriv", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Skriv", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = submenu("File", in: menu)
        file.addItem(withTitle: "New Document", action: #selector(NSDocumentController.newDocument(_:)), keyEquivalent: "n")
        file.addItem(withTitle: "New Tab", action: #selector(SkrivDocumentController.newWindowForTab(_:)), keyEquivalent: "t").target = documents
        let newWindow = file.addItem(withTitle: "New Window", action: #selector(SkrivDocumentController.newWindow(_:)), keyEquivalent: "n")
        newWindow.keyEquivalentModifierMask = [.command, .shift]
        newWindow.target = documents
        file.addItem(withTitle: "Open…", action: #selector(NSDocumentController.openDocument(_:)), keyEquivalent: "o")
        file.addItem(.separator())
        file.addItem(withTitle: "Save…", action: #selector(NSDocument.save(_:)), keyEquivalent: "s")
        let saveAs = file.addItem(withTitle: "Save As…", action: #selector(NSDocument.saveAs(_:)), keyEquivalent: "s")
        saveAs.keyEquivalentModifierMask = [.command, .shift]
        file.addItem(.separator())
        file.addItem(withTitle: "Close Tab", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Discard Changes…", action: #selector(DocumentWindowController.discardChanges(_:)), keyEquivalent: "")

        let edit = submenu("Edit", in: menu)
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Shift Right", action: #selector(VimTextView.shiftRight(_:)), keyEquivalent: "]")
        edit.addItem(withTitle: "Shift Left", action: #selector(VimTextView.shiftLeft(_:)), keyEquivalent: "[")
        edit.addItem(withTitle: "Join Lines", action: #selector(VimTextView.joinLines(_:)), keyEquivalent: "j")
        edit.addItem(.separator())
        let find = submenu("Find", in: edit)
        for (title, action, key, shift) in [
            ("Find…", NSTextFinder.Action.showFindInterface, "f", false),
            ("Find Next", .nextMatch, "g", false),
            ("Find Previous", .previousMatch, "g", true),
            ("Use Selection for Find", .setSearchString, "e", false),
            ("Find and Replace…", .showReplaceInterface, "f", true),
        ] {
            let item = find.addItem(withTitle: title, action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: key)
            item.tag = action.rawValue
            item.keyEquivalentModifierMask = shift ? [.command, .shift] : [.command]
        }

        let view = submenu("View", in: menu)
        let wrap = view.addItem(withTitle: "Wrap Lines", action: #selector(DocumentWindowController.toggleWrapLines(_:)),
                               keyEquivalent: "l")
        wrap.keyEquivalentModifierMask = [.command, .option]

        let window = submenu("Window", in: menu)
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        window.addItem(.separator())
        let nextTab = window.addItem(withTitle: "Next Tab", action: #selector(DocumentWindowController.nextTab(_:)), keyEquivalent: "\t")
        nextTab.keyEquivalentModifierMask = [.control]
        let previousTab = window.addItem(withTitle: "Previous Tab", action: #selector(DocumentWindowController.previousTab(_:)), keyEquivalent: "\t")
        previousTab.keyEquivalentModifierMask = [.control, .shift]
        for number in 1...9 {
            let item = window.addItem(withTitle: "Select Tab \(number)",
                                      action: #selector(DocumentWindowController.selectNumberedTab(_:)),
                                      keyEquivalent: String(number))
            item.keyEquivalentModifierMask = [.command]
            item.tag = number
        }
        window.addItem(.separator())
        window.addItem(withTitle: "Move Tab to New Window", action: #selector(NSWindow.moveTabToNewWindow(_:)), keyEquivalent: "")
        window.addItem(withTitle: "Merge All Windows", action: #selector(NSWindow.mergeAllWindows(_:)), keyEquivalent: "")
        window.delegate = self
        NSApp.windowsMenu = window
        let help = submenu("Help", in: menu)
        let shortcuts = help.addItem(withTitle: "Keyboard Shortcuts", action: #selector(showKeyboardShortcuts(_:)),
                                     keyEquivalent: "/")
        // Keep the literal slash even on layouts where typing it requires Shift.
        shortcuts.allowsAutomaticKeyEquivalentLocalization = false
        shortcuts.target = self
        NSApp.helpMenu = help
        return menu
    }

    private func submenu(_ title: String, in menu: NSMenu) -> NSMenu {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        menu.addItem(item)
        return submenu
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        // AppKit inserts these automatically when tabbing is enabled. Keep our
        // navigation shortcuts and automatic bar visibility, without duplicate items.
        let automaticActions = [#selector(NSWindow.toggleTabBar(_:)),
                                #selector(NSWindow.selectNextTab(_:)),
                                #selector(NSWindow.selectPreviousTab(_:))]
        for item in menu.items where item.action.map(automaticActions.contains) == true {
            menu.removeItem(item)
        }
    }
}

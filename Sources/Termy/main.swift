import AppKit
import Carbon.HIToolbox

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var window: NSWindow!
    var workspace: Workspace!
    private var secureInput = false
    private var secureInputActive = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { workspace = try Workspace(Store(file: Store.location)) }
        catch {
            report(error)
            NSApp.terminate(nil)
            return
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let area = NSScreen.main!.visibleFrame
        let rect = NSRect(x: 0, y: 0, width: min(1440, area.width - 40), height: min(796, area.height - 36))
        window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Termy"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 880, height: 590)
        window.backgroundColor = .canvas
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = workspace
        window.center()
        window.setFrameAutosaveName("Termy")
        let menu = NSMenu()
        func section(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            menu.addItem(item)
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            return submenu
        }
        let appMenu = section("Termy")
        appMenu.addItem(withTitle: "About Termy", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Check for Updates…", action: #selector(Workspace.checkForUpdates), keyEquivalent: "").target = workspace
        appMenu.addItem(withTitle: "Settings…", action: #selector(Workspace.settings), keyEquivalent: ",").target = workspace
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Termy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let fileMenu = section("File")
        for (title, action, key) in [
            ("New Host", #selector(Workspace.newHost), "n"),
            ("Save Host", #selector(Workspace.saveHost), "s"),
            ("New Tab", #selector(Workspace.newTab), "t"),
            ("Quick Connect", #selector(Workspace.newTab), "k"),
            ("Jump to Tab", #selector(Workspace.jumpToTab), "j"),
            ("Toggle AI Chat", #selector(Workspace.toggleChat), "i"),
            ("Split Right", #selector(Workspace.splitRight), "d"),
            ("Split Down", #selector(Workspace.splitDown), "D"),
            ("Reconnect", #selector(Workspace.reconnect), "r"),
            ("Close Tab", #selector(Workspace.closeTab), "w")
        ] {
            fileMenu.addItem(withTitle: title, action: action, keyEquivalent: key).target = workspace
        }
        let edit = section("Edit")
        for (title, key) in [("Undo", "z"), ("Cut", "x"), ("Copy", "c"), ("Paste", "v"), ("Select All", "a")] {
            let action = title == "Select All" ? "selectAll:" : title.lowercased() + ":"
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        edit.addItem(.separator())
        for (title, action, key, tag) in [("Find", #selector(Workspace.find), "f", 1), ("Find Next", #selector(Workspace.findNext), "g", 2),
                                          ("Find Previous", #selector(Workspace.findNext), "G", 3)] {
            let item = edit.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.target = workspace
            item.tag = tag
        }
        edit.addItem(.separator())
        edit.addItem(withTitle: "Secure Keyboard Entry", action: #selector(toggleSecureInput), keyEquivalent: "").target = self
        let terminal = section("Terminal")
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        for (title, action, key, modifiers) in [
            ("Next Pane", #selector(Workspace.nextPane), "]", NSEvent.ModifierFlags.command),
            ("Previous Pane", #selector(Workspace.previousPane), "[", .command),
            ("Zoom Pane", #selector(Workspace.zoomPane), "\r", [.command, .shift]),
            ("Previous Prompt", #selector(Workspace.previousPrompt), up, .command),
            ("Next Prompt", #selector(Workspace.nextPrompt), down, .command),
            ("Select Last Command Output", #selector(Workspace.selectOutput), "A", [.command, .shift])
        ] {
            let item = terminal.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = workspace
        }
        NSApp.mainMenu = menu
        workspace.dropdown.register()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async { self.workspace.updater.reauthorize() }
    }

    @objc func toggleSecureInput(_ sender: NSMenuItem) {
        secureInput.toggle()
        sender.state = secureInput ? .on : .off
        updateSecureInput(active: true)
    }

    private func updateSecureInput(active: Bool) {
        let wanted = secureInput && active
        guard wanted != secureInputActive else { return }
        secureInputActive = wanted
        if wanted { EnableSecureEventInput() } else { DisableSecureEventInput() }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        updateSecureInput(active: true)
        workspace?.clearAttention()
        workspace?.reload()
        workspace?.updater.poll()
    }

    func applicationDidResignActive(_ notification: Notification) {
        workspace?.inspector?.hidePassword()
        updateSecureInput(active: false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace?.updater.finish()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let workspace else { return .terminateNow }
        guard workspace.canDiscard() else { return .terminateCancel }
        if (workspace.sessions + [workspace.dropdown.session].compactMap { $0 }).contains(where: { !$0.ended }) && !confirm("Quit Termy?", "This closes all active terminal sessions.", "Quit") {
            return .terminateCancel
        }
        window.orderOut(nil)
        Session.closeAll(workspace.sessions + [workspace.dropdown.session].compactMap { $0 })
        return .terminateNow
    }
}

struct Change: Decodable {
    let original: Host?
    let host: Host
    let password: String
    let delete: Bool
}

func command(_ args: [String]) throws {
    var store = try Store(file: Store.location)
    if args == ["--write-host"] {
        let change = try JSONDecoder().decode(Change.self, from: FileHandle.standardInput.readDataToEndOfFile())
        guard change.original == store.hosts.first(where: { $0.id == change.host.id }) else {
            throw Issue("The host changed. Retry with its current details.")
        }
        try store.update(change.host, password: change.password, delete: change.delete)
    } else if (2...3).contains(args.count), args[0] == "--ssh", let host = store.hosts.first(where: { $0.id == UUID(uuidString: args[1]) }) {
        try host.validate()
        if let secret = host.secret {
            do { _ = try PasswordStore.local.read(secret, endpoint: host.endpoint) }
            catch { throw Issue("\(error.localizedDescription) To replace it, run in a terminal: termy edit \(host.id.uuidString) --password") }
        }
        let arguments = args.count == 3 ? host.arguments(running: args[2]) : host.arguments
        for (key, value) in host.askpassEnvironment { setenv(key, value, 1) }
        var argv = (["/usr/bin/ssh"] + arguments).map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let result = posix_spawn(&pid, "/usr/bin/ssh", nil, nil, &argv, environ)
        guard result == 0 else { throw Issue(String(cString: strerror(result))) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { throw Issue(String(cString: strerror(errno))) }
        }
        exit(status & 127 == 0 ? status >> 8 : 128 + (status & 127))
    } else {
        throw Issue("Unknown command or host.")
    }
}

umask(0o077)
if let id = ProcessInfo.processInfo.environment["TERMY_SECRET_ID"], CommandLine.arguments.count == 2 {
    do { try askpass(id, prompt: CommandLine.arguments[1]) }
    catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
} else if CommandLine.arguments.dropFirst() == ["--version"] {
    print("Termy " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"))
} else if ["--write-host", "--ssh"].contains(CommandLine.arguments.dropFirst().first ?? "") {
    do { try command(Array(CommandLine.arguments.dropFirst())) }
    catch { fputs("termy: " + error.localizedDescription + "\n", stderr); exit(CommandLine.arguments.count == 4 ? 255 : 1) }
} else {
    let app = NSApplication.shared
    let delegate = App()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}

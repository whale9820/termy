import AppKit

final class Workspace: Surface, NSTextFieldDelegate {
    private var store: Store {
        didSet { hosts = store.orderedHosts }
    }
    private(set) var hosts: [Host]
    let top = Surface(.panel)
    let dashboard = Surface(.canvas)
    let sidebar = Surface(.panel)
    let nav = Surface()
    let toolbar = Surface(.panel)
    let grid = HostGrid()
    let searchBox = Surface(.field, 10)
    let search = input("Find a host, address or tag…")
    var inspector: Inspector?
    var selected: UUID?
    var filter: String?
    var list = false
    var sessions: [Session] = []
    var current: Session?
    private var chatOpen = !UserDefaults.standard.bool(forKey: "chatCollapsed")
    let connection = ConnectionOverlay()
    let terminalCard: Surface = {
        let card = Surface(.terminal, 12)
        card.outline(.line)
        return card
    }()
    var connectionAnimation = 0
    weak var connectionSession: Session?
    var launcher: Launcher?
    var recent: [Destination] = []
    let updater = Updater()
    lazy var cards = scrolling(grid)
    lazy var categories = scrolling(nav)
    lazy var quick = Button("Connect", bg: NSColor(0x323549)) { [weak self] in self?.quickConnect() }
    lazy var newButton = Button("New host", icon: "plus", bg: .field) { [weak self] in self?.newHost() }
    lazy var toggle: Button = Button(icon: "square.grid.2x2.fill", hint: "Switch grid or list") { [weak self] in
        guard let self else { return }
        list.toggle()
        toggle.glyph?.image = NSImage(systemSymbolName: list ? "list.bullet" : "square.grid.2x2.fill", accessibilityDescription: nil)
        renderGrid()
        grid.arrive(y: -6)
    }

    init(_ store: Store) {
        self.store = store
        hosts = store.orderedHosts
        super.init(.line)
        addSubview(top)
        addSubview(dashboard)
        dashboard.addSubview(sidebar)
        sidebar.addSubview(categories)
        dashboard.addSubview(toolbar)
        toolbar.addSubview(searchBox)
        searchBox.addSubview(search)
        searchBox.addSubview(quick)
        search.delegate = self
        search.target = self
        search.action = #selector(quickConnect)
        toolbar.addSubview(newButton)
        toolbar.addSubview(toggle)
        dashboard.addSubview(cards)
        grid.changed = { [weak self] in
            guard let self, grid.marked.count == 1, let host = hosts.first(where: { self.grid.marked.contains($0.id) }) else { return }
            choose(host)
        }
        grid.remove = { [weak self] in self?.confirmDelete(self?.markedHosts ?? []) }
        grid.open = { [weak self] in
            guard let self, markedHosts.count == 1 else { return }
            connect(markedHosts[0])
        }
        grid.cancel = { [weak self] in
            guard let self else { return }
            if grid.marked.count > 1 { markSelected() } else { inspector?.close?() }
        }
        connection.retryAction = { [weak self] in self?.reconnect() }
        connection.hostsAction = { [weak self] in
            self?.show(nil)
        }
        connection.isHidden = true
        updater.changed = { [weak self] in self?.refresh() }
        edit(hosts.first)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let scale = CGFloat(Preferences.zoom) / 100
        setBoundsSize(NSSize(width: newSize.width / scale, height: newSize.height / scale))
        if newSize.width > 0 { refresh() }
    }

    private var updateButton: Button?
    private let agentText = label("The agent is working in this terminal. Stop it to type.", 15, .medium)
    private let agentIcon = symbol("sparkles", 15, NSColor(0x70beff))
    private lazy var agentStop = Button("Stop", icon: "stop.fill", bg: .field, radius: 7) { [weak self] in self?.current?.chat?.cancel() }
    private lazy var agentBar: Surface = {
        let bar = Surface(.panel, 12)
        bar.outline(.blueAccent)
        bar.addSubview(agentIcon)
        bar.addSubview(agentText)
        bar.addSubview(agentStop)
        return bar
    }()

    private var chatWidth: CGFloat {
        chatOpen ? min(400, max(314, floor(bounds.width * 0.26))) + 8 : 0
    }

    private var cardFrame: NSRect {
        NSRect(x: 8, y: 58, width: bounds.width - 16 - chatWidth, height: bounds.height - 66)
    }

    var terminalFrame: NSRect { cardFrame.insetBy(dx: 14, dy: 12) }

    func refresh() {
        guard bounds.width > 0 else { return }
        let w = bounds.width
        let h = bounds.height - 51
        agentBar.removeFromSuperview()
        put(top, 0, 0, w, 50)
        renderTabs()
        if let launcher {
            put(launcher, 0, 51, w, h)
            launcher.render()
            return
        }
        if let current {
            var frame = cardFrame
            if chatOpen && current.chat?.drivingTerminal == true {
                frame.size.height -= 72
                put(agentBar, frame.minX, frame.maxY + 8, frame.width, 64)
                agentText.stringValue = "The agent is working in this terminal. Stop it to type."
                if ceil(agentText.attributedStringValue.size().width) + 10 > frame.width - 170 { agentText.stringValue = "Agent working. Stop to type." }
                let text = min(ceil(agentText.attributedStringValue.size().width) + 10, frame.width - 170)
                let start = max(12, floor((frame.width - (24 + text + 18 + 92)) / 2))
                agentBar.put(agentIcon, start, 0, 22, 64)
                agentBar.put(agentText, start + 30, 21, text, 22)
                agentBar.put(agentStop, start + 30 + text + 18, 16, 92, 32)
            }
            terminalCard.frame = frame
            current.terminal.frame = frame.insetBy(dx: 14, dy: 12)
            if chatOpen {
                if current.chat == nil {
                    current.chat = ChatPanel(current) { [weak self] in self?.openSettings(chat: true) }
                }
                if let chat = current.chat {
                    put(chat, w - chatWidth, 58, chatWidth - 8, h - 15)
                }
            }
            if connection.superview != nil { connection.frame = frame }
            return
        }
        let left: CGFloat = w < 1080 ? 152 : 184
        let width = w - left - 1 - (inspector == nil ? 0 : 341)
        put(dashboard, 0, 51, w, h)
        dashboard.put(sidebar, 0, 0, left, h)
        updateButton?.removeFromSuperview()
        updateButton = updater.release.map { release in
            sidebar.put(Button(updater.busy ? "Updating…" : "Update \(release.version)", icon: "arrow.down.circle.fill", bg: .blueAccent, radius: 7,
                               hint: "Update Termy to \(release.version)") { [weak self] in self?.updater.install() }, 10, h - 44, left - 20, 34)
        }
        sidebar.put(categories, 0, 0, left, h - (updateButton == nil ? 0 : 54))
        dashboard.put(toolbar, left + 1, 0, width, 101)
        toolbar.put(searchBox, 8, 8, width - 16, 36)
        searchBox.put(search, 10, 9, width - 119, 20)
        searchBox.put(quick, width - 100, 6, 76, 24)
        toolbar.put(newButton, 12, 63, 113, 30)
        toolbar.put(toggle, width - 48, 63, 34, 30)
        dashboard.put(cards, left + 1, 101, width, h - 101)
        if let inspector { dashboard.put(inspector, w - 340, 0, 340, h) }
        renderNav()
        renderGrid()
    }

    func renderTabs() {
        top.subviews = []
        let waiting = sessions.filter(\.attention).count
        NSApp.dockTile.badgeLabel = waiting == 0 ? nil : String(waiting)
        top.put(Button("Hosts", icon: "server.rack", bg: current == nil && launcher == nil ? .field : .line) { [weak self] in self?.show(nil) }, 83, 10, 108, 30)
        let terminal = current != nil && launcher == nil
        let available = max(0, bounds.width - 271 - (launcher == nil ? 0 : 245) - (terminal ? 44 : 0))
        let size = min(172, floor(available / CGFloat(max(1, sessions.count))))
        let visible = min(sessions.count, Int(available / max(102, size)))
        let start = max(0, (sessions.firstIndex { $0 === current } ?? 0) - visible + 1)
        var x: CGFloat = 197
        for session in sessions.dropFirst(start).prefix(visible) {
            let width = max(102, size) - 5
            let tab = top.put(Button(bg: session === current && launcher == nil ? .field : .line,
                                     hint: session.destination.name + (session.attention ? ", needs attention" : "")) { [weak self] in
                self?.show(session)
            }, x, 10, width, 30)
            tab.put(symbol(session.ended ? "xmark.circle" : "terminal.fill", 12, session.ended ? .secondary : .ink), 8, 0, 18, 30)
            if session.attention { tab.put(Surface(.systemRed, 4), 21, 5, 8, 8) }
            tab.put(label(session.destination.name, 13, .medium), 31, 6, width - 58, 18)
            top.put(Button(icon: "xmark", color: .secondary, hint: "Close \(session.destination.name)") { [weak self] in
                self?.closeSession(session)
            }, x + width - 26, 12, 24, 26)
            x += width + 5
        }
        if visible < sessions.count {
            let hidden = sessions.prefix(start) + sessions.dropFirst(start + visible)
            let attention = hidden.contains(where: \.attention)
            let more = top.put(Button(icon: "chevron.down", hint: attention ? "All sessions, needs attention" : "All sessions") { [weak self] in
                self?.sessionMenu()
            }, x, 10, 32, 30)
            if attention { more.put(Surface(.systemRed, 4), 22, 4, 8, 8) }
            x += 34
        }
        if launcher != nil {
            let tab = top.put(Surface(.field, 10), x, 10, 240, 30)
            tab.put(Button(icon: "xmark", hint: "Close New Tab") { [weak self] in self?.closeTab() }, 3, 2, 26, 26)
            tab.put(label("New Tab"), 31, 5, 190, 20)
            x += 245
        }
        top.put(Button(icon: "plus", color: .secondary, hint: "New Tab (⌘T)") { [weak self] in self?.newTab() }, x, 10, 32, 30)
        if terminal {
            top.put(Button(icon: "sidebar.right", bg: chatOpen ? .field : .clear,
                           hint: "Toggle AI Chat (⌘I)") { [weak self] in self?.toggleChat() }, bounds.width - 46, 10, 36, 30)
        }
    }

    @objc func checkForUpdates() { updater.check(quiet: false) }

    @objc func settings() { openSettings(chat: false) }

    func openSettings(chat: Bool) {
        guard let window else { return }
        inspector?.hidePassword()
        ChatSettingsView.present(in: window, chat: chat) { [weak self] chatSaved in
            guard let self else { return }
            setFrameSize(frame.size)
            for session in sessions {
                if chatSaved { session.chat?.settingsChanged() } else { session.chat?.sessionChanged() }
            }
            if launcher == nil && chatOpen { current?.chat?.focus() }
        }
    }

    @objc func toggleChat() {
        guard launcher == nil, let current else { return }
        chatOpen.toggle()
        UserDefaults.standard.set(!chatOpen, forKey: "chatCollapsed")
        if !chatOpen {
            current.chat?.removeFromSuperview()
            window?.makeFirstResponder(current.terminal)
        }
        refresh()
        if chatOpen {
            current.chat?.arrive(x: 24)
            current.chat?.focus()
        }
    }

    func sessionMenu() {
        let menu = NSMenu()
        for (index, session) in sessions.enumerated() {
            let item = menu.addItem(withTitle: session.destination.name, action: #selector(selectTab), keyEquivalent: "")
            item.target = self
            item.tag = index
            if session.attention { item.badge = NSMenuItemBadge(string: "●") }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 80, y: 42), in: top)
    }

    @objc func selectTab(_ item: NSMenuItem) { show(sessions[item.tag]) }

    private var allTags: [String] {
        Set(store.hosts.flatMap(\.tags)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func renderNav() {
        nav.subviews = []
        let width = sidebar.bounds.width
        let groups = allTags
        if let filter, !groups.contains(filter) { self.filter = nil }
        nav.frame.size = NSSize(width: width, height: max(100, 94 + CGFloat(groups.count) * 41))
        nav.put(Button("Hosts", icon: "server.rack", bg: filter == nil ? .field : .clear, inset: 10) { [weak self] in
            self?.filterBy(nil)
        }, 10, 10, width - 20, 36)
        if !groups.isEmpty {
            nav.put(label("Tags", 13, .semibold, .secondary), 20, 66, width - 30, 18)
        }
        for (i, tag) in groups.enumerated() {
            nav.put(Button(tag, icon: "tag.fill", bg: filter == tag ? .field : .clear, inset: 10) { [weak self] in
                self?.filterBy(tag)
            }, 10, 94 + CGFloat(i) * 41, width - 20, 36)
        }
    }

    func filterBy(_ tag: String?) {
        filter = tag
        search.stringValue = ""
        markSelected()
        grid.scroll(.zero)
        renderNav()
        renderGrid()
        grid.arrive(y: -6)
    }

    var results: [Host] {
        hosts.filter { host in
            (filter.map { host.tags.contains($0) } ?? true) && host.matches(search.stringValue)
        }
    }

    var markedHosts: [Host] { results.filter { grid.marked.contains($0.id) } }

    private func markSelected() { grid.marked = selected.map { [$0] } ?? [] }

    private func choose(_ host: Host) {
        if selected != host.id && canDiscard() { edit(host) }
        markSelected()
        window?.makeFirstResponder(grid)
    }

    func controlTextDidChange(_ obj: Notification) {
        grid.scroll(.zero)
        markSelected()
        renderGrid()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(cancelOperation(_:)) else { return false }
        search.stringValue = ""
        markSelected()
        renderGrid()
        window?.makeFirstResponder(grid)
        return true
    }

    func renderGrid() {
        let hosts = results
        quick.isEnabled = !hosts.isEmpty && (!search.stringValue.trimmed.isEmpty || hosts.contains { $0.id == selected })
        quick.alphaValue = quick.isEnabled ? 1 : 0.38
        grid.subviews = []
        grid.cards = [:]
        let width = cards.bounds.width
        let margin: CGFloat = width >= 600 ? 30 : 16
        let columns = list ? 1 : max(1, Int((width - 2 * margin + 10) / 256))
        let cell = floor((width - 2 * margin + 10) / CGFloat(columns)) - 10
        let rows = (hosts.count + columns - 1) / columns
        grid.frame.size = NSSize(width: width, height: max(cards.bounds.height, 68 + CGFloat(rows) * 73))
        grid.put(label(filter ?? "Hosts", 14, .semibold), margin, 19, width - 2 * margin, 20)
        if hosts.isEmpty {
            let empty = store.hosts.isEmpty
            let y = max(60, (grid.bounds.height - 130) / 2)
            let center = floor(width / 2)
            let badge = grid.put(Surface(.panel, 17), center - 32, y, 64, 64)
            badge.put(symbol(empty ? "server.rack" : "magnifyingglass", 28, .blueAccent), 0, 0, 64, 64)
            grid.put(label(empty ? "Add your first host" : "No hosts found", 18, .semibold), 5, y + 80, width - 10, 24).alignment = .center
            let message = empty ? "Enter an address and credentials to get started." : "Try another name, address or tag."
            grid.put(label(message, 13, .regular, .secondary), 5, y + 111, width - 10, 20).alignment = .center
            if empty && inspector == nil {
                grid.put(Button("New host", icon: "plus", bg: .blueAccent) { [weak self] in self?.newHost() }, center - 60, y + 149, 120, 34)
            }
        }
        for (i, host) in hosts.enumerated() {
            let x = margin + CGFloat(i % columns) * (cell + 10)
            let y = 53 + CGFloat(i / columns) * 73
            let card = grid.put(Button(bg: .panel, radius: 14, hint: "\(host.name) — \(host.endpoint)") { [weak self] in self?.choose(host) }, x, y, cell, 60)
            card.doubleClick = { [weak self] in self?.connect(host) }
            grid.cards[host.id] = card
            if grid.marked.contains(host.id) { card.outline(.blueAccent, 2) }
            card.put(Badge(host.icon), 12, 10, 40, 40)
            card.put(label(host.name, 14), 61, 13, cell - 72, 19)
            card.put(label(host.subtitle, 11, .regular, .secondary), 61, 33, cell - 72, 15)
        }
    }

    func reload() {
        do {
            let latest = try Store(file: store.file)
            recent = recent.compactMap { $0.refreshed(latest.hosts) }
            guard latest.hosts != store.hosts else { return }
            if let inspector, inspector.dirty {
                if let selected, latest.hosts.first(where: { $0.id == selected }) != inspector.original {
                    guard confirm("Host changed outside Termy", "Reloading discards your unsaved changes.", "Reload") else { return }
                } else {
                    store = latest
                    refresh()
                    return
                }
            }
            store = latest
            if inspector != nil {
                edit(hosts.first { $0.id == selected } ?? hosts.first)
            } else { refresh() }
        } catch { report(error) }
    }

    func canDiscard() -> Bool {
        window?.makeFirstResponder(nil)
        return inspector?.dirty != true || confirm("Discard changes?", "Your edits to this host haven’t been saved.", "Discard")
    }

    func edit(_ host: Host?) {
        let opening = inspector == nil
        selected = host?.id
        markSelected()
        inspector?.removeFromSuperview()
        var blank = Host()
        if let filter { blank.tags = [filter] }
        let editor = Inspector(host ?? blank, new: host == nil)
        editor.tags.suggestions = allTags
        editor.close = { [weak self] in
            guard let self, canDiscard() else { return }
            selected = nil
            markSelected()
            inspector?.hidePassword()
            inspector?.removeFromSuperview()
            inspector = nil
            refresh()
            cards.arrive(x: -12)
            window?.makeFirstResponder(grid)
        }
        editor.save = { [weak self] open in self?.save(open) }
        editor.remove = { [weak self] in
            if let host { self?.confirmDelete([host]) }
        }
        let switching = inspector?.original.id != editor.original.id
        inspector = editor
        refresh()
        if switching {
            editor.arrive(x: opening ? 55 : 12, duration: opening ? 0.26 : 0.18)
            host.flatMap { grid.cards[$0.id] }?.arrive(x: -4, duration: 0.15)
        }
    }

    func confirmDelete(_ targets: [Host]) {
        guard let first = targets.first else { return }
        let one = targets.count == 1
        let names = targets.prefix(5).map(\.name).joined(separator: ", ") + (targets.count > 5 ? " and \(targets.count - 5) more" : "")
        guard confirm(one ? "Delete \(first.name)?" : "Delete \(targets.count) hosts?",
                      one ? "The host and its local password will be removed. Private key files are kept."
                          : names + "\n\nThe hosts and their local passwords will be removed. Private key files are kept.", "Delete") else { return }
        delete(targets)
    }

    func delete(_ targets: [Host]) {
        do { for host in targets { try store.update(host, delete: true) } }
        catch { report(error) }
        if let selected, !hosts.contains(where: { $0.id == selected }) { edit(hosts.first) }
        else { markSelected(); refresh() }
        window?.makeFirstResponder(grid)
    }

    @objc func newHost() {
        show(nil)
        guard canDiscard() else { return }
        search.stringValue = ""
        edit(nil)
        window?.makeFirstResponder(inspector?.address)
    }

    func save(_ open: Bool) {
        guard let inspector else { return }
        window?.makeFirstResponder(nil)
        let host = inspector.draft
        do {
            if inspector.useKey && host.key.isEmpty { throw Issue("Choose an SSH private key.") }
            try store.update(host, password: inspector.password.change ?? "")
            guard let saved = store.hosts.first(where: { $0.id == host.id }) else { return }
            if !results.contains(saved) { filterBy(nil) }
            edit(saved)
            if let card = grid.cards[saved.id] { grid.scrollToVisible(card.frame) }
            if open { connect(saved) }
        } catch { report(error) }
    }

    @objc func saveHost() {
        if current == nil && launcher == nil { save(false) }
    }

    @objc func quickConnect() {
        let matches = results
        if let host = matches.first(where: { $0.id == selected }) ?? matches.first {
            connect(host)
        }
    }

    @objc func find() {
        if store.hosts.isEmpty { newHost(); return }
        show(nil)
        window?.makeFirstResponder(search)
        search.selectText(nil)
    }

    @objc func newTab() { openLauncher(jump: false) }
    @objc func jumpToTab() { openLauncher(jump: true) }

    func openLauncher(jump: Bool) {
        if launcher == nil {
            inspector?.hidePassword()
            recent = recent.compactMap { $0.refreshed(store.hosts) }
            detachTerminal()
            dashboard.isHidden = true
            launcher = Launcher(self)
            refresh()
            top.subviews.dropLast().last?.arrive(x: -12)
        }
        launcher?.focus(jump: jump)
    }

    private func detachTerminal() {
        current?.chat?.removeFromSuperview()
        current?.terminal.removeFromSuperview()
        terminalCard.removeFromSuperview()
        connection.removeFromSuperview()
        connectionSession = nil
    }

    func show(_ session: Session?) {
        guard launcher != nil || session !== current else { return }
        launcher?.removeFromSuperview()
        launcher = nil
        inspector?.hidePassword()
        detachTerminal()
        current = session
        session?.attention = false
        dashboard.isHidden = session != nil
        layer?.backgroundColor = (session == nil ? NSColor.line : .backdrop).cgColor
        if let session {
            session.terminal.frame = terminalFrame
            addSubview(terminalCard)
            addSubview(session.terminal)
        }
        refresh()
        updateConnection()
        window?.makeFirstResponder(session?.terminal ?? grid)
        if let session { session.terminal.arrive(duration: 0.15) }
        else { dashboard.arrive(x: -10) }
    }

    func clearAttention() {
        guard launcher == nil, let current, current.attention else { return }
        current.attention = false
        renderTabs()
    }

    func updateConnection() {
        guard launcher == nil else { return }
        current?.chat?.sessionChanged()
        guard let session = current, session.showsOverlay else {
            hideConnection()
            return
        }
        let changed = connectionSession !== session
        connectionSession = session
        connectionAnimation += 1
        if changed {
            connection.layer?.removeAllAnimations()
            connection.alphaValue = 1
            connection.reset()
        }
        if let failure = session.failure {
            connection.failure(name: session.destination.name, reason: failure)
        } else {
            connection.connecting(to: session.destination.name,
                                   stage: session.stage.isEmpty ? "Opening a secure connection…" : session.stage)
        }
        let reveal = changed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        connection.isHidden = false
        addSubview(connection, positioned: .above, relativeTo: session.terminal)
        connection.frame = terminalCard.frame
        if session.failure != nil, window?.firstResponder === session.terminal { window?.makeFirstResponder(connection) }
        if reveal {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.2
            connection.layer?.add(fade, forKey: "connectionReveal")
        }
    }

    private func hideConnection() {
        guard connectionSession != nil else { return }
        connectionSession = nil
        connectionAnimation += 1
        let token = connectionAnimation
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            connection.removeFromSuperview()
            connection.isHidden = true
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            connection.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                guard token == self.connectionAnimation else { return }
                self.connection.removeFromSuperview()
                self.connection.isHidden = true
                self.connection.alphaValue = 1
            }
        }
    }

    func connect(_ host: Host) { start(.ssh(host)) }

    private func recordOpen(_ destination: Destination) {
        guard case .ssh(let host, true) = destination,
              let index = hosts.firstIndex(where: { $0.id == host.id }) else { return }
        if index != 0 {
            hosts.insert(hosts.remove(at: index), at: 0)
            UserDefaults.standard.set(hosts.map { $0.id.uuidString }, forKey: store.orderKey)
        }
        grid.scroll(.zero)
    }

    func start(_ destination: Destination) {
        if case .ssh(let host, _) = destination {
            do { try host.validate() }
            catch { report(error); return }
        }
        recordOpen(destination)
        recent.removeAll {
            if case .ssh(let old, false) = $0, case .ssh(let new, false) = destination {
                return old.endpoint == new.endpoint
            }
            return $0 == destination
        }
        recent.insert(destination, at: 0)
        recent = Array(recent.prefix(6))
        let session = Session(destination: destination, frame: terminalFrame)
        session.onExit = { [weak self] in self?.renderTabs(); self?.updateConnection() }
        session.update = { [weak self] in self?.renderTabs(); self?.updateConnection() }
        session.onAttention = { [weak self, weak session] in
            guard let self, let session, !session.attention,
                  !(NSApp.isActive && launcher == nil && current === session) else { return }
            session.attention = true
            renderTabs()
        }
        sessions.append(session)
        show(session)
        session.start()
    }

    @objc func reconnect() {
        guard launcher == nil, let current, current.ended else { return }
        if case .ssh(let host, _) = current.destination {
            do {
                try host.validate()
                if let fingerprint = current.changedKey {
                    let alert = NSAlert()
                    alert.messageText = "Forget saved SSH keys for \(host.keyName)?"
                    alert.informativeText = "A changed key could mean someone is intercepting the connection. Verify this fingerprint independently before continuing.\n\n\(fingerprint)\n\nThis removes all keys for this address and port from ~/.ssh/known_hosts for all SSH clients. Only accept the same fingerprint when SSH asks again."
                    alert.addButton(withTitle: "Cancel")
                    alert.addButton(withTitle: "Forget and Retry")
                    guard alert.runModal() == .alertSecondButtonReturn, self.current === current else { return }
                    try host.forgetKeys(in: Host.knownHosts)
                }
            } catch { report(error); return }
        }
        current.reconnect()
        recordOpen(current.destination)
        connection.reset()
        window?.makeFirstResponder(current.terminal)
        updateConnection()
        renderTabs()
    }

    @objc func closeTab() {
        if launcher != nil { show(current) }
        else if let current { closeSession(current) }
        else { window?.performClose(nil) }
    }

    func closeSession(_ session: Session) {
        guard let index = sessions.firstIndex(where: { $0 === session }) else { return }
        sessions.remove(at: index)
        session.finish()
        session.terminal.terminate()
        if current === session { show(sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)]) }
        else { renderTabs() }
    }
}

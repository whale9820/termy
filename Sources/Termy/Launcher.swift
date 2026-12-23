import AppKit

final class Launcher: Surface, NSTextFieldDelegate {
    private weak var workspace: Workspace?
    let query = input("Find a host or enter user@hostname")
    private let panel = Surface(.panel, 15)
    private let rows = Surface()
    private lazy var results = scrolling(rows)
    private let recent = Surface()
    private var jumping = false
    private var index = 0
    private var choices: [Button] = []

    init(_ workspace: Workspace) {
        self.workspace = workspace
        super.init(.canvas)
        addSubview(panel)
        panel.frame.size = NSSize(width: 720, height: 230)
        panel.layer?.masksToBounds = false
        panel.layer?.shadowColor = NSColor.black.cgColor
        panel.layer?.shadowRadius = 18
        panel.layer?.shadowOffset = CGSize(width: 0, height: -9)
        panel.layer?.shadowOpacity = 0.18
        let box = panel.put(Surface(.field, 10), 10, 10, 700, 36)
        box.autoresizingMask = .width
        box.put(symbol("magnifyingglass", 14, .blueAccent), 9, 0, 18, 36)
        box.put(query, 34, 9, 600, 19).autoresizingMask = .width
        box.put(label("⌘+K", 14, .regular, .secondary), 650, 9, 45, 19).autoresizingMask = .minXMargin
        query.textColor = .blueAccent
        query.delegate = self
        panel.addSubview(results)
        addSubview(recent)
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus(jump: Bool) {
        jumping = jump
        query.stringValue = ""
        index = 0
        render()
        window?.makeFirstResponder(query)
        panel.arrive(y: -14, duration: 0.24)
        recent.arrive(y: -6, duration: 0.28)
    }

    func render() {
        guard let workspace, bounds.width > 0 else { return }
        let text = query.stringValue.trimmed
        let w = min(720, bounds.width - 64)
        let x = floor((bounds.width - w) / 2)
        panel.frame = NSRect(x: x, y: 35, width: w, height: 230)
        panel.subviews.compactMap { $0 as? Button }.forEach { $0.removeFromSuperview() }
        let jump = panel.put(Button(bg: jumping ? .field : NSColor(0x393d51), radius: 15, hint: "Jump to an open tab") { [weak self] in
            guard let self else { return }
            focus(jump: !jumping)
        }, 10, 56, 106, 30)
        jump.put(label("Jump To   ⌘+J", 12, .medium, jumping ? .blueAccent : .secondary), 9, 6, 94, 18)
        rows.subviews = []
        choices = []
        var y: CGFloat = 0
        func heading(_ title: String) {
            rows.put(label(title, 14, .medium, .secondary), 10, y + 2, w - 40, 20)
            y += 28
        }
        func option(_ title: String, _ icon: String, detail: String = "", action: @escaping () -> Void) {
            let selected = choices.count == index
            let color = selected ? NSColor.blueAccent : .secondary
            let button = rows.put(Button(bg: selected ? .field : .clear, hint: title, action: action), 0, y, w - 20, 33)
            let glyph = button.put(symbol(icon, 12, color), 11, 0, 18, 33)
            if icon == "powerplug.fill" { glyph.frameCenterRotation = -45 }
            button.put(label(title, 14, .regular, color), 39, 7, detail.isEmpty ? w - 76 : w/2 - 44, 20)
            if !detail.isEmpty {
                let subtitle = button.put(label(detail, 12, .regular, .secondary), w/2, 8, w/2 - 35, 18)
                subtitle.alignment = .right
            }
            choices.append(button)
            y += 33
        }
        if jumping {
            heading("Jump to tab")
            if text.isEmpty || "Hosts".localizedCaseInsensitiveContains(text) {
                option("Hosts", "server.rack") { [weak workspace] in workspace?.show(nil) }
            }
            for session in workspace.sessions where text.isEmpty || session.destination.name.localizedCaseInsensitiveContains(text) {
                option(session.destination.name, "terminal", detail: session.ended ? "Closed" : "") { [weak workspace] in
                    workspace?.show(session)
                }
            }
            if choices.isEmpty { heading("No matching tabs") }
        } else {
            var matches = text.isEmpty ? [] : workspace.hosts.filter { $0.matches(text) }
            if let exact = matches.firstIndex(where: { $0.name.caseInsensitiveCompare(text) == .orderedSame }) {
                matches.insert(matches.remove(at: exact), at: 0)
            }
            if !matches.isEmpty {
                heading("Hosts")
                for host in matches {
                    option(host.name, "server.rack", detail: host.endpoint) { [weak workspace] in workspace?.connect(host) }
                }
                y += 6
            }
            heading("Quick connect")
            if !text.isEmpty {
                option(text, "powerplug.fill") { [weak workspace] in
                    do { try workspace?.start(.ssh(Host.quick(text), saved: false)) }
                    catch { report(error) }
                }
            }
            option("Local Terminal", "terminal") { [weak workspace] in workspace?.start(.local) }
            option("Serial", "cable.connector") { [weak self] in self?.serial() }
        }
        let height = min(y, min(290, bounds.height - 290))
        panel.frame.size.height = 104 + height
        panel.put(results, 10, 94, w - 20, height)
        rows.frame.size = NSSize(width: w - 20, height: y)
        if choices.indices.contains(index) {
            if index == 0 { rows.scroll(.zero) }
            else { rows.scrollToVisible(choices[index].frame) }
        }
        recent.subviews = []
        let space = bounds.height - panel.frame.maxY
        put(recent, x, panel.frame.maxY, w, space)
        if workspace.recent.isEmpty {
            let compact = space < 194
            let top = compact ? floor((space - 78) / 2) - 88 : min(53, floor((space - 164) / 2))
            if !compact {
                let badge = recent.put(Surface(.line, 16), w/2 - 30, top, 60, 60)
                badge.outline(.field)
                badge.put(symbol("powerplug.fill", 20), 0, 0, 60, 60).frameCenterRotation = -45
            }
            recent.put(label("Recent sessions", 18, .medium), 0, top + 88, w, 26).alignment = .center
            recent.put(label("Your recent sessions will be visible here.", 14, .regular, .secondary), 0, top + 124, w, 20).alignment = .center
            recent.put(label("In the meantime, start connecting with ⌘+K", 14, .regular, .secondary), 0, top + 145, w, 20).alignment = .center
        } else {
            recent.put(label("Recent sessions", 15, .medium), 10, 24, w - 20, 21)
            for (i, destination) in workspace.recent.prefix(6).enumerated() {
                let width = floor((w - 40) / 3)
                let row = CGFloat(i / 3) * 48 + 55
                if row + 39 > space { break }
                recent.put(Button(destination.name, icon: destination.icon, bg: .panel, inset: 12) { [weak workspace] in
                    workspace?.start(destination)
                }, CGFloat(i % 3) * (width + 10) + 10, row, width, 39)
            }
        }
    }

    private func serial() {
        let devices = ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []).filter { $0.hasPrefix("cu.") }.sorted()
        let alert = NSAlert()
        alert.messageText = "Serial connection"
        guard !devices.isEmpty else {
            alert.informativeText = "No serial devices found."
            notify(alert)
            return
        }
        let options = NSStackView()
        options.frame.size = NSSize(width: 340, height: 32)
        let ports = NSPopUpButton()
        ports.addItems(withTitles: devices)
        ports.setAccessibilityLabel("Serial port")
        let rates = NSPopUpButton()
        rates.addItems(withTitles: ["9600", "19200", "38400", "57600", "115200"])
        rates.setAccessibilityLabel("Baud rate")
        options.addArrangedSubview(ports)
        options.addArrangedSubview(rates)
        alert.accessoryView = options
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, let device = ports.titleOfSelectedItem,
           let rate = Int(rates.titleOfSelectedItem ?? "") { workspace?.start(.serial(device, rate)) }
    }

    func controlTextDidChange(_ notification: Notification) {
        index = 0
        render()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(cancelOperation(_:)): workspace?.closeTab()
        case #selector(insertNewline(_:)):
            if choices.indices.contains(index) { choices[index].run() }
        case #selector(moveDown(_:)), #selector(moveUp(_:)):
            guard !choices.isEmpty else { return true }
            let delta = command == #selector(moveDown(_:)) ? 1 : -1
            let previous = index
            index = (index + delta + choices.count) % choices.count
            for i in [previous, index] where choices.indices.contains(i) {
                let button = choices[i]
                let color = i == index ? NSColor.blueAccent : .secondary
                button.background = i == index ? .field : .clear
                (button.subviews.first as? NSImageView)?.contentTintColor = color
                button.subviews.compactMap { $0 as? NSTextField }.first?.textColor = color
            }
            if index == 0 { rows.scroll(.zero) }
            else { rows.scrollToVisible(choices[index].frame) }
            choices[index].arrive(x: -5, duration: 0.12)
        default: return false
        }
        return true
    }
}

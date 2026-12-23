import AppKit

final class Inspector: Surface, NSTextFieldDelegate {
    let original: Host
    let address = input("Hostname or IP address")
    let port = input("Port")
    let user = input("Username")
    let password: PasswordField
    let path = input("Private key path")
    let name = input("Label (optional)")
    let tags = TagField()
    let form = Surface()
    let footer = Surface(.canvas)
    let credentials = Surface(.panel, 11)
    let badge = Surface()
    var icon: String
    var useKey: Bool
    var save: ((Bool) -> Void)?
    var close: (() -> Void)?
    var remove: (() -> Void)?
    lazy var viewport = scrolling(form)

    init(_ host: Host, new: Bool) {
        original = host
        password = PasswordField(host)
        icon = host.icon
        useKey = !host.key.isEmpty
        super.init(.canvas)
        put(Surface(.panel), 0, 0, 340, 56)
        put(label(new ? "New Host" : "Host Details", 14, .bold), 15, 19, 190, 20)
        if !new {
            put(Button(icon: "trash", hint: "Delete host") { [weak self] in self?.remove?() }, 257, 13, 30, 30)
        }
        put(Button(icon: "arrow.right.to.line", hint: "Close details") { [weak self] in self?.close?() }, 297, 13, 32, 30)
        put(Surface(.line), 0, 56, 340, 1)
        addSubview(viewport)
        form.frame.size = NSSize(width: 340, height: 553)
        let first = form.put(Surface(.panel, 11), 15, 15, 310, 103)
        first.put(label("Address", 14, .medium), 20, 17, 265, 19)
        first.put(badge, 20, 47, 36, 36)
        refreshBadge()
        address.stringValue = host.address
        first.box(address, 66, 47, 224)

        let general = form.put(Surface(.panel, 11), 15, 133, 310, 149)
        general.put(label("General", 14, .medium), 20, 17, 260, 19)
        name.stringValue = host.label
        general.box(name, 20, 47, 270)
        general.put(tags, 20, 93, 270, 36)
        tags.items = host.tags
        tags.resized = { [weak self, weak general] extra in
            general?.frame.size.height = 149 + extra
            self?.credentials.frame.origin.y = 297 + extra
            self?.form.frame.size.height = 553 + extra
        }
        form.put(credentials, 15, 297, 310, 241)
        tags.render()
        port.stringValue = String(host.port)
        user.stringValue = host.user
        path.stringValue = host.key
        refreshCredentials()
        for field in [address, port, user, password, path, name] { field.delegate = self }
        tags.next = self
        addSubview(footer)
        footer.put(Button("Save", bg: .field) { [weak self] in self?.save?(false) }, 15, 12, 88, 36)
        footer.put(Button("Connect", bg: .blueAccent, hint: "Save and connect") { [weak self] in self?.save?(true) }, 113, 12, 212, 36)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        viewport.frame = NSRect(x: 0, y: 57, width: 340, height: bounds.height - 125)
        footer.frame = NSRect(x: 0, y: bounds.height - 68, width: 340, height: 68)
    }

    func refreshBadge() {
        badge.subviews = []
        badge.put(Badge(icon, size: 36), 0, 0, 36, 36)
        badge.put(Button(hint: "Choose host icon") { [weak self] in
            guard let self else { return }
            let menu = NSMenu()
            for title in ["Debian", "Ubuntu", "Terminal"] {
                menu.addItem(withTitle: title, action: #selector(chooseIcon), keyEquivalent: "").target = self
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 37), in: badge)
        }, 0, 0, 36, 36)
    }

    @objc func chooseIcon(_ item: NSMenuItem) {
        icon = item.title.lowercased()
        refreshBadge()
    }

    func refreshCredentials() {
        let box = credentials
        box.subviews = []
        box.put(label("SSH on", 14, .medium), 20, 24, 62, 19)
        box.box(port, 84, 16, 78)
        box.put(label("port", 14, .medium), 170, 24, 70, 19)
        box.put(Surface(.field), 20, 66, 270, 1)
        box.put(label("Credentials", 14, .medium), 20, 83, 270, 19)
        box.box(user, 20, 111, 270, "person.fill")
        for (index, title) in ["Password", "SSH key"].enumerated() {
            let active = useKey == (index == 1)
            box.put(Button(title, bg: active ? .field : .clear, color: active ? .ink : .secondary, radius: 7) { [weak self] in
                self?.hidePassword()
                self?.useKey = index == 1
                self?.refreshCredentials()
            }, index == 0 ? 20 : 157, 156, 133, 26)
        }
        if useKey {
            box.box(path, 20, 191, 270, "key.fill", extra: 32)
            box.put(Button(icon: "folder", hint: "Choose private key") { [weak self] in
                let open = NSOpenPanel()
                open.showsHiddenFiles = true
                open.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
                if open.runModal() == .OK, let url = open.url { self?.path.stringValue = url.path }
            }, 254, 194, 30, 30)
        } else {
            box.box(password, 20, 191, 270, "lock.fill", extra: 32)
            box.put(password.eye, 254, 194, 30, 30)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(insertNewline(_:)): save?(false)
        case #selector(cancelOperation(_:)): close?()
        default: return false
        }
        return true
    }

    func hidePassword() {
        if password.currentEditor() != nil { window?.makeFirstResponder(nil) }
        password.hideSecret()
    }

    var draft: Host {
        var value = original
        value.icon = icon
        value.label = name.stringValue.trimmed
        value.address = address.stringValue.trimmed
        value.user = user.stringValue.trimmed
        value.port = Int(port.stringValue.trimmed) ?? 0
        value.tags = tags.value
        value.key = useKey ? (path.stringValue.trimmed as NSString).expandingTildeInPath : ""
        if password.change == "" || useKey { value.secret = nil }
        return value
    }

    var dirty: Bool {
        draft != original || password.change != nil || useKey != !original.key.isEmpty
    }
}

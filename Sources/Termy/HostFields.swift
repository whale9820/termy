import AppKit
import Carbon

final class TagField: Surface, NSTextFieldDelegate {
    let entry = input("Tags, separated by commas")
    var items: [String] = []
    var resized: ((CGFloat) -> Void)?
    var suggestions: [String] = []
    weak var next: NSTextFieldDelegate?
    private let chips = Surface()
    let dropdown = Surface(.line, 10)
    private(set) var choices: [Button] = []
    private var index = -1

    init() {
        super.init(.panel, 10)
        outline(.field)
        put(symbol("tag.fill", 11, .secondary), 9, 0, 17, 36)
        addSubview(chips)
        addSubview(entry)
        entry.delegate = self
        entry.isAutomaticTextCompletionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError() }

    var value: [String] {
        Host.parseTags((items + [entry.stringValue]).joined(separator: ","))
    }

    func render() {
        chips.subviews = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        let width = bounds.width - 40
        for tag in items {
            let title = label(tag, 13)
            let size = min(width, ceil(title.intrinsicContentSize.width) + 36)
            if x + size > width { x = 0; y += 27 }
            let chip = chips.put(Button(bg: NSColor(0x595e73), radius: 11, hint: "Remove \(tag)") { [weak self] in
                self?.items.removeAll { $0 == tag }
                self?.render()
            }, x, y, size, 22)
            chip.put(title, 10, 2, size - 31, 19)
            chip.put(symbol("xmark.circle.fill", 10), size - 19, 0, 14, 22)
            x += size + 5
        }
        chips.frame = NSRect(x: 30, y: 7, width: width, height: y + 22)
        if x + 48 > width { x = 0; y += 27 }
        entry.placeholderString = items.isEmpty ? "Tags, separated by commas" : ""
        entry.frame = NSRect(x: 30 + x, y: 9 + y, width: width - x, height: 19)
        frame.size.height = y + 36
        resized?(y)
    }

    private func commit() {
        items = value
        entry.stringValue = ""
        render()
        suggest()
    }

    private func suggest() {
        dropdown.removeFromSuperview()
        dropdown.subviews = []
        choices = []
        index = -1
        let text = entry.stringValue.trimmed
        guard !text.isEmpty, let page = enclosingScrollView?.documentView else { return }
        let matches = suggestions.filter { tag in
            tag.localizedCaseInsensitiveContains(text) && !items.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
        }
        let starts = matches.filter { $0.lowercased().hasPrefix(text.lowercased()) }
        let shown = (starts + matches.filter { !starts.contains($0) }).prefix(5)
        guard !shown.isEmpty else { return }
        for (i, tag) in shown.enumerated() {
            let choice = dropdown.put(Button(tag, icon: "tag.fill", radius: 7, inset: 9, hint: "Add tag \(tag)") { [weak self] in
                self?.entry.stringValue = tag
                self?.commit()
            }, 4, 4 + CGFloat(i) * 30, bounds.width - 8, 30)
            choice.refusesFirstResponder = true
            choices.append(choice)
        }
        dropdown.outline(.field)
        let origin = convert(NSPoint(x: 0, y: bounds.height + 4), to: page)
        page.put(dropdown, origin.x, origin.y, bounds.width, 8 + CGFloat(shown.count) * 30)
        dropdown.scrollToVisible(dropdown.bounds)
    }

    func controlTextDidChange(_ notification: Notification) {
        if entry.stringValue.contains(",") { commit() } else { suggest() }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if !entry.stringValue.isEmpty { commit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        if !choices.isEmpty, command == #selector(moveDown(_:)) || command == #selector(moveUp(_:)) {
            let delta = command == #selector(moveDown(_:)) ? 1 : -1
            index = index < 0 && delta < 0 ? choices.count - 1 : (index + delta + choices.count) % choices.count
            for (i, choice) in choices.enumerated() { choice.background = i == index ? .field : .clear }
        } else if choices.indices.contains(index), command == #selector(insertNewline(_:)) || command == #selector(insertTab(_:)) {
            choices[index].run()
        } else if !choices.isEmpty, command == #selector(cancelOperation(_:)) {
            dropdown.removeFromSuperview()
            choices = []
            index = -1
        } else if command == #selector(insertNewline(_:)), !entry.stringValue.isEmpty {
            commit()
        } else if command == #selector(deleteBackward(_:)), entry.stringValue.isEmpty, !items.isEmpty {
            items.removeLast()
            render()
        } else { return next?.control?(control, textView: textView, doCommandBy: command) ?? false }
        return true
    }
}

private final class PasswordCell: NSTextFieldCell {
    let editor = PasswordEditor()
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        editor.owner = controlView as? PasswordField
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.allowsUndo = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        return editor
    }
}

private final class PasswordEditor: NSTextView {
    weak var owner: PasswordField?
    private var protected = false

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        if !protected { protected = EnableSecureEventInput() == noErr }
        return true
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        if protected { DisableSecureEventInput(); protected = false }
        return true
    }

    deinit {
        if protected { DisableSecureEventInput() }
    }

    override func shouldChangeText(in range: NSRange, replacementString text: String?) -> Bool {
        guard let owner, let text else { return super.shouldChangeText(in: range, replacementString: text) }
        guard text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        if owner.revealed { return super.shouldChangeText(in: range, replacementString: text) }
        let count = string.count
        var chars: [Character]
        do {
            chars = range.length == count ? [] : Array(try owner.valueForEditing())
        } catch {
            report(error)
            return false
        }
        let end = NSMaxRange(range) == count ? chars.count : min(NSMaxRange(range), chars.count)
        let start = NSMaxRange(range) == count ? max(0, end - range.length) : min(range.location, end)
        chars.replaceSubrange(start..<end, with: text)
        owner.replacement = String(chars)
        string = owner.mask
        setSelectedRange(NSRange(location: start + text.count, length: 0))
        didChangeText()
        return false
    }
}

final class PasswordField: NSTextField {
    private let name: String
    private var read: (() throws -> String?)?
    lazy var eye = Button(icon: "eye.slash", color: .secondary, hint: "Show \(name)") { [weak self] in
        guard let self else { return }
        do { try setRevealed(!revealed) }
        catch { report(error) }
    }
    fileprivate var replacement: String?
    private(set) var revealed = false
    private var loaded: String?

    convenience init(_ host: Host) {
        self.init("Password (optional)", name: "password")
        if let id = host.secret {
            reset { String(decoding: try PasswordStore.local.read(id, endpoint: host.endpoint), as: UTF8.self) }
        }
    }

    init(_ placeholder: String, name: String) {
        self.name = name
        super.init(frame: .zero)
        cell = PasswordCell(textCell: "")
        isEditable = true
        _ = input(placeholder, field: self)
        isAutomaticTextCompletionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(hideSecret), name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc func hideSecret() {
        try? setRevealed(false)
    }

    func reset(read: (() throws -> String?)? = nil) {
        hideSecret()
        self.read = read
        replacement = nil
        stringValue = mask
    }

    required init?(coder: NSCoder) { fatalError() }

    fileprivate var mask: String {
        String(repeating: "•", count: replacement?.count ?? loaded?.count ?? (read == nil ? 0 : 12))
    }

    var change: String? {
        guard let replacement, replacement != loaded else { return nil }
        return read == nil && replacement.isEmpty ? nil : replacement
    }

    fileprivate func valueForEditing() throws -> String {
        if let replacement { return replacement }
        return try loaded ?? read?() ?? ""
    }

    override func textDidChange(_ notification: Notification) {
        if revealed { replacement = currentEditor()?.string ?? stringValue }
        super.textDidChange(notification)
    }

    func setRevealed(_ visible: Bool) throws {
        guard visible != revealed else { return }
        if currentEditor() != nil { window?.makeFirstResponder(nil) }
        if visible && replacement == nil { loaded = try valueForEditing() }
        revealed = visible
        stringValue = visible ? (replacement ?? loaded ?? "") : mask
        let hint = (visible ? "Hide " : "Show ") + name
        eye.glyph?.image = NSImage(systemSymbolName: visible ? "eye" : "eye.slash", accessibilityDescription: nil)
        eye.toolTip = hint
        eye.setAccessibilityLabel(hint)
        if !visible {
            (cell as? PasswordCell)?.editor.string = ""
            if change == nil { replacement = nil }
            loaded = nil
        }
    }
}

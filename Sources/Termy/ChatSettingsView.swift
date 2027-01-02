import AppKit

enum Preferences {
    static let zooms = 80...150
    static var zoom: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "zoom")
            return zooms.contains(value) ? value : 100
        }
        set { UserDefaults.standard.set(min(max(newValue, zooms.lowerBound), zooms.upperBound), forKey: "zoom") }
    }
    static var separateShell: Bool {
        get { UserDefaults.standard.object(forKey: "agentSeparateShell") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "agentSeparateShell") }
    }
    static var checkUpdates: Bool {
        get { UserDefaults.standard.object(forKey: "checkUpdates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "checkUpdates") }
    }
    static var askReauthorize: Bool {
        get { UserDefaults.standard.object(forKey: "askReauthorize") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "askReauthorize") }
    }
    static var authorizedVersion: String {
        get { UserDefaults.standard.string(forKey: "authorizedVersion") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "authorizedVersion") }
    }
    static var theme: String {
        get { UserDefaults.standard.string(forKey: "theme") ?? Theme.standard }
        set { UserDefaults.standard.set(newValue, forKey: "theme") }
    }
    static var font: String {
        get { UserDefaults.standard.string(forKey: "terminalFont") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "terminalFont") }
    }
    static var terminalFont: NSFont {
        let system = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        return font.isEmpty ? system : NSFontManager.shared.font(withFamily: font, traits: [], weight: 5, size: 14) ?? system
    }
    static var gpu: Bool {
        get { UserDefaults.standard.object(forKey: "gpuRendering") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "gpuRendering") }
    }
    static var quickTerminal: Bool {
        get { UserDefaults.standard.bool(forKey: "quickTerminal") }
        set { UserDefaults.standard.set(newValue, forKey: "quickTerminal") }
    }
    static var shellIntegration: Bool {
        get { UserDefaults.standard.object(forKey: "shellIntegration") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "shellIntegration") }
    }
    static var shareScreen: Bool {
        get { UserDefaults.standard.bool(forKey: "chatShareScreen") }
        set { UserDefaults.standard.set(newValue, forKey: "chatShareScreen") }
    }
}

private func settingLabel(_ title: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .ink) -> NSTextField {
    let field = label(title, size, weight, color)
    field.font = .systemFont(ofSize: size, weight: weight)
    return field
}

final class ChatSettingsView: Surface, NSTextFieldDelegate {
    private let saved = ChatSettings.saved
    private let skillInstaller: SkillInstaller
    private let sidebar = Surface(.panel)
    private let title = settingLabel("", 18, .semibold)
    private let apiPage = Surface()
    private let cliPage = Surface()
    private let signIn = settingLabel("", 13, .regular, .secondary)
    private let loginCommand = settingLabel("")
    private var subscription: Subscription?
    private let chatPage = Surface()
    private let rule = Surface(.line)
    private let codeify = Surface()
    private let generalPage = Surface()
    let terminalPage = Surface()
    let skillPage = Surface()
    let skillList = Surface()
    private lazy var skillScroll = scrolling(skillList)
    private let skillSummary = settingLabel("", 12, .medium, .secondary)
    private let skillFeedback = settingLabel("", 12, .regular, .secondary)
    private let zoomValue = settingLabel("", 13, .semibold)
    private let share = NSSwitch()
    private let separate = NSSwitch()
    private let updates = NSSwitch()
    private let reauthorize = NSSwitch()
    let themes = NSPopUpButton()
    private let fonts = NSPopUpButton()
    private let gpu = NSSwitch()
    private let integration = NSSwitch()
    private let quickTerminal = NSSwitch()
    private var zoom = Preferences.zoom
    private var chatVisited = false
    private var chatSaved = false
    private lazy var generalRow = Button(radius: 6, hint: "General") { [weak self] in self?.showGeneral() }
    private lazy var terminalRow = Button(radius: 6, hint: "Terminal") { [weak self] in self?.showTerminal() }
    private lazy var skillRow = Button(radius: 6, hint: "Termy Skill") { [weak self] in self?.showSkills() }
    lazy var installAllSkills = Button("Install all", bg: .blueAccent, radius: 6, hint: "Install Termy skill in all folders") { [weak self] in self?.installAllSkillTargets() }
    lazy var uninstallAllSkills = Button("Uninstall all", bg: .field, radius: 6, hint: "Uninstall Termy skill from all folders") { [weak self] in self?.uninstallAllSkillTargets() }
    private lazy var smaller = Button(icon: "minus", bg: .field, radius: 7, hint: "Zoom out") { [weak self] in self?.adjustZoom(-10) }
    private lazy var larger = Button(icon: "plus", bg: .field, radius: 7, hint: "Zoom in") { [weak self] in self?.adjustZoom(10) }
    private let url = input("https://example.com/v1")
    private let key = PasswordField("Enter an API key", name: "API key")
    private let status = settingLabel("", 12, .regular, .secondary)
    private let indicator = symbol("checkmark.circle.fill", 15, .systemGreen)
    private let spinner = Spinner()
    private let keyInfo = settingLabel("", 12, .regular, .secondary)
    private let footerNote = settingLabel("", 12, .regular, .secondary)
    private var testTask: Task<Void, Never>?
    private var removing = false
    private var customURL = ""
    private var rows: [Button] = []
    private lazy var remove = Button("Remove key", color: .systemRed) { [weak self] in
        guard let self else { return }
        window?.makeFirstResponder(nil)
        if key.change == "" {
            resetKey()
        } else {
            key.hideSecret()
            removing.toggle()
        }
        updateKey()
        resetTest()
    }
    private lazy var test = Button("Test connection", icon: "bolt", bg: .field, radius: 6) { [weak self] in self?.testConnection() }

    static func present(in parent: NSWindow, chat: Bool, saved: @escaping (Bool) -> Void) {
        guard parent.attachedSheet == nil else { return }
        let view = ChatSettingsView(chat: chat)
        let panel = NSPanel(contentRect: view.bounds, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Settings"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.contentView = view
        parent.beginSheet(panel) { result in
            if result == .OK { saved(view.chatSaved) }
        }
    }

    init(chat: Bool, skillInstaller: SkillInstaller = SkillInstaller()) {
        self.skillInstaller = skillInstaller
        super.init(.canvas)
        let presets = ChatSettings.presets
        let height = max(532, CGFloat(334 + presets.count * 33))
        frame.size = NSSize(width: 578, height: height)
        put(sidebar, 0, 0, 162, height)
        put(Surface(.line), 162, 0, 1, height)
        sidebar.put(settingLabel("Settings", 16, .semibold), 17, 15, 130, 23)
        sidebar.put(generalRow, 8, 46, 146, 31)
        generalRow.put(symbol("slider.horizontal.3", 13), 9, 0, 19, 31)
        generalRow.put(settingLabel("General", 13, .regular), 36, 6, 96, 20)
        sidebar.put(terminalRow, 8, 79, 146, 31)
        terminalRow.put(symbol("terminal", 13), 9, 0, 19, 31)
        terminalRow.put(settingLabel("Terminal", 13, .regular), 36, 6, 96, 20)
        sidebar.put(skillRow, 8, 112, 146, 31)
        skillRow.put(symbol("sparkles", 13), 9, 0, 19, 31)
        skillRow.put(settingLabel("Termy Skill", 13, .regular), 36, 6, 96, 20)
        let subscriptions = presets.prefix { Subscription(rawValue: $0.url) != nil }.count
        sidebar.put(settingLabel("Subscriptions", 11, .medium, .secondary), 17, 156, 130, 17)
        sidebar.put(settingLabel("API providers", 11, .medium, .secondary), 17, CGFloat(188 + subscriptions * 33), 130, 17)
        let active = saved.map { selected in presets.firstIndex { $0.url == selected.baseURL } ?? presets.count - 1 }
        for (index, preset) in presets.enumerated() {
            let y = 176 + index * 33 + (index >= subscriptions ? 32 : 0)
            let row = sidebar.put(Button(radius: 6, hint: preset.name) { [weak self] in self?.select(index) },
                                  8, CGFloat(y), 146, 31)
            if !preset.url.isEmpty,
               let image = NSImage(named: preset.name == "ChatGPT" ? "OpenAI" : preset.name) {
                let mark = row.put(Surface(.white, 5), 9, 6, 19, 19)
                mark.layer?.masksToBounds = true
                let inset: CGFloat = ["Codeify", "Grok"].contains(preset.name) ? 3 : 0
                let view = NSImageView(image: image)
                view.imageScaling = .scaleProportionallyUpOrDown
                mark.put(view, inset, inset, 19 - 2 * inset, 19 - 2 * inset)
            } else {
                row.put(symbol("network", 14, .secondary), 9, 0, 19, 31)
            }
            row.put(settingLabel(preset.name, 13, .regular), 36, 6, 89, 20)
            if active == index {
                row.put(symbol("checkmark", 11, .systemGreen), 124, 0, 16, 31)
                row.setAccessibilityLabel("\(preset.name), active provider")
            }
            rows.append(row)
        }

        put(title, 184, 15, 372, 26)
        put(chatPage, 184, 52, 372, height - 110)
        put(generalPage, 184, 52, 372, height - 110)
        put(terminalPage, 184, 52, 372, height - 110)
        put(skillPage, 184, 52, 372, height - 110)
        chatPage.put(apiPage, 0, 0, 372, 170)
        apiPage.put(settingLabel("Base URL", 13, .medium), 0, 4, 200, 19)
        apiPage.box(url, 0, 27, 372, "link")
        apiPage.put(settingLabel("API key", 13, .medium), 0, 75, 200, 19)
        apiPage.put(remove, 272, 71, 100, 25)
        apiPage.box(key, 0, 98, 372, "key.fill", extra: 32)
        apiPage.put(key.eye, 336, 101, 30, 30)
        apiPage.put(keyInfo, 0, 141, 372, 20)
        chatPage.put(cliPage, 0, 0, 372, 170)
        cliPage.put(signIn, 0, 5, 372, 20)
        cliPage.put(settingLabel("To sign in, run this in Terminal", 13, .medium), 0, 54, 372, 20)
        let command = cliPage.put(Surface(.panel, 6), 0, 80, 372, 35)
        loginCommand.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
        loginCommand.isSelectable = true
        command.put(symbol("terminal", 12, .secondary), 10, 0, 18, 35)
        command.put(loginCommand, 34, 9, 300, 19)
        command.put(Button(icon: "doc.on.doc", color: .secondary, hint: "Copy sign-in command") { [weak self] in
            guard let command = self?.loginCommand.stringValue else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        }, 338, 2, 31, 31)
        chatPage.put(rule, 0, 174, 372, 1)
        chatPage.put(test, 0, 199, 144, 30)
        chatPage.put(spinner, 154, 205, 18, 18)
        chatPage.put(indicator, 154, 205, 18, 18)
        status.lineBreakMode = .byWordWrapping
        status.cell?.wraps = true
        status.maximumNumberOfLines = 4
        chatPage.put(status, 179, 182, 193, 64)
        chatPage.put(codeify, 0, 262, 372, 92)
        codeify.put(Surface(.line), 0, 0, 372, 1)
        codeify.put(settingLabel("Codeify provides frontier AI at a fraction of the price", 13, .medium), 0, 20, 372, 20)
        let visit = codeify.put(Button("Visit Codeify", icon: "arrow.up.right", bg: .field, radius: 6) {
            NSWorkspace.shared.open(URL(string: "https://codeify.cc")!)
        }, 0, 52, 132, 30)

        generalPage.put(settingLabel("Zoom", 13, .medium), 0, 18, 220, 20)
        generalPage.put(smaller, 268, 14, 27, 27)
        zoomValue.alignment = .center
        generalPage.put(zoomValue, 295, 18, 50, 20)
        generalPage.put(larger, 345, 14, 27, 27)
        generalPage.put(Surface(.line), 0, 60, 372, 1)
        generalPage.put(settingLabel("AI Chat", 12, .medium, .secondary), 0, 78, 200, 18)
        generalPage.put(settingLabel("Share terminal screen", 13, .medium), 0, 110, 300, 20)
        generalPage.put(settingLabel("Include visible terminal text with each message.", 12, .regular, .secondary), 0, 130, 328, 18)
        share.state = Preferences.shareScreen ? .on : .off
        share.controlSize = .small
        share.setAccessibilityLabel("Share terminal screen")
        generalPage.put(share, 334, 116, 38, 24)
        generalPage.put(Surface(.line), 0, 164, 372, 1)
        generalPage.put(settingLabel("Agentic coding harness", 13, .medium), 0, 182, 320, 20)
        let separateDetail = settingLabel("Share the folder path and use a separate shell. Turn off to run commands in your terminal.", 12, .regular, .secondary)
        separateDetail.lineBreakMode = .byWordWrapping
        separateDetail.cell?.wraps = true
        separateDetail.maximumNumberOfLines = 2
        generalPage.put(separateDetail, 0, 204, 324, 34)
        separate.state = Preferences.separateShell ? .on : .off
        separate.controlSize = .small
        separate.setAccessibilityLabel("Agentic coding harness")
        generalPage.put(separate, 334, 188, 38, 24)
        generalPage.put(Surface(.line), 0, 252, 372, 1)
        generalPage.put(settingLabel("Check for updates", 13, .medium), 0, 270, 300, 20)
        generalPage.put(settingLabel("Look on GitHub and ask before installing.", 12, .regular, .secondary), 0, 290, 328, 18)
        updates.state = Preferences.checkUpdates ? .on : .off
        updates.controlSize = .small
        updates.setAccessibilityLabel("Check for updates")
        generalPage.put(updates, 334, 276, 38, 24)
        generalPage.put(Surface(.line), 0, 322, 372, 1)
        generalPage.put(settingLabel("Ask to reauthorize permissions", 13, .medium), 0, 336, 300, 20)
        generalPage.put(settingLabel("Offer once after each update.", 12, .regular, .secondary), 0, 356, 328, 18)
        reauthorize.state = Preferences.askReauthorize ? .on : .off
        reauthorize.controlSize = .small
        reauthorize.setAccessibilityLabel("Ask to reauthorize permissions")
        generalPage.put(reauthorize, 334, 342, 38, 24)
        let authorize = generalPage.put(Button("Reauthorize now", bg: .field, radius: 6) { Updater.requestPermissions() }, 0, 382, 132, 30)

        themes.addItem(withTitle: Theme.standard)
        themes.selectItem(at: 0)
        fonts.addItem(withTitle: "System")
        terminalPage.put(settingLabel("Theme", 13, .medium), 0, 18, 120, 20)
        terminalPage.put(themes, 132, 14, 240, 27)
        terminalPage.put(settingLabel("Font", 13, .medium), 0, 58, 120, 20)
        terminalPage.put(fonts, 132, 54, 240, 27)
        themes.setAccessibilityLabel("Theme")
        fonts.setAccessibilityLabel("Font")
        for (index, (title, detail, control, on)) in [
            ("GPU rendering", "Draw terminals with Metal.", gpu, Preferences.gpu),
            ("Shell integration", "Mark prompts in new local zsh tabs.", integration, Preferences.shellIntegration),
            ("Quick terminal", "Press ⌃` in any app to drop down a terminal.", quickTerminal, Preferences.quickTerminal)
        ].enumerated() {
            let y = CGFloat(100 + index * 70)
            terminalPage.put(Surface(.line), 0, y, 372, 1)
            terminalPage.put(settingLabel(title, 13, .medium), 0, y + 14, 300, 20)
            terminalPage.put(settingLabel(detail, 12, .regular, .secondary), 0, y + 34, 328, 18)
            control.state = on ? .on : .off
            control.controlSize = .small
            control.setAccessibilityLabel(title)
            terminalPage.put(control, 334, y + 20, 38, 24)
        }

        let skillIntro = settingLabel("Install the Termy CLI skill so AI agents use the termy command by default when you mention Termy.", 12, .regular, .secondary)
        skillIntro.lineBreakMode = .byWordWrapping
        skillIntro.cell?.wraps = true
        skillIntro.maximumNumberOfLines = 2
        skillPage.put(skillIntro, 0, 2, 372, 34)
        skillPage.put(skillSummary, 0, 50, 188, 18)
        skillPage.put(installAllSkills, 194, 44, 84, 28)
        skillPage.put(uninstallAllSkills, 284, 44, 88, 28)
        installAllSkills.caption?.font = .systemFont(ofSize: 12, weight: .medium)
        uninstallAllSkills.caption?.font = .systemFont(ofSize: 12, weight: .medium)
        skillPage.put(Surface(.line), 0, 82, 372, 1)
        skillPage.put(skillScroll, 0, 92, 372, height - 228)
        skillPage.put(skillFeedback, 0, height - 130, 372, 18)

        put(Surface(.line), 163, height - 58, 415, 1)
        put(footerNote, 184, height - 37, 206, 18)
        let cancel = put(Button("Cancel", bg: .field, radius: 6) { [weak self] in self?.end(.cancel) }, 396, height - 44, 76, 30)
        let save = put(Button("Save", bg: .blueAccent, radius: 6) { [weak self] in self?.save() }, 480, height - 44, 76, 30)
        cancel.keyEquivalent = "\u{1b}"
        save.keyEquivalent = "\r"
        for button in [cancel, save, remove, test, visit, authorize] { button.caption?.font = .systemFont(ofSize: 13, weight: .medium) }
        url.delegate = self
        key.delegate = self
        url.setAccessibilityLabel("Base URL")
        key.setAccessibilityLabel("API key")
        if active == presets.count - 1 { customURL = saved?.baseURL ?? "" }
        updateZoom()
        if chat { select(active ?? 0) } else { showGeneral() }
    }

    required init?(coder: NSCoder) { fatalError() }

    private var draft: ChatSettings {
        if let subscription { return .provider(subscription.rawValue) }
        var base = url.stringValue.trimmed
        while base.hasSuffix("/") { base.removeLast() }
        return .provider(Subscription(rawValue: base) == nil ? base : "")
    }

    private func highlightSidebar(_ selected: Button) {
        for row in [generalRow, terminalRow, skillRow] + rows {
            let active = row === selected
            row.background = active ? .field : .clear
            row.outline(active ? .blueAccent : .clear, 1)
            row.setAccessibilitySelected(active)
        }
    }

    private func showGeneral() {
        window?.makeFirstResponder(nil)
        chatPage.isHidden = true
        generalPage.isHidden = false
        terminalPage.isHidden = true
        skillPage.isHidden = true
        title.stringValue = "General"
        key.hideSecret()
        resetTest()
        highlightSidebar(generalRow)
    }

    func showTerminal() {
        window?.makeFirstResponder(nil)
        chatPage.isHidden = true
        generalPage.isHidden = true
        terminalPage.isHidden = false
        skillPage.isHidden = true
        title.stringValue = "Terminal"
        key.hideSecret()
        resetTest()
        highlightSidebar(terminalRow)
        guard themes.numberOfItems == 1 else { return }
        themes.addItems(withTitles: Theme.load().map(\.name))
        themes.selectItem(withTitle: Preferences.theme)
        if themes.indexOfSelectedItem < 0 { themes.selectItem(at: 0) }
        let manager = NSFontManager.shared
        let families = Set((manager.availableFontNames(with: .fixedPitchFontMask) ?? []).compactMap { NSFont(name: $0, size: 14)?.familyName })
        fonts.addItems(withTitles: families.filter { !$0.hasPrefix(".") }.sorted())
        fonts.selectItem(withTitle: Preferences.font)
        if fonts.indexOfSelectedItem < 0 { fonts.selectItem(at: 0) }
    }

    func showSkills() {
        window?.makeFirstResponder(nil)
        chatPage.isHidden = true
        generalPage.isHidden = true
        terminalPage.isHidden = true
        skillPage.isHidden = false
        title.stringValue = "Termy Skill"
        key.hideSecret()
        resetTest()
        highlightSidebar(skillRow)
        skillFeedback.stringValue = ""
        skillFeedback.toolTip = nil
        renderSkills()
    }

    private func showSkillFeedback(_ message: String, error: Bool = false) {
        skillFeedback.stringValue = message
        skillFeedback.toolTip = message.isEmpty ? nil : message
        skillFeedback.textColor = error ? .systemOrange : .secondary
    }

    private func installSkillTarget(_ target: SkillTarget) {
        let updating = skillInstaller.status(for: target) == .outdated
        do {
            try skillInstaller.install(to: target)
            renderSkills()
            showSkillFeedback("\(updating ? "Updated" : "Installed") in \(target.name).")
        } catch {
            renderSkills()
            showSkillFeedback(error.localizedDescription, error: true)
        }
    }

    private func uninstallSkillTarget(_ target: SkillTarget) {
        do {
            try skillInstaller.uninstall(from: target)
            renderSkills()
            showSkillFeedback("Uninstalled from \(target.name).")
        } catch {
            renderSkills()
            showSkillFeedback(error.localizedDescription, error: true)
        }
    }

    private func installAllSkillTargets() {
        do {
            let changed = try skillInstaller.installAll()
            renderSkills()
            let total = skillInstaller.targets.count
            showSkillFeedback(changed == 0 ? "All \(total) folders are up to date." : "Installed in all \(total) folders.")
        } catch {
            renderSkills()
            showSkillFeedback(error.localizedDescription, error: true)
        }
    }

    private func uninstallAllSkillTargets() {
        do {
            let removed = try skillInstaller.uninstallAll()
            renderSkills()
            showSkillFeedback(removed == 0 ? "Not installed in any folder." : "Uninstalled from \(removed) folder\(removed == 1 ? "" : "s").")
        } catch {
            renderSkills()
            showSkillFeedback(error.localizedDescription, error: true)
        }
    }

    func renderSkills() {
        let origin = skillScroll.contentView.bounds.origin
        let targets = skillInstaller.targets
        let statuses = targets.map { skillInstaller.status(for: $0) }
        let installed = statuses.filter { $0 == .installed }.count
        let outdated = statuses.filter { $0 == .outdated }.count
        let present = installed + outdated
        let total = targets.count
        if present == 0 {
            skillSummary.stringValue = "Not installed"
        } else if outdated > 0 {
            skillSummary.stringValue = "\(present) of \(total) installed · \(outdated) update\(outdated == 1 ? "" : "s")"
        } else {
            skillSummary.stringValue = "Installed in \(installed) of \(total) folders"
        }
        let bulkTitle = present == total && outdated > 0 ? "Update all" : "Install all"
        installAllSkills.caption?.stringValue = bulkTitle
        installAllSkills.needsLayout = true
        installAllSkills.setAccessibilityLabel(bulkTitle)
        installAllSkills.isEnabled = installed < total
        installAllSkills.alphaValue = installAllSkills.isEnabled ? 1 : 0.4
        uninstallAllSkills.isEnabled = present > 0
        uninstallAllSkills.alphaValue = uninstallAllSkills.isEnabled ? 1 : 0.4

        skillList.subviews = []
        let contentHeight = max(skillScroll.bounds.height, CGFloat(targets.count) * 52 - 6)
        skillList.frame.size = NSSize(width: 372, height: contentHeight)
        for (index, target) in targets.enumerated() {
            let state = statuses[index]
            let detected = skillInstaller.isDetected(target)
            let row = skillList.put(Surface(.panel, 8), 0, CGFloat(index) * 52, 372, 46)
            row.toolTip = target.skillFile(in: skillInstaller.home).path
            let icon: NSImageView
            switch state {
            case .installed:
                icon = symbol("checkmark.circle.fill", 13, .systemGreen)
            case .outdated:
                icon = symbol("arrow.triangle.2.circlepath.circle.fill", 13, .systemOrange)
            case .notInstalled:
                icon = symbol("folder", 13, .secondary)
                icon.alphaValue = detected ? 1 : 0.45
            }
            row.put(icon, 11, 15, 16, 16)
            let textWidth: CGFloat = state == .outdated ? 174 : 244
            row.put(settingLabel(target.name, 13, .medium, .ink), 34, 7, textWidth, 18)
            let detail: String
            let detailColor: NSColor
            switch state {
            case .installed:
                detail = "\(target.displayPath) · Installed"
                detailColor = .secondary
            case .outdated:
                detail = "\(target.displayPath) · Update available"
                detailColor = .systemOrange
            case .notInstalled:
                detail = detected ? "\(target.displayPath) · Detected" : target.displayPath
                detailColor = .secondary
            }
            row.put(settingLabel(detail, 11, .regular, detailColor), 34, 25, textWidth, 15)
            switch state {
            case .notInstalled:
                let action = row.put(Button("Install", bg: .field, radius: 6, hint: "Install Termy skill in \(target.name)") { [weak self] in
                    self?.installSkillTarget(target)
                }, 286, 10, 74, 26)
                action.caption?.font = .systemFont(ofSize: 12, weight: .medium)
            case .installed:
                let action = row.put(Button("Uninstall", bg: .field, radius: 6, hint: "Uninstall Termy skill from \(target.name)") { [weak self] in
                    self?.uninstallSkillTarget(target)
                }, 286, 10, 74, 26)
                action.caption?.font = .systemFont(ofSize: 12, weight: .medium)
            case .outdated:
                let update = row.put(Button("Update", bg: .blueAccent, radius: 6, hint: "Update Termy skill in \(target.name)") { [weak self] in
                    self?.installSkillTarget(target)
                }, 216, 10, 64, 26)
                let remove = row.put(Button("Uninstall", bg: .field, radius: 6, hint: "Uninstall Termy skill from \(target.name)") { [weak self] in
                    self?.uninstallSkillTarget(target)
                }, 286, 10, 74, 26)
                update.caption?.font = .systemFont(ofSize: 12, weight: .medium)
                remove.caption?.font = .systemFont(ofSize: 12, weight: .medium)
            }
        }
        skillScroll.contentView.scroll(to: origin)
        skillScroll.reflectScrolledClipView(skillScroll.contentView)
    }

    private func adjustZoom(_ delta: Int) {
        zoom = min(max(zoom + delta, Preferences.zooms.lowerBound), Preferences.zooms.upperBound)
        updateZoom()
    }

    private func updateZoom() {
        zoomValue.stringValue = "\(zoom)%"
        zoomValue.setAccessibilityLabel("Zoom \(zoom) percent")
        smaller.isEnabled = zoom > Preferences.zooms.lowerBound
        larger.isEnabled = zoom < Preferences.zooms.upperBound
        smaller.alphaValue = smaller.isEnabled ? 1 : 0.4
        larger.alphaValue = larger.isEnabled ? 1 : 0.4
    }

    private func select(_ index: Int) {
        let preset = ChatSettings.presets[index]
        window?.makeFirstResponder(nil)
        chatVisited = true
        chatPage.isHidden = false
        generalPage.isHidden = true
        terminalPage.isHidden = true
        skillPage.isHidden = true
        subscription = Subscription(rawValue: preset.url)
        apiPage.isHidden = subscription != nil
        cliPage.isHidden = subscription == nil
        if let subscription {
            signIn.stringValue = "Uses your \(subscription.title) sign-in on this Mac."
            loginCommand.stringValue = subscription.login
        }
        let next = preset.url.isEmpty ? customURL : preset.url
        if subscription != nil {
            url.stringValue = ""
            resetKey()
        } else if next != url.stringValue {
            url.stringValue = next
            resetKey()
        }
        updateSelection()
        if subscription == nil { window?.makeFirstResponder(preset.url.isEmpty ? url : key) }
    }

    private var actionTop: CGFloat { subscription == nil ? 199 : 153 }

    private func placeActions() {
        let top = actionTop
        rule.frame.origin.y = top - 25
        test.frame.origin.y = top
        spinner.frame.origin.y = top + 6
        indicator.frame.origin.y = top + 6
    }

    private func updateSelection() {
        let presets = ChatSettings.presets
        let current = draft
        let index = presets.firstIndex { $0.url == current.baseURL } ?? presets.count - 1
        if index == presets.count - 1 { customURL = url.stringValue }
        title.stringValue = presets[index].name + (subscription == nil ? "" : " subscription")
        codeify.isHidden = presets[index].name != "Codeify"
        let action = subscription == nil ? "Test connection" : "Check sign-in"
        test.caption?.stringValue = action
        test.needsLayout = true
        test.setAccessibilityLabel(action)
        highlightSidebar(rows[index])
        footerNote.stringValue = saved != nil && current.baseURL != saved?.baseURL
            ? "Saving clears chats in all tabs." : ""
        if subscription == nil { updateKey() }
        resetTest()
    }

    private func resetKey() {
        removing = false
        let provider = draft
        key.reset(read: subscription == nil && provider.hasKey ? provider.apiKey : nil)
    }

    private var removingKey: Bool { removing || key.change == "" }

    private func updateKey() {
        let stored = draft.hasKey
        remove.isHidden = !stored
        remove.caption?.stringValue = removingKey ? "Undo" : "Remove key"
        remove.needsLayout = true
        remove.setAccessibilityLabel(remove.caption?.stringValue)
        key.isEnabled = !removing
        key.alphaValue = removing ? 0.45 : 1
        key.eye.isHidden = removing
        keyInfo.stringValue = removingKey ? "Saving will remove the key for this URL." :
            stored ? "Key encrypted on this Mac for this URL." : "Keys are encrypted on this Mac. Leave blank if optional."
        keyInfo.textColor = removingKey ? .systemOrange : .secondary
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === url {
            resetKey()
            updateSelection()
        } else {
            updateKey()
            resetTest()
        }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        (notification.object as? NSTextField)?.superview?.outline(.blueAccent)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        (notification.object as? NSTextField)?.superview?.outline(.field)
    }

    private func resetTest() {
        testTask?.cancel()
        testTask = nil
        spinner.stop()
        spinner.isHidden = true
        indicator.isHidden = true
        test.isEnabled = true
        test.alphaValue = 1
        status.stringValue = ""
        status.textColor = .secondary
        status.toolTip = nil
        placeActions()
        status.frame.origin.y = actionTop + 6
    }

    private func showStatus(_ message: String, success: Bool) {
        resetTest()
        let icon = success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
        indicator.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        indicator.contentTintColor = success ? .systemGreen : .systemOrange
        indicator.isHidden = false
        status.stringValue = message
        status.toolTip = message
        status.textColor = success ? .ink : .systemOrange
        let height = status.sizeThatFits(NSSize(width: 193, height: 64)).height
        status.frame.origin.y = floor(actionTop + 15 - min(height, 64) / 2)
    }

    private func testConnection() {
        window?.makeFirstResponder(nil)
        let provider = draft
        let override = removingKey ? "" : key.change?.trimmed
        resetTest()
        test.isEnabled = false
        test.alphaValue = 0.6
        spinner.isHidden = false
        spinner.start()
        status.stringValue = subscription == nil ? "Fetching models…" : "Checking sign-in…"
        testTask = Task { [weak self] in
            do {
                if let subscription = provider.subscription {
                    try await subscription.checkLogin()
                    guard !Task.isCancelled else { return }
                    self?.showStatus("Signed in with \(provider.name)", success: true)
                    return
                }
                let models = try await provider.models(key: override)
                guard !Task.isCancelled else { return }
                ModelCache.shared.save(models, for: provider.baseURL)
                self?.showStatus("Connected · \(models.count) model\(models.count == 1 ? "" : "s")", success: true)
            } catch {
                guard !Task.isCancelled else { return }
                self?.showStatus(error.localizedDescription, success: false)
            }
        }
    }

    private func end(_ result: NSApplication.ModalResponse) {
        testTask?.cancel()
        window?.makeFirstResponder(nil)
        key.reset()
        guard let window else { return }
        window.sheetParent?.endSheet(window, returnCode: result)
    }

    private func save() {
        window?.makeFirstResponder(nil)
        do {
            if chatVisited { try draft.save(key: key.change?.trimmed ?? "", remove: removingKey) }
            chatSaved = chatVisited
            Preferences.zoom = zoom
            if themes.numberOfItems > 1 {
                Preferences.theme = themes.titleOfSelectedItem ?? Theme.standard
                Preferences.font = fonts.indexOfSelectedItem > 0 ? fonts.titleOfSelectedItem ?? "" : ""
            }
            Preferences.gpu = gpu.state == .on
            Preferences.shellIntegration = integration.state == .on
            Preferences.quickTerminal = quickTerminal.state == .on
            Preferences.shareScreen = share.state == .on
            Preferences.separateShell = separate.state == .on
            Preferences.checkUpdates = updates.state == .on
            Preferences.askReauthorize = reauthorize.state == .on
            end(.OK)
        } catch {
            if chatPage.isHidden { select(ChatSettings.presets.firstIndex { $0.url == draft.baseURL } ?? ChatSettings.presets.count - 1) }
            showStatus(error.localizedDescription, success: false)
        }
    }
}

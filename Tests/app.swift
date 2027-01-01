import AppKit
import SwiftTerm

@main
struct AppCheck {
    @MainActor
    static func wait(_ message: String, until done: () -> Bool) {
        let limit = Date().addingTimeInterval(20)
        while !done() && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(done(), message)
    }

    @MainActor
    static func hosts() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "termy-check-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try Store(file: folder.appending(path: "hosts.json"))
        for i in 0..<6 { try store.update(Host(address: "host\(i).example.org", label: "host\(i)", tags: ["tag\(i)"])) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        let workspace = Workspace(store)
        window.contentView = workspace
        workspace.layoutSubtreeIfNeeded()
        let grid = workspace.grid
        let ids = workspace.hosts.map(\.id)
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ flags: NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with: type, location: grid.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: grid.mouseDown(with: event)
            case .leftMouseDragged: grid.mouseDragged(with: event)
            default: grid.mouseUp(with: event)
            }
        }
        func click(_ id: UUID, _ flags: NSEvent.ModifierFlags = []) {
            let frame = grid.cards[id]!.frame, point = NSPoint(x: frame.midX, y: frame.midY)
            precondition(grid.hitTest(grid.convert(point, to: grid.superview)) === grid, "the grid receives card clicks")
            mouse(.leftMouseDown, point, flags)
            mouse(.leftMouseUp, point, flags)
        }
        func press(_ key: String) {
            grid.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!)
        }
        precondition(grid.marked == [ids[0]] && workspace.inspector?.tags.suggestions.count == 6, "the first host is selected and existing tags are offered")
        click(ids[2])
        precondition(workspace.selected == ids[2] && grid.marked == [ids[2]] && window.firstResponder === grid, "a click selects and focuses")
        click(ids[3], .command)
        precondition(grid.marked == [ids[2], ids[3]], "a command click extends the selection")
        press("\u{1b}")
        precondition(grid.marked == [ids[2]] && workspace.inspector != nil, "Escape returns to one selection")
        press("\u{1b}")
        precondition(workspace.inspector == nil && grid.marked.isEmpty, "Escape closes the editor")
        let first = grid.cards[ids[0]]!.frame, second = grid.cards[ids[1]]!.frame
        mouse(.leftMouseDown, NSPoint(x: 2, y: first.minY - 5))
        mouse(.leftMouseDragged, NSPoint(x: second.midX, y: max(first.midY, second.midY)))
        mouse(.leftMouseUp, NSPoint(x: second.midX, y: max(first.midY, second.midY)))
        precondition(grid.marked == [ids[0], ids[1]], "a drag selects the cards it touches")
        precondition(workspace.markedHosts.map(\.id) == [ids[0], ids[1]], "the selection maps to hosts")
        var removals = 0
        let remove = grid.remove
        grid.remove = { removals += 1 }
        press("\u{7f}")
        precondition(removals == 1, "Backspace asks to delete")
        grid.remove = remove
        workspace.delete(workspace.markedHosts)
        let saved = try Store(file: folder.appending(path: "hosts.json")).hosts
        precondition(saved.map(\.id) == Array(ids[2...]), "only the selection is deleted")
        grid.selectAll(nil)
        precondition(grid.marked == Set(ids[2...]), "select all marks every card")
        workspace.newHost()
        workspace.inspector!.address.stringValue = "draft.example.org"
        workspace.delete([workspace.hosts[0]])
        precondition(workspace.inspector?.address.stringValue == "draft.example.org", "deleting another host keeps unsaved edits")
        let session = Session(destination: .ssh(Host(address: "example.org")), frame: .zero)
        let card = workspace.terminalCard
        workspace.show(session)
        for size in [NSSize(width: 880, height: 590), NSSize(width: 1200, height: 700)] {
            workspace.setFrameSize(size)
            precondition(card.superview === workspace && session.terminal.frame == card.frame.insetBy(dx: 14, dy: 12),
                         "the terminal keeps its padding when resized")
        }
        session.connecting = true
        workspace.updateConnection()
        precondition(workspace.connection.superview === workspace && workspace.connection.frame == card.frame, "the connection screen covers the card")
        workspace.show(nil)
        precondition(card.superview == nil && session.terminal.superview == nil && workspace.connection.superview == nil, "the card leaves with its terminal")
        setenv("SHELL", "/bin/sh", 1)
        workspace.start(.local)
        workspace.start(.local)
        let tabs = workspace.sessions
        defer { Session.closeAll(tabs) }
        func dots() -> Int { workspace.top.subviews.flatMap(\.subviews).filter { ($0 as? Surface)?.frame.width == 8 }.count }
        for tab in tabs { tab.terminal.bellStyle = .visual }
        tabs[0].terminal.feed(text: "\u{07}")
        wait("a bell marks its background tab") { tabs[0].attention && !tabs[1].attention && dots() == 1 }
        workspace.show(tabs[0])
        precondition(!tabs[0].attention && dots() == 0, "showing a tab clears its mark")
        tabs[1].terminal.feed(text: "\u{1b}]9;Done\u{07}")
        wait("a notification marks its background tab") { tabs[1].attention && dots() == 1 }
        let chat = ChatPanel(tabs[0], settings: {})
        func receive(_ answer: ChatMessage) {
            let turn = ChatPanel.Turn("Check", attachments: [], shared: false, model: "test")
            chat.turns = [turn]
            chat.receive(answer, for: turn)
        }
        workspace.show(tabs[1])
        receive(ChatMessage(role: "assistant", content: "Done"))
        precondition(tabs[0].attention && dots() == 1, "a finished AI reply marks its background tab")
        workspace.show(tabs[0])
        workspace.show(tabs[1])
        receive(ChatMessage(role: "assistant", content: "", command: "rm demo"))
        precondition(tabs[0].attention && dots() == 1, "a command waiting for approval marks its background tab")
        workspace.show(tabs[0])
        tabs[1].onAttention?()
        workspace.setFrameSize(NSSize(width: 380, height: 590))
        precondition(dots() == 1, "the session menu shows marks of hidden tabs")
        workspace.closeSession(tabs[1])
        precondition(dots() == 0, "closing a tab drops its mark")
        tabs[0].onAttention?()
        precondition(dots() == 1, "a bell marks the current tab while Termy is inactive")
        workspace.clearAttention()
        precondition(dots() == 0, "returning to Termy clears the current tab's mark")
    }

    @MainActor
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "chatActionsExpanded")
        let call = AgentToolCall.normalize(id: "1", name: "run_command", arguments: ["command": "pwd\nls"])
        assert(call.copyText == "pwd\nls")
        let plan = AgentToolCall.normalize(id: "2", name: "update_plan", arguments: ["todos": [["content": "Check", "status": "pending"]]])
        let turn = ChatPanel.Turn("Check", attachments: [], shared: false, model: "test")
        turn.steps = [ChatPanel.Step(answer: ChatMessage(role: "assistant", content: "", toolCalls: [plan, call])),
                      ChatPanel.Step(answer: ChatMessage(role: "assistant", content: "", command: "date")),
                      ChatPanel.Step(answer: ChatMessage(role: "assistant", content: "Checking disk space", command: "df"))]
        turn.steps[0].executions[0].ran = true
        turn.steps[0].executions[1].ran = true
        turn.steps[1].executions[0].ran = true
        turn.steps[2].executions[0].ran = true
        let local = Session(destination: .local, frame: .zero)
        let panel = ChatPanel(local, settings: {})
        panel.turns = [turn]
        func groups() -> [Button] {
            panel.transcript.subviews.compactMap { $0 as? Button }.filter { $0.caption != nil }
        }
        func copies() -> Int {
            panel.transcript.subviews.flatMap { $0.subviews }.filter { $0.toolTip == "Copy" }.count
        }
        panel.setFrameSize(NSSize(width: 310, height: 560))
        let headers = groups()
        let message = panel.transcript.subviews.first { $0 is ReplyText }!
        assert(headers.count == 2 && copies() == 0)
        assert(headers[0].caption!.stringValue == "Ran 2 commands" && headers[1].caption!.stringValue == "Ran 1 command")
        assert(headers[0].frame.maxY <= message.frame.minY && message.frame.maxY <= headers[1].frame.minY)
        headers[0].run()
        panel.setFrameSize(NSSize(width: 620, height: 560))
        assert(copies() == 2 && ChatPanel.ToolExecution(call: call).expanded)
        groups()[1].run()
        assert(copies() == 3)
        groups()[0].run()
        assert(copies() == 1 && !ChatPanel.ToolExecution(call: call).expanded)
        groups()[1].run()
        func planned(_ status: String, _ content: String = "Check") -> ChatPanel.Step {
            let update = AgentToolCall.normalize(id: "3", name: "update_plan", arguments: ["todos": [["content": content, "status": status]]])
            var step = ChatPanel.Step(answer: ChatMessage(role: "assistant", content: "", toolCalls: [update]))
            step.executions[0].ran = true
            return step
        }
        func planTitles() -> [String] {
            panel.transcript.subviews.flatMap(\.subviews).compactMap { ($0 as? NSTextField)?.stringValue }.filter { $0.hasPrefix("Plan ·") }
        }
        func redraw() { panel.setFrameSize(NSSize(width: panel.frame.width == 620 ? 600 : 620, height: 560)) }
        turn.steps.append(planned("in_progress"))
        turn.activity = "Running…"
        redraw()
        assert(planTitles() == ["Plan · 0/1 done"] && groups().last!.caption!.stringValue == "Running 1 command…")
        func spinner() -> Spinner? { panel.transcript.subviews.flatMap(\.subviews).compactMap { $0 as? Spinner }.first }
        let spinning = spinner()!
        let animation = spinning.layer!.sublayers!.first!.animation(forKey: "spin")
        turn.activity = "Reading tool output"
        redraw()
        assert(spinner() === spinning && spinning.layer!.sublayers!.first!.animation(forKey: "spin") === animation)
        turn.activity = ""
        let followUp = ChatPanel.Turn("Continue", attachments: [], shared: false, model: "test")
        followUp.steps = [planned("completed"), planned("completed")]
        panel.turns.append(followUp)
        redraw()
        assert(planTitles() == ["Plan · 1/1 done"] && spinner() == nil)
        let another = ChatPanel.Turn("Another task", attachments: [], shared: false, model: "test")
        another.steps = [planned("pending", "Different")]
        panel.turns.append(another)
        redraw()
        assert(planTitles() == ["Plan · 1/1 done", "Plan · 0/1 done"])
        let canvas = NSImage(size: NSSize(width: 400, height: 100), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
        let wide = ChatAttachment.fromImage(canvas, name: "wide.png")!
        let steered = ChatPanel.Turn("Start", attachments: [], shared: false, model: "test")
        var ran = ChatPanel.Step(answer: ChatMessage(role: "assistant", content: "", toolCalls: [call]))
        ran.executions[0].ran = true
        ran.executions[0].output = "done"
        ran.delivered = [ChatMessage(role: "user", content: "Use this", attachments: [wide])]
        steered.separate = true
        steered.steps = [ran]
        let sent = steered.messages(recent: true)
        precondition(sent.last?.role == "user" && sent.last?.content == "Use this" && sent.last?.attachments == [wide], "a queued message is sent as a real user message with its image")
        precondition(!sent.dropLast().contains { $0.content.contains("Use this") }, "tool output never carries user text")
        steered.queued = [ChatMessage(role: "user", content: "", attachments: [wide])]
        panel.turns = [steered]
        redraw()
        let images = panel.transcript.subviews.compactMap { $0 as? Button }.filter { $0.toolTip == "Open wide.png" }
        precondition(images.count == 2 && images.allSatisfy { $0.frame.width > $0.frame.height * 2 && $0.frame.maxX <= panel.transcript.bounds.width }, "images keep their shape and open on click")
        precondition(ChatPanel.fitted(NSSize(width: 100, height: 1000), in: NSSize(width: 260, height: 200)) == NSSize(width: 24, height: 200), "tall images fit")
        local.finish()
        defaults.removeObject(forKey: "chatActionsExpanded")
        try hosts()
        let skillHome = FileManager.default.temporaryDirectory.appending(path: "termy-skill-ui-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: skillHome) }
        try FileManager.default.createDirectory(at: skillHome, withIntermediateDirectories: true)
        let skillInstaller = SkillInstaller(home: skillHome)
        let firstTarget = SkillInstaller.targets[0]
        try FileManager.default.createDirectory(at: firstTarget.skillDirectory(in: skillHome), withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: firstTarget.skillFile(in: skillHome))
        let settings = ChatSettingsView(chat: false, skillInstaller: skillInstaller)
        settings.showSkills()
        precondition(!settings.skillPage.isHidden && settings.skillList.subviews.count == SkillInstaller.targets.count, "the skill page lists every target")
        let firstButtons = settings.skillList.subviews[0].subviews.compactMap { $0 as? Button }
        precondition(firstButtons.compactMap { $0.caption?.stringValue } == ["Update", "Uninstall"], "outdated targets offer Update and Uninstall")
        firstButtons[0].run()
        precondition(skillInstaller.status(for: firstTarget) == .installed, "clicking Update refreshes the skill file")
        settings.installAllSkills.run()
        precondition(SkillInstaller.targets.allSatisfy { skillInstaller.status(for: $0) == .installed } && !settings.installAllSkills.isEnabled, "Install all installs every folder")
        settings.uninstallAllSkills.run()
        precondition(SkillInstaller.targets.allSatisfy { skillInstaller.status(for: $0) == .notInstalled } && !settings.uninstallAllSkills.isEnabled, "Uninstall all clears every folder")
        let ssh = Session(destination: .ssh(Host(address: "example.org")), frame: .zero)
        let rejected = "Host key verification failed."
        precondition(ssh.failureReason(rejected) != nil && ssh.changedKey == nil)
        let warning = """
        debug1: Server host key: ssh-ed25519 SHA256:fixture
        @ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @
        Offending ED25519 key in \(Host.knownHosts.path):1
        \(rejected)
        """
        precondition(ssh.failureReason(warning) != nil && ssh.changedKey == "SHA256:fixture")
        let folder = FileManager.default.temporaryDirectory.appending(path: "termy-check-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shell = folder.appending(path: "shell")
        let script = """
        #!/bin/sh
        if [ -e "$0.ran" ]; then echo second-start; exec sleep 60; fi
        touch "$0.ran"
        i=1; while [ $i -le 3000 ]; do echo "line $i"; i=$((i+1)); done
        printf 'below\\033[5A\\033[2;6r\\033[?1049h\\033[?1003h\\033[?1006h\\033[?1004h\\033[?2004h\\033[?1h\\033[>1ufull-screen\\033]0;cut'
        """
        try Data(script.utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
        setenv("SHELL", shell.path, 1)
        let session = Session(destination: .local, frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        defer { session.finish(); session.terminal.terminate() }
        func rows() -> [String] { session.terminal.terminalContentSnapshot(region: .all, buffer: .normal)!.rows.map(\.text) }
        session.start()
        wait("the first session ends") { session.ended }
        precondition(rows().contains("line 1"), "long output keeps its first line")
        session.reconnect()
        wait("the second session prints") { rows().contains("second-start") }
        let text = rows().filter { !$0.isEmpty }
        let expected = (1...3000).map { "line \($0)" } + ["below", "Connection closed. Press ⌘R to reconnect.", "second-start"]
        precondition(text == expected, "a reconnect continues below the old output: \(text.suffix(5))")
        let state = session.terminal.terminalContentSnapshot(region: .viewport)!.inputState
        precondition(!state.isAlternateBuffer && state.mouseMode == .off && !state.focusReportingEnabled && !state.bracketedPasteMode
            && !state.applicationCursor && state.keyboardEnhancementFlags.isEmpty, "a reconnect starts with default input modes")
        let slow = folder.appending(path: "slow"), pids = folder.appending(path: "pids")
        try Data("""
        #!/bin/sh
        if mkdir "$0.ran"; then
            /bin/sh -c 'trap "sleep 0.5; exit" HUP; echo $$ >> "$0"; while :; do sleep 0.1; done' "\(pids.path)" &
        else
            trap '' HUP TERM
        fi
        echo $$ >> "\(pids.path)"
        while :; do sleep 0.1; done
        """.utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: slow.path)
        setenv("SHELL", slow.path, 1)
        func started() -> [pid_t] { ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) } }
        let slowExit = Session(destination: .local, frame: .zero), stubborn = Session(destination: .local, frame: .zero)
        slowExit.start()
        wait("the slow session starts") { started().count == 2 }
        stubborn.start()
        wait("the stubborn session starts") { started().count == 3 }
        precondition(started().allSatisfy(Session.isRunning), "the quit fixtures are running")
        Session.closeAll([session, slowExit])
        precondition(!started().prefix(2).contains(where: Session.isRunning), "quitting waits for programs that exit slowly")
        precondition(!started().contains(where: Session.isRunning), "quitting stops shells that ignore the hangup")
    }
}

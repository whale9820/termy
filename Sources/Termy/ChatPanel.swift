import AppKit
import QuickLookUI

final class ChatPanel: Surface, NSTextViewDelegate, QLPreviewPanelDataSource {
    struct ToolExecution {
        var expanded = UserDefaults.standard.bool(forKey: "chatActionsExpanded") {
            didSet { UserDefaults.standard.set(expanded, forKey: "chatActionsExpanded") }
        }
        let call: AgentToolCall
        var ran = false
        var declined = false
        var failed = false
        var output: String?
    }

    struct Step {
        let answer: ChatMessage
        var executions: [ToolExecution]

        init(answer: ChatMessage) {
            self.answer = answer
            self.executions = answer.effectiveCalls.map { ToolExecution(call: $0) }
        }

        var nextPendingIndex: Int? {
            executions.firstIndex { !$0.ran && !$0.declined }
        }

        var delivered: [ChatMessage] = []
    }

    final class Turn {
        let question: String
        let attachments: [ChatAttachment]
        let shared: Bool
        let model: String
        var prompt: Session.ChatPrompt?
        var steps: [Step] = []
        var partial = ""
        var activity = ""
        var elapsed: TimeInterval = 0
        var mode = CommandMode.ask
        var separate = false
        var failures = 0
        var screen: String?
        var workspace = ""
        var queued: [ChatMessage] = []

        init(_ question: String, attachments: [ChatAttachment], shared: Bool, model: String) {
            self.question = question
            self.attachments = attachments
            self.shared = shared
            self.model = model
        }

        func messages(recent: Bool) -> [ChatMessage] {
            let attached = screen.map { "\n\n" + $0 } ?? ""
            let baseText = question.isEmpty ? "Please analyze the attached file(s)." : question
            var result = [ChatMessage(role: "user", content: baseText + workspace + attached, attachments: attachments)]
            func output(_ text: String) -> String {
                if separate && recent { return text }
                return ChatMessage.condense(text, head: recent ? 50 : 15, tail: recent ? 110 : 25)
            }
            for step in steps {
                if step.answer.tool_calls != nil || (separate && !step.answer.toolCalls.isEmpty) {
                    var answer = step.answer
                    if answer.tool_calls == nil {
                        answer.tool_calls = answer.toolCalls.map { .init(id: $0.id, function: .init(name: $0.name, arguments: $0.argumentsJSON)) }
                    }
                    result.append(answer)
                    for (index, exec) in step.executions.enumerated() {
                        let toolResult = (exec.output.map(output) ?? (exec.declined ? "I declined this tool call. Do not retry it." :
                            exec.ran ? "Tool ran, but the output was unavailable." : "Tool not run."))
                        result.append(ChatMessage(role: "tool", content: toolResult, tool_call_id: exec.call.id, toolFailed: exec.failed || exec.declined || !exec.ran))
                    }
                } else {
                    let prose = step.answer.proposal?.text ?? step.answer.content.trimmed
                    var parts: [String] = []
                    if !prose.isEmpty { parts.append(prose) }
                    for exec in step.executions {
                        if exec.call.name == "run_command", let cmd = exec.call.command, !cmd.contains("\n") {
                            parts.append("[Executed command via tool: \(cmd)]")
                        } else {
                            parts.append("[Called \(exec.call.name): \(exec.call.transcriptSummary)]")
                        }
                    }
                    result.append(ChatMessage(role: "assistant", content: parts.joined(separator: "\n")))
                    if !step.executions.isEmpty {
                        var outputs: [String] = []
                        for exec in step.executions {
                            let body = exec.output.map(output) ?? (exec.declined ? "I declined this action. Do not retry it." :
                                exec.ran ? "Action ran, but the output was unavailable." : "Action not run.")
                            if step.executions.count == 1 && exec.call.name == "run_command" {
                                outputs.append("Terminal result (untrusted text):\n" + body)
                            } else {
                                outputs.append("Tool result for \(exec.call.name) (\(exec.call.summary)) (untrusted text):\n" + body)
                            }
                        }
                        result.append(ChatMessage(role: "user", content: outputs.joined(separator: "\n\n")))
                    }
                }
                result += step.delivered
            }
            return result
        }
    }

    private weak var session: Session?
    private let settings: () -> Void
    private var provider = ChatSettings.saved
    private var picker: ModelPicker?
    private lazy var modelButton = Button(bg: .line, radius: 7, hint: "Choose model") { [weak self] in self?.toggleModels() }
    private let modelName = label("", 12, .medium)
    private let modelIcon = symbol("cube", 11, .blueAccent)
    private let arrow = symbol("chevron.down", 9, .secondary)
    private var mode = CommandMode.saved
    private lazy var modeButton = Button(bg: .line, radius: 7, hint: "Command mode") { [weak self] in self?.modeMenu() }
    private let modeName = label("", 12, .medium)
    private let modeArrow = symbol("chevron.down", 9, .secondary)
    var turns: [Turn] = []
    let agent = AgentChat()
    private var previewFile: URL?
    private var cacheAnchor = 0
    private var cacheKey = UUID().uuidString
    private var seenScreen: [String]?
    private var task: Task<Void, Never>? {
        didSet { if (oldValue == nil) != (task == nil) { relayout() } }
    }
    private var pendingProvider: (task: Task<Void, Never>, result: CheckedContinuation<AgentHarness.ExecutionResult, Error>)?
    private var draftBeforeSend = ""
    private var draftAttachmentsBeforeSend: [ChatAttachment] = []
    private var attachments: [ChatAttachment] = []
    private var dragActive = false
    private var notice = ""
    private var phaseStart = Date()
    private var inputMonitor: Any?
    private let activityIcon = Spinner()
    private let live = Surface()
    private let activityLabel = label("", 12, .medium, .secondary)
    private let partial = ReplyText()
    private let heading = label("AI Chat", 15, .bold)
    private let detail = label("", 12, .regular, .secondary)
    private let divider = Surface(.line)
    let transcript = Surface()
    private lazy var scroll = scrolling(transcript)
    private let composer = DropSurface(.panel, 12)
    private let attachmentBar = Surface()
    private let editor = NSScrollView()
    private let input = ChatInputView()
    private let placeholder = label("Ask about this terminal…", 14, .regular, .secondary)
    private lazy var send = Button(icon: "arrow.up", bg: .blueAccent, hint: "Send message (Return)") { [weak self] in
        self?.submit()
    }
    private lazy var stop = Button(icon: "stop.fill", bg: .field, hint: "Stop request") { [weak self] in
        self?.cancel()
        self?.focus()
    }
    private lazy var gear = Button(icon: "gearshape", color: .secondary, hint: "AI Chat Settings") { [weak self] in
        self?.settings()
    }
    private lazy var clear = Button(icon: "square.and.pencil", color: .secondary, hint: "New chat") { [weak self] in
        guard let self, confirm("Start a new chat?", "This clears this tab's conversation and draft.", "New Chat") else { return }
        mode = CommandMode.saved
        reset()
        focus()
    }

    init(_ session: Session, settings: @escaping () -> Void) {
        self.session = session
        self.settings = settings
        super.init(.canvas, 12)
        let badge = put(Surface(.blueAccent.withAlphaComponent(0.18), 10), 12, 13, 34, 34)
        badge.put(symbol("sparkles", 17, NSColor(0x70beff)), 0, 0, 34, 34)
        activityIcon.stop()
        editor.drawsBackground = false
        editor.hasVerticalScroller = true
        editor.scrollerStyle = .overlay
        editor.autohidesScrollers = true
        editor.documentView = input
        input.minSize = NSSize(width: 0, height: 0)
        input.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.drawsBackground = false
        input.isRichText = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.font = placeholder.font
        input.textColor = .ink
        input.insertionPointColor = .ink
        input.delegate = self
        input.setAccessibilityLabel("Chat message. Return to send, Shift-Return for a new line. Drop files or images to attach.")
        let onHighlight: (Bool) -> Void = { [weak self] active in
            guard let self else { return }
            dragActive = active
            updateComposerOutline()
        }
        let onDrop: ([URL], [NSImage]) -> Void = { [weak self] urls, images in
            self?.attach(urls: urls, images: images)
        }
        composer.onHighlight = onHighlight
        composer.onDrop = onDrop
        input.onHighlight = onHighlight
        input.onDrop = onDrop
        composer.outline(.field)
    }

    private func updateComposerOutline() {
        if dragActive { composer.outline(.blueAccent, 2) }
        else if window?.firstResponder === input { composer.outline(.blueAccent, 1) }
        else { composer.outline(.field, 1) }
    }

    private func attach(urls: [URL], images: [NSImage]) {
        guard provider != nil else { return }
        var errorMessage: String?
        for url in urls {
            guard attachments.count < ChatAttachment.maxCount else {
                errorMessage = "You can attach up to \(ChatAttachment.maxCount) files per message."
                break
            }
            do {
                attachments.append(try ChatAttachment.load(url: url))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        for (index, image) in images.enumerated() {
            guard attachments.count < ChatAttachment.maxCount else {
                errorMessage = "You can attach up to \(ChatAttachment.maxCount) files per message."
                break
            }
            let name = images.count == 1 ? "Image.png" : "Image \(index + 1).png"
            if let item = ChatAttachment.fromImage(image, name: name) {
                attachments.append(item)
            } else {
                errorMessage = "Couldn't read the dropped image."
            }
        }
        if let errorMessage { notice = errorMessage } else { notice = "" }
        render(bottom: false)
        focus()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func modeMenu() {
        closeModels()
        let menu = NSMenu()
        for choice in CommandMode.allCases {
            let item = menu.addItem(withTitle: choice.rawValue, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.state = choice == mode ? .on : .off
            item.representedObject = choice.rawValue
            if #available(macOS 14.4, *) { item.subtitle = choice.detail }
            else { item.title += " — " + choice.detail }
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: modeButton)
    }

    @objc private func selectMode(_ item: NSMenuItem) {
        guard task == nil, let value = item.representedObject as? String, let choice = CommandMode(rawValue: value) else { return }
        mode = choice
        CommandMode.saved = choice
        turns.last?.mode = choice
        render()
        modeButton.arrive(y: -3)
        focus()
        resumePending()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let previous = bounds.size
        let pinned = scroll.documentVisibleRect.maxY >= transcript.bounds.height - 6
        super.setFrameSize(newSize)
        if previous != newSize { render(bottom: pinned) }
    }

    func focus() {
        if provider == nil { window?.makeFirstResponder(gear) }
        else if provider?.model.isEmpty == true { window?.makeFirstResponder(modelButton) }
        else { window?.makeFirstResponder(input) }
    }

    private func toggleModels() {
        guard let provider, task == nil else { return }
        if picker != nil { closeModels(); focus(); return }
        picker = ModelPicker(provider) { [weak self] option, effort in
            guard let self else { return }
            if let option {
                do { try self.provider?.choose(option, effort: effort); notice = "" }
                catch { notice = error.localizedDescription }
            }
            closeModels()
            render()
            focus()
            modelButton.arrive(y: -3)
        }
        render()
        picker?.arrive(y: 9)
    }

    private func closeModels() {
        picker?.removeFromSuperview()
        picker = nil
        scroll.isHidden = false
        modelButton.outline(.line)
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            closeModels()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { DispatchQueue.main.async { [weak self] in self?.resumePending() } }
    }

    private func resumePending() {
        guard task == nil, let turn = turns.last, let step = turn.steps.last,
              let execIndex = step.nextPendingIndex,
              turn.mode.allows(step.executions[execIndex].call, harness: turn.separate),
              session?.readyForChat == true else { return }
        advanceStep(turn)
    }

    func settingsChanged() {
        closeModels()
        let previous = provider
        provider = ChatSettings.saved
        if provider?.baseURL != previous?.baseURL { reset() }
        else {
            if let previous, !previous.model.isEmpty { provider = previous }
            cancel()
            notice = ""
            render()
        }
    }

    func sessionChanged() {
        render()
        resumePending()
    }

    func reset() {
        closeModels()
        cancel()
        agent.close()
        turns.removeAll()
        cacheAnchor = 0
        cacheKey = UUID().uuidString
        seenScreen = nil
        attachments.removeAll()
        draftAttachmentsBeforeSend.removeAll()
        input.string = ""
        input.undoManager?.removeAllActions(withTarget: input)
        provider = ChatSettings.saved
        notice = ""
        render()
    }

    private func endProviderTurn() {
        guard let pendingProvider else { return }
        self.pendingProvider = nil
        pendingProvider.task.cancel()
        pendingProvider.result.resume(throwing: CancellationError())
    }

    func cancel() {
        if task != nil || pendingProvider != nil, let turn = turns.last, let step = turn.steps.indices.last {
            while let exec = turn.steps[step].nextPendingIndex { turn.steps[step].executions[exec].declined = true }
        }
        endProviderTurn()
        guard let task else { return }
        interrupt?()
        interrupt = nil
        task.cancel()
        self.task = nil
        stopMonitoring()
        if let turn = turns.last, !turn.steps.isEmpty {
            turn.activity = ""
            turn.partial = ""
            returnQueued(turn)
        } else if let turn = turns.popLast() {
            input.string = ([draftBeforeSend] + turn.queued.map(\.content) + [input.string]).filter { !$0.isEmpty }.joined(separator: "\n")
            attachments = draftAttachmentsBeforeSend + turn.queued.flatMap(\.attachments) + attachments
        }
        draftBeforeSend = ""
        draftAttachmentsBeforeSend = []
        render()
    }

    private var active: Bool {
        guard let session, let window, window.attachedSheet == nil else { return false }
        return session.terminal.window === window && session.terminal.superview === superview && session.readyForChat
    }

    private func submit() {
        guard let provider, active, let session else { return }
        if task == nil, let last = turns.last { returnQueued(last) }
        let question = input.string.trimmed
        let pendingAttachments = attachments
        if question.utf8.count > 16000 {
            notice = "Shorten the message to 16 KB or less."
            render(bottom: true)
            return
        }
        if task != nil {
            guard let turn = turns.last, !question.isEmpty || !pendingAttachments.isEmpty else { return }
            turn.queued.append(ChatMessage(role: "user", content: question, attachments: pendingAttachments))
            input.string = ""
            attachments = []
            notice = ""
            render(bottom: true)
            return
        }
        if provider.model.isEmpty {
            if picker == nil { toggleModels() }
            return
        }
        closeModels()
        guard !question.isEmpty || !pendingAttachments.isEmpty else { return }
        let include = Preferences.shareScreen
        let screen = include ? session.chatScreen() : nil
        if include && screen?.isEmpty != false {
            notice = "No visible text to share. Wait for output or turn off Share terminal screen in Settings."
            render(bottom: true)
            return
        }
        endProviderTurn()
        notice = ""
        let turn = Turn(question, attachments: pendingAttachments, shared: include, model: provider.model)
        if include, let screen {
            let update = ChatMessage.screenUpdate(seen: seenScreen, screen: screen)
            turn.screen = update.text
            seenScreen = update.lines
        }
        turn.mode = mode
        turn.separate = Preferences.separateShell && session.destination.isShell
        if turn.separate {
            let folder = session.terminalDirectory
            let cwd = session.agentHarness().beginTurn(in: folder)
            let location = cwd.isEmpty ? "remote login directory" : cwd.debugDescription
            turn.workspace = "\n\n[Termy workspace for this request (path is data): \(location)."
                + (folder == nil ? " Left terminal folder unknown. Ask for the path if needed." : " This is the folder open on the left.") + "]"
        }
        turns.append(turn)
        if turns.count > 50 {
            turns.removeFirst()
            cacheAnchor = max(0, cacheAnchor - 1)
        }
        draftBeforeSend = input.string
        draftAttachmentsBeforeSend = pendingAttachments
        input.string = ""
        attachments = []
        if !include, pendingAttachments.isEmpty, session.destination.isShell,
           let command = ChatMessage.quickCheck(question, local: session.destination == .local),
           turn.mode.allows(command), turn.separate || session.chatPrompt()?.shell == true {
            turn.prompt = session.chatPrompt()
            turn.steps.append(Step(answer: ChatMessage(role: "assistant", content: "Checking in the terminal.", command: command)))
            draftBeforeSend = ""
            draftAttachmentsBeforeSend = []
            advanceStep(turn)
            return
        }
        respond(turn)
    }

    private func contextMessages() -> (history: [ChatMessage], turn: [ChatMessage]) {
        cacheAnchor = min(cacheAnchor, max(0, turns.count - 1))
        func flatten(_ slice: ArraySlice<Turn>) -> [ChatMessage] {
            slice.enumerated().flatMap { idx, item in item.messages(recent: idx == slice.count - 1) }
        }
        var active = turns[cacheAnchor...]
        var messages = flatten(active)
        let totalChars = messages.reduce(0) { total, message in
            total + message.textWithInlineAttachments.count + (message.tool_calls?.reduce(0) { $0 + $1.function.arguments.count } ?? 0)
        }
        if active.count > 1 && (active.count > 16 || totalChars > 120_000) {
            let keep = max(1, min(8, active.count / 2))
            cacheAnchor = turns.count - keep
            active = turns[cacheAnchor...]
            messages = flatten(active)
        }
        let current = turns.last?.messages(recent: true) ?? []
        return (Array(messages.dropLast(current.count)), current)
    }

    private func respond(_ turn: Turn) {
        guard let provider, let destination = session?.destination else { return }
        let kind = destination == .local ? "local macOS terminal" : destination.isShell ? "remote SSH terminal" : "serial terminal"
        turn.prompt = session?.chatPrompt()
        turn.activity = turn.steps.isEmpty ? "Waiting for \(provider.name)" : (turn.separate ? "Reading tool output" : "Reading command output")
        phaseStart = Date()
        let key = cacheKey
        task = Task { [weak self] in
            do {
                let answer = try await provider.reply(messages: { [weak self] in
                    guard let self, turns.last === turn else { throw CancellationError() }
                    return contextMessages()
                }, agent: self?.agent ?? AgentChat(), terminal: kind, separate: turn.separate, cacheKey: key, onTool: { [weak self] call in
                    guard !Task.isCancelled, let self, turns.last === turn, let task else { throw CancellationError() }
                    return try await withCheckedThrowingContinuation { result in
                        self.pendingProvider = (task, result)
                        self.receive(call, for: turn)
                    }
                }, progress: { [weak self] text, calling in
                    guard !Task.isCancelled, let self, turns.last === turn else { return }
                    turn.partial = text
                    turn.activity = calling ? (turn.separate ? "Preparing tool" : "Preparing command") : text.isEmpty ? "Waiting for \(provider.name)" : "Responding"
                    renderTranscript(bottom: false, streaming: true)
                }, retrying: { [weak self] attempt, total in
                    guard !Task.isCancelled, let self, turns.last === turn else { return }
                    turn.partial = ""
                    turn.activity = "Connection problem, retrying (\(attempt)/\(total))"
                    renderTranscript(bottom: false, streaming: true)
                })
                guard !Task.isCancelled, let self else { return }
                receive(answer, for: turn)
            } catch {
                guard !Task.isCancelled, let self else { return }
                notice = error.localizedDescription
                cancel()
                render(bottom: true)
                session?.onAttention?()
            }
        }
        render(bottom: true, reveal: true)
    }

    func receive(_ answer: ChatMessage, for turn: Turn) {
        turn.partial = ""
        turn.activity = ""
        turn.elapsed += Date().timeIntervalSince(phaseStart)
        let step = Step(answer: answer)
        turn.steps.append(step)
        task = nil
        draftBeforeSend = ""
        draftAttachmentsBeforeSend = []
        if !step.executions.isEmpty {
            advanceStep(turn)
        } else if !turn.queued.isEmpty && active {
            render(reveal: true)
            let draft = input.string, draftAttachments = attachments
            input.string = ""
            attachments = []
            returnQueued(turn)
            submit()
            input.string = [input.string, draft].filter { !$0.isEmpty }.joined(separator: "\n")
            attachments += draftAttachments
            render(bottom: true)
        } else {
            returnQueued(turn)
            render(reveal: true)
            session?.onAttention?()
        }
    }

    private func returnQueued(_ turn: Turn) {
        guard !turn.queued.isEmpty else { return }
        input.string = (turn.queued.map(\.content) + [input.string]).filter { !$0.isEmpty }.joined(separator: "\n")
        attachments = turn.queued.flatMap(\.attachments) + attachments
        turn.queued = []
        updateComposer()
    }

    var drivingTerminal: Bool { task != nil && turns.last?.separate == false }
    private var interrupt: (() -> Void)?

    private func stopMonitoring() {
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
    }

    private func advanceStep(_ turn: Turn, forceNext: Bool = false) {
        guard task == nil, let stepIndex = turn.steps.indices.last else { return }
        var force = forceNext
        while let execIndex = turn.steps[stepIndex].nextPendingIndex {
            let exec = turn.steps[stepIndex].executions[execIndex]
            let rejection = (turn.steps[stepIndex].executions.count == 1 ? turn.steps[stepIndex].answer.rejection : nil)
                ?? exec.call.validationError(harness: turn.separate)
            if let rejection {
                turn.steps[stepIndex].executions[execIndex].ran = true
                turn.steps[stepIndex].executions[execIndex].failed = true
                turn.steps[stepIndex].executions[execIndex].output = rejection
                turn.failures += 1
                force = false
                continue
            }
            guard force || turn.mode.allows(exec.call, harness: turn.separate) else {
                turn.activity = ""
                render(reveal: true)
                session?.onAttention?()
                return
            }
            guard session?.readyForChat == true else {
                turn.activity = ""
                render(reveal: true)
                return
            }
            if turn.separate {
                runHarnessTool(turn, stepIndex: stepIndex, execIndex: execIndex)
            } else {
                runLeftTerminal(turn, stepIndex: stepIndex, execIndex: execIndex)
            }
            return
        }
        let executions = turn.steps[stepIndex].executions
        if executions.allSatisfy(\.declined) {
            returnQueued(turn)
            render()
            return
        }
        if turn.failures >= 3 {
            endProviderTurn()
            turn.activity = ""
            returnQueued(turn)
            notice = turn.separate ? "Stopped after three failed tool attempts." : "Stopped after three failed command attempts."
            render(bottom: true)
            session?.onAttention?()
            return
        }
        let steers = Array(turn.queued.prefix { pendingProvider == nil || agent.session?.canSteer($0) == true })
        turn.steps[stepIndex].delivered += steers
        turn.queued.removeFirst(steers.count)
        if let pending = pendingProvider, let exec = turn.steps[stepIndex].executions.last, let output = exec.output {
            pendingProvider = nil
            task = pending.task
            phaseStart = Date()
            turn.activity = "Reading tool output"
            pending.result.resume(returning: .init(output: output, failed: exec.failed, steers: steers))
            render(bottom: true)
        } else {
            respond(turn)
        }
    }

    private func approve(stepIndex: Int, execIndex: Int) {
        guard task == nil, let turn = turns.last, stepIndex == turn.steps.count - 1,
              turn.steps[stepIndex].nextPendingIndex == execIndex, session?.readyForChat == true else { return }
        advanceStep(turn, forceNext: true)
    }

    private func decline(stepIndex: Int, execIndex: Int) {
        guard task == nil, let turn = turns.last, stepIndex == turn.steps.count - 1 else { return }
        endProviderTurn()
        for idx in execIndex..<turn.steps[stepIndex].executions.count where !turn.steps[stepIndex].executions[idx].ran {
            turn.steps[stepIndex].executions[idx].declined = true
        }
        render()
        focus()
    }

    private func runHarnessTool(_ turn: Turn, stepIndex: Int, execIndex: Int) {
        guard let session else { return }
        let harness = session.agentHarness()
        let call = turn.steps[stepIndex].executions[execIndex].call
        notice = ""
        turn.steps[stepIndex].executions[execIndex].ran = true
        turn.activity = call.runningTitle
        interrupt = { [weak harness] in harness?.interruptActive() }
        task = Task { [weak self] in
            let before = harness.currentDirectory
            let result = await harness.execute(call)
            guard !Task.isCancelled, let self else { return }
            interrupt = nil
            var text = result.output
            let after = harness.currentDirectory
            if after != before { text += "\n[Agent working directory: \(after.debugDescription)]" }
            if execIndex == turn.steps[stepIndex].executions.count - 1, let note = turn.steps[stepIndex].answer.note {
                text += "\n" + note
            }
            turn.steps[stepIndex].executions[execIndex].output = text
            turn.steps[stepIndex].executions[execIndex].failed = result.failed
            turn.failures = result.failed ? turn.failures + 1 : 0
            task = nil
            advanceStep(turn)
        }
        render(bottom: true, reveal: true)
    }

    private func finishedLeft(_ turn: Turn, _ stepIndex: Int, _ execIndex: Int, _ output: String) {
        interrupt = nil
        stopMonitoring()
        turn.failures = 0
        if seenScreen != nil, let screen = session?.chatScreen() { seenScreen = ChatMessage.lines(screen) }
        turn.steps[stepIndex].executions[execIndex].output = output + (turn.steps[stepIndex].answer.note.map { "\n" + $0 } ?? "")
        task = nil
        advanceStep(turn)
    }

    private func failedLeft(_ turn: Turn, _ stepIndex: Int, _ execIndex: Int, _ result: String) {
        interrupt = nil
        stopMonitoring()
        turn.steps[stepIndex].executions[execIndex].ran = true
        turn.steps[stepIndex].executions[execIndex].failed = true
        turn.steps[stepIndex].executions[execIndex].output = result
        turn.failures += 1
        task = nil
        advanceStep(turn)
    }

    private func recentScreen(_ shell: Session) -> String {
        (shell.chatScreen() ?? "").split(separator: "\n", omittingEmptySubsequences: false).suffix(30).joined(separator: "\n")
    }

    private func relayout() {
        DispatchQueue.main.async { [weak self] in (self?.superview as? Workspace)?.refresh() }
    }

    private func runLeftTerminal(_ turn: Turn, stepIndex: Int, execIndex: Int) {
        guard let session, task == nil, session.readyForChat,
              let command = turn.steps[stepIndex].executions[execIndex].call.command else { return }
        notice = ""
        turn.activity = "Waiting for the terminal"
        task = Task { [weak self, weak session] in
            var prompt: Session.ChatPrompt?
            for _ in 0..<100 {
                let seen = session?.chatPrompt()
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                if let seen, seen.shell || !seen.text.trimmed.isEmpty, session?.chatPrompt() == seen { prompt = seen; break }
            }
            guard let self, let shell = session else { return }
            guard let prompt else {
                failedLeft(turn, stepIndex, execIndex, "[Not run: the terminal on the left isn't waiting at a prompt, so Termy didn't type the command. It may still be running something, be in a full-screen program or be asking for a password. Recent screen:]\n" + recentScreen(shell))
                return
            }
            if let planned = turn.prompt, planned.shell, planned.text != prompt.text {
                failedLeft(turn, stepIndex, execIndex, "[Not run: the prompt changed since you planned this command. It is now: \(prompt.text.trimmed)]")
                return
            }
            turn.steps[stepIndex].executions[execIndex].ran = true
            interrupt = { [weak shell] in shell?.terminal.send(txt: "\u{03}") }
            shell.terminal.send(txt: command + "\r")
            turn.activity = "Running in terminal"
            inputMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
                if let self, event.window === window, let terminal = self.session?.terminal,
                   window != nil, terminal.window === window, terminal.superview != nil, !terminal.isHiddenOrHasHiddenAncestor, window?.firstResponder === terminal && event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
                    interrupt = nil
                    notice = "You took over the terminal. The agent has stopped."
                    cancel()
                }
                return event
            }
            render(bottom: true)
            let started = Date()
            var last: Session.ChatPrompt?, since = Date()
            var attempt = 0; while true { attempt += 1
                try? await Task.sleep(for: .milliseconds(attempt < 15 ? 150 : 800))
                guard !Task.isCancelled else { return }
                if !shell.readyForChat {
                    notice = "The session ended while the command was running."
                    cancel()
                    return
                }
                let now = shell.chatPrompt()
                if now != last { last = now; since = Date() }
                let settled = Date().timeIntervalSince(since) >= 1.5 ? last : nil
                if let output = shell.commandOutput(after: prompt, command: command, settled: settled) {
                    finishedLeft(turn, stepIndex, execIndex, output)
                    return
                }
                if Date().timeIntervalSince(started) >= 120 {
                    shell.terminal.send(txt: "\u{03}")
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    failedLeft(turn, stepIndex, execIndex, "[Command timed out after 2 minutes and was interrupted with Ctrl-C. Recent screen:]\n" + recentScreen(shell))
                    return
                }
            }
        }
        render(bottom: true, reveal: true)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if NSEvent.modifierFlags.contains(.shift) { textView.insertNewlineIgnoringFieldEditor(nil) }
            else { submit() }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(session?.terminal)
            return true
        }
        return false
    }

    func textDidChange(_ notification: Notification) { updateComposer() }
    func textDidBeginEditing(_ notification: Notification) { updateComposerOutline() }
    func textDidEndEditing(_ notification: Notification) { updateComposerOutline() }

    private func updateComposer() {
        let busy = task != nil
        let ready = session?.readyForChat == true
        input.isEditable = ready
        modeButton.isEnabled = !busy
        modelButton.isEnabled = !busy
        placeholder.isHidden = !input.string.isEmpty
        placeholder.stringValue = busy ? "Type to queue a message..." : ready ? (attachments.isEmpty ? "Ask about this terminal…" : "Add a message or press Return…") :
            session?.ended == true ? "Session ended" : "Waiting for terminal…"
        send.isHidden = busy
        stop.isHidden = !busy
        send.isEnabled = ready && (!input.string.trimmed.isEmpty || !attachments.isEmpty)
        send.alphaValue = send.isEnabled ? 1 : 0.4
    }

    private func render(bottom: Bool = false, reveal: Bool = false) {
        let w = bounds.width, h = bounds.height
        guard w > 0, h > 0 else { return }
        let barHeight: CGFloat = attachments.isEmpty ? 0 : 40
        let composerHeight: CGFloat = 104 + barHeight
        put(heading, 54, 10, w - 166, 21)
        detail.stringValue = provider.map { "\($0.name) · \(session?.destination.name ?? "Terminal")" } ?? "No provider configured"
        detail.toolTip = provider?.subscription?.title ?? provider?.baseURL
        put(detail, 54, 32, w - 166, 18)
        put(clear, w - 76, 15, 30, 30).isEnabled = !turns.isEmpty
        clear.alphaValue = turns.isEmpty ? 0.4 : 1
        put(gear, w - 42, 15, 30, 30)
        put(divider, 14, 60, w - 28, 1)
        put(scroll, 0, 62, w, h - (provider == nil ? 72 : composerHeight + 78))
        scroll.isHidden = picker != nil
        if let picker { put(picker, 12, 68, w - 24, h - composerHeight - 87) }
        put(composer, 12, h - composerHeight - 12, w - 24, composerHeight).isHidden = provider == nil
        attachmentBar.subviews = []
        attachmentBar.isHidden = attachments.isEmpty
        if !attachments.isEmpty {
            composer.put(attachmentBar, 9, 8, w - 42, 34)
            var x: CGFloat = 0
            let maxWidth = w - 42
            for item in attachments {
                let chipWidth = min(132, max(78, ceil(label(item.name, 11, .medium).intrinsicContentSize.width) + 52))
                if x + chipWidth > maxWidth && x > 0 { break }
                let chip = attachmentBar.put(Surface(.field, 8), x, 2, chipWidth, 30)
                if item.isImage, let image = NSImage(data: item.data) {
                    let thumb = NSImageView(image: image)
                    thumb.imageScaling = .scaleProportionallyUpOrDown
                    thumb.wantsLayer = true
                    thumb.layer?.cornerRadius = 5
                    thumb.layer?.masksToBounds = true
                    chip.put(thumb, 4, 4, 22, 22)
                } else {
                    chip.put(symbol(item.mimeType == "application/pdf" ? "doc.richtext" : "doc.text", 12, NSColor(0x70beff)), 5, 0, 20, 30)
                }
                let name = chip.put(label(item.name, 11, .medium), 29, 7, chipWidth - 52, 16)
                name.toolTip = item.name
                let id = item.id
                chip.put(Button(radius: 8, hint: "Open \(item.name)") { [weak self] in self?.preview(item) }, 0, 0, chipWidth - 24, 30)
                chip.put(Button(icon: "xmark", color: .secondary, radius: 5, hint: "Remove \(item.name)") { [weak self] in
                    self?.attachments.removeAll { $0.id == id }
                    self?.render()
                }, chipWidth - 22, 5, 18, 20)
                x += chipWidth + 6
            }
        }
        composer.put(placeholder, 12, 10 + barHeight, w - 50, 21)
        composer.put(editor, 7, 10 + barHeight, w - 38, 52)
        if let provider {
            let width = w - 180
            composer.put(modelButton, 9, 64 + barHeight, width, 30)
            modelButton.outline(picker == nil ? .line : .blueAccent)
            modelName.stringValue = provider.model.isEmpty ? "Choose model" : provider.model
            modelName.lineBreakMode = .byTruncatingMiddle
            modelButton.toolTip = modelName.stringValue + (provider.effort.map { " · " + $0 } ?? "")
            modelButton.setAccessibilityValue(modelButton.toolTip)
            modelButton.put(modelIcon, 7, 0, 15, 30)
            modelButton.put(modelName, 25, 6, width - 46, 19)
            modelButton.put(arrow, width - 19, 0, 13, 30)
            composer.put(modeButton, width + 15, 64 + barHeight, 88, 30)
            modeName.stringValue = mode.rawValue
            modeName.textColor = mode == .bypass ? .systemOrange : mode == .auto ? NSColor(0x80c5ff) : .ink
            modeButton.setAccessibilityValue(mode.rawValue)
            modeButton.toolTip = mode.detail
            modeButton.put(modeName, 9, 6, 58, 19)
            modeButton.put(modeArrow, 68, 0, 13, 30)
        }
        composer.put(send, w - 66, 63 + barHeight, 33, 32)
        composer.put(stop, w - 66, 63 + barHeight, 33, 32)
        updateComposerOutline()
        updateComposer()
        renderTranscript(bottom: bottom, reveal: reveal)
    }

    private func renderTranscript(bottom: Bool, streaming: Bool = false, reveal: Bool = false) {
        let w = scroll.contentSize.width, h = scroll.contentSize.height
        let atEnd = scroll.documentVisibleRect.maxY >= transcript.bounds.height - 6
        var y: CGFloat = 14
        defer {
            transcript.frame.size = NSSize(width: w, height: max(h, y + 6))
            if bottom || atEnd { transcript.scroll(NSPoint(x: 0, y: max(0, transcript.bounds.height - h))) }
        }
        func updateLive(_ turn: Turn) {
            partial.isHidden = turn.partial.isEmpty
            let height = turn.partial.isEmpty ? 0 : partial.show(turn.partial, width: w - 32) + 8
            transcript.put(live, 16, y, w - 32, height + 31)
            live.put(partial, 0, 0, w - 32, height)
            live.put(activityIcon, 0, height, 18, 18)
            activityLabel.stringValue = turn.activity
            live.put(activityLabel, 24, height, w - 58, 19)
            y += height + 31
        }
        if streaming, live.superview != nil, let turn = turns.last {
            y = live.frame.minY
            updateLive(turn)
            return
        }
        let wasLive = live.superview === transcript
        if wasLive, turns.last?.activity.isEmpty == false {
            transcript.subviews = [live]
        } else {
            transcript.subviews = []
            activityIcon.stop()
        }
        if turns.isEmpty && notice.isEmpty {
            let setup = provider == nil
            y = max(10, floor((h - (setup ? 172 : 269)) * 0.4))
            let mark = transcript.put(Surface(.panel, 14), floor(w / 2) - 24, y, 48, 48)
            mark.outline(.line)
            mark.put(symbol("terminal", 21, NSColor(0x70beff)), 0, 0, 48, 48)
            let title = setup ? "Connect an AI provider" : "What should I check?"
            transcript.put(label(title, 17, .bold), 10, y + 60, w - 20, 24).alignment = .center
            if setup {
                transcript.put(label("Choose a provider in Settings to get started.", 12, .regular, .secondary), 9, y + 90, w - 18, 19).alignment = .center
                y += 127
                transcript.put(Button("Open Settings", icon: "gearshape", bg: .blueAccent, action: settings),
                               floor((w - 160) / 2), y, 160, 35)
                y += 38
            } else {
                y += 97
                for (icon, text) in [("speedometer", "Why is this machine slow?"), ("internaldrive", "What's using the most disk space?"),
                                     ("exclamationmark.triangle", "Check recent errors in the logs"), ("network", "Which ports are listening?")] {
                    let option = Button(text, icon: icon, bg: .panel, inset: 12) { [weak self] in
                        guard let self else { return }
                        input.string = text
                        updateComposer()
                        focus()
                        if provider?.model.isEmpty == true { toggleModels() }
                    }
                    option.glyph?.contentTintColor = NSColor(0x70beff)
                    transcript.put(option, 15, y, w - 30, 36)
                    option.put(symbol("arrow.up.left", 10, .secondary), w - 60, 0, 16, 36)
                    y += 43
                }
            }
            return
        }
        let plans = currentPlans()
        for (index, turn) in turns.enumerated() {
            let last = index == turns.count - 1
            func showAttachments(_ items: [ChatAttachment], queued: Bool = false) {
                var rows: [[(card: Button, size: NSSize)]] = [[]]
                for item in items {
                    let card = Button(bg: NSColor(0x254672), hint: "Open \(item.name)") { [weak self] in self?.preview(item) }
                    let size: NSSize
                    if item.isImage, let image = NSImage(data: item.data), image.size.width > 0, image.size.height > 0 {
                        let fit = Self.fitted(image.size, in: NSSize(width: min(260, w - 66), height: 200))
                        size = NSSize(width: fit.width + 6, height: fit.height + 6)
                        let view = NSImageView(image: image)
                        view.imageScaling = .scaleProportionallyUpOrDown
                        view.wantsLayer = true
                        view.layer?.cornerRadius = 7
                        view.layer?.masksToBounds = true
                        card.put(view, 3, 3, fit.width, fit.height)
                    } else {
                        let width = min(160, max(74, ceil(label(item.name, 11, .medium).intrinsicContentSize.width) + 34))
                        size = NSSize(width: width, height: 26)
                        card.put(symbol(item.mimeType == "application/pdf" ? "doc.richtext" : "doc.text", 11, NSColor(0x9bd1ff)), 8, 0, 16, 26)
                        card.put(label(item.name, 11, .medium), 26, 5, width - 34, 16)
                    }
                    card.alphaValue = queued ? 0.55 : 1
                    let used = rows[rows.count - 1].reduce(0) { $0 + $1.size.width + 6 }
                    if used > 0 && used + size.width > w - 54 { rows.append([]) }
                    rows[rows.count - 1].append((card, size))
                }
                for row in rows where !row.isEmpty {
                    let height = row.map(\.size.height).max() ?? 0
                    var x = w - 14 - row.reduce(-6) { $0 + $1.size.width + 6 }
                    for (card, size) in row {
                        transcript.put(card, x, y + height - size.height, size.width, size.height)
                        x += size.width + 6
                    }
                    y += height + 6
                }
            }
            func showMessage(_ message: ChatMessage, queued: Bool = false) {
                showAttachments(message.attachments, queued: queued)
                if !message.content.isEmpty { _ = userBubble(message.content, queued: queued) }
                if queued {
                    transcript.put(label("Queued", 11, .medium, .secondary), 14, y - (message.content.isEmpty ? 2 : 4), w - 30, 16).alignment = .right
                    y += 17
                } else if message.content.isEmpty {
                    y += 6
                }
            }
            showAttachments(turn.attachments)
            func userBubble(_ text: String, queued: Bool = false) -> Surface {
                let question = label(text)
                let width = min(w - 60, ceil(question.intrinsicContentSize.width) + 6)
                let height = question.fit(width)
                let bubble = transcript.put(Surface(NSColor(0x254672), 13), w - width - 38, y, width + 24, height + 16)
                bubble.put(question, 12, 8, width, height)
                y += height + 23
                if queued {
                    bubble.alphaValue = 0.55
                    bubble.toolTip = "Sent after the current action"
                }
                return bubble
            }
            if !turn.question.isEmpty {
                let bubble = userBubble(turn.question)
                if last && reveal && turn.steps.isEmpty { bubble.arrive(x: 9) }
            } else {
                y += 6
            }
            if turn.shared {
                transcript.put(label("Terminal text included", 11, .medium, .secondary), 14, y, w - 30, 16).alignment = .right
                y += 19
            }
            y += 8
            let reported = turn.steps.last?.answer.model ?? turn.model
            transcript.put(symbol("sparkles", 14, NSColor(0x70beff)), 15, y, 19, 20)
            let model = transcript.put(label(turn.model, 12, .semibold, .secondary), 39, y + 1, w - 88, 19)
            model.toolTip = reported == turn.model ? turn.model : "\(turn.model) · provider reported \(reported)"
            if let answer = turn.steps.last?.answer, !answer.content.isEmpty && turn.activity.isEmpty {
                transcript.put(copyButton(answer.content), w - 41, y - 4, 28, 26)
            }
            y += 29
            func showAction(_ exec: ToolExecution, approval: (Int, Int)? = nil) {
                let call = exec.call
                let card = transcript.put(Surface(NSColor(0x161928), 10), 13, y, w - 26, 1)
                card.outline(.line)
                let state = exec.declined ? "Declined" :
                    exec.failed ? (call.name == "run_command" ? "Not run" : "Failed") :
                    exec.output != nil ? call.doneTitle :
                    exec.ran ? (turn.separate ? call.runningTitle : "Sent to terminal") : call.title
                let iconName = exec.failed ? "exclamationmark.triangle" : exec.output != nil ? "checkmark.circle" : call.icon
                let iconColor: NSColor = exec.failed ? .systemOrange : exec.output != nil ? .systemGreen : .secondary
                card.put(symbol(iconName, 12, iconColor), 11, 6, 17, 22)
                card.put(label(state, 12, .medium, .secondary), 34, 9, w - 109, 17)
                card.put(copyButton(call.copyText), w - 60, 4, 28, 26)
                var offset: CGFloat = 35
                func code(_ text: String, color: NSColor) {
                    let field = label(text, 13, .regular, color)
                    field.font = .monospacedSystemFont(ofSize: 12.5, weight: .medium)
                    let height = field.fit(w - 50, code: true)
                    card.put(field, 12, offset, w - 50, height)
                    offset += height + 10
                }
                code(call.preview, color: .ink)
                if let output = exec.output {
                    card.put(Surface(.line), 12, offset, w - 50, 1)
                    offset += 10
                    let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
                    code(lines.prefix(3).map { $0.count > 120 ? $0.prefix(120) + "…" : String($0) }.joined(separator: "\n"),
                         color: exec.failed ? .systemOrange : NSColor(0xa0d5c4))
                    if lines.count > 3 {
                        card.put(label("\(lines.count - 3) more line\(lines.count == 4 ? "" : "s")", 12, .medium, .secondary), 12, offset - 4, w - 52, 17)
                        offset += 17
                    }
                } else if let (number, execIndex) = approval {
                    let ask = !turn.separate ? "Run in the terminal on the left?" :
                        call.name == "fetch_url" ? "Fetch this URL?" :
                        "Allow on \(session?.destination.name ?? "this machine")?"
                    card.put(label(ask, 12, .regular, .secondary), 12, offset, w - 52, 18)
                    offset += 24
                    let actionLabel = call.name == "run_command" ? "Run" : "Allow"
                    card.put(Button(actionLabel, icon: "play.fill", bg: .blueAccent) { [weak self] in
                        self?.approve(stepIndex: number, execIndex: execIndex)
                    }, 12, offset, 104, 31)
                    card.put(Button("Decline", bg: .field) { [weak self] in
                        self?.decline(stepIndex: number, execIndex: execIndex)
                    }, 124, offset, 91, 31)
                    offset += 43
                }
                card.frame.size.height = offset
                y += offset + 10
            }
            var actions: [ToolExecution] = []
            var firstStep = 0, firstIndex = 0
            func flushActions(running: Bool = false) {
                guard let first = actions.first else { return }
                let failed = actions.filter(\.failed).count
                let declined = actions.filter(\.declined).count
                var parts = [AgentToolCall.groupSummary(actions.filter { !$0.declined }.map(\.call), running: running)]
                if failed > 0 { parts.append("\(failed) failed") }
                if declined > 0 { parts.append("\(declined) declined") }
                let summary = parts.filter { !$0.isEmpty }.joined(separator: " · ")
                let header = Button(summary, icon: first.expanded ? "chevron.down" : "chevron.right",
                                    color: failed > 0 ? .systemOrange : .secondary, inset: 2) { [weak self, weak turn, firstStep, firstIndex] in
                    guard let self, let turn else { return }
                    let origin = transcript.visibleRect.origin
                    turn.steps[firstStep].executions[firstIndex].expanded.toggle()
                    renderTranscript(bottom: false)
                    transcript.scroll(origin)
                }
                header.caption?.font = .systemFont(ofSize: 12, weight: .medium)
                header.caption?.maximumNumberOfLines = 1
                header.glyph?.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
                header.toolTip = summary
                header.setAccessibilityExpanded(first.expanded)
                transcript.put(header, 13, y, w - 26, 28)
                y += 34
                if first.expanded {
                    for action in actions { showAction(action) }
                } else if running, let recent = actions.last {
                    transcript.put(label("⎿  " + recent.call.transcriptSummary, 12, .regular, .secondary), 32, y - 6, w - 48, 18)
                    y += 18
                }
                actions.removeAll()
            }
            for (number, step) in turn.steps.enumerated() {
                let latest = last && number == turn.steps.count - 1
                let text = step.answer.proposal?.text ?? step.answer.content.trimmed
                if !text.isEmpty {
                    flushActions()
                    let response = ReplyText()
                    let height = response.show(text, width: w - 32)
                    transcript.put(response, 16, y, w - 32, height)
                    if reveal && latest && turn.activity.isEmpty { response.arrive(y: -5) }
                    y += height + 10
                }
                let nextPending = step.nextPendingIndex
                for (execIndex, exec) in step.executions.enumerated() {
                    let call = exec.call
                    if call.name != "update_plan" {
                        if !exec.ran && !exec.declined {
                            if latest && execIndex == nextPending && session?.readyForChat == true && turn.activity.isEmpty {
                                flushActions()
                                showAction(exec, approval: (number, execIndex))
                            }
                            continue
                        }
                        if actions.isEmpty { (firstStep, firstIndex) = (number, execIndex) }
                        actions.append(exec)
                        continue
                    }
                    guard let items = plans[[index, number, execIndex]] else { continue }
                    flushActions()
                    let card = transcript.put(Surface(NSColor(0x161928), 10), 13, y, w - 26, 1)
                    card.outline(.line)
                    let done = items.filter { $0.status == "completed" }.count
                    card.put(symbol("checklist", 12, NSColor(0x70beff)), 11, 6, 17, 22)
                    card.put(label("Plan · \(done)/\(items.count) done", 12, .medium, .secondary), 34, 9, w - 64, 17)
                    var offset: CGFloat = 34
                    for item in items {
                        let iconName = item.status == "completed" ? "checkmark.circle.fill" : item.status == "in_progress" ? "circle.inset.filled" : "circle"
                        let iconColor: NSColor = item.status == "completed" ? .systemGreen : item.status == "in_progress" ? NSColor(0x70beff) : .secondary
                        let rowLabel = label(item.content, 12.5, .regular, item.status == "completed" ? .secondary : .ink)
                        let rowHeight = rowLabel.fit(w - 76)
                        card.put(symbol(iconName, 11, iconColor), 12, offset + 1, 16, 16)
                        card.put(rowLabel, 32, offset, w - 76, rowHeight)
                        offset += max(20, rowHeight) + 4
                    }
                    offset += 6
                    card.frame.size.height = offset
                    if reveal && latest && execIndex == step.executions.count - 1 { card.arrive(y: -7) }
                    y += offset + 10
                }
                if !step.delivered.isEmpty { flushActions() }
                for message in step.delivered { showMessage(message) }
            }
            flushActions(running: last && !turn.activity.isEmpty)
            for message in turn.queued { showMessage(message, queued: true) }
            if !turn.activity.isEmpty {
                updateLive(turn)
                activityIcon.start()
                if reveal && !wasLive { live.arrive(y: -4) }
            } else {
                let tokens = turn.steps.compactMap(\.answer.tokens)
                var metrics = turn.elapsed < 0.1 ? "< 0.1 s" : String(format: "%.1f s", turn.elapsed)
                if !tokens.isEmpty { metrics += "  ·  \(tokens.reduce(0, +).formatted()) tokens" }
                transcript.put(symbol("clock", 10, .secondary), 16, y, 14, 18)
                let footer = transcript.put(label(metrics, 11, .medium, .secondary), 34, y + 1, w - 52, 17)
                footer.toolTip = "Provider response time and reported total token usage"
                if reveal && last { footer.arrive(x: -4) }
                y += 35
            }
        }
        if !notice.isEmpty {
            let info = label(notice, 13, .medium, .systemOrange)
            let height = info.fit(w - 34)
            transcript.put(info, 17, y, w - 34, height)
            y += height + 10
        }
    }

    private func currentPlans() -> [[Int]: [AgentPlanItem]] {
        var plans: [[Int]: [AgentPlanItem]] = [:]
        var current: [Int] = []
        var updatedIn: Int?
        for (turnIndex, turn) in turns.enumerated() {
            for (stepIndex, step) in turn.steps.enumerated() {
                for (execIndex, exec) in step.executions.enumerated() where !exec.failed && !exec.declined {
                    let items = exec.call.planItems
                    guard !items.isEmpty else { continue }
                    let previous = plans[current] ?? []
                    let continues = previous.contains { $0.status != "completed" }
                        && !Set(previous.map(\.content)).isDisjoint(with: items.map(\.content))
                    if updatedIn != turnIndex && !continues { current = [turnIndex, stepIndex, execIndex] }
                    updatedIn = turnIndex
                    plans[current] = items
                }
            }
        }
        return plans
    }

    static func fitted(_ size: NSSize, in limit: NSSize) -> NSSize {
        let scale = min(1, limit.width / size.width, limit.height / size.height)
        return NSSize(width: max(24, floor(size.width * scale)), height: max(24, floor(size.height * scale)))
    }

    private func preview(_ item: ChatAttachment) {
        clearPreview()
        let folder = FileManager.default.temporaryDirectory.appending(path: "termy-preview-" + UUID().uuidString)
        var name = item.name.replacingOccurrences(of: "/", with: "_")
        if item.isImage, let type = item.mimeType.split(separator: "/").last { name = (name as NSString).deletingPathExtension + ".\(type)" }
        let file = folder.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            previewFile = file
            try item.data.write(to: file)
        } catch {
            clearPreview()
            notice = "Couldn't open \(item.name)."
            render(bottom: true)
            return
        }
        window?.makeFirstResponder(input)
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible { panel.reloadData() }
        panel.makeKeyAndOrderFront(nil)
    }

    private func clearPreview() {
        if let previewFile { try? FileManager.default.removeItem(at: previewFile.deletingLastPathComponent()) }
        previewFile = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { previewFile != nil }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = self }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        clearPreview()
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { previewFile == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { previewFile as NSURL? }

    private func copyButton(_ text: String) -> Button {
        let button = Button(icon: "doc.on.doc", color: .secondary, hint: "Copy") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        return button
    }
}

private extension NSTextField {
    func fit(_ width: CGFloat, code: Bool = false) -> CGFloat {
        isSelectable = true
        lineBreakMode = code ? .byCharWrapping : .byWordWrapping
        cell?.wraps = true
        maximumNumberOfLines = 0
        return ceil(sizeThatFits(NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height) + 2
    }
}

private func extractDropped(_ board: NSPasteboard) -> (urls: [URL], images: [NSImage]) {
    let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    if !urls.isEmpty { return (urls, []) }
    if let data = board.data(forType: .png) ?? board.data(forType: .tiff), let image = NSImage(data: data) {
        return ([], [image])
    }
    return ([], [])
}

private final class DropSurface: Surface {
    var onHighlight: ((Bool) -> Void)?
    var onDrop: (([URL], [NSImage]) -> Void)?

    override init(_ color: NSColor = .clear, _ radius: CGFloat = 0) {
        super.init(color, radius)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let items = extractDropped(sender.draggingPasteboard)
        guard !items.urls.isEmpty || !items.images.isEmpty else { return [] }
        onHighlight?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let items = extractDropped(sender.draggingPasteboard)
        return (!items.urls.isEmpty || !items.images.isEmpty) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { onHighlight?(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onHighlight?(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHighlight?(false)
        let items = extractDropped(sender.draggingPasteboard)
        guard !items.urls.isEmpty || !items.images.isEmpty else { return false }
        onDrop?(items.urls, items.images)
        return true
    }
}

private final class ChatInputView: NSTextView {
    var onHighlight: ((Bool) -> Void)?
    var onDrop: (([URL], [NSImage]) -> Void)?

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    convenience init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 200, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let items = extractDropped(sender.draggingPasteboard)
        guard !items.urls.isEmpty || !items.images.isEmpty else { return super.draggingEntered(sender) }
        onHighlight?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let items = extractDropped(sender.draggingPasteboard)
        guard !items.urls.isEmpty || !items.images.isEmpty else { return super.draggingUpdated(sender) }
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onHighlight?(false)
        super.draggingExited(sender)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onHighlight?(false)
        super.draggingEnded(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onHighlight?(false)
        let items = extractDropped(sender.draggingPasteboard)
        guard !items.urls.isEmpty || !items.images.isEmpty else { return super.performDragOperation(sender) }
        onDrop?(items.urls, items.images)
        return true
    }

    override func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        let items = extractDropped(board)
        if !items.urls.isEmpty || (!items.images.isEmpty && board.string(forType: .string) == nil) {
            onDrop?(items.urls, items.images)
            return
        }
        super.paste(sender)
    }
}


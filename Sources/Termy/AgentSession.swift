import Foundation

final class AgentChat {
    private(set) var session: AgentSession?

    func reply(history: [ChatMessage], turn: [ChatMessage], key: AgentSession.Key, onTool: @escaping Subscription.ToolHandler,
               progress: @escaping @MainActor (String, Bool) -> Void) async throws -> ChatMessage {
        if session?.alive != true || session?.key != key {
            close()
            session = try AgentSession(key)
        }
        guard let session else { throw CancellationError() }
        return try await session.reply(history: history, turn: turn, onTool: onTool, progress: progress)
    }

    func close() {
        session?.close()
        session = nil
    }

    deinit { close() }
}

final class AgentSession: @unchecked Sendable {
    typealias Object = [String: Any]

    struct Key: Equatable {
        let provider: Subscription
        let model: String
        let effort: String?
        let instruction: String
        let separate: Bool
    }

    static let cleanup = DispatchGroup()
    let key: Key
    private let process = Process()
    private let socket: ToolSocket
    private let cwd: URL
    private let writer: FileHandle
    private let output: Pipe
    private let lock = NSLock()
    private var closed = false
    private var started = false
    private var fresh = true
    private var buffer = Data()
    private var scanned = 0
    private var deadline = ContinuousClock.now
    private var text = ""
    private var itemStart = 0
    private var nextID = 0
    private var sessionID = ""
    private var turnID = ""
    private var promptID = 0
    private var prompting = false
    private var toolIDs = Set<String>()
    private var pending = Set<String>()
    private var steerIDs = Set<Int>()
    private var agentVersion = ""
    private var lastProgress = Date.distantPast
    private var onTool: Subscription.ToolHandler?
    private var progress: (@MainActor (String, Bool) -> Void)?
    private var idle: Task<Void, Never>?

    private var provider: Subscription { key.provider }

    var alive: Bool { lock.withLock { !closed } && process.isRunning }

    init(_ key: Key) throws {
        self.key = key
        socket = try ToolSocket(separate: key.separate)
        cwd = socket.directory.appending(path: "workspace")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: false)
        let stdin = Pipe()
        output = Pipe()
        writer = stdin.fileHandleForWriting
        try key.provider.configure(process, arguments: try Self.arguments(key, socket: socket, cwd: cwd))
        process.currentDirectoryURL = cwd
        process.standardInput = stdin
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0,
              fcntl(output.fileHandleForReading.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
            throw Issue("Cannot connect to \(key.provider.title).")
        }
        try process.run()
    }

    deinit { close() }

    private static func arguments(_ key: Key, socket: ToolSocket, cwd: URL) throws -> [String] {
        switch key.provider {
        case .codex:
            let off = ["shell_tool", "shell_snapshot", "apps", "plugins", "hooks", "multi_agent", "memories", "image_generation",
                       "code_mode", "apply_patch_freeform"]
            return ["app-server", "--listen", "stdio://", "-c", "model_provider=\"openai\"", "-c", "web_search=\"disabled\"", "-c", "notify=[]"]
                + off.flatMap { ["-c", "features.\($0)=false"] }
        case .claude:
            let servers = AgentToolCall.encodeJSON(["mcpServers": ["termy": ["command": "/usr/bin/nc", "args": ["-U", socket.path]]]])
            return ["--restricted", "--setting-sources", "", "--settings", #"{"disableAllHooks":true}"#, "--disable-slash-commands",
                    "-p", "--tools", "", "--strict-mcp-config", "--mcp-config", servers, "--allowedTools", "mcp__termy",
                    "--permission-mode", "dontAsk", "--no-session-persistence", "--input-format", "stream-json",
                    "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--replay-user-messages",
                    "--system-prompt", key.instruction, "--model", key.model] + (key.effort.map { ["--effort", $0] } ?? [])
        case .antigravity:
            let gemini = socket.directory.appending(path: "gemini")
            try FileManager.default.createDirectory(at: gemini, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let agents = cwd.appending(path: ".agents/agents/termy")
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
            let agent = "---\nname: termy\ndescription: Termy terminal chat assistant.\nmainAgent: true\ntools: []\n---\n" + key.instruction + "\n"
            try Data(agent.utf8).write(to: agents.appending(path: "agent.md"), options: .atomic)
            return ["acp", "--disable-telemetry", "--include-default-customizations=false", "--gemini-dir", gemini.path, "--agent", "termy"]
        case .grok:
            return ["agent", "--no-leader", "--model", key.model] + (key.effort.map { ["--reasoning-effort", $0] } ?? []) + ["stdio"]
        }
    }

    func close() {
        guard lock.withLock({ defer { closed = true }; return !closed }) else { return }
        idle?.cancel()
        try? writer.close()
        guard process.processIdentifier > 0 else { return }
        if process.isRunning { process.terminate() }
        let process = process, id = provider == .grok && UUID(uuidString: sessionID) != nil ? sessionID : nil
        Self.cleanup.enter()
        Task.detached {
            let limit = ContinuousClock.now + .milliseconds(500)
            while process.isRunning && ContinuousClock.now < limit { try? await Task.sleep(for: .milliseconds(10)) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            if let id { _ = try? await Subscription.grok.run(["sessions", "delete", id], timeout: 10) }
            Self.cleanup.leave()
        }
    }

    func canSteer(_ message: ChatMessage) -> Bool {
        switch provider {
        case .codex, .claude: return true
        case .antigravity: return agentVersion.compare("1.5.0", options: .numeric) != .orderedAscending
        case .grok: return !message.attachments.contains { $0.textContent == nil }
        }
    }

    func reply(history: [ChatMessage], turn: [ChatMessage], onTool: @escaping Subscription.ToolHandler,
               progress: @escaping @MainActor (String, Bool) -> Void) async throws -> ChatMessage {
        idle?.cancel()
        self.onTool = onTool
        self.progress = progress
        defer {
            self.onTool = nil
            self.progress = nil
        }
        do {
            let answer = try await withTaskCancellationHandler {
                try await exchange(history: history, turn: turn)
            } onCancel: {
                self.close()
            }
            idle = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(600)) } catch { return }
                self?.close()
            }
            return answer
        } catch {
            close()
            try Task.checkCancellation()
            throw error
        }
    }

    private func exchange(history: [ChatMessage], turn: [ChatMessage]) async throws -> ChatMessage {
        deadline = .now + .seconds(120)
        text = ""
        itemStart = 0
        pending = []
        steerIDs = []
        turnID = ""
        if !started {
            async let login: Void = provider.checkLogin()
            try await start()
            try await login
            started = true
        }
        var content: [Object] = []
        if fresh {
            if provider == .grok { content += blocks(ChatMessage(role: "user", content: key.instruction)) }
            if !history.isEmpty {
                let media = history.last { !$0.attachments.isEmpty }?.attachments.filter { $0.textContent == nil } ?? []
                content += blocks(ChatMessage(role: "user", content: try Subscription.transcriptText(history), attachments: media))
            }
        }
        if let question = turn.first { content += blocks(question) }
        if turn.count > 1 {
            content += blocks(ChatMessage(role: "user", content: try Subscription.transcriptText(Array(turn.dropFirst()))))
        }
        fresh = false
        prompting = true
        defer { prompting = false }
        switch provider {
        case .claude: try sendClaude(content)
        case .codex:
            var params: Object = ["threadId": sessionID, "input": content]
            params["effort"] = key.effort
            let result = try await request("turn/start", params)
            guard let id = (result["turn"] as? Object)?["id"] as? String else { throw Issue("Couldn’t start the Codex chat.") }
            turnID = id
        case .antigravity, .grok: promptID = try send("session/prompt", ["sessionId": sessionID, "prompt": content])
        }
        while try await !handle(next()) {}
        guard !text.trimmed.isEmpty else { throw Issue("\(provider.title) ended the turn without an answer.") }
        if provider == .grok && !pending.isEmpty { close() }
        return ChatMessage(role: "assistant", content: text.trimmed, allowsProposal: false)
    }

    private func start() async throws {
        let info = ["name": "termy", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"]
        switch provider {
        case .claude: return
        case .codex:
            _ = try await request("initialize", ["clientInfo": info, "capabilities": ["experimentalApi": true]])
            try write(["method": "initialized", "params": [:]])
            guard let config = try await request("config/read", [:])["config"] as? Object else { throw Issue("Cannot read the Codex configuration.") }
            let disabled = (config["mcp_servers"] as? Object ?? [:]).mapValues { _ in ["enabled": false] }
            let result = try await request("thread/start", [
                "model": key.model, "ephemeral": true, "approvalPolicy": "never", "sandbox": "read-only",
                "baseInstructions": key.instruction, "config": ["mcp_servers": disabled],
                "isolatedDynamicTools": true,
                "developerInstructions": "Use Termy tools for requested changes. Termy handles approvals and runs tools with the terminal user's permissions, independently of the Codex sandbox. Report access errors based on tool results.",
                "dynamicTools": AgentToolCall.mcpTools(separate: key.separate).map { $0.merging(["type": "function"]) { value, _ in value } },
                "environments": []
            ])
            guard let id = (result["thread"] as? Object)?["id"] as? String else { throw Issue("Couldn’t start the Codex chat.") }
            sessionID = id
        case .antigravity, .grok:
            let result = try await request("initialize", ["protocolVersion": 1, "clientCapabilities": [:], "clientInfo": info])
            guard result["protocolVersion"] as? Int == 1 else { throw Issue("Unsupported ACP version from \(provider.title).") }
            agentVersion = (result["agentInfo"] as? Object)?["version"] as? String ?? ""
            var params: Object = ["cwd": cwd.path, "mcpServers": [socket.server]]
            if provider == .grok {
                if (result["authMethods"] as? [Object])?.contains(where: { $0["id"] as? String == "cached_token" }) == true {
                    _ = try await request("authenticate", ["methodId": "cached_token", "_meta": ["headless": true]])
                }
                params["_meta"] = ["yoloMode": false, "autoMode": false]
            }
            var session = try await request("session/new", params)
            guard let id = session["sessionId"] as? String, !id.isEmpty else { throw Issue("Could not start the ACP session.") }
            sessionID = id
            var applied = Set<String>()
            var changes = ACP.configuration(session, model: key.model, effort: key.effort, provider: provider)
            while !changes.isEmpty {
                let (method, change) = changes.removeFirst()
                applied.insert(ACP.configKey(method, change))
                let result = try await request(method, change.merging(["sessionId": id]) { value, _ in value })
                if result["configOptions"] != nil {
                    session = result
                    changes = ACP.configuration(session, model: key.model, effort: key.effort, provider: provider, applied: applied)
                }
            }
        }
    }

    func blocks(_ message: ChatMessage) -> [Object] {
        var body = message.textWithInlineAttachments
        var media: [Object] = []
        for item in message.attachments where item.textContent == nil {
            let data = item.data.base64EncodedString()
            switch provider {
            case .codex where item.isImage:
                media.append(["type": "image", "url": "data:\(item.mimeType);base64,\(data)"])
            case .claude where item.isImage || item.mimeType == "application/pdf":
                media.append(["type": item.isImage ? "image" : "document",
                              "source": ["type": "base64", "media_type": item.mimeType, "data": data]])
            case .antigravity where item.isImage, .grok where item.isImage:
                let image = provider == .grok ? item.compactImage() : (data: item.data, mimeType: item.mimeType)
                media.append(["type": "image", "mimeType": image.mimeType, "data": image.data.base64EncodedString()])
            case .antigravity, .grok:
                media.append(["type": "resource", "resource": ["uri": "termy://attachment/\(item.id)", "mimeType": item.mimeType, "blob": data]])
            default:
                body += "\n\n[Attached file \(item.name) can't be opened by \(provider.title).]"
            }
        }
        guard !body.trimmed.isEmpty else { return media }
        var block: Object = ["type": "text", "text": body]
        if provider == .codex { block["text_elements"] = [] }
        return [block] + media
    }

    private func steer(_ message: ChatMessage) throws {
        let content = blocks(message)
        switch provider {
        case .claude: try sendClaude(content, priority: "next")
        case .codex: steerIDs.insert(try send("turn/steer", ["threadId": sessionID, "expectedTurnId": turnID, "input": content]))
        case .antigravity: promptID = try send("session/prompt", ["sessionId": sessionID, "prompt": content])
        case .grok:
            let id = UUID().uuidString.lowercased()
            pending.insert(id)
            steerIDs.insert(try send("_x.ai/interject", ["sessionId": sessionID, "interjectionId": id, "text": message.textWithInlineAttachments]))
        }
    }

    private func call(_ message: ChatMessage) async throws -> AgentHarness.ExecutionResult {
        guard let onTool else { throw Issue("Unexpected tool request outside the active turn.") }
        let result = try await onTool(message)
        for message in result.steers { try steer(message) }
        text = ""
        itemStart = 0
        deadline = .now + .seconds(120)
        return result
    }

    private func write(_ message: Object) throws { try writer.write(contentsOf: ACP.line(message)) }

    private func send(_ method: String, _ params: Object) throws -> Int {
        nextID += 1
        try writer.write(contentsOf: ACP.request(nextID, method, params))
        return nextID
    }

    private func sendClaude(_ content: [Object], priority: String? = nil) throws {
        let id = UUID().uuidString.lowercased()
        pending.insert(id)
        var line: Object = ["type": "user", "uuid": id, "session_id": "", "parent_tool_use_id": NSNull(),
                            "message": ["role": "user", "content": content]]
        line["priority"] = priority
        try write(line)
    }

    private func request(_ method: String, _ params: Object) async throws -> Object {
        let id = try send(method, params)
        while true {
            let event = try await next()
            if event["method"] == nil, event["id"] as? Int == id {
                if let error = event["error"] as? Object { throw ACP.failure(error, provider: provider) }
                return event["result"] as? Object ?? [:]
            }
            if try await handle(event) { throw Issue("\(provider.title) ended the turn early.") }
        }
    }

    private func next() async throws -> Object {
        let fd = output.fileHandleForReading.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 65536)
        while true {
            try Task.checkCancellation()
            if let end = buffer[(buffer.startIndex + scanned)...].firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[(end + 1)...])
                scanned = 0
                if let event = try? JSONSerialization.jsonObject(with: line) as? Object { return event }
                continue
            }
            scanned = buffer.count
            let count = read(fd, &bytes, bytes.count)
            if count > 0 {
                deadline = .now + .seconds(120)
                guard buffer.count + count <= 256 * 1024 * 1024 else { throw Issue("Reply too large.") }
                buffer.append(bytes, count: count)
                continue
            }
            if count == 0 || (errno != EAGAIN && errno != EINTR) {
                throw Retryable(errorDescription: "\(provider.title) disconnected during the turn.", after: nil)
            }
            if try await socket.poll(active: prompting, text: text, onTool: { try await self.call($0) }) {
                deadline = .now + .seconds(120)
                continue
            }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func append(_ delta: String?) async throws {
        guard prompting, let delta, !delta.isEmpty else { return }
        text += delta
        guard text.utf8.count <= 64000 else { throw Issue("Reply too large. Ask for a shorter answer.") }
        if Date().timeIntervalSince(lastProgress) >= 0.075 { await report(false) }
    }

    private func report(_ calling: Bool) async {
        await progress?(text, calling)
        lastProgress = Date()
    }

    private func handle(_ event: Object) async throws -> Bool {
        if event["method"] == nil, let id = event["id"] as? Int, steerIDs.remove(id) != nil {
            if let error = event["error"] as? Object { throw ACP.failure(error, provider: provider) }
            return false
        }
        switch provider {
        case .claude: return try await handleClaude(event)
        case .codex: return try await handleCodex(event)
        case .antigravity, .grok: return try await handleACP(event)
        }
    }

    private func handleClaude(_ event: Object) async throws -> Bool {
        switch event["type"] as? String {
        case "user":
            if let id = event["uuid"] as? String { pending.remove(id.lowercased()) }
        case "stream_event":
            let chunk = event["event"] as? Object ?? [:]
            if (chunk["content_block"] as? Object)?["type"] as? String == "tool_use" { await report(true) }
            if let delta = chunk["delta"] as? Object, delta["type"] as? String == "text_delta" { try await append(delta["text"] as? String) }
        case "result":
            guard event["is_error"] as? Bool != true, event["subtype"] as? String == "success" else {
                let details = [event["result"] as? String] + (event["errors"] as? [String] ?? [])
                throw ACP.failure(["message": details.compactMap { $0 }.joined(separator: " ")], provider: provider)
            }
            guard pending.isEmpty else {
                if !text.isEmpty { text += "\n\n" }
                return false
            }
            if text.trimmed.isEmpty { text = event["result"] as? String ?? "" }
            return true
        default: break
        }
        return false
    }

    private func handleCodex(_ event: Object) async throws -> Bool {
        let method = event["method"] as? String
        let params = event["params"] as? Object ?? [:]
        if let id = event["id"], let method {
            guard method == "item/tool/call", prompting, let name = params["tool"] as? String else {
                try write(["id": id, "error": ["code": -32601, "message": "Use Termy tools."]])
                return false
            }
            let tool = AgentToolCall.normalize(id: params["callId"] as? String ?? "", name: name, arguments: params["arguments"] as? Object ?? [:])
            let result = try await call(ChatMessage(role: "assistant", content: text, toolCalls: [tool]))
            try write(["id": id, "result": ["contentItems": [["type": "inputText", "text": result.output]], "success": !result.failed]])
            return false
        }
        let item = params["item"] as? Object
        switch method {
        case "item/started" where item?["type"] as? String == "agentMessage":
            if !text.isEmpty { text += "\n\n" }
            itemStart = text.count
        case "item/agentMessage/delta": try await append(params["delta"] as? String)
        case "item/completed" where item?["type"] as? String == "agentMessage":
            text = String(text.prefix(itemStart))
            try await append(item?["text"] as? String)
        case "turn/completed":
            let turn = params["turn"] as? Object ?? [:]
            guard turnID.isEmpty || turn["id"] as? String == turnID else { return false }
            guard turn["status"] as? String == "completed" else {
                let error = turn["error"] as? Object
                let code = error?["codexErrorInfo"].map { String(describing: $0) } ?? ""
                if ["serverOverloaded", "ConnectionFailed", "Disconnected", "internalServerError"].contains(where: code.contains) {
                    throw Retryable(errorDescription: "\(provider.title) is temporarily unavailable.", after: nil)
                }
                throw ACP.failure(["message": error?["message"] as? String ?? "The turn did not finish."], provider: provider)
            }
            return true
        default: break
        }
        return false
    }

    private func handleACP(_ event: Object) async throws -> Bool {
        let params = event["params"] as? Object ?? [:]
        guard let method = event["method"] as? String else {
            guard prompting, event["id"] as? Int == promptID else { return false }
            if let error = event["error"] as? Object { throw ACP.failure(error, provider: provider) }
            guard (event["result"] as? Object)?["stopReason"] as? String == "end_turn" else {
                throw Issue("\(provider.title) ended the turn without a complete answer.")
            }
            return true
        }
        if let id = event["id"] {
            if prompting, method == "session/request_permission", params["sessionId"] as? String == sessionID {
                try write(["id": id, "result": ACP.permission(params, pending: toolIDs)])
            } else {
                try write(["id": id, "error": ["code": -32601, "message": "Use Termy MCP tools."]])
            }
            return false
        }
        if method == "_x.ai/session/steer_settled", params["state"] as? String == "delivered", let id = params["interjectionId"] as? String {
            pending.remove(id)
        }
        guard method == "session/update", params["sessionId"] as? String == sessionID, let update = params["update"] as? Object else { return false }
        let kind = update["sessionUpdate"] as? String
        if let id = update["toolCallId"] as? String {
            if kind == "tool_call", ACP.termyTool(update) {
                toolIDs.insert(id)
                if prompting { await report(true) }
            }
            if ["completed", "failed"].contains(update["status"] as? String ?? "") { toolIDs.remove(id) }
            if update["title"] as? String == "mcp__termy__startup", update["status"] as? String == "failed" {
                throw Issue("The ACP agent could not connect to Termy tools.")
            }
        }
        if kind == "agent_message_chunk" { try await append((update["content"] as? Object)?["text"] as? String) }
        return false
    }
}

import Foundation
import Darwin

private final class ToolSocket {
    let directory: URL
    let path: String
    private let listener: Int32
    private var peers: [(fd: Int32, buffer: Data)] = []

    init() throws {
        let root = URL(fileURLWithPath: "/private/tmp/termy-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        directory = root
        let location = root.appending(path: "tools").path
        path = location
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let length = socklen_t(MemoryLayout.size(ofValue: address))
        address.sun_len = UInt8(length)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: location.utf8) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        listener = fd
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
        }
        guard fd >= 0, bound == 0, listen(fd, 8) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            throw Issue("Could not start the private Termy tool connection.")
        }
    }

    deinit {
        for peer in peers where peer.fd >= 0 { close(peer.fd) }
        if listener >= 0 { close(listener) }
        try? FileManager.default.removeItem(at: directory)
    }

    var server: [String: Any] {
        ["name": "termy", "command": "/usr/bin/nc", "args": ["-U", path], "env": []]
    }

    func poll(active: Bool, text: String, onTool: Subscription.ToolHandler) async throws -> (handled: Bool, called: Bool) {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 && (errno == EAGAIN || errno == EINTR) { break }
            var uid: uid_t = 0, gid: gid_t = 0
            guard client >= 0, getpeereid(client, &uid, &gid) == 0, uid == getuid(),
                  fcntl(client, F_SETNOSIGPIPE, 1) == 0 else {
                if client >= 0 { close(client) }
                throw Issue("Cannot connect to the Termy tools.")
            }
            peers.append((client, Data()))
        }
        var handled = false
        var bytes = [UInt8](repeating: 0, count: 16384)
        var index = 0
        while index < peers.count {
            var closed = false
            while true {
                let count = recv(peers[index].fd, &bytes, bytes.count, MSG_DONTWAIT)
                if count < 0 && (errno == EAGAIN || errno == EINTR) { break }
                if count == 0 {
                    closed = true
                    break
                }
                guard count > 0, peers[index].buffer.count + count <= 2_000_000 else {
                    throw Issue("Invalid Termy tool request.")
                }
                peers[index].buffer.append(bytes, count: count)
            }
            while let end = peers[index].buffer.firstIndex(of: 10) {
                let line = peers[index].buffer[..<end]
                peers[index].buffer.removeSubrange(...end)
                handled = true
                guard let message = try JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = message["id"], id is String || id is Int else { continue }
                let calling = message["method"] as? String == "tools/call"
                guard !calling || active else { throw Issue("Unexpected tool request outside the active turn.") }
                let result = try await Subscription.mcpResult(message, requestID: String(describing: id), text: text, onTool: onTool)
                var response: ACP.Object = ["id": id]
                if let result { response["result"] = result }
                else { response["error"] = ["code": -32601, "message": "Method not found"] }
                var data = try ACP.line(response)
                let deadline = ContinuousClock.now + .seconds(10)
                while !data.isEmpty {
                    try Task.checkCancellation()
                    let count = data.withUnsafeBytes { send(peers[index].fd, $0.baseAddress, $0.count, MSG_DONTWAIT) }
                    if count < 0 && (errno == EAGAIN || errno == EINTR) && ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(5))
                        continue
                    }
                    guard count > 0 else { throw Issue("Could not return the tool result.") }
                    data.removeFirst(count)
                }
                if calling { return (true, true) }
            }
            if closed {
                close(peers[index].fd)
                peers.remove(at: index)
            } else {
                index += 1
            }
        }
        return (handled, false)
    }
}

struct ACP {
    typealias Object = [String: Any]

    static func line(_ message: Object) throws -> Data {
        var packet = message
        packet["jsonrpc"] = "2.0"
        var data = try JSONSerialization.data(withJSONObject: packet, options: [.withoutEscapingSlashes])
        data.append(10)
        return data
    }

    static func request(_ id: Int, _ method: String, _ params: Object) throws -> Data {
        try line(["id": id, "method": method, "params": params])
    }

    static func termyTool(_ call: Object) -> Bool {
        if let input = call["rawInput"] as? Object,
           let server = (input["server"] as? String) ?? (input["ServerName"] as? String) {
            let tool = (input["tool"] as? String) ?? (input["ToolName"] as? String) ?? ""
            return server == "termy" && AgentToolCall.allNames.contains(tool)
        }
        if let input = call["rawInput"] as? Object, let name = input["tool_name"] as? String {
            return AgentToolCall.allNames.contains { name == "termy__\($0)" }
        }
        let name = call["title"] as? String ?? ""
        return AgentToolCall.allNames.contains { tool in
            ["termy__\(tool)", "mcp__termy__\(tool)", "termy/\(tool)", "termy: \(tool)", "termy - \(tool)"].contains(name)
        }
    }

    static func permission(_ params: Object, pending: Set<String>) -> Object {
        let call = params["toolCall"] as? Object ?? [:]
        let allowed = termyTool(call) || pending.contains(call["toolCallId"] as? String ?? "")
        let options = params["options"] as? [Object] ?? []
        if let option = options.first(where: { $0["kind"] as? String == (allowed ? "allow_once" : "reject_once") }),
           let id = option["optionId"] as? String {
            return ["outcome": ["outcome": "selected", "optionId": id]]
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    static func configKey(_ method: String, _ params: Object) -> String {
        if let id = params["configId"] as? String { return "\(method):\(id)" }
        return method
    }

    static func configuration(_ session: Object, model: String, effort: String?, provider: Subscription,
                              applied: Set<String> = []) -> [(String, Object)] {
        let options = session["configOptions"] as? [Object] ?? []
        var changes: [(String, Object)] = []
        func set(_ option: Object, _ value: String) {
            guard let id = option["id"] as? String, option["currentValue"] as? String != value else { return }
            let params: Object = ["configId": id, "value": value]
            guard !applied.contains(configKey("session/set_config_option", params)) else { return }
            if let choices = option["options"] as? [Object], !choices.isEmpty,
               option["category"] as? String != "model", id != "model",
               !choices.contains(where: { $0["value"] as? String == value }) {
                return
            }
            changes.append(("session/set_config_option", params))
        }
        if let mode = options.first(where: { $0["category"] as? String == "mode" }) {
            if provider == .codex { set(mode, "read-only") }
            if provider == .claude || provider == .antigravity { set(mode, "default") }
        }
        if let option = options.first(where: { $0["category"] as? String == "model" || $0["id"] as? String == "model" }) {
            set(option, model)
        } else if !applied.contains("session/set_model") {
            let target = provider == .antigravity ? (effort.map { "\(model)-\($0)" } ?? model) : model
            if let models = session["models"] as? Object, models["currentModelId"] as? String != target {
                changes.append(("session/set_model", ["modelId": target]))
            } else if provider == .antigravity && session["models"] == nil {
                changes.append(("session/set_model", ["modelId": target]))
            }
        }
        if let effort, let option = options.first(where: {
            $0["category"] as? String == "thought_level" || ["reasoning_effort", "effort", "thought_level"].contains($0["id"] as? String ?? "")
        }) {
            set(option, effort)
        }
        return changes
    }

    static func failure(_ error: Object, provider: Subscription) -> Error {
        let message = error["message"] as? String ?? "ACP request failed."
        let lower = message.lowercased()
        if error["code"] as? Int == -32000 || ["not logged into", "not signed in", "not authenticated", "authentication required"].contains(where: lower.contains) {
            return Issue("Run \(provider.login) in Terminal and sign in with your subscription.")
        }
        if ["429", "500", "502", "503", "504", "timeout", "timed out", "rate limit", "overloaded",
            "model_capacity_exhausted", "capacity", "temporarily unavailable", "connection"].contains(where: lower.contains) {
            return Retryable(errorDescription: "\(provider.title) is temporarily unavailable.", after: nil)
        }
        return Issue("\(provider.title): \(message.prefix(300))")
    }
}

extension Subscription {
    func acpReply(_ command: String, instruction: String, prompt: String, media: [ChatAttachment], model: String, effort: String?,
                  loginCheck: Task<Void, Error>, onTool: ToolHandler, progress: @MainActor (String, Bool) -> Void) async throws -> ChatMessage {
        defer { loginCheck.cancel() }
        let socket = try ToolSocket()
        let cwd = socket.directory.appending(path: "workspace")
        try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: false)
        let args: [String]
        let promptText: String
        switch self {
        case .grok:
            args = ["agent", "--no-leader", "--model", model] + (effort.map { ["--reasoning-effort", $0] } ?? []) + ["stdio"]
            promptText = instruction + "\n\n" + prompt
        case .antigravity:
            let geminiDir = socket.directory.appending(path: "gemini")
            try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let agents = cwd.appending(path: ".agents/agents/termy")
            try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
            let agent = "---\nname: termy\ndescription: Termy terminal chat assistant.\nmainAgent: true\ntools: []\n---\n" + instruction + "\n"
            try Data(agent.utf8).write(to: agents.appending(path: "agent.md"), options: .atomic)
            args = ["acp", "--disable-telemetry", "--include-default-customizations=false", "--gemini-dir", geminiDir.path, "--agent", "termy"]
            promptText = prompt
        case .codex, .claude:
            args = []
            promptText = instruction + "\n\n" + prompt
        }
        var blocks: [ACP.Object] = [["type": "text", "text": promptText]]
        for item in media {
            if item.isImage {
                blocks.append(["type": "image", "mimeType": item.mimeType, "data": item.data.base64EncodedString()])
            } else {
                blocks.append(["type": "resource", "resource": ["uri": "termy://attachment/\(item.id)", "mimeType": item.mimeType,
                                                                "blob": item.data.base64EncodedString()]])
            }
        }
        let initial = try ACP.request(1, "initialize", ["protocolVersion": 1, "clientCapabilities": [:],
            "clientInfo": ["name": "termy", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"]])
        var text = ""
        var last = Date.distantPast
        var sessionID = ""
        var options: [(String, ACP.Object)] = []
        var appliedConfigs = Set<String>()
        var pending = 1
        var prompting = false
        var closeDeadline: ContinuousClock.Instant?
        var toolIDs = Set<String>()
        var canDelete = false
        var canClose = false
        defer {
            if self == .grok, UUID(uuidString: sessionID) != nil {
                Task.detached { _ = try? await self.run(["sessions", "delete", sessionID], timeout: 10) }
            }
        }
        _ = try await run(args, input: initial, timeout: 120, streaming: true, interactive: true, directory: cwd,
                          acpCommand: command, pollTools: {
            if let closeDeadline { return .now >= closeDeadline ? .stop : .next }
            let polled = try await socket.poll(active: prompting, text: text, onTool: onTool)
            if polled.called {
                text = ""
                return .continued
            }
            return polled.handled ? .continued : .next
        }) { line, writer in
            guard let event = try? JSONSerialization.jsonObject(with: line) as? ACP.Object else { return .next }
            if closeDeadline != nil { return event["id"] as? Int == pending ? .stop : .next }
            if let method = event["method"] as? String {
                let params = event["params"] as? ACP.Object ?? [:]
                if let id = event["id"] {
                    let response: ACP.Object
                    if prompting, method == "session/request_permission", params["sessionId"] as? String == sessionID {
                        response = ["id": id, "result": ACP.permission(params, pending: toolIDs)]
                    } else {
                        response = ["id": id, "error": ["code": -32601, "message": "Use Termy MCP tools."]]
                    }
                    try writer.write(contentsOf: ACP.line(response))
                } else if method == "session/update", params["sessionId"] as? String == sessionID,
                          let update = params["update"] as? ACP.Object {
                    let kind = update["sessionUpdate"] as? String
                    if let id = update["toolCallId"] as? String {
                        if kind == "tool_call", ACP.termyTool(update) {
                            toolIDs.insert(id)
                            if prompting {
                                await progress(text, true)
                                last = Date()
                            }
                        }
                        if ["completed", "failed"].contains(update["status"] as? String ?? "") { toolIDs.remove(id) }
                        if update["title"] as? String == "mcp__termy__startup", update["status"] as? String == "failed" {
                            throw Issue("The ACP agent could not connect to Termy tools.")
                        }
                    }
                    guard prompting, kind == "agent_message_chunk",
                          let content = update["content"] as? ACP.Object, let chunk = content["text"] as? String else { return .next }
                    text += chunk
                    guard text.utf8.count <= 64000 else { throw Issue("Reply too large. Ask for a shorter answer.") }
                    if Date().timeIntervalSince(last) >= 0.075 {
                        await progress(text, false)
                        last = Date()
                    }
                }
                return .next
            }
            guard event["id"] as? Int == pending else { return .next }
            if let error = event["error"] as? ACP.Object {
                throw ACP.failure(error, provider: self)
            }
            let result = event["result"] as? ACP.Object ?? [:]
            if pending == 1 {
                guard result["protocolVersion"] as? Int == 1 else { throw Issue("Unsupported ACP version from \(title).") }
                let caps = (result["agentCapabilities"] as? ACP.Object)?["sessionCapabilities"] as? ACP.Object
                canDelete = caps?["delete"] != nil && self == .codex
                canClose = caps?["close"] != nil
                let methods = result["authMethods"] as? [ACP.Object] ?? []
                if self == .grok && methods.contains(where: { $0["id"] as? String == "cached_token" }) {
                    pending = 2
                    try writer.write(contentsOf: ACP.request(pending, "authenticate", ["methodId": "cached_token", "_meta": ["headless": true]]))
                    return .next
                }
            }
            if pending <= 2 {
                var params: ACP.Object = ["cwd": cwd.path, "mcpServers": [socket.server]]
                if self == .grok { params["_meta"] = ["yoloMode": false, "autoMode": false] }
                if self == .claude {
                    var settings: ACP.Object = ["model": model, "tools": [], "allowedTools": ["mcp__termy"], "settingSources": [],
                                                "strictMcpConfig": true, "persistSession": false, "promptSuggestions": false]
                    settings["effort"] = effort
                    params["_meta"] = ["claudeCode": ["options": settings]]
                }
                pending = 3
                try writer.write(contentsOf: ACP.request(pending, "session/new", params))
                return .next
            }
            if pending == 3 {
                guard let id = result["sessionId"] as? String, !id.isEmpty else { throw Issue("Could not start the ACP session.") }
                sessionID = id
                options = ACP.configuration(result, model: model, effort: effort, provider: self, applied: appliedConfigs)
            } else if !prompting, result["configOptions"] != nil {
                options = ACP.configuration(result, model: model, effort: effort, provider: self, applied: appliedConfigs)
            }
            pending += 1
            var params: ACP.Object = ["sessionId": sessionID]
            if !options.isEmpty {
                let (method, change) = options.removeFirst()
                appliedConfigs.insert(ACP.configKey(method, change))
                params.merge(change) { _, value in value }
                try writer.write(contentsOf: ACP.request(pending, method, params))
            } else if !prompting {
                try await loginCheck.value
                prompting = true
                params["prompt"] = blocks
                try writer.write(contentsOf: ACP.request(pending, "session/prompt", params))
            } else {
                guard result["stopReason"] as? String == "end_turn", !text.trimmed.isEmpty else {
                    throw Issue("\(title) ended the ACP turn without a complete answer.")
                }
                closeDeadline = .now + .seconds(2)
                guard canDelete || canClose else { return .stop }
                try? writer.write(contentsOf: ACP.request(pending, canDelete ? "session/delete" : "session/close", params))
            }
            return .continued
        }
        guard closeDeadline != nil else { throw Retryable(errorDescription: "\(title) disconnected during the turn.", after: nil) }
        return ChatMessage(role: "assistant", content: text.trimmed, allowsProposal: false)
    }
}

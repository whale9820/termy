import Foundation
import Darwin

final class ToolSocket {
    let directory: URL
    let path: String
    private let separate: Bool
    private let listener: Int32
    private var peers: [(fd: Int32, buffer: Data)] = []

    init(separate: Bool) throws {
        self.separate = separate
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

    func poll(active: Bool, text: String, onTool: Subscription.ToolHandler) async throws -> Bool {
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
                let result = try await Subscription.mcpResult(message, requestID: String(describing: id), text: text, separate: separate, onTool: onTool)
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
                if calling { return true }
            }
            if closed {
                close(peers[index].fd)
                peers.remove(at: index)
            } else {
                index += 1
            }
        }
        return handled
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
        if error["code"] as? Int == -32000 || ["not logged in", "/login", "not signed in", "not authenticated", "authentication required"].contains(where: lower.contains) {
            return Issue("Run \(provider.login) in Terminal and sign in with your subscription.")
        }
        if ["429", "500", "502", "503", "504", "timeout", "timed out", "rate limit", "overloaded",
            "model_capacity_exhausted", "capacity", "temporarily unavailable", "connection"].contains(where: lower.contains) {
            return Retryable(errorDescription: "\(provider.title) is temporarily unavailable.", after: nil)
        }
        return Issue("\(provider.title): \(message.prefix(300))")
    }
}

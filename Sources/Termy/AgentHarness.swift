import Darwin
import Foundation
import Network

struct AgentPlanItem: Equatable, Codable {
    let id: String
    let content: String
    let status: String
}

struct AgentToolCall: Equatable {
    let id: String
    let name: String
    let originalName: String
    let argumentsJSON: String

    static let allNames: [String] = [
        "run_command", "manage_process", "read_file", "write_file", "edit_file",
        "delete_file", "list_dir", "find_files", "grep_search", "git_inspect",
        "fetch_url", "update_plan"
    ]

    static let readOnlyNames: Set<String> = [
        "read_file", "list_dir", "find_files", "grep_search", "git_inspect", "update_plan"
    ]

    static func shell(_ command: String, id: String = UUID().uuidString, originalName: String = "run_command") -> AgentToolCall {
        let encoded = encodeJSON(["command": command])
        return AgentToolCall(id: id, name: "run_command", originalName: originalName, argumentsJSON: encoded)
    }

    static func encodeJSON(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    static func parseArguments(_ raw: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]) ?? [:]
    }

    static func normalize(id: String, name: String, arguments: [String: Any], fromClaude: Bool = false) -> AgentToolCall {
        let callID = id.isEmpty ? "call_" + UUID().uuidString.prefix(12) : id
        var args = arguments
        switch name {
        case "run_command", "Bash", "run_terminal_command", "run_terminal_cmd":
            var out: [String: Any] = [:]
            if let cmd = (args["command"] as? String) ?? (args["CommandLine"] as? String) { out["command"] = cmd }
            if let wd = (args["workdir"] as? String) ?? (args["cwd"] as? String) ?? (args["Cwd"] as? String), !wd.trimmed.isEmpty { out["workdir"] = wd }
            if let t = intValue(args["timeout"]) { out["timeout"] = fromClaude && t > 600 ? max(1, t / 1000) : t }
            if let bg = boolValue(args["background"] ?? args["run_in_background"] ?? args["IsDaemon"]) { out["background"] = bg }
            return AgentToolCall(id: callID, name: "run_command", originalName: name, argumentsJSON: encodeJSON(out))
        case "manage_process", "manage_task":
            var out: [String: Any] = [:]
            if let a = (args["action"] as? String) ?? (args["Action"] as? String) { out["action"] = a.lowercased() }
            if let j = (args["job_id"] as? String) ?? (args["TaskId"] as? String) { out["job_id"] = j }
            if let tl = intValue(args["tail_lines"]) { out["tail_lines"] = tl }
            return AgentToolCall(id: callID, name: "manage_process", originalName: name, argumentsJSON: encodeJSON(out))
        case "read_file", "Read", "view_file":
            var out: [String: Any] = [:]
            if let p = (args["path"] as? String) ?? (args["file_path"] as? String) ?? (args["Path"] as? String) { out["path"] = p }
            let start = intValue(args["start_line"] ?? args["offset"] ?? args["StartLine"])
            var end = intValue(args["end_line"] ?? args["EndLine"])
            if end == nil, let limit = intValue(args["limit"]), limit > 0 {
                end = (start ?? 1) + limit - 1
            }
            if let start { out["start_line"] = start }
            if let end { out["end_line"] = end }
            return AgentToolCall(id: callID, name: "read_file", originalName: name, argumentsJSON: encodeJSON(out))
        case "write_file", "Write":
            var out: [String: Any] = [:]
            if let p = (args["path"] as? String) ?? (args["file_path"] as? String) ?? (args["Path"] as? String) { out["path"] = p }
            if let c = (args["content"] as? String) ?? (args["Content"] as? String) { out["content"] = c }
            if let d = boolValue(args["create_dirs"]) { out["create_dirs"] = d }
            return AgentToolCall(id: callID, name: "write_file", originalName: name, argumentsJSON: encodeJSON(out))
        case "edit_file", "Edit":
            var out: [String: Any] = [:]
            if let p = (args["path"] as? String) ?? (args["file_path"] as? String) ?? (args["Path"] as? String) { out["path"] = p }
            if let old = (args["old_text"] as? String) ?? (args["old_string"] as? String) ?? (args["Target"] as? String) { out["old_text"] = old }
            if let rep = (args["new_text"] as? String) ?? (args["new_string"] as? String) ?? (args["Replacement"] as? String) { out["new_text"] = rep }
            if let ra = boolValue(args["replace_all"]) { out["replace_all"] = ra }
            if let rawEdits = (args["edits"] as? [[String: Any]]) ?? (args["Edits"] as? [[String: Any]]) {
                let mapped: [[String: String]] = rawEdits.compactMap { item in
                    guard let o = (item["old_text"] as? String) ?? (item["old_string"] as? String) ?? (item["Target"] as? String),
                          let n = (item["new_text"] as? String) ?? (item["new_string"] as? String) ?? (item["Replacement"] as? String) else { return nil }
                    return ["old_text": o, "new_text": n]
                }
                if !mapped.isEmpty { out["edits"] = mapped }
            }
            return AgentToolCall(id: callID, name: "edit_file", originalName: name, argumentsJSON: encodeJSON(out))
        case "delete_file":
            var out: [String: Any] = [:]
            if let p = args["path"] as? String { out["path"] = p }
            if let r = boolValue(args["recursive"]) { out["recursive"] = r }
            return AgentToolCall(id: callID, name: "delete_file", originalName: name, argumentsJSON: encodeJSON(out))
        case "list_dir":
            var out: [String: Any] = [:]
            if let p = args["path"] as? String { out["path"] = p }
            if let d = intValue(args["depth"]) { out["depth"] = d }
            if let h = boolValue(args["show_hidden"]) { out["show_hidden"] = h }
            return AgentToolCall(id: callID, name: "list_dir", originalName: name, argumentsJSON: encodeJSON(out))
        case "find_files", "Glob":
            var out: [String: Any] = [:]
            if let pat = args["pattern"] as? String { out["pattern"] = pat }
            if let p = args["path"] as? String { out["path"] = p }
            if let m = intValue(args["max_results"]) { out["max_results"] = m }
            return AgentToolCall(id: callID, name: "find_files", originalName: name, argumentsJSON: encodeJSON(out))
        case "grep_search", "Grep":
            var out: [String: Any] = [:]
            if let pat = args["pattern"] as? String { out["pattern"] = pat }
            if let p = args["path"] as? String { out["path"] = p }
            if let g = args["glob"] as? String { out["glob"] = g }
            if let ci = boolValue(args["case_insensitive"] ?? args["-i"]) { out["case_insensitive"] = ci }
            if let ctx = intValue(args["context_lines"] ?? args["-C"]) { out["context_lines"] = ctx }
            if let m = intValue(args["max_results"] ?? args["head_limit"]) { out["max_results"] = m }
            return AgentToolCall(id: callID, name: "grep_search", originalName: name, argumentsJSON: encodeJSON(out))
        case "git_inspect":
            var out: [String: Any] = [:]
            if let a = args["action"] as? String { out["action"] = a.lowercased() }
            if let p = args["path"] as? String { out["path"] = p }
            if let r = args["ref"] as? String { out["ref"] = r }
            if let s = boolValue(args["staged"]) { out["staged"] = s }
            if let l = intValue(args["limit"]) { out["limit"] = l }
            return AgentToolCall(id: callID, name: "git_inspect", originalName: name, argumentsJSON: encodeJSON(out))
        case "fetch_url", "WebFetch":
            var out: [String: Any] = [:]
            if let u = args["url"] as? String { out["url"] = u }
            if let m = intValue(args["max_chars"]) { out["max_chars"] = m }
            return AgentToolCall(id: callID, name: "fetch_url", originalName: name, argumentsJSON: encodeJSON(out))
        case "update_plan", "TodoWrite", "update_steps":
            let rawList = (args["todos"] as? [[String: Any]]) ?? (args["steps"] as? [[String: Any]]) ?? (args["items"] as? [[String: Any]]) ?? []
            var items: [[String: String]] = []
            for (index, item) in rawList.enumerated() {
                let text = ((item["content"] as? String) ?? (item["title"] as? String) ?? "").trimmed
                guard !text.isEmpty else { continue }
                let rawStatus = ((item["status"] as? String) ?? "pending").lowercased()
                let status: String
                switch rawStatus {
                case "completed", "done": status = "completed"
                case "in_progress", "active": status = "in_progress"
                default: status = "pending"
                }
                let itemID = (item["id"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0 } ?? String(index + 1)
                items.append(["id": itemID, "content": text, "status": status])
            }
            return AgentToolCall(id: callID, name: "update_plan", originalName: name, argumentsJSON: encodeJSON(["todos": items]))
        default:
            args = arguments
            return AgentToolCall(id: callID, name: name, originalName: name, argumentsJSON: encodeJSON(args))
        }
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let v = raw as? Int { return v }
        if let v = raw as? Double { return Int(v) }
        if let v = raw as? String { return Int(v.trimmed) }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let v = raw as? Bool { return v }
        if let v = raw as? String {
            if v.lowercased() == "true" { return true }
            if v.lowercased() == "false" { return false }
        }
        return nil
    }

    var arguments: [String: Any] { Self.parseArguments(argumentsJSON) }

    var command: String? {
        guard name == "run_command" else { return nil }
        return arguments["command"] as? String
    }

    var isReadOnly: Bool {
        if Self.readOnlyNames.contains(name) { return true }
        if name == "manage_process" {
            let action = (arguments["action"] as? String ?? "").lowercased()
            return ["list", "status", "output"].contains(action)
        }
        if name == "run_command" {
            let bg = arguments["background"] as? Bool ?? false
            guard !bg, let cmd = command?.trimmed else { return false }
            return ChatMessage.checks.contains(cmd)
        }
        return false
    }

    var autoAllowedInAsk: Bool { name == "update_plan" }

    var planItems: [AgentPlanItem] {
        guard name == "update_plan", let list = arguments["todos"] as? [[String: Any]] else { return [] }
        return list.enumerated().compactMap { idx, row in
            guard let content = row["content"] as? String, !content.isEmpty else { return nil }
            let status = row["status"] as? String ?? "pending"
            let itemID = row["id"] as? String ?? String(idx + 1)
            return AgentPlanItem(id: itemID, content: content, status: status)
        }
    }

    var icon: String {
        switch name {
        case "read_file": return "doc.text"
        case "write_file": return "doc.badge.plus"
        case "edit_file": return "pencil"
        case "delete_file": return "trash"
        case "list_dir": return "folder"
        case "find_files": return "magnifyingglass"
        case "grep_search": return "magnifyingglass"
        case "git_inspect": return "arrow.triangle.branch"
        case "manage_process": return "gearshape.2"
        case "fetch_url": return "globe"
        case "update_plan": return "checklist"
        default: return "terminal"
        }
    }

    var title: String {
        switch name {
        case "read_file": return "Read file"
        case "write_file": return "Write file"
        case "edit_file": return "Edit file"
        case "delete_file": return "Delete file"
        case "list_dir": return "List directory"
        case "find_files": return "Find files"
        case "grep_search": return "Search files"
        case "git_inspect": return "Git inspect"
        case "manage_process": return "Background process"
        case "fetch_url": return "Fetch URL"
        case "update_plan": return "Plan"
        default: return "Terminal command"
        }
    }

    var runningTitle: String {
        switch name {
        case "read_file": return "Reading file…"
        case "write_file": return "Writing file…"
        case "edit_file": return "Editing file…"
        case "delete_file": return "Deleting…"
        case "list_dir": return "Listing directory…"
        case "find_files": return "Finding files…"
        case "grep_search": return "Searching files…"
        case "git_inspect": return "Inspecting git…"
        case "manage_process": return "Checking process…"
        case "fetch_url": return "Fetching URL…"
        case "update_plan": return "Updating plan…"
        default: return "Running…"
        }
    }

    var doneTitle: String {
        switch name {
        case "read_file": return "Read file"
        case "write_file": return "Wrote file"
        case "edit_file": return "Edited file"
        case "delete_file": return "Deleted"
        case "list_dir": return "Directory listing"
        case "find_files": return "Found files"
        case "grep_search": return "Search results"
        case "git_inspect": return "Git output"
        case "manage_process": return "Process output"
        case "fetch_url": return "Fetched URL"
        case "update_plan": return "Plan"
        default: return "Terminal output"
        }
    }

    private var phrase: (done: String, running: String, one: String, many: String) {
        switch name {
        case "run_command": return ("ran", "running", "command", "commands")
        case "read_file": return ("read", "reading", "file", "files")
        case "write_file": return ("wrote", "writing", "file", "files")
        case "edit_file": return ("edited", "editing", "file", "files")
        case "delete_file": return ("deleted", "deleting", "item", "items")
        case "list_dir": return ("listed", "listing", "directory", "directories")
        case "find_files", "grep_search": return ("searched for", "searching for", "pattern", "patterns")
        case "git_inspect": return ("ran", "running", "git check", "git checks")
        case "manage_process": return ("checked", "checking", "process", "processes")
        case "fetch_url": return ("fetched", "fetching", "URL", "URLs")
        default: return ("called", "calling", "tool", "tools")
        }
    }

    static func groupSummary(_ calls: [AgentToolCall], running: Bool) -> String {
        var order: [String] = []
        var groups: [String: [AgentToolCall]] = [:]
        for call in calls {
            let key = call.phrase.done + call.phrase.one
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(call)
        }
        let text = order.compactMap { groups[$0] }.map { group in
            let phrase = group[0].phrase
            let count = phrase.one == "file" ? Set(group.map { $0.arguments["path"] as? String ?? "" }).count : group.count
            return "\(running ? phrase.running : phrase.done) \(count) \(count == 1 ? phrase.one : phrase.many)"
        }.joined(separator: ", ")
        return text.prefix(1).uppercased() + text.dropFirst() + (running ? "…" : "")
    }

    var summary: String {
        let a = arguments
        switch name {
        case "run_command":
            let cmd = (a["command"] as? String ?? "").trimmed
            let first = cmd.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? cmd
            return cmd.contains("\n") ? first + " …" : first
        case "read_file":
            let p = a["path"] as? String ?? ""
            if let s = a["start_line"] as? Int, let e = a["end_line"] as? Int { return "\(p):\(s)-\(e)" }
            if let s = a["start_line"] as? Int { return "\(p):\(s)+" }
            return p
        case "write_file", "edit_file":
            return a["path"] as? String ?? ""
        case "delete_file":
            let p = a["path"] as? String ?? ""
            return (a["recursive"] as? Bool == true) ? "\(p) (recursive)" : p
        case "list_dir":
            let p = (a["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "."
            return p
        case "find_files":
            let pat = a["pattern"] as? String ?? "*"
            let p = (a["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "."
            return p == "." ? pat : "\(pat) in \(p)"
        case "grep_search":
            let pat = a["pattern"] as? String ?? ""
            let p = (a["path"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "."
            return p == "." ? "/\(pat)/" : "/\(pat)/ in \(p)"
        case "git_inspect":
            var parts = ["git", a["action"] as? String ?? "status"]
            if a["staged"] as? Bool == true { parts.append("--staged") }
            if let ref = a["ref"] as? String, !ref.isEmpty { parts.append(ref) }
            if let p = a["path"] as? String, !p.isEmpty { parts.append(p) }
            return parts.joined(separator: " ")
        case "manage_process":
            let act = a["action"] as? String ?? "list"
            let jid = a["job_id"] as? String ?? ""
            return jid.isEmpty ? act : "\(act) \(jid)"
        case "fetch_url":
            return a["url"] as? String ?? ""
        case "update_plan":
            let items = planItems
            let done = items.filter { $0.status == "completed" }.count
            return "\(done)/\(items.count) completed"
        default:
            return name
        }
    }

    var preview: String {
        let a = arguments
        switch name {
        case "run_command":
            var lines: [String] = []
            if let wd = a["workdir"] as? String, !wd.isEmpty { lines.append("cwd: \(wd)") }
            let cmd = (a["command"] as? String ?? "").trimmed
            let cmdLines = cmd.split(separator: "\n", omittingEmptySubsequences: false)
            if cmdLines.count > 6 {
                lines.append(cmdLines.prefix(5).joined(separator: "\n") + "\n… (\(cmdLines.count - 5) more lines)")
            } else {
                lines.append(cmd)
            }
            if a["background"] as? Bool == true { lines.append("[background]") }
            return lines.joined(separator: "\n")
        case "write_file":
            let p = a["path"] as? String ?? ""
            let content = a["content"] as? String ?? ""
            let lineCount = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
            let sample = content.split(separator: "\n", omittingEmptySubsequences: false).prefix(3).map {
                $0.count > 100 ? String($0.prefix(100)) + "…" : String($0)
            }.joined(separator: "\n")
            return sample.isEmpty ? "\(p) (\(lineCount) lines)" : "\(p) (\(lineCount) lines, \(content.utf8.count) B)\n\(sample)"
        case "edit_file":
            let p = a["path"] as? String ?? ""
            if let edits = a["edits"] as? [[String: Any]], !edits.isEmpty {
                return "\(p) (\(edits.count) edit\(edits.count == 1 ? "" : "s"))"
            }
            let old = (a["old_text"] as? String ?? "").split(separator: "\n", maxSplits: 2).first.map(String.init) ?? ""
            let rep = (a["new_text"] as? String ?? "").split(separator: "\n", maxSplits: 2).first.map(String.init) ?? ""
            var out = p
            if !old.isEmpty { out += "\n- " + String(old.prefix(90)) }
            if !rep.isEmpty { out += "\n+ " + String(rep.prefix(90)) }
            return out
        default:
            return summary
        }
    }

    var copyText: String {
        switch name {
        case "run_command": return arguments["command"] as? String ?? summary
        case "fetch_url": return arguments["url"] as? String ?? summary
        default: return summary
        }
    }

    var transcriptSummary: String {
        let s = summary
        return s.count > 240 ? String(s.prefix(240)) + "…" : s
    }

    func validationError(harness: Bool) -> String? {
        if !harness {
            if name != "run_command" {
                return "[Not run: there is no tool named \(originalName). Use run_command.]"
            }
            let cmd = command ?? ""
            if !ChatMessage.valid(cmd) {
                return "[Not run: Termy only accepts one line of printable ASCII, at most 4096 bytes, with no newlines, tabs or non-ASCII characters. Rewrite it as a single line: chain steps with && or ;, use printf with \\n for multi-line text, or split it into several commands.]"
            }
            return nil
        }
        guard Self.allNames.contains(name) else {
            return "[Not run: there is no tool named \(originalName). Available tools: \(Self.allNames.joined(separator: ", ")).]"
        }
        let a = arguments
        switch name {
        case "run_command":
            let cmd = (a["command"] as? String ?? "").trimmed
            if cmd.isEmpty { return "[Not run: command must not be empty.]" }
            if cmd.utf8.count > 65536 { return "[Not run: command exceeds 64 KB. Write a script with write_file instead.]" }
            if cmd.utf8.contains(0) { return "[Not run: command must not contain null bytes.]" }
        case "manage_process":
            let action = (a["action"] as? String ?? "").lowercased()
            guard ["list", "status", "output", "kill"].contains(action) else {
                return "[Not run: action must be list, status, output, or kill.]"
            }
            if action != "list" && (a["job_id"] as? String ?? "").trimmed.isEmpty {
                return "[Not run: job_id is required for action '\(action)'.]"
            }
        case "read_file":
            if (a["path"] as? String ?? "").trimmed.isEmpty { return "[Not run: path is required.]" }
        case "write_file":
            if (a["path"] as? String ?? "").trimmed.isEmpty { return "[Not run: path is required.]" }
            if a["content"] as? String == nil { return "[Not run: content string is required.]" }
            if (a["content"] as? String ?? "").utf8.count > 512_000 { return "[Not run: content exceeds 512 KB limit.]" }
        case "edit_file":
            if (a["path"] as? String ?? "").trimmed.isEmpty { return "[Not run: path is required.]" }
            let edits = a["edits"] as? [[String: Any]] ?? []
            let hasSingle = !(a["old_text"] as? String ?? "").isEmpty && a["new_text"] as? String != nil
            if edits.isEmpty && !hasSingle {
                return "[Not run: provide non-empty old_text and new_text, or a non-empty edits array.]"
            }
        case "delete_file":
            let p = (a["path"] as? String ?? "").trimmed
            if p.isEmpty { return "[Not run: path is required.]" }
            if ["/", "~", "~/", "."].contains(p) { return "[Not run: refusing to delete '\(p)'.]" }
        case "find_files":
            if (a["pattern"] as? String ?? "").trimmed.isEmpty { return "[Not run: pattern is required.]" }
        case "grep_search":
            if (a["pattern"] as? String ?? "").trimmed.isEmpty { return "[Not run: pattern is required.]" }
        case "git_inspect":
            let act = (a["action"] as? String ?? "").lowercased()
            if !["status", "diff", "log", "branch", "show"].contains(act) {
                return "[Not run: action must be status, diff, log, branch, or show.]"
            }
            if let ref = a["ref"] as? String, !ref.isEmpty {
                if ref.hasPrefix("-") || ref.rangeOfCharacter(from: .whitespacesAndNewlines) != nil || ref.rangeOfCharacter(from: .controlCharacters) != nil {
                    return "[Not run: invalid git ref '\(ref)'.]"
                }
            }
        case "fetch_url":
            let raw = (a["url"] as? String ?? "").trimmed
            if AgentHarness.validatePublicURL(raw) == nil {
                return "[Not run: url must be a public http:// or https:// URL without credentials or private/local hosts.]"
            }
        case "update_plan":
            if planItems.isEmpty { return "[Not run: todos must contain at least one item with content.]" }
        default: break
        }
        return nil
    }

    static func toolSchemas() -> [[String: Any]] {
        [
            [
                "name": "run_command",
                "description": "Run a shell command in your persistent terminal on this machine. Working directory, exported variables and shell state carry over across calls and stay synced with file tools. Supports multi-line scripts, optional workdir, timeout, and background execution for long-running servers or watchers.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string", "description": "Shell command or script to execute."],
                        "workdir": ["type": "string", "description": "Optional directory to run this command in without changing the persistent shell cwd."],
                        "timeout": ["type": "integer", "description": "Optional timeout in seconds (5 to 600, default 120)."],
                        "background": ["type": "boolean", "description": "Set true to run detached in the background and return a job_id for manage_process."]
                    ],
                    "required": ["command"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "manage_process",
                "description": "Inspect, read output from, list, or kill background processes started with run_command(background: true).",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["list", "status", "output", "kill"], "description": "Operation to perform."],
                        "job_id": ["type": "string", "description": "Background job ID returned by run_command (required for status, output, kill)."],
                        "tail_lines": ["type": "integer", "description": "Max trailing log lines to return (default 80)."]
                    ],
                    "required": ["action"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "read_file",
                "description": "Read a text file with 1-based line numbers. Relative paths resolve against the current working directory. Supports optional start_line and end_line for large files.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute or relative file path."],
                        "start_line": ["type": "integer", "description": "Optional 1-based start line (inclusive)."],
                        "end_line": ["type": "integer", "description": "Optional 1-based end line (inclusive)."]
                    ],
                    "required": ["path"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "write_file",
                "description": "Create a new file or overwrite an existing file with exact UTF-8 content. Creates parent directories automatically.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute or relative destination file path."],
                        "content": ["type": "string", "description": "Full text content to write."],
                        "create_dirs": ["type": "boolean", "description": "Create missing parent directories (default true)."]
                    ],
                    "required": ["path", "content"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "edit_file",
                "description": "Make exact search-and-replace edits in an existing file and return a unified diff. Provide old_text and new_text (with optional replace_all), or an edits array for atomic multi-hunk changes.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute or relative file path to modify."],
                        "old_text": ["type": "string", "description": "Exact existing text to replace (must match uniquely unless replace_all is true)."],
                        "new_text": ["type": "string", "description": "Replacement text."],
                        "replace_all": ["type": "boolean", "description": "Replace every occurrence of old_text (default false)."],
                        "edits": [
                            "type": "array",
                            "description": "Optional list of atomic {old_text, new_text} replacements.",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "old_text": ["type": "string"],
                                    "new_text": ["type": "string"]
                                ],
                                "required": ["old_text", "new_text"],
                                "additionalProperties": false
                            ]
                        ]
                    ],
                    "required": ["path"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "delete_file",
                "description": "Delete a file or directory. Set recursive: true to remove a directory.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Absolute or relative path to delete."],
                        "recursive": ["type": "boolean", "description": "Required to delete a directory (default false)."]
                    ],
                    "required": ["path"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "list_dir",
                "description": "List files and directories with types and sizes in a tree view.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Directory path (default '.')."],
                        "depth": ["type": "integer", "description": "Max traversal depth 1 to 4 (default 2)."],
                        "show_hidden": ["type": "boolean", "description": "Include dotfiles (default false)."]
                    ],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "find_files",
                "description": "Find files matching a glob pattern (e.g. '*.swift', '**/*.ts', '*config*') while skipping build and VCS directories.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "pattern": ["type": "string", "description": "Glob pattern to match filenames or relative paths."],
                        "path": ["type": "string", "description": "Root directory to search (default '.')."],
                        "max_results": ["type": "integer", "description": "Maximum paths to return (default 100, max 300)."]
                    ],
                    "required": ["pattern"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "grep_search",
                "description": "Search file contents by regex or text pattern using ripgrep (or grep fallback), returning file:line:content matches.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "pattern": ["type": "string", "description": "Regular expression or text pattern to search for."],
                        "path": ["type": "string", "description": "File or directory to search (default '.')."],
                        "glob": ["type": "string", "description": "Optional file glob filter such as '*.swift' or '*.py'."],
                        "case_insensitive": ["type": "boolean", "description": "Case-insensitive search (default false)."],
                        "context_lines": ["type": "integer", "description": "Optional lines of surrounding context (0 to 5)."],
                        "max_results": ["type": "integer", "description": "Maximum matching lines (default 100, max 300)."]
                    ],
                    "required": ["pattern"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "git_inspect",
                "description": "Read-only Git repository inspection: status, diff, log, branch, or show.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "enum": ["status", "diff", "log", "branch", "show"], "description": "Git read-only subcommand."],
                        "path": ["type": "string", "description": "Optional path to filter diff or log."],
                        "ref": ["type": "string", "description": "Optional commit, branch, or range for diff, log, or show."],
                        "staged": ["type": "boolean", "description": "For diff: show staged changes (default false)."],
                        "limit": ["type": "integer", "description": "For log: max commits (default 20, max 100)."]
                    ],
                    "required": ["action"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "fetch_url",
                "description": "Fetch a public HTTP/HTTPS web page, documentation page, or raw text URL and return cleaned readable text.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "url": ["type": "string", "description": "Public http:// or https:// URL to fetch."],
                        "max_chars": ["type": "integer", "description": "Max characters to return (default 20000, max 40000)."]
                    ],
                    "required": ["url"],
                    "additionalProperties": false
                ]
            ],
            [
                "name": "update_plan",
                "description": "Create or update a visible task checklist to track progress across multi-step coding work.",
                "parameters": [
                    "type": "object",
                    "properties": [
                        "todos": [
                            "type": "array",
                            "description": "Ordered list of tasks.",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "id": ["type": "string"],
                                    "content": ["type": "string"],
                                    "status": ["type": "string", "enum": ["pending", "in_progress", "completed"]]
                                ],
                                "required": ["content", "status"],
                                "additionalProperties": false
                            ]
                        ]
                    ],
                    "required": ["todos"],
                    "additionalProperties": false
                ]
            ]
        ]
    }

    static let leftDescription = "Run one command at the active terminal prompt. Wait for its output."
    static var leftParameters: [String: Any] {
        ["type": "object", "properties": [
            "command": ["type": "string", "description": "One printable ASCII shell command, no newlines."]
        ], "required": ["command"], "additionalProperties": false]
    }

    static func openAITools() -> [[String: Any]] {
        toolSchemas().map { ["type": "function", "function": $0] }
    }

    static func mcpTools(separate: Bool) -> [[String: Any]] {
        if !separate { return [["name": "run_command", "description": leftDescription, "inputSchema": leftParameters]] }
        return toolSchemas().map { schema in
            [
                "name": schema["name"] ?? "",
                "description": schema["description"] ?? "",
                "inputSchema": schema["parameters"] ?? [:]
            ]
        }
    }
}

final class AgentHarness: @unchecked Sendable {
    enum Target {
        case local
        case ssh(host: Host, controlPath: String)
    }

    struct ExecutionResult {
        let output: String
        let failed: Bool
        var steers: [ChatMessage] = []
    }

    private struct BackgroundJob {
        let id: String
        let pid: Int32
        let logPath: String
        let command: String
        let startedAt: Date
        var readOffset: UInt64 = 0
    }

    private final class ShellHandle {
        let process: Process
        let stdin: FileHandle
        let stdout: FileHandle
        var remotePID: Int32 = 0
        var buffer = Data()
        private let stateLock = NSLock()
        private var stopped = false

        var isStopped: Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            return stopped
        }

        init(process: Process, stdin: FileHandle, stdout: FileHandle) {
            self.process = process
            self.stdin = stdin
            self.stdout = stdout
        }

        func terminate() {
            stateLock.lock()
            stopped = true
            stateLock.unlock()
            try? stdin.close()
            if process.isRunning {
                let pid = process.processIdentifier
                if getpgid(pid) == pid { kill(-pid, SIGTERM) }
                process.terminate()
                let deadline = Date().addingTimeInterval(0.3)
                while process.isRunning && Date() < deadline { usleep(15_000) }
                if process.isRunning {
                    if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { kill(pid, SIGKILL) }
                }
            }
        }
    }

    private static let ignoredDirs: Set<String> = [
        ".git", "node_modules", ".build", "__pycache__", ".venv", "venv", "dist", "target", ".next", ".cache"
    ]

    let target: Target
    private let lock = NSLock()
    private var cwd: String
    private var needsDirectorySync = false
    private var homeDir: String
    private var shell: ShellHandle?
    private var jobs: [String: BackgroundJob] = [:]
    private var activeProcess: Process?
    private var closed = false
    private var jobCounter = 0

    init(target: Target, initialCwd: String? = nil) {
        self.target = target
        switch target {
        case .local:
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            self.homeDir = home
            self.cwd = initialCwd.flatMap { $0.isEmpty ? nil : $0 } ?? home
        case .ssh:
            self.homeDir = ""
            self.cwd = initialCwd ?? ""
        }
    }

    static func localProcessCwd(_ pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.hasPrefix("/") && path.rangeOfCharacter(from: .controlCharacters) == nil ? path : nil
    }

    static func remoteDirectory(report: String?, prompt: String?) -> String? {
        if let report, !report.isEmpty {
            let path: String
            if report.hasPrefix("/") {
                path = report
            } else {
                guard let url = URLComponents(string: report), url.scheme == "file",
                      url.query == nil, url.fragment == nil,
                      let decoded = url.percentEncodedPath.removingPercentEncoding, decoded.hasPrefix("/") else { return nil }
                path = decoded
            }
            return path.rangeOfCharacter(from: .controlCharacters) == nil ? path : nil
        }
        guard let prompt = prompt?.trimmed, prompt.last == "$" || prompt.last == "#",
              let colon = prompt.firstIndex(of: ":") else { return nil }
        let prefix = prompt[..<colon]
        guard prefix.split(separator: "@").count == 2,
              prefix.allSatisfy({ $0.isLetter || $0.isNumber || "._-@".contains($0) }) else { return nil }
        let path = String(prompt[prompt.index(after: colon)...].dropLast())
        guard path == "~" || path.hasPrefix("~/") || path.hasPrefix("/"),
              !path.contains("$"), !path.contains("#"), !path.contains("…"), !path.contains(".../"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return path
    }

    func beginTurn(in directory: String?) -> String {
        lock.lock()
        defer { lock.unlock() }
        guard let directory else { return cwd }
        let path = !homeDir.isEmpty && (directory == "~" || directory.hasPrefix("~/"))
            ? homeDir + directory.dropFirst() : directory
        if !path.utf8.elementsEqual(cwd.utf8) {
            cwd = path
            needsDirectorySync = true
        }
        return cwd
    }

    var currentDirectory: String {
        lock.lock()
        defer { lock.unlock() }
        return cwd
    }

    func interruptActive() {
        lock.lock()
        let active = activeProcess
        let currentShell = shell
        shell = nil
        lock.unlock()
        if let active, active.isRunning {
            let pid = active.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { kill(pid, SIGKILL) }
        }
        if let currentShell {
            let remotePID = currentShell.remotePID
            currentShell.terminate()
            if case .ssh = target, remotePID > 1 {
                killRemoteTree(pid: remotePID)
            }
        }
    }

    func close() {
        lock.lock()
        closed = true
        let active = activeProcess
        activeProcess = nil
        let currentShell = shell
        shell = nil
        let allJobs = Array(jobs.values)
        jobs.removeAll()
        lock.unlock()
        if let active, active.isRunning {
            let pid = active.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGKILL) } else { kill(pid, SIGKILL) }
        }
        if let currentShell {
            let remotePID = currentShell.remotePID
            currentShell.terminate()
            if case .ssh = target, remotePID > 1 {
                killRemoteTree(pid: remotePID)
            }
        }
        for job in allJobs {
            switch target {
            case .local:
                if job.pid > 1 {
                    kill(-job.pid, SIGTERM)
                    kill(job.pid, SIGTERM)
                }
                try? FileManager.default.removeItem(atPath: job.logPath)
            case .ssh:
                if job.pid > 1 {
                    killRemoteTree(pid: job.pid, removePath: job.logPath)
                }
            }
        }
    }

    deinit { close() }

    func execute(_ call: AgentToolCall) async -> ExecutionResult {
        if let err = call.validationError(harness: true) {
            return ExecutionResult(output: err, failed: true)
        }
        if call.name == "update_plan" {
            let items = call.planItems
            let done = items.filter { $0.status == "completed" }.count
            let active = items.filter { $0.status == "in_progress" }.count
            let pending = items.count - done - active
            return ExecutionResult(output: "Plan updated: \(done) completed, \(active) in progress, \(pending) pending.", failed: false)
        }
        if call.name == "fetch_url" {
            return await runFetchURL(call.arguments)
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = self.executeSync(call)
                continuation.resume(returning: result)
            }
        }
    }

    private func executeSync(_ call: AgentToolCall) -> ExecutionResult {
        if case .ssh = target, call.name != "manage_process" {
            lock.lock()
            let needsShell = homeDir.isEmpty || needsDirectorySync
            lock.unlock()
            if needsShell {
                do { _ = try ensureShell() }
                catch { return ExecutionResult(output: error.localizedDescription, failed: true) }
            }
        }
        let args = call.arguments
        switch call.name {
        case "run_command":
            let cmd = args["command"] as? String ?? ""
            let workdir = (args["workdir"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
            let timeout = min(max(args["timeout"] as? Int ?? 120, 5), 600)
            let background = args["background"] as? Bool ?? false
            if background {
                return startBackground(command: cmd, workdir: workdir)
            }
            return runForeground(command: cmd, workdir: workdir, timeout: timeout)
        case "manage_process":
            return runManageProcess(args)
        case "read_file":
            return runReadFile(args)
        case "write_file":
            return runWriteFile(args)
        case "edit_file":
            return runEditFile(args)
        case "delete_file":
            return runDeleteFile(args)
        case "list_dir":
            return runListDir(args)
        case "find_files":
            return runFindFiles(args)
        case "grep_search":
            return runGrepSearch(args)
        case "git_inspect":
            return runGitInspect(args)
        default:
            return ExecutionResult(output: "[Not run: unsupported tool '\(call.name)'.]", failed: true)
        }
    }

    private func sshArgs(remoteCommand: String) -> [String] {
        guard case .ssh(let host, let controlPath) = target else { return [] }
        return [
            "-F", "none", "-T", "-S", controlPath,
            "-o", "ControlMaster=no", "-o", "BatchMode=yes", "-o", "UseKeychain=no",
            "-p", String(host.port), "-l", host.user, "--", host.address, remoteCommand
        ]
    }

    private func killRemoteTree(pid: Int32, removePath: String? = nil) {
        guard case .ssh = target else { return }
        var cmd = "pkill -TERM -P \(pid) 2>/dev/null; kill -TERM -\(pid) \(pid) 2>/dev/null; sleep 0.1; pkill -KILL -P \(pid) 2>/dev/null; kill -KILL -\(pid) \(pid) 2>/dev/null"
        if let removePath, !removePath.isEmpty {
            cmd += "; rm -f " + singleQuoted(removePath)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = sshArgs(remoteCommand: cmd)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func ensureShell() throws -> ShellHandle {
        lock.lock()
        if closed {
            lock.unlock()
            throw Issue("The session has closed.")
        }
        let existing = shell?.process.isRunning == true ? shell : nil
        let targetCwd = cwd
        let sync = needsDirectorySync
        lock.unlock()
        if let existing, !sync { return existing }
        let handle = try existing ?? startShell(in: targetCwd)
        do {
            try prepareShell(handle, directory: targetCwd, starting: existing == nil)
            return handle
        } catch {
            handle.terminate()
            throw error
        }
    }

    private func startShell(in targetCwd: String) throws -> ShellHandle {
        let process = Process()
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stdoutPipe

        switch target {
        case .local:
            let userShell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            let base = URL(fileURLWithPath: userShell).lastPathComponent
            let shellPath = ["zsh", "bash", "sh"].contains(base) && FileManager.default.isExecutableFile(atPath: userShell) ? userShell : "/bin/zsh"
            var env = ProcessInfo.processInfo.environment
            let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            if let existing = env["PATH"], !existing.isEmpty {
                env["PATH"] = existing + ":" + defaultPath
            } else {
                env["PATH"] = defaultPath
            }
            env["PAGER"] = "cat"
            env["GIT_PAGER"] = "cat"
            env["SYSTEMD_PAGER"] = "cat"
            env["MANPAGER"] = "cat"
            env["TERM"] = "dumb"
            env["CI"] = "1"
            process.environment = env
            process.executableURL = URL(fileURLWithPath: shellPath)
            process.arguments = ["-l"]
            if !targetCwd.isEmpty {
                process.currentDirectoryURL = URL(fileURLWithPath: targetCwd)
            }
        case .ssh:
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = sshArgs(remoteCommand: "if command -v bash >/dev/null 2>&1; then exec bash -l; else exec /bin/sh -l; fi")
        }

        try process.run()
        let handle = ShellHandle(process: process, stdin: stdinPipe.fileHandleForWriting, stdout: stdoutPipe.fileHandleForReading)
        _ = fcntl(handle.stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = fcntl(handle.stdout.fileDescriptor, F_SETFL, O_NONBLOCK)
        return handle
    }

    private func prepareShell(_ handle: ShellHandle, directory: String, starting: Bool) throws {
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
        var initScript = starting ? """
        export PAGER=cat GIT_PAGER=cat SYSTEMD_PAGER=cat MANPAGER=cat TERM=dumb CI=1
        __termy_sh="/bin/sh"
        [ -n "${BASH_VERSION:-}" ] && __termy_sh="bash"
        [ -n "${ZSH_VERSION:-}" ] && __termy_sh="zsh"
        """ : ""
        if !directory.isEmpty {
            let path = directory == "~" || directory.hasPrefix("~/")
                ? "\"$HOME\"" + singleQuoted(String(directory.dropFirst())) : singleQuoted(directory)
            initScript += "\ncd \(path) || exit 1"
        }
        initScript += "\nprintf '\\n__TERMY_READY_\(token)__ %s\\t%s\\t%s\\n' \"$$\" \"$HOME\" \"$PWD\"\n"
        try handle.stdin.write(contentsOf: Data(initScript.utf8))

        let marker = "__TERMY_READY_\(token)__ "
        let (_, metaLine, eof) = readUntilMarker(handle: handle, marker: marker, timeout: 25)
        guard !eof, let fields = metaLine?.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false),
              fields.count == 3, fields[2].hasPrefix("/") else {
            throw Issue("Could not start the agent shell in \(directory.isEmpty ? "the login directory" : directory).")
        }
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !handle.isStopped, cwd == directory else { throw Issue("The session has closed.") }
        handle.remotePID = Int32(fields[0]) ?? 0
        if homeDir.isEmpty { homeDir = String(fields[1]) }
        cwd = String(fields[2])
        needsDirectorySync = false
        shell = handle
    }

    private func readUntilMarker(handle: ShellHandle, marker: String, timeout: Int) -> (output: String, markerPayload: String?, eof: Bool) {
        let fd = handle.stdout.fileDescriptor
        let markerBytes = Data(marker.utf8)
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        let maxKeep = 65_536
        var headData = Data()
        var tailData = Data()
        var droppedBytes = 0
        var chunk = [UInt8](repeating: 0, count: 16384)

        func appendCaptured(_ data: Data) {
            guard !data.isEmpty else { return }
            if droppedBytes == 0 && headData.count + data.count <= maxKeep {
                headData.append(data)
            } else {
                if droppedBytes == 0 {
                    let keepHead = min(headData.count, maxKeep / 2)
                    let split = headData.index(headData.startIndex, offsetBy: keepHead)
                    let overflow = Data(headData[split...])
                    headData = Data(headData[..<split])
                    tailData.append(overflow)
                }
                tailData.append(data)
                let limit = maxKeep / 2
                if tailData.count > limit {
                    let excess = tailData.count - limit
                    droppedBytes += excess
                    tailData = Data(tailData.dropFirst(excess))
                }
            }
        }

        func buildOutput() -> String {
            if droppedBytes > 0 {
                let h = String(decoding: headData, as: UTF8.self)
                let t = String(decoding: tailData, as: UTF8.self)
                return h + "\n[… \(droppedBytes) bytes omitted …]\n" + t
            }
            return String(decoding: headData, as: UTF8.self)
        }

        while Date() < deadline {
            if handle.isStopped {
                appendCaptured(handle.buffer)
                handle.buffer.removeAll()
                return (buildOutput(), nil, true)
            }
            if let range = handle.buffer.range(of: markerBytes) {
                let after = range.upperBound
                if let nl = handle.buffer[after...].firstIndex(of: 10) {
                    let before = Data(handle.buffer[..<range.lowerBound])
                    appendCaptured(before)
                    let payload = String(decoding: handle.buffer[after..<nl], as: UTF8.self)
                    let next = handle.buffer.index(after: nl)
                    handle.buffer = next < handle.buffer.endIndex ? Data(handle.buffer[next...]) : Data()
                    var out = buildOutput()
                    if out.hasSuffix("\n") { out.removeLast() }
                    return (out, payload, false)
                }
            } else if handle.buffer.count > markerBytes.count + 256 {
                let safeCount = handle.buffer.count - (markerBytes.count + 64)
                let split = handle.buffer.index(handle.buffer.startIndex, offsetBy: safeCount)
                appendCaptured(Data(handle.buffer[..<split]))
                handle.buffer = Data(handle.buffer[split...])
            }

            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                handle.buffer.append(chunk, count: count)
            } else if count == 0 && !handle.process.isRunning {
                appendCaptured(handle.buffer)
                handle.buffer.removeAll()
                return (buildOutput(), nil, true)
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                appendCaptured(handle.buffer)
                handle.buffer.removeAll()
                return (buildOutput(), nil, true)
            } else {
                usleep(20_000)
            }
        }
        appendCaptured(handle.buffer)
        handle.buffer.removeAll()
        return (buildOutput(), nil, false)
    }

    private func runForeground(command: String, workdir: String?, timeout: Int) -> ExecutionResult {
        do {
            let handle = try ensureShell()
            var token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
            var eofTag = "TERMY_EOF_\(token)"
            while command.contains(eofTag) {
                token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16)
                eofTag = "TERMY_EOF_\(token)"
            }
            let body = command.hasSuffix("\n") ? command : command + "\n"
            let runBlock: String
            if let workdir {
                let resolved = resolvePath(workdir)
                runBlock = """
                __termy_prev="$PWD"
                if cd \(singleQuoted(resolved)) 2>&1; then
                  if "$__termy_sh" -n "$__termy_f" 2>&1; then
                    __termy_rc=0
                    . "$__termy_f" 2>&1 || __termy_rc=$?
                  else
                    __termy_rc=$?
                  fi
                  cd "$__termy_prev" 2>/dev/null || true
                else
                  __termy_rc=$?
                fi
                """
            } else {
                runBlock = """
                if "$__termy_sh" -n "$__termy_f" 2>&1; then
                  __termy_rc=0
                  . "$__termy_f" 2>&1 || __termy_rc=$?
                else
                  __termy_rc=$?
                fi
                """
            }
            let wrapper = """
            __termy_f="${TMPDIR:-/tmp}/.termy-cmd-\(token).sh"
            cat <<'\(eofTag)' > "$__termy_f"
            \(body)\(eofTag)
            \(runBlock)
            rm -f "$__termy_f"
            printf '\\n__TERMY_END_\(token)__ %d %s\\n' "$__termy_rc" "$PWD"

            """
            try handle.stdin.write(contentsOf: Data(wrapper.utf8))
            let marker = "__TERMY_END_\(token)__ "
            let (rawOutput, payload, eof) = readUntilMarker(handle: handle, marker: marker, timeout: timeout)
            if let payload {
                let parts = payload.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                let rc = Int(parts.first ?? "0") ?? 0
                if parts.count == 2 {
                    let newPwd = String(parts[1])
                    if !newPwd.isEmpty {
                        lock.lock()
                        if shell === handle { cwd = newPwd }
                        lock.unlock()
                    }
                }
                let cleaned = rawOutput.trimmed.isEmpty ? "(no output)" : rawOutput
                if rc != 0 {
                    return ExecutionResult(output: "\(cleaned)\n[Exit code: \(rc)]", failed: false)
                }
                return ExecutionResult(output: cleaned, failed: false)
            }
            if eof {
                lock.lock()
                if shell === handle { shell = nil }
                lock.unlock()
                if handle.process.isRunning {
                    handle.terminate()
                }
                let code = handle.process.isRunning ? -1 : handle.process.terminationStatus
                let prefix = rawOutput.trimmed.isEmpty ? "" : rawOutput + "\n"
                return ExecutionResult(output: prefix + "[Shell exited with code \(code) and will restart on the next command.]", failed: false)
            }
            let remotePID = handle.remotePID
            lock.lock()
            if shell === handle { shell = nil }
            lock.unlock()
            handle.terminate()
            if case .ssh = target, remotePID > 1 { killRemoteTree(pid: remotePID) }
            let partial = rawOutput.trimmed.isEmpty ? "" : "\nPartial output:\n" + String(rawOutput.suffix(4000))
            return ExecutionResult(output: "[Command timed out after \(timeout)s and was stopped. The shell will reset to \(currentDirectory) on the next command.]\(partial)", failed: true)
        } catch {
            return ExecutionResult(output: "[Error running command: \(error.localizedDescription)]", failed: true)
        }
    }

    private func startBackground(command: String, workdir: String?) -> ExecutionResult {
        let dir = workdir.map(resolvePath) ?? currentDirectory
        lock.lock()
        jobCounter += 1
        let jobID = "bg-\(jobCounter)"
        lock.unlock()

        switch target {
        case .local:
            let logPath = FileManager.default.temporaryDirectory.appending(path: "termy-bg-\(UUID().uuidString.prefix(8)).log").path
            FileManager.default.createFile(atPath: logPath, contents: nil, attributes: [.posixPermissions: 0o600])
            guard let logHandle = FileHandle(forWritingAtPath: logPath) else {
                return ExecutionResult(output: "[Error: could not create background log file.]", failed: true)
            }
            let process = Process()
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (env["PATH"] ?? "") + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            env["PAGER"] = "cat"
            env["TERM"] = "dumb"
            process.environment = env
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            if !dir.isEmpty {
                process.currentDirectoryURL = URL(fileURLWithPath: dir)
            }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = logHandle
            process.standardError = logHandle
            do {
                try process.run()
                let pid = process.processIdentifier
                try? logHandle.close()
                usleep(250_000)
                let data = (try? Data(contentsOf: URL(fileURLWithPath: logPath))) ?? Data()
                let job = BackgroundJob(id: jobID, pid: pid, logPath: logPath, command: command, startedAt: Date(), readOffset: UInt64(data.count))
                lock.lock()
                jobs[jobID] = job
                lock.unlock()
                let alive = kill(pid, 0) == 0
                let initial = String(decoding: data.prefix(4000), as: UTF8.self).trimmed
                var reply = "Started background job \(jobID) (pid \(pid), \(alive ? "running" : "exited"))."
                if !initial.isEmpty { reply += "\nInitial output:\n" + initial }
                return ExecutionResult(output: reply, failed: false)
            } catch {
                try? logHandle.close()
                try? FileManager.default.removeItem(atPath: logPath)
                return ExecutionResult(output: "[Error starting background job: \(error.localizedDescription)]", failed: true)
            }
        case .ssh:
            let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
            let logPath = "/tmp/.termy-bg-\(token).log"
            let cdPart = dir.isEmpty ? "" : "cd \(singleQuoted(dir)) || exit 1; "
            let remote = "\(cdPart)nohup /bin/sh -c \(singleQuoted(command)) > \(singleQuoted(logPath)) 2>&1 < /dev/null & pid=$!; sleep 0.25; echo $pid; head -c 4000 \(singleQuoted(logPath)) 2>/dev/null"
            let (status, out) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: remote), stdin: nil, timeout: 15)
            guard status == 0 else {
                return ExecutionResult(output: "[Error starting remote background job: \(out)]", failed: true)
            }
            let lines = out.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let pid = Int32(String(lines.first ?? "").trimmed) ?? 0
            guard pid > 1 else {
                return ExecutionResult(output: "[Error: could not read remote background PID: \(out)]", failed: true)
            }
            let initial = lines.count > 1 ? String(lines[1]).trimmed : ""
            let job = BackgroundJob(id: jobID, pid: pid, logPath: logPath, command: command, startedAt: Date(), readOffset: UInt64(initial.utf8.count))
            lock.lock()
            jobs[jobID] = job
            lock.unlock()
            var reply = "Started background job \(jobID) (pid \(pid))."
            if !initial.isEmpty { reply += "\nInitial output:\n" + initial }
            return ExecutionResult(output: reply, failed: false)
        }
    }

    private func runManageProcess(_ args: [String: Any]) -> ExecutionResult {
        let action = (args["action"] as? String ?? "list").lowercased()
        let tailLines = min(max(args["tail_lines"] as? Int ?? 80, 1), 400)
        if action == "list" {
            lock.lock()
            let list = Array(jobs.values).sorted { $0.startedAt < $1.startedAt }
            lock.unlock()
            if list.isEmpty { return ExecutionResult(output: "No background jobs in this session.", failed: false) }
            let rows = list.map { job -> String in
                let alive = isJobAlive(job)
                let age = Int(Date().timeIntervalSince(job.startedAt))
                return "\(job.id)  pid=\(job.pid)  \(alive ? "running" : "exited")  \(age)s  \(job.command.prefix(80))"
            }
            return ExecutionResult(output: rows.joined(separator: "\n"), failed: false)
        }
        let jobID = (args["job_id"] as? String ?? "").trimmed
        lock.lock()
        guard var job = jobs[jobID] else {
            lock.unlock()
            return ExecutionResult(output: "[Error: unknown background job '\(jobID)'.]", failed: true)
        }
        lock.unlock()

        if action == "kill" {
            switch target {
            case .local:
                if job.pid > 1 {
                    kill(-job.pid, SIGTERM)
                    kill(job.pid, SIGTERM)
                    usleep(150_000)
                    if kill(job.pid, 0) == 0 {
                        kill(-job.pid, SIGKILL)
                        kill(job.pid, SIGKILL)
                    }
                }
                let finalText = readLocalLogTail(path: job.logPath, from: job.readOffset, tailLines: tailLines).text
                try? FileManager.default.removeItem(atPath: job.logPath)
                lock.lock()
                jobs.removeValue(forKey: jobID)
                lock.unlock()
                return ExecutionResult(output: "Stopped \(jobID) (pid \(job.pid))." + (finalText.isEmpty ? "" : "\nFinal output:\n" + finalText), failed: false)
            case .ssh:
                let remote = "pkill -TERM -P \(job.pid) 2>/dev/null; kill -TERM -\(job.pid) \(job.pid) 2>/dev/null; sleep 0.2; pkill -KILL -P \(job.pid) 2>/dev/null; kill -KILL -\(job.pid) \(job.pid) 2>/dev/null; tail -n \(tailLines) \(singleQuoted(job.logPath)) 2>/dev/null; rm -f \(singleQuoted(job.logPath))"
                let (_, out) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: remote), stdin: nil, timeout: 15)
                lock.lock()
                jobs.removeValue(forKey: jobID)
                lock.unlock()
                let trimmed = out.trimmed
                return ExecutionResult(output: "Stopped \(jobID) (pid \(job.pid))." + (trimmed.isEmpty ? "" : "\nFinal output:\n" + trimmed), failed: false)
            }
        }

        let alive = isJobAlive(job)
        switch target {
        case .local:
            let (text, newOffset) = readLocalLogTail(path: job.logPath, from: job.readOffset, tailLines: tailLines)
            job.readOffset = newOffset
            lock.lock()
            jobs[jobID] = job
            lock.unlock()
            let body = text.trimmed.isEmpty ? "(no new output)" : text
            return ExecutionResult(output: "\(jobID) (pid \(job.pid)): \(alive ? "running" : "exited")\n\(body)", failed: false)
        case .ssh:
            let remote = "if kill -0 \(job.pid) 2>/dev/null; then echo RUNNING; else echo EXITED; fi; tail -n \(tailLines) \(singleQuoted(job.logPath)) 2>/dev/null"
            let (_, out) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: remote), stdin: nil, timeout: 15)
            let parts = out.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let state = String(parts.first ?? "").trimmed == "RUNNING" ? "running" : "exited"
            let body = parts.count > 1 && !String(parts[1]).trimmed.isEmpty ? String(parts[1]) : "(no output)"
            return ExecutionResult(output: "\(jobID) (pid \(job.pid)): \(state)\n\(body)", failed: false)
        }
    }

    private func isJobAlive(_ job: BackgroundJob) -> Bool {
        switch target {
        case .local:
            return job.pid > 1 && kill(job.pid, 0) == 0
        case .ssh:
            let (rc, _) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: "kill -0 \(job.pid) 2>/dev/null"), stdin: nil, timeout: 10)
            return rc == 0
        }
    }

    private func readLocalLogTail(path: String, from offset: UInt64, tailLines: Int) -> (text: String, offset: UInt64) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return ("", offset) }
        defer { try? handle.close() }
        let end = handle.seekToEndOfFile()
        if end > offset {
            handle.seek(toFileOffset: offset)
            let data = handle.readData(ofLength: 32_768)
            return (String(decoding: data, as: UTF8.self), offset + UInt64(data.count))
        }
        let back = end > 16_384 ? end - 16_384 : 0
        handle.seek(toFileOffset: back)
        let data = handle.readDataToEndOfFile()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        return (lines.suffix(tailLines).joined(separator: "\n"), end)
    }

    func resolvePath(_ raw: String) -> String {
        let p = raw.trimmed
        lock.lock()
        let base = cwd
        let home = homeDir
        lock.unlock()
        if p.isEmpty || p == "." { return base.isEmpty ? "." : base }
        if p == "~" { return home.isEmpty ? "~" : home }
        if p.hasPrefix("~/") {
            return home.isEmpty ? p : home + "/" + String(p.dropFirst(2))
        }
        if p.hasPrefix("/") { return URL(fileURLWithPath: p).standardizedFileURL.path }
        if base.isEmpty { return p }
        return URL(fileURLWithPath: base).appendingPathComponent(p).standardizedFileURL.path
    }

    private func runReadFile(_ args: [String: Any]) -> ExecutionResult {
        let rawPath = (args["path"] as? String ?? "").trimmed
        let startLine = args["start_line"] as? Int
        let endLine = args["end_line"] as? Int
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            return Self.readLocalFile(path: path, startLine: startLine, endLine: endLine)
        case .ssh:
            var payload: [String: Any] = ["op": "read_file", "cwd": currentDirectory, "path": rawPath]
            if let startLine { payload["start_line"] = startLine }
            if let endLine { payload["end_line"] = endLine }
            return runRemotePythonTool(payload: payload, shFallback: remoteShRead(path: resolvePath(rawPath), start: startLine, end: endLine))
        }
    }

    static func readLocalFile(path: String, startLine: Int?, endLine: Int?) -> ExecutionResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            return ExecutionResult(output: "[Error: file not found: \(path)]", failed: true)
        }
        if isDir.boolValue {
            return ExecutionResult(output: "[Error: '\(path)' is a directory. Use list_dir instead.]", failed: true)
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return ExecutionResult(output: "[Error: could not read file: \(path)]", failed: true)
        }
        if data.prefix(8192).contains(0) {
            return ExecutionResult(output: "[Binary file: \(path) (\(data.count) bytes). Cannot display as text.]", failed: true)
        }
        if data.isEmpty {
            return ExecutionResult(output: "(empty file: \(path))", failed: false)
        }
        let text = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        return formatFileLines(text: text, path: path, startLine: startLine, endLine: endLine)
    }

    private static func formatFileLines(text: String, path: String, startLine: Int?, endLine: Int?) -> ExecutionResult {
        var all = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if all.last?.isEmpty == true && text.hasSuffix("\n") { all.removeLast() }
        let total = all.count
        let start = max(1, startLine ?? 1)
        if start > total && total > 0 {
            return ExecutionResult(output: "[Error: start_line \(start) is beyond end of file (\(total) lines).]", failed: true)
        }
        let defaultEnd = startLine == nil && endLine == nil ? min(total, 400) : min(total, start + 799)
        let end = min(total, max(start, min(endLine ?? defaultEnd, start + 799)))
        var out: [String] = []
        var bytes = 0
        var lastShown = start - 1
        let width = String(end).count
        for lineNum in start...end {
            let line = all[lineNum - 1]
            let numbered = String(format: "%\(width)d | %@", lineNum, line)
            if bytes + numbered.utf8.count > 46_000 && !out.isEmpty { break }
            out.append(numbered)
            bytes += numbered.utf8.count + 1
            lastShown = lineNum
        }
        if lastShown < total {
            out.append("[Showing lines \(start)-\(lastShown) of \(total) in \(path). Pass start_line and end_line to read more.]")
        }
        return ExecutionResult(output: out.joined(separator: "\n"), failed: false)
    }

    private func runWriteFile(_ args: [String: Any]) -> ExecutionResult {
        let rawPath = (args["path"] as? String ?? "").trimmed
        let content = args["content"] as? String ?? ""
        let createDirs = args["create_dirs"] as? Bool ?? true
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            return Self.writeLocalFile(path: path, content: content, createDirs: createDirs)
        case .ssh:
            let payload: [String: Any] = ["op": "write_file", "cwd": currentDirectory, "path": rawPath, "content": content, "create_dirs": createDirs]
            let resolved = resolvePath(rawPath)
            let shFallback = (createDirs ? "mkdir -p $(dirname \(singleQuoted(resolved))) && " : "") + "cat > \(singleQuoted(resolved))"
            return runRemotePythonTool(payload: payload, shFallback: shFallback, shFallbackStdin: Data(content.utf8))
        }
    }

    static func writeLocalFile(path: String, content: String, createDirs: Bool) -> ExecutionResult {
        let url = URL(fileURLWithPath: path)
        do {
            if createDirs {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            }
            let data = Data(content.utf8)
            try data.write(to: url, options: .atomic)
            let lines = content.isEmpty ? 0 : content.split(separator: "\n", omittingEmptySubsequences: false).count
            return ExecutionResult(output: "Wrote \(path) (\(lines) lines, \(data.count) bytes).", failed: false)
        } catch {
            return ExecutionResult(output: "[Error writing \(path): \(error.localizedDescription)]", failed: true)
        }
    }

    private func runEditFile(_ args: [String: Any]) -> ExecutionResult {
        let rawPath = (args["path"] as? String ?? "").trimmed
        let replaceAll = args["replace_all"] as? Bool ?? false
        var pairs: [(old: String, new: String)] = []
        if let edits = args["edits"] as? [[String: Any]], !edits.isEmpty {
            for e in edits {
                if let o = e["old_text"] as? String, let n = e["new_text"] as? String {
                    pairs.append((o, n))
                }
            }
        } else if let o = args["old_text"] as? String, let n = args["new_text"] as? String {
            pairs.append((o, n))
        }
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            return Self.editLocalFile(path: path, edits: pairs, replaceAll: replaceAll)
        case .ssh:
            let editDicts = pairs.map { ["old_text": $0.old, "new_text": $0.new] }
            let payload: [String: Any] = ["op": "edit_file", "cwd": currentDirectory, "path": rawPath, "edits": editDicts, "replace_all": replaceAll]
            return runRemotePythonTool(payload: payload, shFallback: nil)
        }
    }

    static func editLocalFile(path: String, edits: [(old: String, new: String)], replaceAll: Bool) -> ExecutionResult {
        guard !edits.isEmpty else {
            return ExecutionResult(output: "[Not edited: no edits provided.]", failed: true)
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            return ExecutionResult(output: "[Not edited: file not found: \(path)]", failed: true)
        }
        guard let data = try? Data(contentsOf: url) else {
            return ExecutionResult(output: "[Not edited: could not read \(path)]", failed: true)
        }
        if data.prefix(8192).contains(0) {
            return ExecutionResult(output: "[Not edited: \(path) appears to be a binary file.]", failed: true)
        }
        let original = String(decoding: data, as: UTF8.self)
        var updated = original
        for (index, edit) in edits.enumerated() {
            guard !edit.old.isEmpty else {
                return ExecutionResult(output: "[Not edited: edit #\(index + 1) has empty old_text.]", failed: true)
            }
            let matches = occurrences(of: edit.old, in: updated)
            if matches == 0 {
                return ExecutionResult(output: "[Not edited: old_text in edit #\(index + 1) was not found in \(path). Read the file first to verify exact text and whitespace.]", failed: true)
            }
            if matches > 1 && !replaceAll {
                return ExecutionResult(output: "[Not edited: old_text in edit #\(index + 1) matched \(matches) times in \(path). Provide more surrounding lines or set replace_all: true.]", failed: true)
            }
            if replaceAll {
                updated = updated.replacingOccurrences(of: edit.old, with: edit.new)
            } else if let range = updated.range(of: edit.old) {
                updated.replaceSubrange(range, with: edit.new)
            }
        }
        do {
            try Data(updated.utf8).write(to: url, options: .atomic)
        } catch {
            return ExecutionResult(output: "[Not edited: failed to write \(path): \(error.localizedDescription)]", failed: true)
        }
        let diff = unifiedDiff(old: original, new: updated, label: url.lastPathComponent)
        return ExecutionResult(output: diff.isEmpty ? "Edited \(path) (no textual changes)." : diff, failed: false)
    }

    private static func occurrences(of needle: String, in haystack: String) -> Int {
        var count = 0
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            count += 1
            start = range.upperBound
        }
        return count
    }

    static func unifiedDiff(old: String, new: String, label: String, context: Int = 3) -> String {
        let a = old.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = new.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let diff = b.difference(from: a)
        var removed = Set<Int>()
        var inserted: [Int: [String]] = [:]
        var remOffsets: [Int] = []
        for change in diff {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset); remOffsets.append(offset)
            case .insert(let offset, let element, _): inserted[offset, default: []].append(element)
            }
        }
        if removed.isEmpty && inserted.isEmpty { return "" }
        enum Op { case same(Int, Int, String), del(Int, String), add(Int, String) }
        var ops: [Op] = []
        var ai = 0
        var bi = 0
        while ai < a.count || bi < b.count {
            if ai < a.count && removed.contains(ai) {
                ops.append(.del(ai + 1, a[ai]))
                ai += 1
            } else if bi < b.count && inserted[bi] != nil {
                ops.append(.add(bi + 1, b[bi]))
                bi += 1
            } else if ai < a.count && bi < b.count {
                ops.append(.same(ai + 1, bi + 1, a[ai]))
                ai += 1
                bi += 1
            } else if ai < a.count {
                ops.append(.del(ai + 1, a[ai]))
                ai += 1
            } else {
                ops.append(.add(bi + 1, b[bi]))
                bi += 1
            }
        }
        let changedIndices = ops.enumerated().compactMap { idx, op -> Int? in
            if case .same = op { return nil }
            return idx
        }
        guard !changedIndices.isEmpty else { return "" }
        var ranges: [ClosedRange<Int>] = []
        for idx in changedIndices {
            let lo = max(0, idx - context)
            let hi = min(ops.count - 1, idx + context)
            if let last = ranges.last, lo <= last.upperBound + 1 {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, hi)
            } else {
                ranges.append(lo...hi)
            }
        }
        var out = ["--- a/\(label)", "+++ b/\(label)"]
        for range in ranges {
            var aStart = 0, aCount = 0, bStart = 0, bCount = 0
            var lines: [String] = []
            for idx in range {
                switch ops[idx] {
                case .same(let al, let bl, let t):
                    if aStart == 0 { aStart = al }
                    if bStart == 0 { bStart = bl }
                    aCount += 1; bCount += 1
                    lines.append(" " + t)
                case .del(let al, let t):
                    if aStart == 0 { aStart = al }
                    aCount += 1
                    lines.append("-" + t)
                case .add(let bl, let t):
                    if bStart == 0 { bStart = bl }
                    bCount += 1
                    lines.append("+" + t)
                }
            }
            out.append("@@ -\(max(1, aStart)),\(aCount) +\(max(1, bStart)),\(bCount) @@")
            out.append(contentsOf: lines)
            if out.count > 120 {
                out = Array(out.prefix(120)) + ["[… diff truncated …]"]
                break
            }
        }
        return out.joined(separator: "\n")
    }

    private func runDeleteFile(_ args: [String: Any]) -> ExecutionResult {
        let rawPath = (args["path"] as? String ?? "").trimmed
        let recursive = args["recursive"] as? Bool ?? false
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            guard path != "/" && path != homeDir else {
                return ExecutionResult(output: "[Not deleted: refusing to delete '\(path)'.]", failed: true)
            }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
                return ExecutionResult(output: "[Error: path not found: \(path)]", failed: true)
            }
            if isDir.boolValue && !recursive {
                return ExecutionResult(output: "[Error: '\(path)' is a directory. Pass recursive: true to delete it.]", failed: true)
            }
            do {
                try FileManager.default.removeItem(atPath: path)
                return ExecutionResult(output: "Deleted \(path).", failed: false)
            } catch {
                return ExecutionResult(output: "[Error deleting \(path): \(error.localizedDescription)]", failed: true)
            }
        case .ssh:
            let payload: [String: Any] = ["op": "delete_file", "cwd": currentDirectory, "path": rawPath, "recursive": recursive]
            let resolved = resolvePath(rawPath)
            let shFallback = recursive ? "rm -rf \(singleQuoted(resolved))" : "rm -f \(singleQuoted(resolved))"
            return runRemotePythonTool(payload: payload, shFallback: shFallback)
        }
    }

    private func runListDir(_ args: [String: Any]) -> ExecutionResult {
        let rawPath = (args["path"] as? String ?? ".").trimmed
        let depth = min(max(args["depth"] as? Int ?? 2, 1), 4)
        let showHidden = args["show_hidden"] as? Bool ?? false
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            return Self.listLocalDir(path: path, depth: depth, showHidden: showHidden)
        case .ssh:
            let payload: [String: Any] = ["op": "list_dir", "cwd": currentDirectory, "path": rawPath, "depth": depth, "show_hidden": showHidden]
            let resolved = resolvePath(rawPath)
            let shFallback = "ls -la \(singleQuoted(resolved))"
            return runRemotePythonTool(payload: payload, shFallback: shFallback)
        }
    }

    static func listLocalDir(path: String, depth: Int, showHidden: Bool) -> ExecutionResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else {
            return ExecutionResult(output: "[Error: directory not found: \(path)]", failed: true)
        }
        guard isDir.boolValue else {
            return ExecutionResult(output: "[Error: '\(path)' is a file, not a directory.]", failed: true)
        }
        var lines: [String] = ["\(path)/"]
        var truncated = false
        let limit = 250

        func walk(_ dir: URL, level: Int, prefix: String) {
            guard !truncated else { return }
            let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]
            guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: showHidden ? [] : [.skipsHiddenFiles]) else { return }
            let sorted = urls.sorted { a, b in
                let ad = (try? a.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                let bd = (try? b.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if ad != bd { return ad }
                return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
            }
            for item in sorted {
                if lines.count >= limit { truncated = true; return }
                let vals = try? item.resourceValues(forKeys: Set(keys))
                let isSubdir = vals?.isDirectory == true && vals?.isSymbolicLink != true
                let name = item.lastPathComponent
                if isSubdir {
                    lines.append("\(prefix)\(name)/")
                    if level < depth && !ignoredDirs.contains(name) {
                        walk(item, level: level + 1, prefix: prefix + "  ")
                    }
                } else {
                    let size = formatBytes(vals?.fileSize ?? 0)
                    lines.append("\(prefix)\(name)  (\(size))")
                }
            }
        }
        walk(URL(fileURLWithPath: path), level: 1, prefix: "  ")
        if lines.count == 1 { lines.append("  (empty)") }
        if truncated { lines.append("[Listing capped at \(limit) entries. Pass a narrower path or lower depth.]") }
        return ExecutionResult(output: lines.joined(separator: "\n"), failed: false)
    }

    private static func formatBytes(_ count: Int) -> String {
        if count < 1024 { return "\(count) B" }
        if count < 1024 * 1024 { return String(format: "%.1f KB", Double(count) / 1024.0) }
        return String(format: "%.1f MB", Double(count) / (1024.0 * 1024.0))
    }

    private func runFindFiles(_ args: [String: Any]) -> ExecutionResult {
        let pattern = (args["pattern"] as? String ?? "").trimmed
        let rawPath = (args["path"] as? String ?? ".").trimmed
        let maxResults = min(max(args["max_results"] as? Int ?? 100, 1), 300)
        switch target {
        case .local:
            let path = resolvePath(rawPath)
            return Self.findLocalFiles(pattern: pattern, root: path, maxResults: maxResults)
        case .ssh:
            let payload: [String: Any] = ["op": "find_files", "cwd": currentDirectory, "pattern": pattern, "path": rawPath, "max_results": maxResults]
            let resolved = resolvePath(rawPath)
            let shFallback = "find \(singleQuoted(resolved)) -maxdepth 8 -name \(singleQuoted(pattern)) 2>/dev/null | head -n \(maxResults)"
            return runRemotePythonTool(payload: payload, shFallback: shFallback)
        }
    }

    static func findLocalFiles(pattern: String, root: String, maxResults: Int) -> ExecutionResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root, isDirectory: &isDir), isDir.boolValue else {
            return ExecutionResult(output: "[Error: directory not found: \(root)]", failed: true)
        }
        let rootURL = URL(fileURLWithPath: root).standardizedFileURL
        let rootPrefix = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        var matches: [String] = []
        var more = false
        let matchFull = pattern.contains("/")
        let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        )
        while let url = enumerator?.nextObject() as? URL {
            let name = url.lastPathComponent
            let isSubdir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isSubdir && ignoredDirs.contains(name) && !pattern.contains(name) {
                enumerator?.skipDescendants()
                continue
            }
            if isSubdir { continue }
            let full = url.standardizedFileURL.path
            let rel = full.hasPrefix(rootPrefix) ? String(full.dropFirst(rootPrefix.count)) : name
            let matched = matchFull ? globMatch(pattern: pattern, text: rel) : globMatch(pattern: pattern, text: name)
            if matched {
                if matches.count >= maxResults { more = true; break }
                matches.append(rel)
            }
        }
        matches.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        if matches.isEmpty { return ExecutionResult(output: "No files matched '\(pattern)' in \(root).", failed: false) }
        if more { matches.append("[Capped at \(maxResults) matches. Narrow path or pattern.]") }
        return ExecutionResult(output: matches.joined(separator: "\n"), failed: false)
    }

    static func globMatch(pattern: String, text: String) -> Bool {
        var regex = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                if i + 1 < chars.count && chars[i + 1] == "*" {
                    if i + 2 < chars.count && chars[i + 2] == "/" {
                        regex += "(?:.*/)?"
                        i += 3
                        continue
                    }
                    regex += ".*"
                    i += 2
                    continue
                }
                regex += "[^/]*"
            } else if c == "?" {
                regex += "[^/]"
            } else if "\\^$.|+()[]{}".contains(c) {
                regex += "\\\(c)"
            } else {
                regex.append(c)
            }
            i += 1
        }
        regex += "$"
        return text.range(of: regex, options: .regularExpression) != nil
    }

    private func runGrepSearch(_ args: [String: Any]) -> ExecutionResult {
        let pattern = args["pattern"] as? String ?? ""
        let rawPath = (args["path"] as? String ?? ".").trimmed
        let glob = (args["glob"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
        let ci = args["case_insensitive"] as? Bool ?? false
        let context = min(max(args["context_lines"] as? Int ?? 0, 0), 5)
        let maxResults = min(max(args["max_results"] as? Int ?? 100, 1), 300)

        switch target {
        case .local:
            let path = resolvePath(rawPath)
            guard FileManager.default.fileExists(atPath: path) else {
                return ExecutionResult(output: "[Error: path not found: \(path)]", failed: true)
            }
            let rgPaths = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg", "/usr/bin/rg"]
            if let rg = rgPaths.first(where: FileManager.default.isExecutableFile) {
                var rgArgs = ["--no-heading", "--line-number", "--color", "never", "--max-filesize", "2M"]
                if ci { rgArgs.append("-i") }
                if context > 0 { rgArgs += ["-C", String(context)] }
                if let glob { rgArgs += ["--glob", glob] }
                rgArgs += ["-e", pattern, "--", path]
                let (rc, out) = runOneShot(executable: rg, arguments: rgArgs, stdin: nil, timeout: 30, cwd: currentDirectory)
                return formatGrepOutput(rc: rc, output: out, pattern: pattern, maxLines: maxResults)
            }
            var grepArgs = ["-rnE", "--binary-files=without-match"]
            for dir in Self.ignoredDirs.sorted() { grepArgs.append("--exclude-dir=\(dir)") }
            if ci { grepArgs.append("-i") }
            if context > 0 { grepArgs += ["-C", String(context)] }
            if let glob { grepArgs.append("--include=\(glob)") }
            grepArgs += ["-e", pattern, "--", path]
            let (rc, out) = runOneShot(executable: "/usr/bin/grep", arguments: grepArgs, stdin: nil, timeout: 30, cwd: currentDirectory)
            return formatGrepOutput(rc: rc, output: out, pattern: pattern, maxLines: maxResults)
        case .ssh:
            let payload: [String: Any] = [
                "op": "grep_search", "cwd": currentDirectory, "pattern": pattern,
                "path": rawPath, "glob": glob ?? "", "case_insensitive": ci,
                "context_lines": context, "max_results": maxResults
            ]
            let resolved = resolvePath(rawPath)
            var shFlags = "-rnE"
            if ci { shFlags += "i" }
            let shFallback = "grep \(shFlags) --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=.build -e \(singleQuoted(pattern)) -- \(singleQuoted(resolved)) 2>&1 | head -n \(maxResults)"
            return runRemotePythonTool(payload: payload, shFallback: shFallback)
        }
    }

    private func formatGrepOutput(rc: Int32, output: String, pattern: String, maxLines: Int) -> ExecutionResult {
        if rc == 1 && output.trimmed.isEmpty {
            return ExecutionResult(output: "No matches for '\(pattern)'.", failed: false)
        }
        if rc >= 2 && output.trimmed.isEmpty {
            return ExecutionResult(output: "[Search failed (exit code \(rc)).]", failed: true)
        }
        let all = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var kept = Array(all.prefix(maxLines))
        if all.count > maxLines {
            kept.append("[Capped at \(maxLines) lines (\(all.count) total). Narrow path, glob, or pattern.]")
        }
        let joined = kept.joined(separator: "\n")
        if joined.count > 32_000 {
            return ExecutionResult(output: String(joined.prefix(32_000)) + "\n[Search output truncated at 32 KB.]", failed: false)
        }
        return ExecutionResult(output: joined.trimmed.isEmpty ? "No matches for '\(pattern)'." : joined, failed: rc >= 2)
    }

    private func runGitInspect(_ args: [String: Any]) -> ExecutionResult {
        let action = (args["action"] as? String ?? "status").lowercased()
        let path = (args["path"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
        let ref = (args["ref"] as? String).flatMap { $0.trimmed.isEmpty ? nil : $0.trimmed }
        let staged = args["staged"] as? Bool ?? false
        let limit = min(max(args["limit"] as? Int ?? 20, 1), 100)

        var gitArgs: [String] = []
        switch action {
        case "status":
            gitArgs = ["status", "--short", "--branch"]
        case "branch":
            gitArgs = ["branch", "-a", "-vv"]
        case "log":
            gitArgs = ["log", "-n", String(limit), "--oneline", "--decorate"]
            if let ref { gitArgs.append(ref) }
            if let path { gitArgs += ["--", path] }
        case "diff":
            gitArgs = ["diff"]
            if staged { gitArgs.append("--staged") }
            if let ref { gitArgs.append(ref) }
            if let path { gitArgs += ["--", path] }
        case "show":
            gitArgs = ["show", "--stat", "--patch", ref ?? "HEAD"]
            if let path { gitArgs += ["--", path] }
        default:
            return ExecutionResult(output: "[Error: unsupported git_inspect action '\(action)'.]", failed: true)
        }

        let dir = currentDirectory
        let rc: Int32
        let out: String
        switch target {
        case .local:
            let full = ["-C", dir] + gitArgs
            (rc, out) = runOneShot(executable: "/usr/bin/git", arguments: full, stdin: nil, timeout: 25)
        case .ssh:
            let remoteDir = currentDirectory
            let escaped = (["git", "-C", remoteDir.isEmpty ? "." : remoteDir] + gitArgs).map(singleQuoted).joined(separator: " ")
            (rc, out) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: "GIT_PAGER=cat " + escaped), stdin: nil, timeout: 25)
        }
        let body = out.trimmed.isEmpty ? "(no output)" : out
        let clipped = body.count > 32_000 ? String(body.prefix(32_000)) + "\n[Git output truncated at 32 KB.]" : body
        return ExecutionResult(output: rc == 0 ? clipped : clipped + "\n[Exit code: \(rc)]", failed: rc != 0)
    }

    private func runOneShot(executable: String, arguments: [String], stdin: Data?, timeout: Int, cwd: String? = nil) -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["GIT_PAGER"] = "cat"
        env["PAGER"] = "cat"
        process.environment = env
        if let cwd, !cwd.isEmpty, FileManager.default.fileExists(atPath: cwd) {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
        }
        let outPipe = Pipe()
        let inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = outPipe
        process.standardInput = stdin != nil ? inPipe : FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (1, error.localizedDescription)
        }
        lock.lock()
        activeProcess = process
        lock.unlock()
        defer {
            lock.lock()
            if activeProcess === process { activeProcess = nil }
            lock.unlock()
        }
        if let stdin {
            let writer = inPipe.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .userInitiated).async {
                try? writer.write(contentsOf: stdin)
                try? writer.close()
            }
        }
        let fd = outPipe.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let deadline = Date().addingTimeInterval(TimeInterval(timeout))
        var result = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        var timedOut = false
        while true {
            let count = read(fd, &buf, buf.count)
            if count > 0 {
                if result.count < 262_144 {
                    result.append(buf, count: min(count, 262_144 - result.count))
                }
            } else if count == 0 && !process.isRunning {
                break
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                break
            } else {
                if Date() >= deadline {
                    timedOut = true
                    process.terminate()
                    usleep(100_000)
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    break
                }
                usleep(15_000)
            }
        }
        process.waitUntilExit()
        try? outPipe.fileHandleForReading.close()
        let text = String(decoding: result, as: UTF8.self)
        if timedOut {
            return (124, text + "\n[Timed out after \(timeout)s.]")
        }
        return (process.terminationStatus, text)
    }

    private func runRemotePythonTool(payload: [String: Any], shFallback: String?, shFallbackStdin: Data? = nil) -> ExecutionResult {
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []) else {
            return ExecutionResult(output: "[Error encoding tool request.]", failed: true)
        }
        let remoteCmd = "if command -v python3 >/dev/null 2>&1; then exec python3 -c \(singleQuoted(Self.remotePythonHelper)); else exit 127; fi"
        let (rc, out) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: remoteCmd), stdin: data, timeout: 30)
        if rc == 127, let shFallback {
            let (frc, fout) = runOneShot(executable: "/usr/bin/ssh", arguments: sshArgs(remoteCommand: shFallback), stdin: shFallbackStdin, timeout: 30)
            let body = fout.trimmed.isEmpty ? (frc == 0 ? "Done." : "[Exit code: \(frc)]") : fout
            return ExecutionResult(output: body, failed: frc != 0)
        }
        if let parsed = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
           let text = parsed["output"] as? String,
           let failed = parsed["failed"] as? Bool {
            return ExecutionResult(output: text, failed: failed)
        }
        return ExecutionResult(output: out.trimmed.isEmpty ? "[Remote tool failed (exit \(rc)).]" : out, failed: rc != 0)
    }

    private func remoteShRead(path: String, start: Int?, end: Int?) -> String {
        if let start, let end {
            return "nl -ba \(singleQuoted(path)) | sed -n '\(start),\(end)p'"
        }
        return "nl -ba \(singleQuoted(path)) | head -n 400"
    }

    private func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func validatePublicURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || host.hasSuffix(".internal") {
            return nil
        }
        if isPrivateAddress(host) { return nil }
        return url
    }

    private static func isPrivateAddress(_ host: String) -> Bool {
        let stripped = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let v4 = IPv4Address(stripped) {
            let b = Array(v4.rawValue)
            if b[0] == 0 || b[0] == 10 || b[0] == 127 { return true }
            if b[0] == 169 && b[1] == 254 { return true }
            if b[0] == 172 && (16...31).contains(b[1]) { return true }
            if b[0] == 192 && b[1] == 168 { return true }
            if b[0] == 100 && (64...127).contains(b[1]) { return true }
            return false
        }
        if let v6 = IPv6Address(stripped) {
            let b = Array(v6.rawValue)
            if b.allSatisfy({ $0 == 0 }) { return true }
            if b.dropLast().allSatisfy({ $0 == 0 }) && b.last == 1 { return true }
            if (b[0] & 0xfe) == 0xfc { return true }
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }
            if b[0...9].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {
                let mapped = "\(b[12]).\(b[13]).\(b[14]).\(b[15])"
                return isPrivateAddress(mapped)
            }
            return false
        }
        return false
    }

    private func runFetchURL(_ args: [String: Any]) async -> ExecutionResult {
        let raw = (args["url"] as? String ?? "").trimmed
        guard let url = Self.validatePublicURL(raw) else {
            return ExecutionResult(output: "[Not fetched: invalid or non-public URL.]", failed: true)
        }
        let maxChars = min(max(args["max_chars"] as? Int ?? 20_000, 500), 40_000)
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Termy/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("text/markdown, text/plain, text/html, application/json;q=0.9, */*;q=0.5", forHTTPHeaderField: "Accept")
        let client = ChatSettings.makeClient()
        defer { client.invalidateAndCancel() }
        do {
            let (data, response) = try await client.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return ExecutionResult(output: "[Error: non-HTTP response.]", failed: true)
            }
            if (300...399).contains(http.statusCode), let loc = http.value(forHTTPHeaderField: "Location") {
                return ExecutionResult(output: "[HTTP \(http.statusCode) redirect to: \(loc)]", failed: false)
            }
            guard data.count <= 2_000_000 else {
                return ExecutionResult(output: "[Error: response exceeds 2 MB limit.]", failed: true)
            }
            let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let rawText = String(decoding: data, as: UTF8.self)
            let cleaned = contentType.contains("html") ? Self.stripHTML(rawText) : rawText
            let trimmed = cleaned.trimmed
            let body: String
            if trimmed.count > maxChars {
                body = String(trimmed.prefix(maxChars)) + "\n[Truncated at \(maxChars) chars of \(trimmed.count).]"
            } else {
                body = trimmed.isEmpty ? "(empty response)" : trimmed
            }
            return ExecutionResult(output: "HTTP \(http.statusCode) (\(url.absoluteString))\n\n\(body)", failed: !(200...299).contains(http.statusCode))
        } catch {
            return ExecutionResult(output: "[Fetch error: \(error.localizedDescription)]", failed: true)
        }
    }

    static func stripHTML(_ html: String) -> String {
        var text = html
        for tag in ["script", "style", "noscript", "svg"] {
            text = text.replacingOccurrences(of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", with: " ", options: [.regularExpression, .caseInsensitive])
        }
        text = text.replacingOccurrences(of: "<(br|p|div|li|tr|h[1-6]|section|article|header|footer|pre)\\b[^>]*>", with: "\n", options: [.regularExpression, .caseInsensitive])
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " ")]
        for (k, v) in entities { text = text.replacingOccurrences(of: k, with: v) }
        var lines: [String] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if line.isEmpty && (lines.last?.isEmpty ?? true) { continue }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static let remotePythonHelper = #"""
import difflib, fnmatch, json, os, shutil, subprocess, sys

IGN = {'.git', 'node_modules', '.build', '__pycache__', '.venv', 'venv', 'dist', 'target', '.next', '.cache'}

def out(text, failed=False):
    sys.stdout.write(json.dumps({'output': text, 'failed': failed}))

def resolve(cwd, raw):
    p = (raw or '').strip()
    if not p or p == '.':
        return cwd or os.getcwd()
    if p.startswith('~'):
        return os.path.abspath(os.path.expanduser(p))
    if os.path.isabs(p):
        return os.path.normpath(p)
    return os.path.normpath(os.path.join(cwd or os.getcwd(), p))

def fmt_bytes(n):
    if n < 1024: return f'{n} B'
    if n < 1048576: return f'{n/1024:.1f} KB'
    return f'{n/1048576:.1f} MB'

try:
    req = json.loads(sys.stdin.read())
    op = req.get('op')
    cwd = req.get('cwd') or os.getcwd()
    if op == 'read_file':
        p = resolve(cwd, req.get('path'))
        if not os.path.exists(p): out(f'[Error: file not found: {p}]', True); sys.exit(0)
        if os.path.isdir(p): out(f"[Error: '{p}' is a directory. Use list_dir instead.]", True); sys.exit(0)
        raw = open(p, 'rb').read()
        if b'\x00' in raw[:8192]: out(f'[Binary file: {p} ({len(raw)} bytes). Cannot display as text.]', True); sys.exit(0)
        if not raw: out(f'(empty file: {p})'); sys.exit(0)
        lines = raw.decode('utf-8', 'replace').replace('\r\n', '\n').split('\n')
        if lines and lines[-1] == '': lines.pop()
        total = len(lines)
        sl = req.get('start_line')
        el = req.get('end_line')
        start = max(1, sl or 1)
        if start > total and total > 0: out(f'[Error: start_line {start} is beyond end of file ({total} lines).]', True); sys.exit(0)
        default_end = min(total, 400) if sl is None and el is None else min(total, start + 799)
        end = min(total, max(start, min(el or default_end, start + 799)))
        w = len(str(end))
        res, sz, last = [], 0, start - 1
        for i in range(start, end + 1):
            row = f'{i:>{w}} | {lines[i-1]}'
            if sz + len(row.encode('utf-8')) > 46000 and res: break
            res.append(row); sz += len(row.encode('utf-8')) + 1; last = i
        if last < total: res.append(f'[Showing lines {start}-{last} of {total} in {p}. Pass start_line and end_line to read more.]')
        out('\n'.join(res))
    elif op == 'write_file':
        p = resolve(cwd, req.get('path'))
        if req.get('create_dirs', True):
            d = os.path.dirname(p)
            if d: os.makedirs(d, exist_ok=True)
        content = req.get('content', '')
        data = content.encode('utf-8')
        tmp = p + f'.termy.tmp.{os.getpid()}'
        with open(tmp, 'wb') as f: f.write(data)
        os.replace(tmp, p)
        lc = 0 if not content else len(content.split('\n'))
        out(f'Wrote {p} ({lc} lines, {len(data)} bytes).')
    elif op == 'edit_file':
        p = resolve(cwd, req.get('path'))
        if not os.path.exists(p): out(f'[Not edited: file not found: {p}]', True); sys.exit(0)
        raw = open(p, 'rb').read()
        if b'\x00' in raw[:8192]: out(f'[Not edited: {p} appears to be a binary file.]', True); sys.exit(0)
        orig = raw.decode('utf-8', 'replace')
        cur = orig
        rep_all = bool(req.get('replace_all'))
        for idx, e in enumerate(req.get('edits') or []):
            old, new = e.get('old_text', ''), e.get('new_text', '')
            if not old: out(f'[Not edited: edit #{idx+1} has empty old_text.]', True); sys.exit(0)
            c = cur.count(old)
            if c == 0: out(f'[Not edited: old_text in edit #{idx+1} was not found in {p}. Read the file first to verify exact text and whitespace.]', True); sys.exit(0)
            if c > 1 and not rep_all: out(f'[Not edited: old_text in edit #{idx+1} matched {c} times in {p}. Provide more surrounding lines or set replace_all: true.]', True); sys.exit(0)
            cur = cur.replace(old, new) if rep_all else cur.replace(old, new, 1)
        tmp = p + f'.termy.tmp.{os.getpid()}'
        with open(tmp, 'wb') as f: f.write(cur.encode('utf-8'))
        os.replace(tmp, p)
        name = os.path.basename(p)
        diff = list(difflib.unified_diff(orig.splitlines(), cur.splitlines(), fromfile=f'a/{name}', tofile=f'b/{name}', lineterm='', n=3))
        if len(diff) > 120: diff = diff[:120] + ['[… diff truncated …]']
        out('\n'.join(diff) if diff else f'Edited {p} (no textual changes).')
    elif op == 'delete_file':
        p = resolve(cwd, req.get('path'))
        if p in ('/', os.path.expanduser('~')): out(f"[Not deleted: refusing to delete '{p}'.]", True); sys.exit(0)
        if not os.path.exists(p) and not os.path.islink(p): out(f'[Error: path not found: {p}]', True); sys.exit(0)
        if os.path.isdir(p) and not os.path.islink(p):
            if not req.get('recursive'): out(f"[Error: '{p}' is a directory. Pass recursive: true to delete it.]", True); sys.exit(0)
            shutil.rmtree(p)
        else:
            os.remove(p)
        out(f'Deleted {p}.')
    elif op == 'list_dir':
        p = resolve(cwd, req.get('path') or '.')
        if not os.path.isdir(p): out(f'[Error: directory not found: {p}]', True); sys.exit(0)
        depth = max(1, min(4, int(req.get('depth') or 2)))
        hidden = bool(req.get('show_hidden'))
        res = [p + '/']
        trunc = [False]
        def walk(d, lv, pref):
            if trunc[0]: return
            try: entries = list(os.scandir(d))
            except Exception: return
            if not hidden: entries = [e for e in entries if not e.name.startswith('.')]
            entries.sort(key=lambda e: (not e.is_dir(follow_symlinks=False), e.name.lower()))
            for e in entries:
                if len(res) >= 250: trunc[0] = True; return
                if e.is_dir(follow_symlinks=False):
                    res.append(f'{pref}{e.name}/')
                    if lv < depth and e.name not in IGN: walk(e.path, lv + 1, pref + '  ')
                else:
                    try: sz = fmt_bytes(e.stat(follow_symlinks=False).st_size)
                    except Exception: sz = '?'
                    res.append(f'{pref}{e.name}  ({sz})')
        walk(p, 1, '  ')
        if len(res) == 1: res.append('  (empty)')
        if trunc[0]: res.append('[Listing capped at 250 entries. Pass a narrower path or lower depth.]')
        out('\n'.join(res))
    elif op == 'find_files':
        p = resolve(cwd, req.get('path') or '.')
        pat = (req.get('pattern') or '').strip()
        lim = max(1, min(300, int(req.get('max_results') or 100)))
        if not os.path.isdir(p): out(f'[Error: directory not found: {p}]', True); sys.exit(0)
        full_match = '/' in pat
        res, more = [], False
        for root, dirs, files in os.walk(p):
            dirs[:] = sorted(d for d in dirs if d not in IGN or d in pat)
            for fn in sorted(files):
                rel = os.path.relpath(os.path.join(root, fn), p)
                target = rel if full_match else fn
                if fnmatch.fnmatch(target, pat) or (pat.startswith('**/') and fnmatch.fnmatch(rel, pat[3:])):
                    if len(res) >= lim: more = True; break
                    res.append(rel)
            if more: break
        if not res: out(f"No files matched '{pat}' in {p}.")
        else:
            if more: res.append(f'[Capped at {lim} matches. Narrow path or pattern.]')
            out('\n'.join(res))
    elif op == 'grep_search':
        p = resolve(cwd, req.get('path') or '.')
        if not os.path.exists(p): out(f'[Error: path not found: {p}]', True); sys.exit(0)
        pat = req.get('pattern') or ''
        gl = (req.get('glob') or '').strip()
        ci = bool(req.get('case_insensitive'))
        ctx = max(0, min(5, int(req.get('context_lines') or 0)))
        lim = max(1, min(300, int(req.get('max_results') or 100)))
        if shutil.which('rg'):
            cmd = ['rg', '--no-heading', '--line-number', '--color', 'never', '--max-filesize', '2M']
            if ci: cmd.append('-i')
            if ctx: cmd += ['-C', str(ctx)]
            if gl: cmd += ['--glob', gl]
            cmd += ['-e', pat, '--', p]
        else:
            cmd = ['grep', '-rnE', '--binary-files=without-match'] + [f'--exclude-dir={d}' for d in sorted(IGN)]
            if ci: cmd.append('-i')
            if ctx: cmd += ['-C', str(ctx)]
            if gl: cmd.append(f'--include={gl}')
            cmd += ['-e', pat, '--', p]
        proc = subprocess.run(cmd, cwd=cwd if os.path.isdir(cwd) else None, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace')
        txt = proc.stdout or ''
        if proc.returncode == 1 and not txt.strip(): out(f"No matches for '{pat}'."); sys.exit(0)
        lines = txt.splitlines()
        if len(lines) > lim: lines = lines[:lim] + [f'[Capped at {lim} lines ({len(lines)} total). Narrow path, glob, or pattern.]']
        joined = '\n'.join(lines)
        if len(joined) > 32000: joined = joined[:32000] + '\n[Search output truncated at 32 KB.]'
        out(joined if joined.strip() else f"No matches for '{pat}'.", proc.returncode >= 2)
    else:
        out(f'[Error: unknown op {op}]', True)
except Exception as ex:
    out(f'[Error: {ex}]', True)
"""#
}

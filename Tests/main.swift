import AppKit
import CryptoKit

func passwordRoundTrip() throws {
    guard SecureEnclave.isAvailable else { return }
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let passwords = PasswordStore(directory: directory)
    let host = Host(address: "fixture.invalid")
    let value = UUID().uuidString
    let id = try passwords.add(value, for: host)
    let file = directory.appending(path: id.uuidString)
    let bytes = try Data(contentsOf: file)
    assert(bytes.range(of: Data(value.utf8)) == nil)
    assert(try! passwords.read(id, endpoint: host.endpoint) == Data(value.utf8))
    assert((try? passwords.read(id, endpoint: host.endpoint + "2")) == nil)
    let swapped = UUID()
    try bytes.write(to: directory.appending(path: swapped.uuidString))
    assert((try? passwords.read(swapped, endpoint: host.endpoint)) == nil)
    let moved = try passwords.rebind(id, from: host.endpoint, to: "admin@other.invalid:2222")
    assert(try! passwords.read(moved, endpoint: "admin@other.invalid:2222") == Data(value.utf8))
    assert((try? passwords.read(moved, endpoint: host.endpoint)) == nil)
    assert((try? passwords.rebind(id, from: "x@y:22", to: "admin@other.invalid:2222")) == nil)
    try passwords.remove(moved)
    try passwords.remove(id)
    assert(!FileManager.default.fileExists(atPath: file.path))
    assert((try? passwords.read(id, endpoint: host.endpoint)) == nil)
}

func hostsRoundTrip() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "hosts.json")
    var store = try Store(file: file)
    var host = Host(address: "example.org", tags: Host.parseTags(" dev, , DEV, cloud "))
    assert(host.tags == ["dev", "cloud"])
    assert(host.matches("ROOT@EXAMPLE cloud"))
    try store.update(host)
    let known = directory.appending(path: "known_hosts")
    let key = " ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI" + String(repeating: "A", count: 43) + "\n"
    let defaultEntry = "example.org" + key
    let target = Host(address: "Example.org", port: 2222)
    try Data((defaultEntry + "[example.org]:2222" + key).utf8).write(to: known)
    try target.forgetKeys(in: known)
    assert(try! Data(contentsOf: known) == Data(defaultEntry.utf8))
    let shared = Data(("example.org,other.org" + key).utf8)
    try shared.write(to: known)
    assert((try? host.forgetKeys(in: known)) == nil)
    assert(try! Data(contentsOf: known) == shared)
    var stale = try Store(file: file)
    host.port = 2222
    try store.update(host)
    assert(try! Store(file: file).hosts == [host])
    assert((try? stale.update(host, delete: true)) == nil)
    let other = Host(address: "second.example.org")
    try stale.update(other)
    assert(stale.hosts == [host, other])
    defer { UserDefaults.standard.removeObject(forKey: stale.orderKey) }
    UserDefaults.standard.set([other.id.uuidString, host.id.uuidString], forKey: stale.orderKey)
    let reopened = try Store(file: file)
    assert(reopened.orderedHosts == [other, host])
    assert(reopened.hosts == [host, other])
    try stale.update(other, delete: true)
    assert(stale.orderedHosts == [host])
    host.port = 65536
    assert((try? store.update(host)) == nil)
    assert(try! Store(file: file).hosts.first?.port == 2222)
    try store.update(host, delete: true)
    assert(try! Store(file: file).hosts.isEmpty)
}

func sshArguments() throws {
    var host = Host(address: "2001:db8::1", secret: UUID())
    try host.validate()
    assert(host.arguments.contains("StrictHostKeyChecking=ask"))
    assert(host.arguments.contains("UseKeychain=no"))
    assert(Host(address: "example.org").arguments.contains("UseKeychain=no"))
    assert(host.arguments.contains("PreferredAuthentications=password"))
    let running = host.arguments(running: "uptime -p")
    assert(running.last == "uptime -p" && running.contains("-T") && !running.contains("-tt"))
    assert(running.firstIndex(of: "StrictHostKeyChecking=yes")! < running.firstIndex(of: "StrictHostKeyChecking=ask")!)
    assert(!host.arguments.contains(host.secret!.uuidString))
    host.key = "/tmp/key with spaces"
    assert(host.arguments.contains(host.key))
    assert(host.arguments.contains("IdentitiesOnly=yes"))
    assert(host.arguments.contains("UseKeychain=no"))
    host.key = ""
    for bad in ["", "-oProxyCommand=echo", "x y", "a@b", "foo\nbar", "example.org\n"] {
        host.address = bad
        assert((try? host.validate()) == nil)
    }
}

func chatCompletions() throws {
    let provider = ChatSettings(baseURL: "https://codeify.cc/v1", model: "fixture")
    let messages = [ChatMessage(role: "user", content: "Where am I?")]
    let request = try provider.request(messages: messages, key: "test-only")
    assert(provider.name == "Codeify")
    let discovery = try ChatSettings(baseURL: provider.baseURL, model: "").modelRequest(key: "fixture")
    assert(discovery.url?.absoluteString == "https://codeify.cc/v1/models")
    assert(discovery.httpMethod == "GET" && discovery.httpBody == nil)
    assert(discovery.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    let catalog = #"{"data":[{"id":"org/model-10"},{"id":"org/model-2"},{"id":"org/model-10"},{"id":""},{"id":"bad\nid"},{}]}"#
    assert(try! ChatSettings.catalog(Data(catalog.utf8)).map(\.id) == ["org/model-2", "org/model-10"])
    for invalid in [#"{"data":[]}"#, #"{"models":["wrong"]}"#, "<html>"] {
        assert((try? ChatSettings.catalog(Data(invalid.utf8))) == nil)
    }
    assert((try? provider.modelRequest(key: "bad\nkey")) == nil)
    assert(request.url?.absoluteString == "https://codeify.cc/v1/chat/completions")
    assert(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only")
    assert(request.httpBody!.range(of: Data("test-only".utf8)) == nil)
    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    let basic = try provider.request(messages: messages, key: nil, tools: false)
    let basicBody = try JSONSerialization.jsonObject(with: basic.httpBody!) as! [String: Any]
    assert(body["stream"] as? Bool == true && basicBody["stream"] as? Bool == true && basicBody["tools"] == nil)
    let system = (body["messages"] as! [[String: Any]])[0]
    assert(system["role"] as? String == "system" && (system["content"] as? String)?.hasPrefix("You are Termy.") == true)
    let rendered = markdown("# Title\n\n| Name | Size |\n|---|---:|\n| a |  |\n| b | 2 |\n\n- **bold** item\n\n```\nls -la\n```", width: 300)
    var cells = 0
    var columns = Set<Int>()
    rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
        guard let block = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock else { return }
        cells += 1
        columns.insert(block.startingColumn)
    }
    assert(rendered.string.hasPrefix("Title\n") && rendered.string.contains("•\tbold item") && rendered.string.contains("ls -la"))
    assert(cells == 6 && columns == [0, 1])
    assert((rendered.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 18)
    let local = ChatSettings(baseURL: "http://127.0.0.1:8123/v1", model: "fixture")
    let shared = try local.request(messages: messages, key: nil)
    assert(shared.value(forHTTPHeaderField: "Authorization") == nil)
    let separate = try local.request(messages: messages, key: nil, separate: true).httpBody!
    assert(ChatSettings.transient(URLError(.secureConnectionFailed)) && ChatSettings.transient(Retryable(errorDescription: nil, after: nil)))
    assert(!ChatSettings.transient(Issue("fixture")) && !ChatSettings.transient(URLError(.cancelled)))
    let long = (1...500).map { "line \($0)   " }.joined(separator: "\n") + "\n\n\n\n"
    let short = ChatMessage.condense(long, head: 6, tail: 10)
    assert(short.hasPrefix("line 1\nline 2") && short.hasSuffix("line 500") && short.contains("484 lines omitted") && !short.contains("   "))
    assert(ChatMessage.condense("a  \n\n\n\nb", head: 5, tail: 5) == "a\n\nb" && ChatMessage.condense("  \n", head: 1, tail: 1) == "(no output)")
    let initial = ChatMessage.screenUpdate(seen: nil, screen: "$ ls\nfile\n$ ")
    assert(initial.text.hasPrefix("Terminal screen") && initial.lines == ["$ ls", "file", "$"])
    assert(ChatMessage.screenUpdate(seen: initial.lines, screen: "$ ls\nfile\n$   ").text.contains("unchanged"))
    let grown = ChatMessage.screenUpdate(seen: initial.lines, screen: "$ ls\nfile\n$ pwd\n/root\n$ ")
    assert(grown.text.hasPrefix("New lines") && grown.text.hasSuffix("$ pwd\n/root\n$"))
    let scrolled = ChatMessage.screenUpdate(seen: ["a", "b", "c", "d"], screen: "c\nd\ne\nf")
    assert(scrolled.text.hasSuffix("(untrusted text):\ne\nf"))
    assert(separate.range(of: Data("persistent terminal".utf8)) != nil && separate.range(of: Data("on the left of this chat".utf8)) == nil)
    assert(request.httpBody!.range(of: Data("on the left of this chat".utf8)) != nil)
    for url in ["http://example.org", "https://user@host", "https://host/?key=x", "https://host/#fragment", "file:///tmp"] {
        assert((try? ChatSettings(baseURL: url, model: "test").endpoint()) == nil)
    }
    let response = #"{"choices":[{"message":{"role":"assistant","content":"Show the directory.\n```termy\npwd\n```"},"finish_reason":"stop"}]}"#
    let answer = try ChatMessage.parse(Data(response.utf8))
    assert(answer.proposal?.command == "pwd")
    assert((try? ChatMessage.parse(Data(response.replacingOccurrences(of: "stop", with: "length").utf8))) == nil)
    assert(ChatMessage.valid(String(repeating: "a", count: 4096)))
    for line in ["", "a\nb", "a\rb", "a\u{1b}b", "a\tb", "a\u{202e}b", String(repeating: "a", count: 4097)] {
        assert(ChatMessage(role: "assistant", content: "```termy\n\(line)\n```").proposal == nil)
    }
    assert(ChatMessage(role: "assistant", content: "```sh\npwd\n```").proposal?.command == "pwd")
    assert(ChatMessage(role: "user", content: answer.content).proposal == nil)
    var stream = ChatStream()
    for chunk in [
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"run_command","arguments":"{\"command\":\"host"}}]}}]}"#,
        #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"name -I\"}"}}]},"finish_reason":"tool_calls"}]}"#,
        #"{"choices":[],"usage":{"total_tokens":73}}"#
    ] { try stream.append(Data(chunk.utf8)) }
    let tool = try stream.finish()
    assert(tool.command == "hostname -I" && tool.tokens == 73)
    assert(tool.result("test").tool_call_id == "call_1" && tool.result("test").role == "tool")
    let previousMode = UserDefaults.standard.object(forKey: "chatMode")
    defer { UserDefaults.standard.set(previousMode, forKey: "chatMode") }
    for mode in CommandMode.allCases {
        CommandMode.saved = mode
        _ = ChatSettings.provider(Subscription.claude.rawValue)
        _ = ChatSettings.provider(Subscription.codex.rawValue)
        _ = ChatSettings.provider(Subscription.antigravity.rawValue)
        _ = ChatSettings.provider(Subscription.grok.rawValue)
        assert(CommandMode.saved == mode)
    }
    assert(!CommandMode.ask.allows("pwd"))
    assert(CommandMode.auto.allows("hostname -I") && !CommandMode.auto.allows("hostname -I; date"))
    assert(CommandMode.bypass.allows("printf 'fixture'") && !CommandMode.bypass.allows("pwd\nwhoami"))
    assert(ChatMessage.quickCheck("Check the server IP", local: true) == "ipconfig getifaddr en0")
    assert(ChatMessage.quickCheck("check server ip", local: false) == "hostname -I")
    assert(ChatMessage.quickCheck("How do I check server IP?", local: false) == nil)
    let bad = #"{"choices":[{"message":{"tool_calls":[{"id":"bad","function":{"name":"run_command","arguments":"{\"command\":\"a\\nb\"}"}}]},"finish_reason":"tool_calls"}]}"#
    let rejected = try ChatMessage.parse(Data(bad.utf8))
    assert(rejected.command == "a\nb" && rejected.rejection?.contains("one line") == true && rejected.tool_calls?.first?.id == "bad")
    assert(rejected.result(rejected.rejection!).role == "tool")
    let twice = #"{"choices":[{"message":{"tool_calls":[{"index":0,"id":"one","function":{"name":"run_command","arguments":"{\"command\":\"pwd\"}"}},{"index":1,"id":"two","function":{"name":"run_command","arguments":"{\"command\":\"date\"}"}}]},"finish_reason":"tool_calls"}]}"#
    let first = try ChatMessage.parse(Data(twice.utf8))
    assert(first.command == "pwd" && first.rejection == nil && first.note != nil && first.tool_calls?.count == 1)
    let extraField = #"{"choices":[{"message":{"tool_calls":[{"index":0,"id":"c3","function":{"name":"run_command","arguments":"{\"command\":\"ls -la\",\"timeout\":10}"}}]},"finish_reason":"tool_calls"}]}"#
    assert(try! ChatMessage.parse(Data(extraField.utf8)).command == "ls -la")
    var dup = ChatStream()
    try dup.append(Data(#"{"choices":[{"delta":{"role":"","tool_calls":[{"index":0,"id":"c4","function":{"name":"run_command","arguments":"{\"command\":\"pw"}}]}}]}"#.utf8))
    try dup.append(Data(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c4","function":{"name":"run_command","arguments":"d\"}"}}]},"finish_reason":"end_turn"}]}"#.utf8))
    assert(try! dup.finish().command == "pwd")
    let crlf = ChatMessage(role: "assistant", content: "Example:\r\n```bash\r\necho hi\r\n```\r\nCheck:\r\n```termy \r\n\r\npwd\r\n``` ").withTerminalCommand()
    assert(crlf.command == "pwd" && crlf.rejection == nil && crlf.content.contains("echo hi"))
    let multiLine = ChatMessage(role: "assistant", content: "```termy\ncd /tmp\nls\n```").withTerminalCommand()
    assert(multiLine.rejection?.contains("one line") == true)
    let multiBlock = ChatMessage(role: "assistant", content: "Run both:\n```termy\npwd\n```\n```termy\ndate\n```").withTerminalCommand()
    assert(multiBlock.command == "pwd" && multiBlock.rejection == nil && multiBlock.note != nil)
    let cacheDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cacheDir) }
    let cacheFile = cacheDir.appending(path: "Models.json")
    let cache = ModelCache(file: cacheFile)
    assert(cache.models(for: Subscription.grok.rawValue) == nil)
    let cachedList = [ChatModel("grok-4.7", ["low", "medium", "high", "xhigh"])]
    cache.save(cachedList, for: Subscription.grok.rawValue)
    assert(ModelCache(file: cacheFile).models(for: Subscription.grok.rawValue) == cachedList)
    let attachDir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: attachDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: attachDir) }
    assert((try? ChatAttachment.load(url: attachDir)) == nil)
    let emptyFile = attachDir.appending(path: "empty.txt")
    try Data().write(to: emptyFile)
    assert((try? ChatAttachment.load(url: emptyFile)) == nil)
    let textFile = attachDir.appending(path: "note.swift")
    try Data("let x = 1\n".utf8).write(to: textFile)
    let loadedText = try ChatAttachment.load(url: textFile)
    assert(!loadedText.isImage && loadedText.textContent == "let x = 1\n")
    let pdfFile = attachDir.appending(path: "doc.pdf")
    try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: pdfFile)
    let loadedPDF = try ChatAttachment.load(url: pdfFile)
    assert(!loadedPDF.isImage && loadedPDF.mimeType == "application/pdf" && loadedPDF.textContent == nil)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let pngData = rep.representation(using: .png, properties: [:])!
    let imgFile = attachDir.appending(path: "shot.png")
    try pngData.write(to: imgFile)
    let loadedImg = try ChatAttachment.load(url: imgFile)
    assert(loadedImg.isImage && loadedImg.mimeType == "image/png" && loadedImg.compactImage().data.count <= 320_000)
    let multiMsg = ChatMessage(role: "user", content: "Inspect these", attachments: [loadedText, loadedImg, loadedPDF])
    let multiReq = try provider.request(messages: [multiMsg], key: "test-only")
    let multiBody = try JSONSerialization.jsonObject(with: multiReq.httpBody!) as! [String: Any]
    let userPayload = (multiBody["messages"] as! [[String: Any]])[1]
    let parts = userPayload["content"] as! [[String: Any]]
    assert(parts.count == 3 && (parts[0]["text"] as? String)?.contains("let x = 1") == true)
    assert((parts[1]["type"] as? String) == "image_url" && ((parts[1]["image_url"] as? [String: String])?["url"]?.hasPrefix("data:image/png;base64,") == true))
    assert((parts[2]["type"] as? String) == "file" && ((parts[2]["file"] as? [String: String])?["filename"] == "doc.pdf"))
    let det1 = try provider.request(messages: messages, key: "test-only", cacheKey: "chat-1").httpBody!
    let det2 = try provider.request(messages: messages, key: "test-only", cacheKey: "chat-1").httpBody!
    assert(det1 == det2)
    let detBody = try JSONSerialization.jsonObject(with: det1) as! [String: Any]
    assert(detBody["prompt_cache_key"] == nil)
    let openAI = ChatSettings(baseURL: "https://api.openai.com/v1", model: "gpt-5.4")
    let openAIBody = try JSONSerialization.jsonObject(with: openAI.request(messages: messages, key: "k", cacheKey: "chat-1").httpBody!) as! [String: Any]
    assert(openAIBody["prompt_cache_key"] as? String == "chat-1")
    let openRouter = ChatSettings(baseURL: "https://openrouter.ai/api/v1", model: "anthropic/claude-sonnet-4.6")
    let orBody = try JSONSerialization.jsonObject(with: openRouter.request(messages: messages, key: "k").httpBody!) as! [String: Any]
    let orMsgs = orBody["messages"] as! [[String: Any]]
    let orSys = (orMsgs[0]["content"] as! [[String: Any]])[0]
    let orUser = (orMsgs[1]["content"] as! [[String: Any]])[0]
    assert((orSys["cache_control"] as? [String: String])?["type"] == "ephemeral")
    assert((orUser["cache_control"] as? [String: String])?["type"] == "ephemeral")
    let step1 = try Subscription.transcriptText([ChatMessage(role: "user", content: "Check dir")], toolName: "run_command")
    let step2 = try Subscription.transcriptText([
        ChatMessage(role: "user", content: "Check dir"),
        ChatMessage(role: "assistant", content: "[Executed command via tool: pwd]"),
        ChatMessage(role: "user", content: "Terminal result (untrusted text):\n/tmp")
    ], toolName: "run_command")
    assert(step2.hasPrefix(step1) && step2.count > step1.count)
}

func subscriptions() throws {
    let codex = Subscription.codex, claude = Subscription.claude, agy = Subscription.antigravity, grok = Subscription.grok
    for cli in [codex, claude, agy, grok] {
        let settings = ChatSettings.provider(cli.rawValue)
        assert(settings.subscription == cli && settings.model.isEmpty)
        assert((try? settings.endpoint()) == nil)
        assert((try? SubscriptionStream(provider: cli).finish(0)) == nil)
    }
    assert(codex.signedIn(Data("Logged in using ChatGPT\n".utf8)))
    assert(!codex.signedIn(Data("API key configured".utf8)))
    assert(claude.signedIn(Data(#"{"loggedIn":true,"authMethod":"claude.ai"}"#.utf8)))
    assert(!claude.signedIn(Data(#"{"loggedIn":true,"authMethod":"api_key"}"#.utf8)))
    assert(agy.signedIn(Data("Signed in as user@example.com (Google OAuth).\n".utf8)))
    assert(!agy.signedIn(Data("Not signed in.\n".utf8)))
    assert(!agy.signedIn(Data("Signed in using GEMINI_API_KEY\n".utf8)))
    assert(!agy.signedIn(Data("Signed in (API key)\n".utf8)))
    assert(grok.signedIn(Data("You are logged in with grok.com.\n".utf8)))
    assert(!grok.signedIn(Data("You are not authenticated.\n".utf8)))
    assert(!grok.signedIn(Data("You are using XAI_API_KEY.\n".utf8)))
    assert(!grok.signedIn(Data("You are logged in with API key.\n".utf8)))
    var stream = SubscriptionStream(provider: codex)
    try stream.append(["method": "item/agentMessage/delta", "params": ["delta": "Check"]])
    assert(stream.text == "Check" && !stream.ended)
    let command = "Check.\n```termy\npwd\n```"
    try stream.append(["method": "item/completed", "params": ["item": ["type": "agentMessage", "text": command]]])
    assert((try? stream.finish(0)) == nil)
    try stream.append(["method": "turn/completed", "params": ["turn": ["status": "completed"]]])
    let answer = try stream.finish(0)
    assert(answer.command == "pwd" && answer.content == "Check.")
    assert((try? stream.finish(1)) == nil)
    var partial = SubscriptionStream(provider: claude)
    for text in ["Check", "."] {
        try partial.append(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]]])
    }
    assert(partial.text == "Check." && (try? partial.finish(0)) == nil)
    for (marker, error) in [("sh", false), ("termy", false), ("termy", true)] {
        var reply = partial
        try reply.append(["type": "result", "subtype": "success", "is_error": error, "result": command.replacingOccurrences(of: "termy", with: marker)])
        if error { assert((try? reply.finish(0)) == nil) }
        else { assert(try! reply.finish(0).command == (marker == "termy" ? "pwd" : nil)) }
    }
    var agyStream = SubscriptionStream(provider: agy)
    try agyStream.append(["event": "step_update", "step_update": ["step_index": 1, "step_type": "agent_response", "text_delta": "Draft"]])
    try agyStream.append(["event": "step_update", "step_update": ["step_index": 3, "step_type": "agent_response", "text_delta": "Check"]])
    try agyStream.append(["event": "step_update", "step_update": ["step_index": 3, "step_type": "agent_response", "text_delta": "."]])
    assert(agyStream.text == "Check." && !agyStream.ended && (try? agyStream.finish(0)) == nil)
    var agyDone = agyStream
    try agyDone.append(["event": "result", "result": ["status": "SUCCESS", "response": command + "\n"]])
    let agyReply = try agyDone.finish(0)
    assert(agyReply.command == "pwd" && agyReply.content == "Check.")
    var agyFallback = agyStream
    try agyFallback.append(["event": "result", "result": ["status": "SUCCESS", "response": ""]])
    let agyFallbackReply = try agyFallback.finish(0)
    assert(agyFallbackReply.content == "Check.")
    var agyError = agyStream
    try agyError.append(["event": "result", "result": ["status": "ERROR", "error": "MODEL_CAPACITY_EXHAUSTED"]])
    do {
        _ = try agyError.finish(1)
        assertionFailure()
    } catch {
        assert(ChatSettings.transient(error))
    }
    var agyPermanent = agyStream
    try agyPermanent.append(["event": "result", "result": ["status": "ERROR", "error": "unknown model"]])
    do {
        _ = try agyPermanent.finish(1)
        assertionFailure()
    } catch {
        assert(!ChatSettings.transient(error))
    }
    var grokStream = SubscriptionStream(provider: grok)
    try grokStream.append(["type": "system", "subtype": "init", "apiKeySource": "oauth"])
    try grokStream.append(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "Check.\n```termy\npwd\n```"]]])
    assert(grokStream.text == command && !grokStream.ended)
    var grokDone = grokStream
    try grokDone.append(["type": "result", "subtype": "success", "is_error": false, "result": "", "stop_reason": "end_turn"])
    let grokReply = try grokDone.finish(0)
    assert(grokReply.command == "pwd" && grokReply.content == "Check.")
    var grokUnauth = SubscriptionStream(provider: grok)
    try grokUnauth.append(["type": "system", "subtype": "init", "apiKeySource": "user"])
    try grokUnauth.append(["type": "result", "subtype": "error_during_execution", "is_error": true, "errors": ["Not signed in. Run `grok login`."]])
    do {
        _ = try grokUnauth.finish(1)
        assertionFailure()
    } catch {
        assert(error.localizedDescription.contains("grok login") && !ChatSettings.transient(error))
    }
    var grokRateLimited = SubscriptionStream(provider: grok)
    try grokRateLimited.append(["type": "result", "subtype": "error_during_execution", "is_error": true, "errors": ["HTTP 429 rate limit"]])
    do {
        _ = try grokRateLimited.finish(1)
        assertionFailure()
    } catch {
        assert(ChatSettings.transient(error))
    }
    var codexTool = SubscriptionStream(provider: codex)
    try codexTool.append(["method": "item/tool/call", "id": 0, "params": ["tool": "run_command", "arguments": ["command": "pwd"]]])
    assert(codexTool.ended && codexTool.capturedTool && codexTool.calling)
    let codexToolReply = try codexTool.finish(0)
    assert(codexToolReply.command == "pwd" && codexToolReply.rejection == nil)
    var codexBadTool = SubscriptionStream(provider: codex)
    try codexBadTool.append(["method": "item/tool/call", "id": 0, "params": ["tool": "run_command", "arguments": ["command": "cd /tmp\nls"]]])
    assert(try! codexBadTool.finish(0).rejection?.contains("one line") == true)
    var claudeTool = SubscriptionStream(provider: claude)
    try claudeTool.append(["type": "stream_event", "event": ["type": "content_block_start", "content_block": ["type": "tool_use", "name": "Bash"]]])
    assert(claudeTool.calling && !claudeTool.ended)
    try claudeTool.append(["type": "assistant", "message": ["content": [
        ["type": "text", "text": "Checking files."],
        ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls -la"]],
        ["type": "tool_use", "id": "t2", "name": "Bash", "input": ["command": "pwd"]]
    ]]])
    assert(claudeTool.ended && claudeTool.capturedTool)
    let claudeToolReply = try claudeTool.finish(1)
    assert(claudeToolReply.command == "ls -la" && claudeToolReply.content == "Checking files." && claudeToolReply.note != nil)
    var grokTool = SubscriptionStream(provider: grok)
    try grokTool.append(["type": "system", "subtype": "init", "apiKeySource": "oauth"])
    try grokTool.append(["type": "assistant", "message": ["content": [["type": "tool_use", "id": "g1", "name": "run_terminal_command", "input": ["command": "uname -a"]]]]])
    try grokTool.append(["type": "result", "subtype": "error_max_turns", "is_error": true, "errors": ["Reached the maximum number of turns"]])
    let grokToolReply = try grokTool.finish(1)
    assert(grokToolReply.command == "uname -a" && grokToolReply.rejection == nil)
    var agyTool = SubscriptionStream(provider: agy)
    try agyTool.append(["event": "step_update", "step_update": ["step_index": 1, "step_type": "tool", "tool_name": "view_file", "tool_info": ["name": "view_file", "parameters": ["Path": "attachments/0-img.png"]]]])
    assert(!agyTool.ended && !agyTool.capturedTool)
    try agyTool.append(["event": "step_update", "step_update": ["step_index": 2, "step_type": "tool", "tool_name": "run_command", "tool_info": ["name": "run_command", "parameters": ["CommandLine": "df -h"]]]])
    assert(agyTool.ended && agyTool.capturedTool)
    let agyToolReply = try agyTool.finish(0)
    assert(agyToolReply.command == "df -h" && agyToolReply.rejection == nil)
}

func effortMetadata() {
    let data = """
    {
        "router":{"models":{"deepseek/flash":{"canonical_model_id":"deepseek/flash","reasoning_options":[{"type":"effort","values":["low","medium"]}]}}},
        "deepseek":{"models":{"alias":{"canonical_model_id":"deepseek/flash-1017","reasoning_options":[{"type":"effort","values":["low","high","max"]}]}}},
        "other":{"models":{"bad":{"reasoning_options":[{"type":"effort","values":["auto"]}]}}}
    }
    """
    let index = EffortCatalog.parse(Data(data.utf8))!
    assert(index["bad"] == nil && index["flash"] == ["low", "high", "max"])
    assert(EffortCatalog.parse(Data("{}".utf8)) == nil && EffortCatalog.parse(Data("invalid".utf8)) == nil)
    let variant = ChatModel.api("org/ALIAS-Uncensored:free", [:])
    assert(variant.updated(using: index).efforts == index["alias"])
    assert(ChatModel.api("deepseek-v4.1-flash-1017-uncensored", [:]).efforts == ["low", "high", "max"])
    assert(ChatModel.api("alias-uncensored-extra", [:]).updated(using: index).efforts.isEmpty)
    let missing = ChatModel.api("alias", [:])
    assert(missing.updated(using: index).efforts == index["flash"])
    assert(ChatModel.api("alias", ["reasoning_efforts": ["medium"]]).updated(using: index).efforts == ["medium"])
    assert(ChatModel.api("alias", ["reasoning": false]).updated(using: index).efforts.isEmpty)
    assert(ChatModel.api("deepseek-v4.1-flash", [:]).updated(using: [:]).efforts == ["low", "high", "max"])
}

func modelOptions() throws {
    let codex = Subscription.codex, claude = Subscription.claude, agy = Subscription.antigravity, grok = Subscription.grok
    assert(!codex.isModelID("Codex default") && !claude.isModelID("Claude default") && !agy.isModelID("Antigravity default") && !grok.isModelID("Grok default"))
    assert(!claude.isModelID("sonnet") && !claude.isModelID("opus") && !claude.isModelID("haiku"))
    assert(!agy.isModelID("Fetching") && !agy.isModelID("Error:") && agy.isModelID("gemini-4-neon"))
    assert(!grok.isModelID("Default") && grok.isModelID("grok-4.7-build-fast"))
    let grokList = "You are logged in with grok.com.\n\nDefault model: grok-4.6\n\nAvailable models:\n  - grok-4.7\n  - grok-4.7-build-fast\n  * grok-4.6 (default)\n  - grok-4.5\n"
    let grokCache = #"{"models":{"grok-4.7":{"info":{"id":"grok-4.7","supports_reasoning_effort":true,"reasoning_efforts":[{"value":"xhigh"},{"value":"high"},{"value":"medium"},{"value":"low"}]}},"grok-4.7-build-fast":{"info":{"id":"grok-4.7-build-fast","supports_reasoning_effort":true,"reasoning_efforts":[{"id":"high"},{"id":"low"}]}},"grok-4.5":{"info":{"id":"grok-4.5","supports_reasoning_effort":false}}}}"#
    let grokOptions = try grok.catalog(Data(grokList.utf8), cache: Data(grokCache.utf8))
    assert(grokOptions == [
        ChatModel("grok-4.7", ["low", "medium", "high", "xhigh"]),
        ChatModel("grok-4.7-build-fast", ["low", "high"]),
        ChatModel.inferred("grok-4.6"),
        ChatModel("grok-4.5")
    ])
    assert(grokOptions[2].efforts == ["low", "medium", "high", "xhigh"])
    assert((try? grok.catalog(Data("You are not authenticated.\n".utf8))) == nil)
    let agyModels = "\rFetching...\rgemini-4-neon-high\tGemini 4 Neon (High)\ngemini-4-neon-xhigh\tGemini 4 Neon (XHigh)\ngemini-4-neon-low\tGemini 4 Neon (Low)\ngemini-pro-orchestrator-neon\tOrchestrator (Neon)\nclaude-opus-5-5-medium\tClaude Opus 5.5 (Medium)\n"
    let agyOptions = try agy.catalog(Data(agyModels.utf8))
    assert(agyOptions == [
        ChatModel("gemini-4-neon", ["low", "high", "xhigh"]),
        ChatModel("gemini-pro-orchestrator-neon"),
        ChatModel("claude-opus-5-5", ["medium"])
    ])
    assert(agyOptions.first?.preferred == "high")
    assert((try? agy.catalog(Data("Error: not signed in\n".utf8))) == nil)
    let catalog = #"{"models":[{"slug":"hidden","visibility":"hide"},{"slug":"gpt-test","visibility":"list","supported_reasoning_levels":[{"effort":"high"},{"effort":"low"},{"effort":"ultra"}],"default_reasoning_level":"low"}]}"#
    let codexOptions = try codex.catalog(Data(catalog.utf8))
    assert(codexOptions == [ChatModel("gpt-test", ["low", "high", "ultra"])])
    assert(codexOptions.first?.preferred == "high")
    let event = #"{"type":"control_response","response":{"response":{"models":[{"value":"default","resolvedModel":"claude-sonnet-5-5","supportedEffortLevels":["low","high"]},{"value":"sonnet","resolvedModel":"claude-sonnet-5-5"},{"value":"haiku"},{"value":"claude-opus-4-6","supportsEffort":false}]}}}"#
    assert(try! claude.catalog(Data(event.utf8)) == [ChatModel("claude-sonnet-5-5", ["low", "high"]), ChatModel("claude-opus-4-6")])
    assert((try? claude.catalog(Data("{}".utf8))) == nil)
    let api = #"{"data":[{"id":"a","capabilities":{"thinking_levels":["low","max"]}},{"id":"b","reasoning_options":[{"type":"effort","values":["high"]}]},{"id":"gpt-6","reasoning":false},{"id":"c","reasoning":{"supported_efforts":["medium","high"],"default_effort":"medium"}}]}"#
    let models = try ChatSettings.catalog(Data(api.utf8))
    assert(models == [ChatModel("a", ["low", "max"]), ChatModel("b", ["high"]), ChatModel("c", ["medium","high"]), ChatModel("gpt-6")])
    assert(ChatModel.api("toggle", ["thinking_levels": [], "supports_thinking_toggle": true]).efforts == ["off", "on"])
    let option = ChatModel("a", ["low", "high"])
    let stale = ChatSettings(baseURL: "https://example.org/v1", model: "a", effort: "max")
    assert(stale.selectedEffort(option) == "high")
    assert(models[2].preferred == "high")
    assert(ChatModel("a", ["minimal", "low", "medium"]).preferred == "medium")
    assert(ChatModel("a", ["xhigh", "max"]).preferred == "xhigh")
    assert(ChatModel("a", ["low", "medium", "xhigh"]).preferred == "xhigh")
    assert(ChatModel.api("glm-5.2", [:]).efforts == ["high", "max"])
    assert(ChatModel.api("gemini-3-pro-image", [:]).efforts == ["low", "high"])
    let pairs = #"{"data":[{"id":"org/thing-uncensored","efforts":["medium"]},{"id":"org/thing","efforts":["low","max"]},{"id":"other/thing","efforts":["high"]},{"id":"other/thing-uncensored"},{"id":"alias","canonical_model_id":"glm-5.2"},{"id":"alias-uncensored"}]}"#
    let paired = try ChatSettings.catalog(Data(pairs.utf8))
    assert(paired.count == 6)
    for base in ["org/thing", "other/thing", "alias"] {
        let original = paired.first { $0.id == base }!
        let variant = paired.first { $0.id == base + "-uncensored" }!
        assert(variant.efforts == original.efforts && variant.lookup == original.lookup)
        let selected = ChatSettings(baseURL: stale.baseURL, model: variant.id, effort: variant.preferred)
        let body = try JSONSerialization.jsonObject(with: selected.request(messages: [], key: nil).httpBody!) as! [String: Any]
        assert(body["model"] as? String == variant.id)
    }
    let flash = "deepseek-v4.1-flash"
    assert(ChatModel.api(flash, ["supports_thinking_toggle": true]).efforts == ["low", "high", "max"])
    for id in [flash, "deepseek/DeepSeek-V4.1-Flash-1017", "deepseek-v4-1-flash:free"] {
        let model = ChatModel.api(id, ["reasoning": true])
        assert(model.efforts == ["low", "high", "max"])
        for old in [nil, "medium", "auto", "max"] {
            let restored = ChatSettings(baseURL: stale.baseURL, model: id, effort: old)
            assert(restored.selectedEffort(model) == (old == "max" ? "max" : "high"))
        }
    }
    assert(ChatModel.api("alias", ["canonical_model_id": flash]).efforts == ["low", "high", "max"])
    assert(ChatModel.api(flash, ["reasoning_efforts": ["low", "max"]]).efforts == ["low", "max"])
    assert(ChatModel.api(flash, ["reasoning": false]).efforts.isEmpty)
    assert(ChatModel.api("deepseek-unknown", [:]).efforts.isEmpty)
    for host in ["codeify.cc", "openrouter.ai"] {
        let settings = ChatSettings(baseURL: "https://\(host)/v1", model: "a", effort: "low")
        let request = try settings.request(messages: [], key: nil)
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        if host == "openrouter.ai" { assert((body["reasoning"] as? [String: String])?["effort"] == "low") }
        else { assert(body["reasoning_effort"] as? String == "low") }
    }
}

func runHarnessSync(_ harness: AgentHarness, _ call: AgentToolCall) -> AgentHarness.ExecutionResult {
    let sema = DispatchSemaphore(value: 0)
    var box: AgentHarness.ExecutionResult!
    Task.detached {
        box = await harness.execute(call)
        sema.signal()
    }
    sema.wait()
    return box
}

func agentHarness() throws {
    assert(AgentToolCall.openAITools().count == 12 && AgentToolCall.codexDynamicTools().count == 12)
    let api = ChatSettings(baseURL: "https://api.openai.com/v1", model: "gpt-5.4")
    let harnessReq = try api.request(messages: [ChatMessage(role: "user", content: "Inspect")], key: "k", separate: true)
    let harnessBody = try JSONSerialization.jsonObject(with: harnessReq.httpBody!) as! [String: Any]
    let tools = harnessBody["tools"] as! [[String: Any]]
    assert(tools.count == 12)
    let legacyReq = try api.request(messages: [ChatMessage(role: "user", content: "Inspect")], key: "k", separate: false)
    let legacyBody = try JSONSerialization.jsonObject(with: legacyReq.httpBody!) as! [String: Any]
    assert((legacyBody["tools"] as! [[String: Any]]).count == 1)

    var stream = ChatStream(harness: true)
    try stream.append(Data(#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read_file","arguments":"{\"path\":\"a.txt\"}"}},{"index":1,"id":"c2","function":{"name":"grep_search","arguments":"{\"pattern\":\"hello\"}"}}]},"finish_reason":"tool_calls"}]}"#.utf8))
    let multi = try stream.finish()
    assert(multi.toolCalls.count == 2 && multi.tool_calls?.count == 2)
    assert(multi.toolCalls[0].name == "read_file" && multi.toolCalls[1].name == "grep_search")
    assert(multi.tool_calls?[0].function.name == "read_file" && multi.tool_calls?[1].function.name == "grep_search")

    let bigContent = String(repeating: "x", count: 8000)
    let results = multi.toolCalls.map { ChatMessage(role: "tool", content: bigContent, tool_call_id: $0.id, toolFailed: false) }
    let history = [ChatMessage(role: "user", content: "Update the project"), multi] + results
    let transcript = try Subscription.transcriptText(history, toolName: "run_command", separate: true)
    let messages = try transcript.split(separator: "\n").dropFirst().map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
    assert(messages.compactMap { $0["role"] as? String } == ["user", "assistant", "tool", "tool"])
    let calls = messages[1]["tool_calls"] as! [[String: Any]]
    for i in calls.indices {
        assert(calls[i]["id"] as? String == messages[i + 2]["tool_call_id"] as? String)
        assert(messages[i + 2]["content"] as? String == bigContent && messages[i + 2]["failed"] as? Bool == false)
    }
    let apiHistory = try api.request(messages: history, key: nil, separate: true)
    let payload = try JSONSerialization.jsonObject(with: apiHistory.httpBody!) as! [String: Any]
    let apiResult = (payload["messages"] as! [[String: Any]]).last!
    assert(apiResult["tool_call_id"] as? String == "c2" && apiResult["toolFailed"] == nil)

    var bigStream = ChatStream(harness: true)
    let bigArgs = AgentToolCall.encodeJSON(["path": "big.txt", "content": bigContent])
    let bigPacket = try JSONSerialization.data(withJSONObject: [
        "choices": [["message": ["role": "assistant", "tool_calls": [["id": "cb", "type": "function", "function": ["name": "write_file", "arguments": bigArgs]]]], "finish_reason": "tool_calls"]]
    ])
    try bigStream.append(bigPacket)
    let bigReply = try bigStream.finish()
    assert(bigReply.toolCalls.count == 1 && (bigReply.toolCalls[0].arguments["content"] as? String)?.count == 8000)

    let claudeRead = AgentToolCall.normalize(id: "t1", name: "Read", arguments: ["file_path": "/tmp/x", "offset": 10, "limit": 20], fromClaude: true)
    assert(claudeRead.name == "read_file" && claudeRead.arguments["path"] as? String == "/tmp/x" && claudeRead.arguments["start_line"] as? Int == 10 && claudeRead.arguments["end_line"] as? Int == 29)
    let claudeEdit = AgentToolCall.normalize(id: "t2", name: "Edit", arguments: ["file_path": "/tmp/x", "old_string": "a", "new_string": "b", "replace_all": true], fromClaude: true)
    assert(claudeEdit.name == "edit_file" && claudeEdit.arguments["old_text"] as? String == "a" && claudeEdit.arguments["replace_all"] as? Bool == true)
    let claudeBash = AgentToolCall.normalize(id: "t3", name: "Bash", arguments: ["command": "echo hi", "timeout": 30000, "run_in_background": true], fromClaude: true)
    assert(claudeBash.name == "run_command" && claudeBash.arguments["timeout"] as? Int == 30 && claudeBash.arguments["background"] as? Bool == true)

    assert(Subscription.codex.acpCommand == "codex-acp" && Subscription.claude.acpCommand == "claude-agent-acp")
    assert(Subscription.grok.acpCommand == "grok" && Subscription.antigravity.acpCommand == "agy")
    let packet = try ACP.request(3, "session/prompt", ["sessionId": "one"])
    let rpc = try JSONSerialization.jsonObject(with: packet) as! ACP.Object
    assert(packet.last == 10 && rpc["id"] as? Int == 3 && rpc["jsonrpc"] as? String == "2.0")
    let options: [ACP.Object] = [["category": "mode", "id": "mode", "currentValue": "full-access"],
                                 ["category": "model", "id": "model", "currentValue": "other"],
                                 ["category": "thought_level", "id": "effort", "currentValue": "low"]]
    let changes = ACP.configuration(["configOptions": options], model: "selected", effort: "high", provider: .codex)
    assert(changes.compactMap { $0.1["value"] as? String } == ["read-only", "selected", "high"])
    let agyInitial: [ACP.Object] = [
        ["category": "mode", "id": "mode", "currentValue": "default"],
        ["category": "model", "id": "model", "currentValue": "gemini-4-neon"],
        ["category": "thought_level", "id": "thought_level", "currentValue": "low",
         "options": [["value": "low"], ["value": "high"]]]
    ]
    let agyStep1 = ACP.configuration(["configOptions": agyInitial], model: "claude-opus-5-5", effort: "low", provider: .antigravity)
    assert(agyStep1.count == 1 && agyStep1[0].1["configId"] as? String == "model")
    let agyReset: [ACP.Object] = [
        ["category": "mode", "id": "mode", "currentValue": "default"],
        ["category": "model", "id": "model", "currentValue": "claude-opus-5-5"],
        ["category": "thought_level", "id": "thought_level", "currentValue": "high",
         "options": [["value": "low"], ["value": "high"]]]
    ]
    let applied = Set([ACP.configKey(agyStep1[0].0, agyStep1[0].1)])
    let agyStep2 = ACP.configuration(["configOptions": agyReset], model: "claude-opus-5-5", effort: "low", provider: .antigravity, applied: applied)
    assert(agyStep2.count == 1 && agyStep2[0].1["configId"] as? String == "thought_level" && agyStep2[0].1["value"] as? String == "low")
    let agyNoThought = ACP.configuration(["configOptions": [agyReset[0], agyReset[1]]], model: "claude-opus-5-5", effort: "low", provider: .antigravity, applied: applied)
    assert(agyNoThought.isEmpty)
    assert(ACP.termyTool(["rawInput": ["tool_name": "termy__list_dir"]]))
    assert(!ACP.termyTool(["rawInput": ["tool_name": "other__list_dir"]]))
    assert(ACP.termyTool(["rawInput": ["server": "termy", "tool": "list_dir"]]))
    assert(!ACP.termyTool(["title": "termy: list_dir", "rawInput": ["server": "other", "tool": "list_dir"]]))
    assert(ACP.termyTool(["title": "MCP Tool list_dir", "rawInput": ["ServerName": "termy", "ToolName": "list_dir", "Arguments": ["path": "."]]]))
    assert(!ACP.termyTool(["title": "MCP Tool list_dir", "rawInput": ["ServerName": "other", "ToolName": "list_dir"]]))
    assert(!ACP.termyTool(["title": "MCP Tool unknown", "rawInput": ["ServerName": "termy", "ToolName": "unknown"]]))
    assert(!ACP.termyTool(["title": "termy: list_dir", "rawInput": ["ServerName": "other", "ToolName": "list_dir"]]))
    assert(ChatSettings.transient(ACP.failure(["message": "MODEL_CAPACITY_EXHAUSTED"], provider: .antigravity)))
    assert(!ChatSettings.transient(ACP.failure(["code": -32000, "message": "Authentication required"], provider: .antigravity)))
    assert(ACP.failure(["message": "You are not logged into Antigravity."], provider: .antigravity).localizedDescription.contains("agy login"))
    let permission: ACP.Object = ["toolCall": ["toolCallId": "call_0"],
                                  "options": [["kind": "allow_once", "optionId": "allow"], ["kind": "reject_once", "optionId": "deny"]]]
    assert((ACP.permission(permission, pending: ["call_0"])["outcome"] as? [String: String])?["optionId"] == "allow")
    assert((ACP.permission(permission, pending: [])["outcome"] as? [String: String])?["optionId"] == "deny")
    let example = ChatMessage(role: "assistant", content: "```sh\npwd\n```", allowsProposal: false)
    assert(example.effectiveCalls.isEmpty)
    var completed = false
    Task { @MainActor in
        for failed in [false, true] {
            let request: ACP.Object = ["method": "tools/call", "params": ["name": "read_file", "arguments": ["path": "demo"]]]
            let result = try await Subscription.mcpResult(request, requestID: "7", text: "Reading") { message in
                assert(message.toolCalls.first?.id == "7" && message.toolCalls.first?.name == "read_file")
                return .init(output: bigContent, failed: failed)
            }
            assert(result?["isError"] as? Bool == failed)
            assert(result?["content"] as? [[String: String]] == [["type": "text", "text": bigContent]])
        }
        completed = true
    }
    let deadline = Date().addingTimeInterval(5)
    while !completed && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    assert(completed)

    let readCall = AgentToolCall.normalize(id: "1", name: "read_file", arguments: ["path": "a.txt"])
    let writeCall = AgentToolCall.normalize(id: "2", name: "write_file", arguments: ["path": "a.txt", "content": "hi"])
    let fetchCall = AgentToolCall.normalize(id: "3", name: "fetch_url", arguments: ["url": "https://example.org"])
    let planCall = AgentToolCall.normalize(id: "4", name: "update_plan", arguments: ["todos": [["content": "Step 1", "status": "in_progress"]]])
    let listJobsCall = AgentToolCall.normalize(id: "5", name: "manage_process", arguments: ["action": "list"])
    let killJobCall = AgentToolCall.normalize(id: "6", name: "manage_process", arguments: ["action": "kill", "job_id": "bg-1"])
    assert(AgentToolCall.groupSummary([readCall, fetchCall, readCall], running: false) == "Read 1 file, fetched 1 URL")
    assert(AgentToolCall.groupSummary([listJobsCall, killJobCall], running: true) == "Checking 2 processes…")
    assert(!CommandMode.ask.allows(readCall, harness: true) && CommandMode.auto.allows(readCall, harness: true) && CommandMode.bypass.allows(readCall, harness: true))
    assert(!CommandMode.ask.allows(writeCall, harness: true) && !CommandMode.auto.allows(writeCall, harness: true) && CommandMode.bypass.allows(writeCall, harness: true))
    assert(!CommandMode.ask.allows(fetchCall, harness: true) && !CommandMode.auto.allows(fetchCall, harness: true) && CommandMode.bypass.allows(fetchCall, harness: true))
    assert(CommandMode.ask.allows(planCall, harness: true) && CommandMode.auto.allows(planCall, harness: true))
    assert(CommandMode.auto.allows(listJobsCall, harness: true) && !CommandMode.auto.allows(killJobCall, harness: true))

    for blocked in ["http://localhost/a", "http://127.0.0.1:8080", "http://169.254.169.254/latest", "http://10.0.0.1", "http://192.168.1.5", "http://[::1]/", "https://user:pass@example.org", "file:///etc/passwd", "https://printer.local"] {
        assert(AgentHarness.validatePublicURL(blocked) == nil)
    }
    assert(AgentHarness.validatePublicURL("https://example.org/docs") != nil)
    assert(AgentHarness.stripHTML("<html><head><style>body{}</style><script>alert(1)</script></head><body><h1>Hi &amp; Bye</h1><p>Line 2</p></body></html>") == "Hi & Bye\nLine 2")

    assert(AgentHarness.remoteDirectory(report: "file://server/opt/my%20app", prompt: "u@h:~$") == "/opt/my app")
    assert(AgentHarness.remoteDirectory(report: nil, prompt: "u@h:~/my app$ ") == "~/my app")
    assert(AgentHarness.remoteDirectory(report: nil, prompt: "root@h:/srv/app# ") == "/srv/app")
    for invalid in ["file://server/a%0Ab", "file://server/a%00b", "https://server/app", "relative"] {
        assert(AgentHarness.remoteDirectory(report: invalid, prompt: nil) == nil)
    }
    for prompt in ["u@h:~/app$ echo #", "project $", "Password:", "u@h:~/.../child$"] {
        assert(AgentHarness.remoteDirectory(report: nil, prompt: prompt) == nil)
    }

    let tmp = FileManager.default.temporaryDirectory.appending(path: "termy-harness-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let harness = AgentHarness(target: .local, initialCwd: tmp.path)
    defer { harness.close() }

    let wr = runHarnessSync(harness, AgentToolCall.normalize(id: "w1", name: "write_file", arguments: ["path": "sub/demo.txt", "content": "alpha\nbeta\ngamma\ndelta\n"]))
    assert(!wr.failed && wr.output.contains("Wrote"))

    let rd = runHarnessSync(harness, AgentToolCall.normalize(id: "r1", name: "read_file", arguments: ["path": "sub/demo.txt", "start_line": 2, "end_line": 3]))
    assert(!rd.failed && rd.output.contains("2 | beta") && rd.output.contains("3 | gamma") && !rd.output.contains("alpha"))

    let binFile = tmp.appending(path: "bin.dat")
    try Data([0x41, 0x00, 0x42]).write(to: binFile)
    let binRd = runHarnessSync(harness, AgentToolCall.normalize(id: "r2", name: "read_file", arguments: ["path": "bin.dat"]))
    assert(binRd.failed && binRd.output.contains("Binary"))

    let ed = runHarnessSync(harness, AgentToolCall.normalize(id: "e1", name: "edit_file", arguments: ["path": "sub/demo.txt", "old_text": "beta\ngamma", "new_text": "BETA\nGAMMA"]))
    assert(!ed.failed && ed.output.contains("-beta") && ed.output.contains("+BETA"))

    let badEd = runHarnessSync(harness, AgentToolCall.normalize(id: "e2", name: "edit_file", arguments: ["path": "sub/demo.txt", "old_text": "missing", "new_text": "x"]))
    assert(badEd.failed && badEd.output.contains("not found"))

    let multiEd = runHarnessSync(harness, AgentToolCall.normalize(id: "e3", name: "edit_file", arguments: ["path": "sub/demo.txt", "edits": [["old_text": "alpha", "new_text": "ALPHA"], ["old_text": "delta", "new_text": "DELTA"]]]))
    assert(!multiEd.failed && multiEd.output.contains("+ALPHA") && multiEd.output.contains("+DELTA"))

    let ld = runHarnessSync(harness, AgentToolCall.normalize(id: "l1", name: "list_dir", arguments: ["path": ".", "depth": 2]))
    assert(!ld.failed && ld.output.contains("sub/") && ld.output.contains("demo.txt"))

    let ff = runHarnessSync(harness, AgentToolCall.normalize(id: "f1", name: "find_files", arguments: ["pattern": "*.txt"]))
    assert(!ff.failed && ff.output.contains("sub/demo.txt"))

    let gs = runHarnessSync(harness, AgentToolCall.normalize(id: "g1", name: "grep_search", arguments: ["pattern": "gamma", "case_insensitive": true]))
    assert(!gs.failed && gs.output.contains("GAMMA"))

    let sh1 = runHarnessSync(harness, AgentToolCall.normalize(id: "s1", name: "run_command", arguments: ["command": "export TERMY_TEST_VAR=42\ncd sub\npwd"]))
    assert(!sh1.failed && sh1.output.contains("sub"))
    let sh2 = runHarnessSync(harness, AgentToolCall.normalize(id: "s2", name: "run_command", arguments: ["command": "echo $TERMY_TEST_VAR"]))
    assert(!sh2.failed && sh2.output.trimmed == "42")
    let rdRel = runHarnessSync(harness, AgentToolCall.normalize(id: "r3", name: "read_file", arguments: ["path": "demo.txt"]))
    assert(!rdRel.failed && rdRel.output.contains("ALPHA"))
    let synErr = runHarnessSync(harness, AgentToolCall.normalize(id: "s3", name: "run_command", arguments: ["command": "if then broken"]))
    assert(!synErr.failed && synErr.output.contains("Exit code"))
    let sh3 = runHarnessSync(harness, AgentToolCall.normalize(id: "s4", name: "run_command", arguments: ["command": "cd .. && pwd"]))
    assert(!sh3.failed && sh3.output.contains(tmp.lastPathComponent))

    let second = tmp.appending(path: "other's folder")
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
    let folder = harness.beginTurn(in: second.path)
    assert(folder == second.path)
    let writeSecond = runHarnessSync(harness, .normalize(id: "new", name: "write_file", arguments: ["path": "demo.txt", "content": "second"]))
    assert(!writeSecond.failed && !FileManager.default.fileExists(atPath: tmp.appending(path: "demo.txt").path))
    let checkSecond = runHarnessSync(harness, .shell("echo $TERMY_TEST_VAR; cat demo.txt; cd .."))
    assert(checkSecond.output.trimmed == "42\nsecond")
    assert(harness.currentDirectory.hasSuffix(tmp.lastPathComponent))
    _ = harness.beginTurn(in: second.path)
    let reread = runHarnessSync(harness, .normalize(id: "again", name: "read_file", arguments: ["path": "demo.txt"]))
    assert(reread.output.contains("second"))
    _ = harness.beginTurn(in: tmp.path)
    let streamed = runHarnessSync(harness, AgentToolCall.normalize(id: "s5", name: "run_command", arguments: ["command": "python3 -c 'import sys, time\nfor i in range(6):\n print(f\"chunk-{i}-\" + \"x\" * 1800, flush=True)\n time.sleep(0.03)\n'"]))
    assert(!streamed.failed && streamed.output.contains("chunk-0-") && streamed.output.contains("chunk-5-"))
    let huge = runHarnessSync(harness, AgentToolCall.normalize(id: "s6", name: "run_command", arguments: ["command": "python3 -c 'import sys, time\nprint(\"HEAD_MARK\", flush=True)\nfor i in range(30):\n print(f\"row-{i:02d}-\" + \"y\" * 3000, flush=True)\n time.sleep(0.01)\nprint(\"TAIL_MARK\", flush=True)\n'"]))
    assert(!huge.failed && huge.output.contains("HEAD_MARK") && huge.output.contains("bytes omitted") && huge.output.contains("TAIL_MARK"))
    let afterHuge = runHarnessSync(harness, AgentToolCall.normalize(id: "s7", name: "run_command", arguments: ["command": "echo $TERMY_TEST_VAR"]))
    assert(!afterHuge.failed && afterHuge.output.trimmed == "42")

    let interruptDone = DispatchSemaphore(value: 0)
    var interruptResult: AgentHarness.ExecutionResult?
    DispatchQueue.global(qos: .userInitiated).async {
        interruptResult = runHarnessSync(harness, AgentToolCall.normalize(id: "s8", name: "run_command", arguments: ["command": "sleep 10"]))
        interruptDone.signal()
    }
    usleep(200_000)
    harness.interruptActive()
    assert(interruptDone.wait(timeout: .now() + 5) == .success)
    assert(interruptResult?.output.contains("Shell exited") == true)
    let restarted = runHarnessSync(harness, AgentToolCall.normalize(id: "s9", name: "run_command", arguments: ["command": "echo recovered"]))
    assert(!restarted.failed && restarted.output.trimmed == "recovered")

    let gitInit = runHarnessSync(harness, AgentToolCall.normalize(id: "gi0", name: "run_command", arguments: ["command": "git init -q && git config user.email t@t && git config user.name t && git add sub/demo.txt && git commit -q -m init"]))
    assert(!gitInit.failed)
    let gStatus = runHarnessSync(harness, AgentToolCall.normalize(id: "gi1", name: "git_inspect", arguments: ["action": "status"]))
    assert(!gStatus.failed && gStatus.output.contains("##"))
    let gLog = runHarnessSync(harness, AgentToolCall.normalize(id: "gi2", name: "git_inspect", arguments: ["action": "log", "limit": 5]))
    assert(!gLog.failed && gLog.output.contains("init"))
    let gBadRef = runHarnessSync(harness, AgentToolCall.normalize(id: "gi3", name: "git_inspect", arguments: ["action": "show", "ref": "--exec=bad"]))
    assert(gBadRef.failed && gBadRef.output.contains("invalid git ref"))

    let bg = runHarnessSync(harness, AgentToolCall.normalize(id: "b1", name: "run_command", arguments: ["command": "echo bg_ready && sleep 30", "background": true]))
    assert(!bg.failed && bg.output.contains("bg-1") && bg.output.contains("bg_ready"))
    let bgList = runHarnessSync(harness, AgentToolCall.normalize(id: "b2", name: "manage_process", arguments: ["action": "list"]))
    assert(!bgList.failed && bgList.output.contains("bg-1") && bgList.output.contains("running"))
    let bgKill = runHarnessSync(harness, AgentToolCall.normalize(id: "b3", name: "manage_process", arguments: ["action": "kill", "job_id": "bg-1"]))
    assert(!bgKill.failed && bgKill.output.contains("Stopped bg-1"))

    let delDirFail = runHarnessSync(harness, AgentToolCall.normalize(id: "d1", name: "delete_file", arguments: ["path": "sub"]))
    assert(delDirFail.failed && delDirFail.output.contains("recursive"))
    let delDirOk = runHarnessSync(harness, AgentToolCall.normalize(id: "d2", name: "delete_file", arguments: ["path": "sub", "recursive": true]))
    assert(!delDirOk.failed && !FileManager.default.fileExists(atPath: tmp.appending(path: "sub").path))
    let delRoot = runHarnessSync(harness, AgentToolCall.normalize(id: "d3", name: "delete_file", arguments: ["path": "/"]))
    assert(delRoot.failed && delRoot.output.contains("refusing"))

    let planRes = runHarnessSync(harness, planCall)
    assert(!planRes.failed && planRes.output.contains("1 in progress"))
}

effortMetadata()
assert("/Users/a b/it's(1)&é.txt".shellEscaped == "/Users/a\\ b/it\\'s\\(1\\)\\&é.txt")
try modelOptions()
try subscriptions()
try hostsRoundTrip()
try passwordRoundTrip()
try sshArguments()
try chatCompletions()
try agentHarness()

let quick = try Host.quick("ssh admin@example.org:2222")
assert(quick.endpoint == "admin@example.org:2222" && quick.secret == nil)
assert(try! Host.quick("::1").port == 22)
assert(try! Host.quick("[2001:db8::1]:2200").address == "2001:db8::1")
for invalid in ["-option", "user@host:65536", "host:0", "host:", "a@b@c", "user@host:abc", "[::1]:", "host:2:2"] {
    assert((try? Host.quick(invalid)) == nil)
}

func updates() throws {
    func feed(_ tag: String, digest: String = "sha256:00", host: String = "github.com") -> Data {
        let assets = ["arm64", "x86_64"].map { arch in
            let name = "Termy-\(tag.dropFirst())-\(arch).zip"
            return ["name": name, "digest": digest, "browser_download_url": "https://\(host)/whale9820/termy/releases/download/\(tag)/\(name)"]
        }
        return try! JSONSerialization.data(withJSONObject: ["tag_name": tag, "assets": assets])
    }
    assert(try! Release.newer(feed("v1.10.0"), than: "1.9.9")?.version == "1.10.0")
    for old in ["1.10.0", "1.10.1", "2.0.0"] { assert(try! Release.newer(feed("v1.10.0"), than: old) == nil) }
    assert(try! Release.newer(feed("v1.10.0", host: "example.org"), than: "1.0.0") == nil)
    assert(try! Release.newer(feed("v1.10.0", digest: ""), than: "1.0.0") == nil)
    for bad in [feed("v1.10.0-beta"), feed("v../1.1"), Data("{}".utf8)] { assert((try? Release.newer(bad, than: "1.0.0")) == nil) }

    let folder = FileManager.default.temporaryDirectory.appending(path: "termy-update-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    func shell(_ command: String) throws {
        let process = try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: ["-ec", command, folder.path])
        process.waitUntilExit()
        assert(process.terminationStatus == 0)
    }
    let source = folder.appending(path: "source/Termy.app/Contents")
    try FileManager.default.createDirectory(at: source.appending(path: "MacOS"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "app.termy.ssh", "CFBundleShortVersionString": "1.10.0", "CFBundleExecutable": "Termy"],
                                       format: .xml, options: 0).write(to: source.appending(path: "Info.plist"))
    try shell("cd \"$0\"; cp /usr/bin/true source/Termy.app/Contents/MacOS/Termy; codesign --force --sign - source/Termy.app 2>/dev/null; ditto -c -k --keepParent source/Termy.app update.zip; mkdir good wrong stale broken installed; cp -R source/Termy.app installed/; echo old > installed/Termy.app/old; echo x >> source/Termy.app/Contents/Info.plist; ditto -c -k --keepParent source/Termy.app broken.zip")
    func digest(_ name: String) throws -> String {
        "sha256:" + SHA256.hash(data: try Data(contentsOf: folder.appending(path: name))).map { String(format: "%02x", $0) }.joined()
    }
    let release = try Release.newer(feed("v1.10.0"), than: "1.0.0")!, other = try Release.newer(feed("v1.11.0"), than: "1.0.0")!
    let archive = folder.appending(path: "update.zip"), broken = folder.appending(path: "broken.zip")
    assert((try? release.unpack(archive, digest: "sha256:00", in: folder.appending(path: "wrong"))) == nil)
    assert((try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "wrong").path)) == [])
    assert((try? other.unpack(archive, digest: digest("update.zip"), in: folder.appending(path: "stale"))) == nil)
    assert((try? release.unpack(broken, digest: digest("broken.zip"), in: folder.appending(path: "broken"))) == nil)
    let staged = try release.unpack(archive, digest: digest("update.zip"), in: folder.appending(path: "good"))
    let installed = folder.appending(path: "installed/Termy.app")
    try Updater.replace(installed, with: staged)
    assert(!FileManager.default.fileExists(atPath: installed.appending(path: "old").path))
    try shell("codesign --verify --strict \"$0/installed/Termy.app\"")
}
try updates()

func skillInstallerChecks() throws {
    let bundled = SkillInstaller.bundledContent
    assert(bundled != nil)
    let text = String(data: bundled!, encoding: .utf8)!
    assert(text.contains("name: termy") && text.contains("termy exec") && text.contains("termy --json"))
    let home = FileManager.default.temporaryDirectory.appending(path: "termy-skill-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let installer = SkillInstaller(home: home)
    let claude = SkillInstaller.targets.first { $0.id == "claude" }!
    let codex = SkillInstaller.targets.first { $0.id == "codex" }!
    assert(!installer.isDetected(claude) && installer.status(for: claude) == .notInstalled)
    try FileManager.default.createDirectory(at: claude.rootDirectory(in: home), withIntermediateDirectories: true)
    assert(installer.isDetected(claude))
    try installer.install(to: claude)
    assert(installer.status(for: claude) == .installed)
    assert((try! Data(contentsOf: claude.skillFile(in: home))) == bundled)

    try Data("old skill".utf8).write(to: claude.skillFile(in: home))
    assert(installer.status(for: claude) == .outdated)
    try installer.install(to: claude)
    assert(installer.status(for: claude) == .installed)

    let extra = claude.skillDirectory(in: home).appending(path: "notes.txt")
    try Data("keep".utf8).write(to: extra)
    try installer.uninstall(from: claude)
    assert(installer.status(for: claude) == .notInstalled && FileManager.default.fileExists(atPath: extra.path))
    try FileManager.default.removeItem(at: extra)
    try installer.install(to: claude)
    try installer.uninstall(from: claude)
    assert(!FileManager.default.fileExists(atPath: claude.skillDirectory(in: home).path))
    assert(FileManager.default.fileExists(atPath: claude.skillsDirectory(in: home).path))

    let external = home.appending(path: "external-skill")
    try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
    let externalFile = external.appending(path: "SKILL.md")
    try Data("legacy".utf8).write(to: externalFile)
    try FileManager.default.createDirectory(at: codex.skillsDirectory(in: home), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: codex.skillDirectory(in: home), withDestinationURL: external)
    assert(installer.status(for: codex) == .outdated)
    try installer.install(to: codex)
    assert(installer.status(for: codex) == .installed && (try! String(contentsOf: externalFile, encoding: .utf8)) == "legacy")
    try installer.uninstall(from: codex)
    try bundled!.write(to: externalFile)
    try FileManager.default.createSymbolicLink(at: codex.skillDirectory(in: home), withDestinationURL: external)
    assert(installer.status(for: codex) == .installed)
    try installer.uninstall(from: codex)
    assert(installer.status(for: codex) == .notInstalled && FileManager.default.fileExists(atPath: externalFile.path))

    let broken = home.appending(path: "does-not-exist")
    try FileManager.default.createSymbolicLink(at: codex.skillDirectory(in: home), withDestinationURL: broken)
    assert(installer.status(for: codex) == .outdated)
    try installer.uninstall(from: codex)
    assert(installer.status(for: codex) == .notInstalled)

    try Data("blocker".utf8).write(to: codex.skillDirectory(in: home))
    assert((try? installer.install(to: codex)) == nil)
    assert((try! String(contentsOf: codex.skillDirectory(in: home), encoding: .utf8)) == "blocker")
    try FileManager.default.removeItem(at: codex.skillDirectory(in: home))

    assert((try! installer.installAll()) == SkillInstaller.targets.count)
    assert(SkillInstaller.targets.allSatisfy { installer.status(for: $0) == .installed })
    assert((try! installer.installAll()) == 0)
    assert((try! installer.uninstallAll()) == SkillInstaller.targets.count)
    assert(SkillInstaller.targets.allSatisfy { installer.status(for: $0) == .notInstalled })
}
try skillInstallerChecks()

NSApplication.shared.setActivationPolicy(.prohibited)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 750), styleMask: .borderless, backing: .buffered, defer: false)
let panel = Inspector(Host(), new: true)
window.contentView = panel
let password = panel.password
window.makeFirstResponder(password)
let field = password.currentEditor() as! NSTextView
field.insertText("a!💻", replacementRange: field.selectedRange())
window.makeFirstResponder(nil)
assert(password.stringValue == "•••" && password.change == "a!💻")
try password.setRevealed(true)
assert(password.stringValue == "a!💻")
panel.hidePassword()
assert(password.stringValue == "•••")
let apiKey = PasswordField("Enter an API key", name: "API key")
window.contentView = apiKey
var reads = 0
apiKey.reset { reads += 1; return "fixture-key" }
assert(apiKey.stringValue == "••••••••••••" && reads == 0 && apiKey.change == nil)
apiKey.eye.run()
assert(apiKey.stringValue == "fixture-key" && reads == 1 && apiKey.change == nil)
apiKey.hideSecret()
assert(apiKey.stringValue != "fixture-key" && apiKey.change == nil)
window.makeFirstResponder(apiKey)
let keyEditor = apiKey.currentEditor() as! NSTextView
keyEditor.insertText("new-key", replacementRange: NSRange(location: 0, length: keyEditor.string.count))
window.makeFirstResponder(nil)
assert(apiKey.change == "new-key" && reads == 1)
apiKey.reset()
assert(apiKey.change == nil && apiKey.stringValue.isEmpty)
let baseURL = input("https://example.com/v1")
assert(baseURL.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == baseURL.font)
window.contentView = panel
window.makeFirstResponder(panel.tags.entry)
let tags = panel.tags.entry.currentEditor() as! NSTextView
tags.insertText("test,Lab,test,", replacementRange: tags.selectedRange())
assert(panel.draft.tags == ["test", "Lab"])
tags.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
assert(panel.draft.tags == ["test"])
panel.tags.suggestions = ["edge", "prod", "Production", "test"]
func typeTag(_ text: String) { tags.insertText(text, replacementRange: NSRange(location: 0, length: tags.string.count)) }
func suggested() -> [String] { panel.tags.dropdown.superview == nil ? [] : panel.tags.choices.compactMap { $0.caption?.stringValue } }
typeTag("tes")
assert(suggested().isEmpty)
typeTag("D")
assert(suggested() == ["edge", "prod", "Production"])
typeTag("PRO")
assert(suggested() == ["prod", "Production"])
tags.doCommand(by: #selector(NSResponder.moveDown(_:)))
tags.doCommand(by: #selector(NSResponder.moveDown(_:)))
tags.doCommand(by: #selector(NSResponder.insertNewline(_:)))
assert(panel.draft.tags == ["test", "Production"] && suggested().isEmpty && tags.string.isEmpty)
var saves = 0, closes = 0
panel.save = { _ in saves += 1 }
panel.close = { closes += 1 }
typeTag("pro")
tags.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
assert(suggested().isEmpty && closes == 0)
tags.doCommand(by: #selector(NSResponder.insertNewline(_:)))
assert(panel.draft.tags == ["test", "Production", "pro"] && saves == 0)
tags.doCommand(by: #selector(NSResponder.insertNewline(_:)))
tags.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
assert(saves == 1 && closes == 1)
for field in [panel.address, panel.password] {
    window.makeFirstResponder(field)
    field.currentEditor()!.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    window.makeFirstResponder(field)
    field.currentEditor()!.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
}
assert(saves == 3 && closes == 3)

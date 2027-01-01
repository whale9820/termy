import AppKit
import SwiftTerm

private func executablePath(_ pid: pid_t) -> String? {
    var path = [CChar](repeating: 0, count: 4096)
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
    return String(cString: path)
}

func askpass(_ identifier: String, prompt: String) throws {
    var parent = kinfo_proc()
    var count = MemoryLayout.size(ofValue: parent)
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getppid()]
    guard sysctl(&mib, 4, &parent, &count, nil, 0) == 0, count > 0,
          let path = executablePath(parent.kp_eproc.e_ppid),
          path == Bundle.main.executableURL?.resolvingSymlinksInPath().path,
          let id = UUID(uuidString: identifier) else { exit(1) }
    if prompt.hasPrefix("The authenticity of host ") || prompt.hasPrefix("Please type ") {
        guard let tty = fopen("/dev/tty", "r+") else { exit(1) }
        defer { fclose(tty) }
        fputs(prompt, tty)
        fflush(tty)
        var response = [CChar](repeating: 0, count: 128)
        guard fgets(&response, 128, tty) != nil else { exit(1) }
        print(String(cString: response).trimmed)
    } else if prompt.hasSuffix("'s password: ") {
        guard let endpoint = ProcessInfo.processInfo.environment["TERMY_ENDPOINT"] else { exit(1) }
        FileHandle.standardOutput.write(try PasswordStore.local.read(id, endpoint: endpoint))
    } else {
        exit(1)
    }
}

extension Host {
    var askpassEnvironment: [String: String] {
        guard let secret else { return [:] }
        return ["SSH_ASKPASS_REQUIRE": "force", "SSH_ASKPASS": executablePath(getpid()) ?? Bundle.main.executablePath!,
                "TERMY_SECRET_ID": secret.uuidString, "TERMY_ENDPOINT": endpoint]
    }
}

enum Destination: Equatable {
    case ssh(Host, saved: Bool = true)
    case local
    case serial(String, Int)

    var isShell: Bool {
        if case .serial = self { return false }
        return true
    }

    var name: String {
        switch self {
        case .ssh(let host, _): return host.name
        case .local: return "Local Terminal"
        case .serial(let device, _): return device
        }
    }

    var icon: String {
        switch self {
        case .ssh: return "powerplug.fill"
        case .local: return "terminal"
        case .serial: return "cable.connector"
        }
    }

    func refreshed(_ hosts: [Host]) -> Destination? {
        guard case .ssh(let host, true) = self else { return self }
        return hosts.first { $0.id == host.id }.map { .ssh($0) }
    }
}

@MainActor
final class Session: TerminalViewDelegate {
    let destination: Destination
    let terminal: RemoteTerminal
    private let kittyWindowID = Int32.random(in: 1 ... .max)
    private let directory: String?
    static var zshIntegration = Bundle.main.resourceURL?.appending(path: "zsh")
    private(set) var controlPath = ""
    private static var controlPaths: Set<String> = []
    private(set) var harness: AgentHarness?
    private var reportedDirectory: String?
    private var agentDirectory: String?
    var chat: ChatPanel?
    var ended = false
    var connecting = false
    var failure: String?
    private(set) var changedKey: String?
    var stage = ""
    var promptVisible = false
    var attention = false
    var onAttention: (() -> Void)?
    var onFocus: (() -> Void)?
    var onExit: (() -> Void)?
    var update: (() -> Void)?
    private var monitor: DispatchSourceFileSystemObject?
    private var logFile: URL?
    private var log = Data()
    private var offset = 0
    private var firstRow = 0
    private var deadline: DispatchWorkItem?
    private var awaitingExit = false
    private var pendingRestart = false

    var showsOverlay: Bool {
        guard case .ssh = destination else { return false }
        return connecting && (failure != nil || !promptVisible)
    }

    init(destination: Destination, frame: NSRect, directory: String? = nil) {
        self.destination = destination
        self.directory = directory
        let local = destination == .local
        let graphics = KittyGraphicsConfiguration(
            storageLimitBytesPerScreen: 320_000_000,
            localMediaPolicy: local ? [.regularFiles, .temporaryFiles, .sharedMemory] : [],
            trustedTemporaryDirectory: local ? URL(fileURLWithPath: NSTemporaryDirectory()) : nil)
        terminal = RemoteTerminal(frame: frame, font: Preferences.terminalFont,
                                  options: TerminalOptions(scrollback: 20_000, kittyGraphics: graphics))
        terminal.terminalDelegate = self
        terminal.session = self
        terminal.linkHighlightMode = .hover
        terminal.linkUnderlineColor = .blueAccent
        terminal.registerForDraggedTypes([.fileURL, .string])
        if Theme.current != nil { style() }
        else {
            terminal.nativeBackgroundColor = .terminal
            terminal.nativeForegroundColor = .ink
        }
    }

    func style() {
        let theme = Theme.current
        terminal.nativeBackgroundColor = .terminalBackground
        terminal.nativeForegroundColor = theme?.foreground ?? .ink
        terminal.caretColor = theme?.cursor ?? .selectedControlColor
        terminal.caretTextColor = theme?.cursorText
        terminal.selectedTextBackgroundColor = theme?.selection ?? NSColor(0x00a6b2)
        terminal.selectedTextForegroundColor = theme?.selectionText ?? .black
        terminal.installColors(theme?.palette.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255))
        } ?? SwiftTerm.Color.defaultInstalledColors)
        terminal.updateColorScheme(theme?.isLight == true ? .light : .dark)
        if terminal.font != Preferences.terminalFont { terminal.font = Preferences.terminalFont }
        terminal.updateRenderer()
    }

    func start() {
        guard !pendingRestart else { return }
        reportedDirectory = nil
        changedKey = nil
        closeAgent()
        stopMonitor()
        ended = false
        failure = nil
        promptVisible = false
        stage = ""
        log.removeAll()
        offset = 0
        firstRow = terminal.terminalContentSnapshot(region: .rows(0..<0), buffer: .normal)?.cursorRow ?? 0
        terminal.scroll(toPosition: 1)
        if case .ssh = destination {
            controlPath = NSTemporaryDirectory() + "termy-" + UUID().uuidString.prefix(8)
            Self.controlPaths.insert(controlPath)
            connecting = true
            awaitingExit = true
            observe()
        }
        launch()
        update?()
    }

    func reconnect() {
        guard ended else { return }
        if awaitingExit {
            pendingRestart = true
            ended = false
            failure = nil
            stage = ""
            terminal.terminate()
        } else {
            start()
        }
    }

    var terminalDirectory: String? {
        switch destination {
        case .local: return (terminal.process?.shellPid).flatMap(AgentHarness.localProcessCwd)
        case .ssh:
            let prompt = reportedDirectory?.isEmpty == false ? nil : chatPrompt(joinWrapped: true)?.text
            return AgentHarness.remoteDirectory(report: reportedDirectory, prompt: prompt)
        case .serial: return nil
        }
    }

    func agentHarness() -> AgentHarness {
        if let harness { return harness }
        let created: AgentHarness
        switch destination {
        case .local:
            created = AgentHarness(target: .local, initialCwd: agentDirectory)
        case .ssh(let host, _):
            created = AgentHarness(target: .ssh(host: host, controlPath: controlPath), initialCwd: agentDirectory)
        case .serial:
            created = AgentHarness(target: .local)
        }
        harness = created
        return created
    }

    func closeAgent() {
        agentDirectory = harness?.currentDirectory ?? agentDirectory
        harness?.close()
        harness = nil
    }

    func finish() {
        closeAgent()
        if let pid = terminal.process?.shellPid, pid > 0 { kill(pid, SIGHUP) }
        pendingRestart = false
        chat?.cancel()
        chat?.agent.close()
        stopMonitor()
        terminal.setProcessOutputHandler(nil)
        update = nil
        onExit = nil
        onAttention = nil
        onFocus = nil
    }

    static func closeAll(_ sessions: [Session]) {
        let running = descendants(of: getpid())
        for session in sessions {
            session.finish()
            session.terminal.terminate()
        }
        let pids = running.union(children(of: getpid()))
        wait(seconds: 3) { pids.contains(where: isRunning) || AgentSession.cleanup.wait(timeout: .now()) == .timedOut }
        for pid in children(of: getpid()) { kill(pid, SIGKILL) }
        for path in controlPaths where FileManager.default.fileExists(atPath: path) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-F", "none", "-S", path, "-O", "exit", "termy"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
        }
        wait(seconds: 1) { controlPaths.contains(where: FileManager.default.fileExists) }
    }

    private static func children(of parent: pid_t) -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: 4096)
        let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(parent), &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Set(pids.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).filter { $0 > 1 })
    }

    private static func descendants(of parent: pid_t) -> Set<pid_t> {
        children(of: parent).reduce(into: []) { $0.formUnion(descendants(of: $1).union([$1])) }
    }

    static func isRunning(_ pid: pid_t) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0
    }

    private static func wait(seconds: TimeInterval, while busy: () -> Bool) {
        let limit = Date().addingTimeInterval(seconds)
        while busy() && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            usleep(5_000)
        }
    }

    private func launch() {
        var environment = Terminal.getEnvironmentVariables()
        environment.append("TERM_PROGRAM=Termy")
        if destination.isShell { environment.append("KITTY_WINDOW_ID=\(kittyWindowID)") }
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            environment.append("TERM_PROGRAM_VERSION=" + version)
        }
        if let socket = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] {
            environment.append("SSH_AUTH_SOCK=" + socket)
        }
        switch destination {
        case .ssh(let host, _):
            environment += host.askpassEnvironment.map { $0.key + "=" + $0.value }
            var args = ["-o", "SendEnv=KITTY_WINDOW_ID", "-o", "ControlMaster=yes", "-o", "ControlPersist=5", "-o", "ControlPath=" + controlPath] + host.arguments
            if let logFile {
                args = ["-E", logFile.path, "-o", "LogLevel=DEBUG"] + args
            }
            terminal.startProcess(executable: "/usr/bin/ssh", args: args, environment: environment)
            terminal.setProcessOutputHandler { [weak self] in
                Task { @MainActor in self?.captureOutput() }
            }
            armDeadline()
        case .local:
            let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
            environment += ["SHELL=" + shell, "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR=" + NSTemporaryDirectory()]
            if let plugin = Bundle.main.path(forResource: "ClaudeImages", ofType: "zip") {
                environment += ["CLAUDE_CODE_PLUGIN_DIRS=" + plugin, "CLAUDE_CODE_FORCE_TERMINAL_IMAGES=1"]
            }
            if Preferences.shellIntegration, shell.hasSuffix("/zsh"), let folder = Self.zshIntegration,
               FileManager.default.isReadableFile(atPath: folder.appending(path: ".zshenv").path) {
                environment.append("ZDOTDIR=" + folder.path)
            }
            terminal.startProcess(executable: shell, args: ["-l"], environment: environment,
                                  currentDirectory: directory ?? FileManager.default.homeDirectoryForCurrentUser.path)
        case .serial(let device, let baud):
            terminal.startProcess(executable: "/usr/bin/cu", args: ["-l", "/dev/" + device, "-s", String(baud), "dir"],
                                  environment: environment)
        }
    }

    private func observe() {
        stopMonitor()
        let file = FileManager.default.temporaryDirectory.appending(path: "termy-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: file.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else { return }
        logFile = file
        let descriptor = open(file.path, O_EVTONLY)
        guard descriptor >= 0 else { logFile = nil; return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .extend], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.captureLog() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        monitor = source
    }

    private func armDeadline() {
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.captureLog()
                guard self.connecting, !self.promptVisible, self.failure == nil, !self.pendingRestart else { return }
                self.fail("The connection timed out before the SSH session was ready.")
            }
        }
        deadline?.cancel()
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 35, execute: item)
    }

    private func stopMonitor() {
        monitor?.cancel()
        monitor = nil
        deadline?.cancel()
        deadline = nil
        if let logFile {
            if let handle = try? FileHandle(forWritingTo: logFile) {
                try? handle.truncate(atOffset: 0)
                try? handle.close()
            }
            try? FileManager.default.removeItem(at: logFile)
        }
        logFile = nil
    }

    private func captureOutput() {
        guard connecting, failure == nil, !promptVisible else { return }
        let text = terminalText().lowercased()
        guard text.contains("password:") || text.contains("passphrase") ||
              text.contains("are you sure you want to continue connecting") ||
              text.contains("please type 'yes' or 'no'") || text.contains("verification code:") else { return }
        promptVisible = true
        if text.contains("are you sure you want to continue connecting") {
            stage = "Confirm the server's host key in the terminal"
        } else {
            stage = "Waiting for authentication…"
        }
        deadline?.cancel()
        deadline = nil
        terminal.setProcessOutputHandler(nil)
        update?()
    }

    private func captureLog() {
        guard let logFile, let handle = try? FileHandle(forReadingFrom: logFile) else {
            evaluate()
            return
        }
        defer { try? handle.close() }
        handle.seek(toFileOffset: UInt64(offset))
        let data = handle.readDataToEndOfFile()
        offset += data.count
        if !data.isEmpty { log.append(data) }
        evaluate()
    }

    private func evaluate() {
        guard !pendingRestart else { return }
        let plain = String(decoding: log, as: UTF8.self)
        if plain.contains("Authenticated to") && plain.contains("Entering interactive session") {
            connecting = false
            promptVisible = false
            stopMonitor()
            terminal.setProcessOutputHandler(nil)
            update?()
            return
        }
        if plain.contains("Authenticating to") {
            if stage != "Authenticating with the server…" { stage = "Authenticating with the server…"; update?() }
        } else if plain.contains("SSH2_MSG_KEXINIT") {
            if stage != "Negotiating encryption…" { stage = "Negotiating encryption…"; update?() }
        } else if plain.contains("Connecting to") {
            if stage != "Opening a secure connection…" { stage = "Opening a secure connection…"; update?() }
        }
        guard failure == nil, let reason = failureReason(plain) else { return }
        fail(reason)
    }

    private func terminalText() -> String {
        let snapshot = terminal.terminalContentSnapshot(region: .rows(firstRow..<Int.max), buffer: .normal)
        return snapshot?.rows.map(\.text).joined() ?? ""
    }

    var readyForChat: Bool {
        !ended && !connecting && !pendingRestart && terminal.process?.running == true
    }

    func chatScreen() -> String? {
        guard readyForChat, let snapshot = terminal.terminalContentSnapshot(region: .viewport) else { return nil }
        return snapshot.rows.map(\.text).joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    struct ChatPrompt: Equatable {
        let text: String
        let row: Int
        let columns: Int
        let shell: Bool
    }

    func chatPrompt(joinWrapped: Bool = false) -> ChatPrompt? {
        guard readyForChat, let snapshot = terminal.terminalContentSnapshot(region: .viewport),
              !snapshot.inputState.isAlternateBuffer, snapshot.capturedRange.lowerBound == snapshot.liveTopRow,
              var index = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else { return nil }
        let row = snapshot.rows[index]
        var text = row.cells.prefix(snapshot.cursorColumn).map { $0.isBlank ? " " : $0.text }.joined()
        while joinWrapped && snapshot.rows[index].isWrapped {
            guard index > 0 else { return nil }
            index -= 1
            text = snapshot.rows[index].text + text
        }
        let line = text.lowercased()
        guard !["password:", "passphrase", "verification code:", "yes/no"].contains(where: line.contains) else { return nil }
        let looksIdle = ["$", "#", "%", "❯", "➜", "›", "»", "λ"].contains { line.trimmed.hasSuffix($0) }
        return ChatPrompt(text: text, row: row.absoluteRow,
                          columns: snapshot.dimensions.cols, shell: looksIdle && snapshot.cursorColumn < snapshot.dimensions.cols - 1)
    }

    func commandOutput(after prompt: ChatPrompt, command: String, settled: ChatPrompt? = nil) -> String? {
        guard let now = chatPrompt(), now.row > prompt.row, now.columns == prompt.columns,
              now.text == prompt.text || (now.shell && prompt.shell)
                || (now == settled && !now.text.trimmed.isEmpty),
              let snapshot = terminal.terminalContentSnapshot(region: .rows(max(prompt.row, now.row - 500)..<now.row)),
              let first = snapshot.rows.first else { return nil }
        var rows = snapshot.rows[...]
        var lines: [String] = []
        if first.absoluteRow == prompt.row {
            var echo = rows.removeFirst().text
            while let row = rows.first, row.isWrapped { echo += rows.removeFirst().text }
            let displayed = echo.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let expected = command.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard displayed.contains(expected) else { return nil }
        } else {
            lines.append("[Earlier output scrolled off]")
        }
        for row in rows {
            if row.isWrapped && !lines.isEmpty { lines[lines.count - 1] += row.text }
            else { lines.append(row.text) }
        }
        if now.text != prompt.text, !prompt.text.isEmpty, now.text.hasSuffix(prompt.text) {
            lines.append(String(now.text.dropLast(prompt.text.count)))
        }
        let output = lines.joined(separator: "\n")
        if output.isEmpty { return "(no output)" }
        if output.count <= 12000 { return output }
        return output.prefix(6000) + "\n[Output truncated]\n" + output.suffix(6000)
    }

    func failureReason(_ plain: String) -> String? {
        let lines = plain.split(whereSeparator: \.isNewline).map(String.init)
        func match(_ needles: [String]) -> String? {
            lines.last { line in !line.hasPrefix("debug1:") && needles.contains { line.contains($0) } }?.trimmed
        }
        if let line = match(["Could not resolve hostname"]) { return line }
        if let line = match(["Permission denied ("]) {
            if case .ssh(let host, _) = destination, host.secret != nil {
                return "\(line)\nIn Hosts, select the entire password, re-enter it and choose Connect."
            }
            return line
        }
        if let line = match(["No supported authentication methods"]) { return line }
        if let line = match(["Connection refused"]) { return line }
        if let line = match(["Connection timed out", "Operation timed out", "timed out during banner exchange"]) { return line }
        if let line = match(["No route to host"]) { return line }
        if let line = match(["Network is unreachable"]) { return line }
        if match(["Host key verification failed"]) != nil {
            if plain.contains("REMOTE HOST IDENTIFICATION HAS CHANGED!") {
                guard let line = lines.first(where: { $0.hasPrefix("debug1: Server host key: ") }),
                      let fingerprint = line.split(separator: " ").last, fingerprint.hasPrefix("SHA256:"),
                      lines.contains(where: { $0.hasPrefix("Offending ") && $0.contains(" key in " + Host.knownHosts.path + ":") })
                else { return "The server’s host key changed. Ask your administrator to verify the key and update the SSH trust file." }
                changedKey = String(fingerprint)
                return "Host key changed. Verify this fingerprint with your administrator.\n\(fingerprint)\nChoose Retry to review the saved keys."
            }
            return "Host key not accepted. Retry and verify the fingerprint in the terminal before typing yes."
        }
        if let line = match(["kex_exchange_identification", "Connection reset by peer"]) {
            return line.replacingOccurrences(of: "kex_exchange_identification: ", with: "")
        }
        if let line = match(["Unable to negotiate", "Bad permissions", "bad permissions", "invalid format", "Load key"]) {
            return line
        }
        if let line = match(["Connection closed by"]) { return line }
        return nil
    }

    private func fail(_ reason: String) {
        guard failure == nil else { return }
        failure = reason
        connecting = true
        promptVisible = false
        pendingRestart = false
        stopMonitor()
        terminal.setProcessOutputHandler(nil)
        terminal.terminate()
        ended = true
        onExit?()
        update?()
    }

    func processDidExit(_ exitCode: Int32?) {
        awaitingExit = false
        if pendingRestart {
            pendingRestart = false
            start()
            return
        }
        captureLog()
        if connecting, failure == nil {
            let reason = failureReason(String(decoding: log, as: UTF8.self))
            fail(reason ?? (exitCode == 0 ? "The connection closed before the session was ready." : "The SSH process exited before the session was ready."))
            return
        }
        closeAgent()
        ended = true
        onExit?()
        update?()
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) { terminal.send(source: source, data: data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        terminal.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }
    func scrolled(source: TerminalView, position: Double) {}
    func bell(source: TerminalView, style: BellStyle) {
        if style.playsSound { bell(source: source) }
        onAttention?()
    }
    func notification(source: TerminalView, title: String, body: String) { onAttention?() }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if case .ssh = destination { reportedDirectory = directory }
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

final class RemoteTerminal: LocalProcessTerminalView {
    weak var session: Session?
    private let linkHint = LinkHint()
    private var hoveredLink: String?
    private var hintQueued = false
    private var hintMonitor: Any?
    private var zoom: CGFloat = 1

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hintMonitor.map(NSEvent.removeMonitor)
        hintMonitor = nil
        linkHint.removeFromSuperview()
        guard window != nil else { return }
        updateRenderer()
        hintMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .flagsChanged, .scrollWheel, .leftMouseDown, .rightMouseDown, .mouseExited]) { [weak self] event in
            guard let self, event.window === window || event.type == .flagsChanged else { return event }
            if event.type == .leftMouseDown || event.type == .rightMouseDown, superview != nil,
               bounds.contains(convert(event.locationInWindow, from: nil)) { session?.onFocus?() }
            switch event.type {
            case .flagsChanged:
                if linkHint.superview != nil { hoveredLink = linkHint.link }
                queueLinkHint()
            case .mouseMoved: queueLinkHint()
            default: linkHint.removeFromSuperview()
            }
            return event
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rescale()
    }

    func rescale(_ zoom: CGFloat? = nil) {
        self.zoom = zoom ?? self.zoom
        let scale = self.zoom == 1 ? nil : window.map { $0.backingScaleFactor * self.zoom }
        if metalScaleFactorOverride != scale { metalScaleFactorOverride = scale }
    }

    func updateRenderer() {
        guard window != nil, isUsingMetalRenderer != Preferences.gpu else { return }
        rescale()
        do { try setUseMetal(Preferences.gpu) }
        catch { NSLog("Termy: GPU rendering is unavailable: \(error)") }
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        let allowed = super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
        hoveredLink = allowed ? link : nil
        queueLinkHint()
        return allowed && NSEvent.modifierFlags.contains(.command)
    }

    override func mouseUp(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { return super.mouseUp(with: event) }
        linkHighlightMode = .hoverWithModifier
        super.mouseUp(with: event)
        linkHighlightMode = .hover
    }

    private func queueLinkHint() {
        guard !hintQueued else { return }
        hintQueued = true
        DispatchQueue.main.async { [weak self] in self?.showLinkHint() }
    }

    private func showLinkHint() {
        hintQueued = false
        let link = hoveredLink
        hoveredLink = nil
        for case let preview as NSTextField in subviews { preview.isHidden = true }
        guard let link, let window else { return linkHint.removeFromSuperview() }
        if linkHint.superview !== self { addSubview(linkHint) }
        linkHint.show(link, command: NSEvent.modifierFlags.contains(.command),
                      at: convert(window.mouseLocationOutsideOfEventStream, from: nil), in: bounds, flipped: isFlipped)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard let text = urls.isEmpty ? board.string(forType: .string) : urls.map(\.path.shellEscaped).joined(separator: " ") + " ",
              !text.isEmpty else { return false }
        window?.makeFirstResponder(self)
        pasteText(text)
        return true
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        restoreScreen()
        feed(text: "\r\nConnection closed. Press ⌘R to reconnect.\r\n")
        session?.processDidExit(exitCode)
    }

    private func restoreScreen() {
        feed(text: "\u{18}\u{1b}[?5;9;1000;1002;1003;1004;1005;1006;1015;1016;1049;2004;2026;2031;2033;2048;5522l\u{1b}[?1007h\u{1b}[=0;1u\u{1b}[!p\u{1b}(B\u{1b}]7;\u{07}")
        guard let screen = terminalContentSnapshot(region: .history(maximumScrollbackRows: 0), buffer: .normal) else { return }
        let last = screen.rows.lastIndex { !$0.text.trimmed.isEmpty } ?? 0
        feed(text: "\u{1b}[\(last + 1);1H")
    }

    override func processFailedToStart(_ source: LocalProcess, error: LocalProcessError) {
        super.processFailedToStart(source, error: error)
        session?.processDidExit(nil)
    }
}

final class LinkHint: NSView {
    private let label = NSTextField(labelWithString: "")
    private(set) var link = ""

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        layer?.backgroundColor = NSColor.panel.cgColor
        let glow = NSShadow()
        glow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        glow.shadowBlurRadius = 6
        glow.shadowOffset = NSSize(width: 0, height: -2)
        shadow = glow
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ link: String, command: Bool, at point: NSPoint, in area: NSRect, flipped: Bool) {
        self.link = link
        let accent: NSColor = command ? .blueAccent : .ink
        let text = NSMutableAttributedString(string: command ? "Click to open" : "⌘-click to open",
                                             attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: accent])
        text.append(NSAttributedString(string: "  " + link,
                                       attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondary]))
        label.attributedStringValue = text
        layer?.borderColor = (command ? NSColor.blueAccent : NSColor.line).cgColor
        let fit = label.fittingSize
        let size = NSSize(width: min(fit.width, max(80, min(420, area.width - 16) - 16)) + 16, height: fit.height + 8)
        label.frame = NSRect(x: 8, y: 4, width: size.width - 16, height: fit.height)
        let gap: CGFloat = 20
        let below = flipped ? point.y + gap : point.y - gap - size.height
        let above = flipped ? point.y - gap - size.height : point.y + gap
        let fitsBelow = flipped ? below + size.height <= area.maxY - 4 : below >= area.minY + 4
        let x = min(max(area.minX + 4, point.x - 12), area.maxX - size.width - 4)
        let y = min(max(area.minY + 4, fitsBelow ? below : above), area.maxY - size.height - 4)
        frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
        setAccessibilityLabel((command ? "Click to open " : "Command-click to open ") + link)
    }
}

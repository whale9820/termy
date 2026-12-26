import AppKit
import CryptoKit
import LocalAuthentication
import Security
import Network

struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var shellEscaped: String {
        String(flatMap { $0.isLetter || $0.isNumber || "/._-+,:@%".contains($0) ? [$0] : ["\\", $0] })
    }
}

struct Host: Codable, Equatable, Identifiable {
    var id = UUID()
    var address = ""
    var port = 22
    var user = "root"
    var label = ""
    var tags: [String] = []
    var icon = "debian"
    var key = ""
    var secret: UUID?

    var name: String { label.isEmpty ? address : label }
    var subtitle: String { (["ssh", user] + tags).joined(separator: ", ") }
    var endpoint: String { "\(user)@\(address):\(port)" }

    static func parseTags(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: ",").map(\.trimmed).filter {
            !$0.isEmpty && seen.insert($0.lowercased()).inserted
        }
    }

    static func quick(_ query: String) throws -> Host {
        let text = query.trimmed
        let target = text.hasPrefix("ssh ") ? String(text.dropFirst(4)).trimmed : text
        let parts = target.components(separatedBy: "@")
        guard parts.count <= 2 else { throw Issue("Enter a single SSH destination.") }
        var host = Host(address: parts.last ?? "")
        if parts.count == 2 { host.user = parts[0] }
        if host.address.hasPrefix("[") || host.address.filter({ $0 == ":" }).count > 1 {
            if host.address.hasPrefix("[") {
                let pair = host.address.dropFirst().split(separator: "]", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, pair[1].isEmpty || pair[1].first == ":" else { throw Issue("Use [IPv6]:port.") }
                host.address = String(pair[0])
                if !pair[1].isEmpty { host.port = Int(pair[1].dropFirst()) ?? 0 }
            }
            guard IPv6Address(host.address) != nil else { throw Issue("Enter a valid IPv6 address.") }
        } else if let colon = host.address.firstIndex(of: ":") {
            host.port = Int(host.address[host.address.index(after: colon)...]) ?? 0
            host.address = String(host.address[..<colon])
        }
        try host.validate()
        return host
    }

    func matches(_ query: String) -> Bool {
        let text = "\(name) \(endpoint) \(tags.joined(separator: " "))"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
    }

    func validate() throws {
        guard address.range(of: #"^[a-zA-Z0-9_:][a-zA-Z0-9_.:-]*\z"#, options: .regularExpression) != nil else {
            throw Issue("Enter a hostname or IP address without a username or port.")
        }
        guard user.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_.-]*\$?\z"#, options: .regularExpression) != nil else {
            throw Issue("Enter an SSH username.")
        }
        guard (1...65535).contains(port) else { throw Issue("Enter a port between 1 and 65535.") }
        if !key.isEmpty {
            var directory: ObjCBool = false
            guard key.hasPrefix("/"), !key.contains("%"), !key.contains("${"),
                  FileManager.default.fileExists(atPath: key, isDirectory: &directory), !directory.boolValue,
                  FileManager.default.isReadableFile(atPath: key) else {
                throw Issue("Choose a readable private key file.")
            }
        }
    }

    static let knownHosts = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".ssh/known_hosts")

    var keyName: String {
        port == 22 ? address.lowercased() : "[\(address.lowercased())]:\(port)"
    }

    func forgetKeys(in file: URL) throws {
        try validate()
        let original = try Data(contentsOf: file)
        let copy = file.deletingLastPathComponent().appending(path: UUID().uuidString)
        try original.write(to: copy, options: .withoutOverwriting)
        defer {
            try? FileManager.default.removeItem(at: copy)
            try? FileManager.default.removeItem(at: copy.appendingPathExtension("old"))
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        task.arguments = ["-R", keyName, "-f", copy.path]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        let updated = try Data(contentsOf: copy)
        let remaining = Set(updated.split(separator: 10))
        let removed = original.split(separator: 10).filter { !remaining.contains($0) }
        guard task.terminationStatus == 0, !removed.isEmpty, removed.allSatisfy({ line in
            let name = line.prefix { $0 != 32 && $0 != 9 }
            return name.starts(with: "|1|".utf8) || String(decoding: name, as: UTF8.self).lowercased() == keyName
        }), try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
            try Data(contentsOf: file) == original else {
            throw Issue("Couldn’t safely remove the saved keys. Review ~/.ssh/known_hosts manually.")
        }
        try updated.write(to: file, options: .atomic)
    }

    var arguments: [String] {
        var args = ["-F", "none", "-tt", "-p", String(port), "-l", user, "-o", "StrictHostKeyChecking=ask", "-o", "UseKeychain=no"]
        if !key.isEmpty {
            args += ["-i", key, "-o", "IdentitiesOnly=yes", "-o", "PreferredAuthentications=publickey"]
        } else if secret != nil {
            args += ["-o", "PreferredAuthentications=password", "-o", "NumberOfPasswordPrompts=1"]
        }
        return args + ["--", address]
    }

    func arguments(running command: String) -> [String] {
        ["-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=15"] + arguments.map { $0 == "-tt" ? "-T" : $0 } + [command]
    }
}

struct PasswordStore {
    static let local = PasswordStore(directory: URL.applicationSupportDirectory.appending(path: "Termy/Passwords"))
    let directory: URL

    private struct Record: Codable {
        let wrappedKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    private var context: LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    private func binding(_ id: UUID, _ endpoint: String) -> Data {
        Data("app.termy.ssh.v1:\(id.uuidString):\(endpoint)".utf8)
    }

    func save(_ password: Data, id: UUID, endpoint: String) throws {
        guard SecureEnclave.isAvailable,
              let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [], nil) else {
            throw Issue("Saving credentials requires a Mac with a Secure Enclave.")
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access, authenticationContext: context)
        var sender = try HPKE.Sender(recipientKey: key.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256,
                                     info: binding(id, endpoint))
        let record = Record(wrappedKey: key.dataRepresentation, encapsulatedKey: sender.encapsulatedKey,
                            ciphertext: try sender.seal(password))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(record).write(to: directory.appending(path: id.uuidString), options: .atomic)
    }

    func add(_ password: String, for host: Host) throws -> UUID {
        let id = UUID()
        try save(Data(password.utf8), id: id, endpoint: host.endpoint)
        return id
    }

    func rebind(_ id: UUID, from old: String, to new: String) throws -> UUID {
        let fresh = UUID()
        try save(try read(id, endpoint: old), id: fresh, endpoint: new)
        return fresh
    }

    func remove(_ id: UUID) throws {
        if unlink(directory.appending(path: id.uuidString).path) != 0 && errno != ENOENT {
            throw Issue("Could not remove the old encrypted credential.")
        }
    }

    func read(_ id: UUID, endpoint: String) throws -> Data {
        let url = directory.appending(path: id.uuidString)
        let bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            throw Issue("No encrypted credential on this Mac. Re-enter it and save again.")
        }
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        guard SecureEnclave.isAvailable else {
            throw Issue("Cannot reach the Secure Enclave to decrypt the saved credential. If this runs in a sandbox, run it outside.")
        }
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.wrappedKey,
                                                                     authenticationContext: context)
            var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: .P256_SHA256_AES_GCM_256,
                                               info: binding(id, endpoint), encapsulatedKey: record.encapsulatedKey)
            return try recipient.open(record.ciphertext)
        } catch let error as NSError where error.domain == "CryptoTokenKit" && error.code == -10 {
            throw Issue("macOS invalidated the key protecting this saved credential, so it cannot be recovered. Re-enter it and save again.")
        }
    }
}

struct Store {
    static var location: URL {
        if let path = ProcessInfo.processInfo.environment["TERMY_DATA_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path).appending(path: "hosts.json")
        }
        return URL.applicationSupportDirectory.appending(path: "Termy/hosts.json")
    }

    let file: URL
    private(set) var hosts: [Host]

    var orderKey: String { "hostOrder:\(file.path)" }

    var orderedHosts: [Host] {
        guard let order = UserDefaults.standard.stringArray(forKey: orderKey) else { return hosts }
        var rank: [UUID: Int] = [:]
        for (index, value) in order.enumerated() {
            if let id = UUID(uuidString: value) { rank[id] = index }
        }
        return hosts.sorted { rank[$0.id, default: .max] < rank[$1.id, default: .max] }
    }

    init(file: URL) throws {
        self.file = file
        if FileManager.default.fileExists(atPath: file.path) {
            hosts = try JSONDecoder().decode([Host].self, from: Data(contentsOf: file))
        } else {
            hosts = []
        }
    }

    mutating func update(_ host: Host, password: String = "", delete: Bool = false) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(file.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Issue("Cannot open the host list lock.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw Issue("Cannot lock the host list.") }
        let disk = try Store(file: file)
        guard hosts.first(where: { $0.id == host.id }) == disk.hosts.first(where: { $0.id == host.id }) else {
            throw Issue("Another window or command changed this host. Reopen its details and try again.")
        }
        hosts = disk.hosts
        let index = hosts.firstIndex { $0.id == host.id }
        let previous = index.flatMap { hosts[$0].secret }
        var next = hosts
        var saved = host
        if delete {
            guard let index else { return }
            next.remove(at: index)
            saved.secret = nil
        } else {
            try saved.validate()
            guard saved.secret == nil || saved.secret == previous else { throw Issue("Invalid password reference.") }
            if !saved.key.isEmpty {
                saved.secret = nil
            } else if !password.isEmpty {
                guard password.rangeOfCharacter(from: .controlCharacters) == nil else {
                    throw Issue("Passwords cannot contain control characters.")
                }
                saved.secret = try PasswordStore.local.add(password, for: saved)
            } else if let secret = saved.secret, let index, hosts[index].endpoint != saved.endpoint {
                saved.secret = try PasswordStore.local.rebind(secret, from: hosts[index].endpoint, to: saved.endpoint)
            }
            if let index { next[index] = saved } else { next.append(saved) }
        }
        do {
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
        } catch {
            if let id = saved.secret, id != previous { try? PasswordStore.local.remove(id) }
            throw error
        }
        hosts = next
        if let previous, previous != saved.secret { try PasswordStore.local.remove(previous) }
    }
}

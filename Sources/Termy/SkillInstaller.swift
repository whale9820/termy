import Foundation

enum SkillStatus: Equatable {
    case notInstalled
    case installed
    case outdated
}

struct SkillTarget: Equatable {
    let id: String
    let name: String
    let relativePath: String
    let rootPath: String

    var displayPath: String { "~/" + relativePath }

    func rootDirectory(in home: URL) -> URL {
        home.appending(path: rootPath, directoryHint: .isDirectory)
    }

    func skillsDirectory(in home: URL) -> URL {
        home.appending(path: relativePath, directoryHint: .isDirectory)
    }

    func skillDirectory(in home: URL) -> URL {
        skillsDirectory(in: home).appending(path: SkillInstaller.skillName, directoryHint: .isDirectory)
    }

    func skillFile(in home: URL) -> URL {
        skillDirectory(in: home).appending(path: "SKILL.md")
    }
}

struct SkillInstaller {
    static let skillName = "termy"
    static let targets: [SkillTarget] = [
        SkillTarget(id: "agents", name: "Agents (Shared)", relativePath: ".agents/skills", rootPath: ".agents"),
        SkillTarget(id: "claude", name: "Claude Code", relativePath: ".claude/skills", rootPath: ".claude"),
        SkillTarget(id: "codex", name: "Codex", relativePath: ".codex/skills", rootPath: ".codex"),
        SkillTarget(id: "cursor", name: "Cursor", relativePath: ".cursor/skills", rootPath: ".cursor"),
        SkillTarget(id: "antigravity", name: "Antigravity", relativePath: ".gemini/config/skills", rootPath: ".gemini/config"),
        SkillTarget(id: "gemini", name: "Gemini CLI", relativePath: ".gemini/skills", rootPath: ".gemini"),
        SkillTarget(id: "opencode", name: "OpenCode", relativePath: ".config/opencode/skills", rootPath: ".config/opencode"),
        SkillTarget(id: "copilot", name: "GitHub Copilot", relativePath: ".copilot/skills", rootPath: ".copilot"),
        SkillTarget(id: "windsurf", name: "Windsurf", relativePath: ".codeium/windsurf/skills", rootPath: ".codeium/windsurf")
    ]

    static var bundledContent: Data? {
        guard let url = Bundle.main.url(forResource: "TermySkill", withExtension: "md") else { return nil }
        return try? Data(contentsOf: url)
    }

    let home: URL
    let targets: [SkillTarget]
    let content: Data?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         targets: [SkillTarget] = SkillInstaller.targets,
         content: Data? = SkillInstaller.bundledContent) {
        self.home = home
        self.targets = targets
        self.content = content
    }

    func isDetected(_ target: SkillTarget) -> Bool {
        FileManager.default.fileExists(atPath: target.rootDirectory(in: home).path)
    }

    func status(for target: SkillTarget) -> SkillStatus {
        let fm = FileManager.default
        let dir = target.skillDirectory(in: home)
        let file = target.skillFile(in: home)
        if let data = try? Data(contentsOf: file) {
            return data == content ? .installed : .outdated
        }
        if isSymlink(dir, fm) || isSymlink(file, fm) {
            return .outdated
        }
        return .notInstalled
    }

    func install(to target: SkillTarget) throws {
        guard let content, !content.isEmpty else {
            throw Issue("Bundled Termy skill could not be loaded.")
        }
        let fm = FileManager.default
        let skillsDir = target.skillsDirectory(in: home)
        let dir = target.skillDirectory(in: home)
        let file = target.skillFile(in: home)
        try fm.createDirectory(at: skillsDir, withIntermediateDirectories: true)
        if isSymlink(dir, fm) {
            try fm.removeItem(at: dir)
        } else if fm.fileExists(atPath: dir.path) {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: dir.path, isDirectory: &isDir)
            if !isDir.boolValue {
                throw Issue("Cannot install in \(target.displayPath)/\(Self.skillName) because a file exists there.")
            }
        }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        if isSymlink(file, fm) {
            try fm.removeItem(at: file)
        }
        try content.write(to: file, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    }

    func uninstall(from target: SkillTarget) throws {
        let fm = FileManager.default
        let dir = target.skillDirectory(in: home)
        let file = target.skillFile(in: home)
        if isSymlink(dir, fm) {
            try fm.removeItem(at: dir)
            return
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return }
        if fm.fileExists(atPath: file.path) || isSymlink(file, fm) {
            try fm.removeItem(at: file)
        }
        let remaining = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let meaningful = remaining.filter { $0 != ".DS_Store" }
        if meaningful.isEmpty {
            try fm.removeItem(at: dir)
        }
    }

    @discardableResult
    func installAll() throws -> Int {
        var count = 0
        var failures: [String] = []
        for target in targets {
            do {
                if status(for: target) != .installed {
                    try install(to: target)
                    count += 1
                }
            } catch {
                failures.append("\(target.name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            throw Issue(failures.joined(separator: "; "))
        }
        return count
    }

    @discardableResult
    func uninstallAll() throws -> Int {
        var count = 0
        var failures: [String] = []
        for target in targets {
            do {
                if status(for: target) != .notInstalled {
                    try uninstall(from: target)
                    count += 1
                }
            } catch {
                failures.append("\(target.name): \(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            throw Issue(failures.joined(separator: "; "))
        }
        return count
    }

    private func isSymlink(_ url: URL, _ fm: FileManager) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }
}

import Foundation

actor EffortCatalog {
    typealias Index = [String: [String]]
    private struct Cache: Codable {
        let levels: Index
        let seen: Set<String>
    }

    static let shared = EffortCatalog(file: URL.cachesDirectory.appending(path: "Termy/ModelEfforts.json"))
    private static let interval: TimeInterval = 4 * 3600
    private let file: URL
    private var seen = Set<String>()
    private var nextRefresh = Date.distantPast
    private var pending: Task<Index, Never>?
    private(set) var current: Index = [:]

    init(file: URL) {
        self.file = file
        if let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           let data = try? Data(contentsOf: file), data.count < 2_000_000 {
            let decoder = JSONDecoder()
            if let cache = try? decoder.decode(Cache.self, from: data), !cache.levels.isEmpty {
                current = cache.levels
                seen = cache.seen
                nextRefresh = min(date, Date()).addingTimeInterval(Self.interval)
            } else if let legacy = try? decoder.decode(Index.self, from: data) {
                current = legacy
            }
        }
    }

    func refresh(for models: [ChatModel]) async -> Index {
        let previousCount = seen.count
        seen.formUnion(models.lazy.map(\.id))
        if let pending { return await pending.value }
        guard seen.count != previousCount || nextRefresh <= Date() else { return current }
        let task = Task { () -> Index in
            defer { pending = nil }
            let client = ChatSettings.makeClient()
            defer { client.invalidateAndCancel() }
            let request = URLRequest(url: URL(string: "https://models.dev/api.json")!, timeoutInterval: 5)
            guard let (data, response) = try? await client.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let levels = Self.parse(data) else {
                nextRefresh = Date().addingTimeInterval(60)
                return current
            }
            current = levels
            nextRefresh = Date().addingTimeInterval(Self.interval)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(Cache(levels: levels, seen: seen)).write(to: file, options: .atomic)
            return levels
        }
        pending = task
        return await task.value
    }

    static func parse(_ data: Data) -> Index? {
        struct Provider: Decodable {
            struct Model: Decodable {
                struct Option: Decodable {
                    let type: String
                    let values: [String]?
                }
                let canonical_model_id: String?
                let reasoning_options: [Option]?
            }
            let models: [String: Model]?
        }
        guard data.count <= 16_000_000,
              let providers = try? JSONDecoder().decode([String: Provider].self, from: data) else { return nil }
        var matches: [String: (rank: Int, levels: [String]?)] = [:]
        for (provider, entry) in providers {
            for (id, model) in entry.models ?? [:] {
                guard let values = model.reasoning_options?.first(where: { $0.type == "effort" })?.values,
                      !values.isEmpty, values.allSatisfy(ChatModel.levels.contains) else { continue }
                if ChatModel.baseID(id) != nil { continue }
                let canonical = model.canonical_model_id ?? id
                let rank = canonical.hasPrefix(provider + "/") ? 2 : model.canonical_model_id == nil && !id.contains("/") ? 1 : 0
                for name in Set([id, canonical]) {
                    guard let slug = ChatModel.slug(name), slug.utf8.count <= 256 else { continue }
                    for key in Set([slug, ChatModel.undated(slug)]) {
                        if let existing = matches[key], existing.rank >= rank {
                            if existing.rank == rank && existing.levels != values { matches[key] = (rank, nil) }
                        } else { matches[key] = (rank, values) }
                    }
                }
            }
        }
        let index = matches.compactMapValues { $0.levels }
        return index.isEmpty ? nil : index
    }
}

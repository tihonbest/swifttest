import Foundation
import CryptoKit

actor RecordingExchange {
    static let shared = RecordingExchange()
    private let fm = FileManager.default
    private let extensions = ["wav", "txt", "json"]

    private struct Version: Codable, Equatable {
        var files: [String: String]
    }

    private func digest(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        let stream = try FileHandle(forReadingFrom: url)
        defer { try? stream.close() }
        var hash = SHA256()
        while let data = try stream.read(upToCount: 512 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func local(_ id: String, _ ext: String) -> URL {
        switch ext {
        case "wav": return Store.wav(id)
        case "txt": return Store.txt(id)
        default: return Store.json(id)
        }
    }

    private func snapshot(_ id: String) throws -> Version {
        var result = Version(files: [:])
        for ext in extensions {
            let file = local(id, ext)
            if fm.fileExists(atPath: file.path) { result.files[ext] = try digest(file) }
        }
        return result
    }

    private func valid(_ id: String) -> Bool {
        id.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}(-[A-Fa-f0-9]{12})?$"#, options: .regularExpression) != nil
    }

    private func install(_ version: Version, id: String, from folder: URL, replacing original: Version) throws {
        let staging = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        guard version.files["wav"] != nil || version.files["txt"] != nil else { throw CocoaError(.fileReadCorruptFile) }
        for (ext, hash) in version.files {
            guard extensions.contains(ext), hash.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let source = folder.appendingPathComponent(hash + "." + ext)
            let temp = staging.appendingPathComponent(ext)
            if (try? source.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) == true {
                try fm.startDownloadingUbiquitousItem(at: source)
            }
            guard try digest(source) == hash else { throw CocoaError(.fileReadCorruptFile) }
            try fm.copyItem(at: source, to: temp)
            if ext == "json" { _ = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: temp)) }
        }
        guard try snapshot(id) == original else { throw CocoaError(.fileWriteFileExists) }
        var changed: [String] = []
        do {
            for ext in extensions where version.files[ext] != nil && version.files[ext] != original.files[ext] {
                let target = local(id, ext)
                let temp = staging.appendingPathComponent(ext)
                if original.files[ext] != nil {
                    try fm.copyItem(at: target, to: staging.appendingPathComponent("old-" + ext))
                    _ = try fm.replaceItemAt(target, withItemAt: temp)
                } else { try fm.moveItem(at: temp, to: target) }
                changed.append(ext)
            }
        } catch {
            for ext in changed {
                let target = local(id, ext)
                if original.files[ext] == nil { try? fm.removeItem(at: target) }
                else { _ = try? fm.replaceItemAt(target, withItemAt: staging.appendingPathComponent("old-" + ext)) }
            }
            throw error
        }
    }

    func run(_ bookmark: Data, ids: [String]) throws -> String {
        var stale = false
        let root = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
        guard root.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        defer { root.stopAccessingSecurityScopedResource() }
        let folder = root.appendingPathComponent("RecorderSync-v1", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var error: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: .forMerging, error: &error) { url in
            result = Result { try exchange(url, ids: ids) }
        }
        if let error { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private func exchange(_ folder: URL, ids: [String]) throws -> String {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let index = folder.appendingPathComponent("index.json")
        let indexExists = fm.fileExists(atPath: index.path)
        if NSFileVersion.unresolvedConflictVersionsOfItem(at: index)?.isEmpty == false {
            throw CocoaError(.fileWriteFileExists)
        }
        if !indexExists, !(try fm.contentsOfDirectory(atPath: folder.path)).isEmpty {
            try? fm.startDownloadingUbiquitousItem(at: index)
            throw CocoaError(.fileReadUnknown)
        }
        var cloud = indexExists ? try decoder.decode([String: Version].self, from: Data(contentsOf: index)) : [:]
        let defaults = UserDefaults.standard
        let key = "exchange.baseline." + folder.path
        var base = try defaults.data(forKey: key).map { try decoder.decode([String: Version].self, from: $0) } ?? [:]
        var sent = 0, received = 0, conflicts = 0
        if !indexExists { try encoder.encode(cloud).write(to: index, options: .atomic) }
        for id in Set(ids).union(cloud.keys).sorted() where valid(id) {
            let here = try snapshot(id)
            let there = cloud[id]
            let previous = base[id]
            let exists = here.files["wav"] != nil || here.files["txt"] != nil
            if !exists && previous != nil { continue }
            if let there, here != there, there != previous {
                if !exists || (here == previous && Set(here.files.keys).isSubset(of: there.files.keys)) {
                    try install(there, id: id, from: folder, replacing: here)
                    base[id] = there
                    received += 1
                    continue
                }
                let suffix = String(UUID().uuidString.suffix(12))
                let copyID = String(id.prefix(19)) + "-" + suffix
                let existing = try snapshot(copyID)
                if existing != there {
                    guard existing.files.isEmpty else { throw CocoaError(.fileWriteFileExists) }
                    try install(there, id: copyID, from: folder, replacing: existing)
                }
                cloud[copyID] = there
                base[copyID] = there
                conflicts += 1
            }
            if exists && here != there {
                if let there, there == previous, !Set(there.files.keys).isSubset(of: here.files.keys) {
                    // A local removal must not erase another device’s audio or transcript.
                    continue
                }
                for (ext, hash) in here.files {
                    let dest = folder.appendingPathComponent(hash + "." + ext)
                    if !fm.fileExists(atPath: dest.path) {
                        let tmp = folder.appendingPathComponent(UUID().uuidString)
                        defer { try? fm.removeItem(at: tmp) }
                        try fm.copyItem(at: local(id, ext), to: tmp)
                        guard try digest(tmp) == hash else { throw CocoaError(.fileReadCorruptFile) }
                        try fm.moveItem(at: tmp, to: dest)
                    }
                }
                cloud[id] = here
                try encoder.encode(cloud).write(to: index, options: .atomic)
                sent += 1
            }
            if exists { base[id] = here }
        }
        defaults.set(try encoder.encode(base), forKey: key)
        return "Отправлено \(sent), получено \(received), конфликтов \(conflicts)"
    }
}

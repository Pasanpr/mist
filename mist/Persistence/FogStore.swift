import Foundation
import os

/// Saves fog chunks as one small binary file each, in Application Support/Fog.
///
/// Files rather than SwiftData rows: a chunk is an opaque blob that is always read and written
/// whole, writes must keep working in the background while the phone is locked, and an actor
/// owning plain files avoids SwiftData's main-actor/model-context friction. CloudKit sync, when it
/// comes, can upload chunk files as assets.
actor FogStore {
    let directory: URL
    private var cache: [ChunkID: FogChunk] = [:]
    private var storedIDs: Set<ChunkID>
    private let log = Logger(subsystem: "mist", category: "FogStore")

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        storedIDs = Set(names.compactMap(FogStore.chunkID(fromFileName:)))
    }

    static func defaultDirectory() throws -> URL {
        try FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Fog", isDirectory: true)
    }

    // MARK: Reading

    var chunkCount: Int { storedIDs.count }

    var allChunkIDs: [ChunkID] { storedIDs.sorted() }

    func chunk(_ id: ChunkID) -> FogChunk? {
        if let cached = cache[id] { return cached }
        guard storedIDs.contains(id) else { return nil }
        let url = fileURL(for: id)
        do {
            let chunk = try FogChunk(id: id, data: Data(contentsOf: url))
            cache[id] = chunk
            return chunk
        } catch {
            // Don't let one bad file block tracking forever: set it aside and start that chunk fresh.
            log.error("Unreadable chunk \(id.description, privacy: .public): \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("corrupt"))
            storedIDs.remove(id)
            return nil
        }
    }

    func chunks(_ ids: some Sequence<ChunkID>) -> [FogChunk] {
        ids.compactMap { chunk($0) }
    }

    /// Stored chunks within a chunk-coordinate range (for rendering one map tile).
    func chunks(x: ClosedRange<UInt32>, y: ClosedRange<UInt32>) -> [FogChunk] {
        let ids = storedIDs.filter { x.contains($0.x) && y.contains($0.y) }
        return chunks(ids)
    }

    /// Total revealed cells. Loads every chunk, so it's for debugging and stats, not per-frame use.
    func cellCount() -> Int {
        storedIDs.reduce(0) { $0 + (chunk($1)?.cells.count ?? 0) }
    }

    // MARK: Writing

    /// Reveals the segments and saves every chunk they changed. Returns the number of cells touched.
    @discardableResult
    func reveal(_ segments: [TrackSegment], using engine: RevealEngine) throws -> Int {
        var map = FogMap()
        var touchedCount = 0
        for segment in segments {
            let touched = engine.cells(for: segment)
            for id in Set(touched.keys.map(\.chunk)) where map.chunks[id] == nil {
                if let stored = chunk(id) { map.insert(stored) }
            }
            engine.record(touched, from: segment, into: &map)
            touchedCount += touched.count
        }
        for chunk in map.takeDirtyChunks() {
            try write(chunk)
        }
        return touchedCount
    }

    func deleteAll() throws {
        for id in storedIDs {
            try? FileManager.default.removeItem(at: fileURL(for: id))
        }
        storedIDs.removeAll()
        cache.removeAll()
    }

    private func write(_ chunk: FogChunk) throws {
        // Readable after first unlock, so background tracking can save while the phone is locked.
        try chunk.encoded().write(
            to: fileURL(for: chunk.id),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        cache[chunk.id] = chunk
        storedIDs.insert(chunk.id)
    }

    // MARK: File names

    private func fileURL(for id: ChunkID) -> URL {
        directory.appendingPathComponent(FogStore.fileName(for: id))
    }

    static func fileName(for id: ChunkID) -> String {
        "\(id.x)_\(id.y).chunk"
    }

    static func chunkID(fromFileName name: String) -> ChunkID? {
        guard name.hasSuffix(".chunk") else { return nil }
        let parts = name.dropLast(".chunk".count).split(separator: "_")
        guard parts.count == 2, let x = UInt32(parts[0]), let y = UInt32(parts[1]) else { return nil }
        return ChunkID(x: x, y: y)
    }
}

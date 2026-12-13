import Foundation

/// An in-memory set of chunks, tracking which ones changed since they were last saved.
///
/// `FogStore` loads chunks into a map, applies changes, and saves the dirty ones.
nonisolated struct FogMap: Sendable {
    private(set) var chunks: [ChunkID: FogChunk] = [:]
    private(set) var dirtyChunks: Set<ChunkID> = []

    init(chunks: [FogChunk] = []) {
        for chunk in chunks { self.chunks[chunk.id] = chunk }
    }

    /// Adds a chunk loaded from storage. Doesn't mark it dirty.
    mutating func insert(_ chunk: FogChunk) {
        chunks[chunk.id] = chunk
    }

    subscript(cell: CellID) -> CellState? {
        chunks[cell.chunk]?[cell]
    }

    mutating func update(_ cell: CellID, _ body: (inout CellState) -> Void) {
        let id = cell.chunk
        chunks[id, default: FogChunk(id: id)].update(cell, body)
        dirtyChunks.insert(id)
    }

    /// Returns the changed chunks and marks them clean.
    mutating func takeDirtyChunks() -> [FogChunk] {
        defer { dirtyChunks.removeAll() }
        return dirtyChunks.sorted().compactMap { chunks[$0] }
    }

    var cellCount: Int {
        chunks.values.reduce(0) { $0 + $1.cells.count }
    }
}

import Foundation

/// The touched cells of one chunk, stored sparsely.
nonisolated struct FogChunk: Equatable, Sendable {
    let id: ChunkID
    /// Cell states keyed by `CellID.indexInChunk`.
    private(set) var cells: [UInt16: CellState]

    init(id: ChunkID, cells: [UInt16: CellState] = [:]) {
        self.id = id
        self.cells = cells
    }

    var isEmpty: Bool { cells.isEmpty }

    subscript(cell: CellID) -> CellState? {
        precondition(cell.chunk == id, "\(cell) is not in \(id)")
        return cells[cell.indexInChunk]
    }

    mutating func update(_ cell: CellID, _ body: (inout CellState) -> Void) {
        precondition(cell.chunk == id, "\(cell) is not in \(id)")
        body(&cells[cell.indexInChunk, default: CellState()])
    }

    /// All stored cells with their IDs, in index order.
    var storedCells: [(CellID, CellState)] {
        cells.keys.sorted().map { (id.cell(atIndex: $0), cells[$0]!) }
    }
}

// MARK: - Binary encoding

nonisolated extension FogChunk {
    nonisolated enum DecodingError: Error, Equatable {
        case truncated
        case unsupportedVersion(UInt8)
        case invalidCellIndex(UInt16)
        case duplicateCellIndex(UInt16)
        case trailingBytes
    }

    /// Format version 1, little-endian:
    /// `version: u8, count: u16`, then per cell (sorted by index):
    /// `index: u16, firstVisitDay: u16, lastVisitDay: 4 × u16, lastSeenMinute: u32, visitCount: u16, trust: u8`.
    static let formatVersion: UInt8 = 1
    static let bytesPerCell = 19

    func encoded() -> Data {
        var writer = BinaryWriter(capacity: 3 + cells.count * FogChunk.bytesPerCell)
        writer.write(FogChunk.formatVersion)
        writer.write(UInt16(cells.count))
        for index in cells.keys.sorted() {
            let state = cells[index]!
            writer.write(index)
            writer.write(state.firstVisitDay)
            for tier in 0..<4 { writer.write(state.lastVisitDay[tier]) }
            writer.write(state.lastSeenMinute)
            writer.write(state.visitCount)
            writer.write(state.trust)
        }
        return writer.data
    }

    init(id: ChunkID, data: Data) throws(DecodingError) {
        var reader = BinaryReader(data: data)
        let version = try reader.read(UInt8.self)
        guard version == FogChunk.formatVersion else { throw .unsupportedVersion(version) }
        let count = try reader.read(UInt16.self)
        var cells: [UInt16: CellState] = [:]
        cells.reserveCapacity(Int(count))
        for _ in 0..<count {
            let index = try reader.read(UInt16.self)
            guard Int(index) < ChunkID.cellCount else { throw .invalidCellIndex(index) }
            guard cells[index] == nil else { throw .duplicateCellIndex(index) }
            var state = CellState()
            state.firstVisitDay = try reader.read(UInt16.self)
            for tier in 0..<4 { state.lastVisitDay[tier] = try reader.read(UInt16.self) }
            state.lastSeenMinute = try reader.read(UInt32.self)
            state.visitCount = try reader.read(UInt16.self)
            state.trust = try reader.read(UInt8.self)
            cells[index] = state
        }
        guard reader.isAtEnd else { throw .trailingBytes }
        self.init(id: id, cells: cells)
    }
}

nonisolated private struct BinaryWriter {
    private(set) var data: Data

    init(capacity: Int) {
        data = Data(capacity: capacity)
    }

    mutating func write<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
}

nonisolated private struct BinaryReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(data: Data) {
        bytes = Array(data)
    }

    var isAtEnd: Bool { offset == bytes.count }

    mutating func read<T: FixedWidthInteger>(_: T.Type) throws(FogChunk.DecodingError) -> T {
        let size = MemoryLayout<T>.size
        guard offset + size <= bytes.count else { throw .truncated }
        var value: T = 0
        for i in 0..<size {
            value |= T(truncatingIfNeeded: bytes[offset + i]) << (8 * i)
        }
        offset += size
        return value
    }
}

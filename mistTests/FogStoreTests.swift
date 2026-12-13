import Foundation
import Testing
@testable import mist

struct FogStoreTests {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("FogStoreTests-\(UUID().uuidString)", isDirectory: true)
    let engine = RevealEngine()
    let noon = utc("2026-06-01T12:00:00Z")

    func walk(at time: Date) -> TrackSegment {
        let points = Places.cnTower.samples(to: Places.cnTower.offset(east: 3_000), every: 50)
            .enumerated()
            .map { TrackPoint(coordinate: $1, timestamp: time + Double($0) * 30) }
        return TrackSegment(tier: .foot, points: points)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func revealedCellsSurviveARelaunch() async throws {
        defer { cleanUp() }
        let store = try FogStore(directory: directory)
        let touched = try await store.reveal([walk(at: noon)], using: engine)
        #expect(touched > 300)
        // 3 km east crosses at least one chunk boundary (chunks are ~1.8 km wide here).
        #expect(await store.chunkCount >= 2)

        let reopened = try FogStore(directory: directory)
        let original = await store.chunkCount
        #expect(await reopened.chunkCount == original)
        #expect(await reopened.cellCount() == touched)

        let cell = CellID(Places.cnTower.offset(east: 1_000))
        let state = try #require(await reopened.chunk(cell.chunk)?[cell])
        #expect(state.visitCount == 1)
        #expect(state.lastVisitDay(for: .foot) == FogCalendar.day(for: noon))
    }

    @Test func laterVisitsUpdateStoredCells() async throws {
        defer { cleanUp() }
        let store = try FogStore(directory: directory)
        try await store.reveal([walk(at: noon)], using: engine)
        try await store.reveal([walk(at: noon + 86_400)], using: engine)

        let cell = CellID(Places.cnTower.offset(east: 1_000))
        let reopened = try FogStore(directory: directory)
        let state = try #require(await reopened.chunk(cell.chunk)?[cell])
        #expect(state.visitCount == 2)
        #expect(state.lastVisitDay(for: .foot) == FogCalendar.day(for: noon + 86_400))
    }

    @Test func corruptChunksAreSetAsideAndRebuilt() async throws {
        defer { cleanUp() }
        let store = try FogStore(directory: directory)
        try await store.reveal([walk(at: noon)], using: engine)
        let id = CellID(Places.cnTower).chunk
        let file = directory.appendingPathComponent(FogStore.fileName(for: id))
        try Data([1, 2, 3]).write(to: file)

        let reopened = try FogStore(directory: directory)
        #expect(await reopened.chunk(id) == nil)
        #expect(FileManager.default.fileExists(atPath: file.appendingPathExtension("corrupt").path))

        try await reopened.reveal([walk(at: noon + 86_400)], using: engine)
        #expect(await reopened.chunk(id)?[CellID(Places.cnTower)]?.visitCount == 1)
    }

    @Test func eraseRemovesEverything() async throws {
        defer { cleanUp() }
        let store = try FogStore(directory: directory)
        try await store.reveal([walk(at: noon)], using: engine)
        try await store.deleteAll()
        #expect(await store.chunkCount == 0)
        #expect(await (try FogStore(directory: directory)).chunkCount == 0)
    }

    @Test func fileNamesRoundTrip() {
        let id = CellID(Places.sydneyOperaHouse).chunk
        #expect(FogStore.chunkID(fromFileName: FogStore.fileName(for: id)) == id)
        #expect(FogStore.chunkID(fromFileName: ".DS_Store") == nil)
        #expect(FogStore.chunkID(fromFileName: "1_2.chunk.corrupt") == nil)
        #expect(FogStore.chunkID(fromFileName: "a_b.chunk") == nil)
    }
}

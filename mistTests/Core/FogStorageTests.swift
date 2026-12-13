import Foundation
import Testing
@testable import mist

struct FogCalendarTests {
    @Test func dayNumbersStartAtOneOnTheEpoch() {
        let epoch = FogCalendar.epoch
        #expect(FogCalendar.day(for: epoch) == 1)
        #expect(FogCalendar.day(for: epoch + 86_399) == 1)
        #expect(FogCalendar.day(for: epoch + 86_400) == 2)
        #expect(FogCalendar.day(for: epoch - 1_000_000) == 1)
        #expect(FogCalendar.minute(for: epoch) == 1)
        #expect(FogCalendar.minute(for: epoch + 60) == 2)
    }

    @Test func dayRoundTripsToDate() {
        let day = FogCalendar.day(for: utc("2026-12-13T15:30:00Z"))
        #expect(FogCalendar.date(forDay: day) == utc("2026-12-13T00:00:00Z"))
    }
}

struct CellStateTests {
    let debounce: TimeInterval = 3 * 3600
    let noon = utc("2026-06-01T12:00:00Z")

    @Test func firstVisitRecordsEverything() {
        var state = CellState()
        #expect(!state.hasBeenVisited)
        state.recordVisit(tier: .foot, at: noon, trust: Trust.full, debounce: debounce)

        let day = FogCalendar.day(for: noon)
        #expect(state.visitCount == 1)
        #expect(state.firstVisitDay == day)
        #expect(state.lastVisitDay(for: .foot) == day)
        #expect(state.lastVisitDay(for: .transit) == 0)
        #expect(state.lastSeenMinute == FogCalendar.minute(for: noon))
    }

    @Test func touchesWithinTheDebounceAreOneVisit() {
        var state = CellState()
        state.recordVisit(tier: .foot, at: noon, trust: Trust.full, debounce: debounce)
        state.recordVisit(tier: .foot, at: noon + 3600, trust: Trust.full, debounce: debounce)
        state.recordVisit(tier: .foot, at: noon + 2 * 3600, trust: Trust.full, debounce: debounce)
        #expect(state.visitCount == 1)

        state.recordVisit(tier: .foot, at: noon + 5 * 3600 + 60, trust: Trust.full, debounce: debounce)
        #expect(state.visitCount == 2)
    }

    @Test func olderTouchesUpdateDaysButNotVisits() {
        var state = CellState()
        state.recordVisit(tier: .foot, at: noon, trust: Trust.full, debounce: debounce)
        let lastYear = noon - 365 * 86_400
        state.recordVisit(tier: .transit, at: lastYear, trust: Trust.full, debounce: debounce)

        #expect(state.visitCount == 1)
        #expect(state.firstVisitDay == FogCalendar.day(for: lastYear))
        #expect(state.lastVisitDay(for: .transit) == FogCalendar.day(for: lastYear))
        #expect(state.lastVisitDay(for: .foot) == FogCalendar.day(for: noon))
    }

    @Test func trustKeepsTheLowestValue() {
        var state = CellState()
        state.recordVisit(tier: .foot, at: noon, trust: Trust.low, debounce: debounce)
        state.recordVisit(tier: .foot, at: noon + 86_400, trust: Trust.full, debounce: debounce)
        #expect(state.trust == Trust.low)
    }
}

struct FogChunkTests {
    let chunkID = CellID(Places.cnTower).chunk

    func sampleChunk() -> FogChunk {
        var chunk = FogChunk(id: chunkID)
        for (offset, index) in [0, 1, 777, 4095].enumerated() {
            chunk.update(chunkID.cell(atIndex: UInt16(index))) { state in
                state.firstVisitDay = UInt16(9_000 + offset)
                state.lastVisitDay = SIMD4(UInt16(offset), 9_500, 0, 65_535)
                state.lastSeenMinute = 4_000_000_000 + UInt32(offset)
                state.visitCount = UInt16(offset * 100)
                state.trust = UInt8(offset * 50)
            }
        }
        return chunk
    }

    @Test func encodingRoundTrips() throws {
        let chunk = sampleChunk()
        let data = chunk.encoded()
        #expect(data.count == 3 + 4 * FogChunk.bytesPerCell)
        #expect(try FogChunk(id: chunkID, data: data) == chunk)
    }

    @Test func emptyChunkRoundTrips() throws {
        let empty = FogChunk(id: chunkID)
        #expect(try FogChunk(id: chunkID, data: empty.encoded()) == empty)
    }

    @Test func encodingIsDeterministic() {
        #expect(sampleChunk().encoded() == sampleChunk().encoded())
    }

    @Test func corruptDataIsRejected() {
        let data = sampleChunk().encoded()

        #expect(throws: FogChunk.DecodingError.truncated) {
            try FogChunk(id: chunkID, data: data.dropLast())
        }
        #expect(throws: FogChunk.DecodingError.trailingBytes) {
            try FogChunk(id: chunkID, data: data + [0])
        }

        var badVersion = data
        badVersion[0] = 99
        #expect(throws: FogChunk.DecodingError.unsupportedVersion(99)) {
            try FogChunk(id: chunkID, data: badVersion)
        }

        var badIndex = data
        badIndex[3] = 0xFF
        badIndex[4] = 0xFF
        #expect(throws: FogChunk.DecodingError.invalidCellIndex(0xFFFF)) {
            try FogChunk(id: chunkID, data: badIndex)
        }

        var duplicate = data
        let secondRecord = 3 + FogChunk.bytesPerCell
        duplicate[secondRecord] = data[3]
        duplicate[secondRecord + 1] = data[4]
        #expect(throws: FogChunk.DecodingError.duplicateCellIndex(0)) {
            try FogChunk(id: chunkID, data: duplicate)
        }
    }

    @Test func fogMapTracksDirtyChunks() {
        var map = FogMap()
        let here = CellID(Places.cnTower)
        let there = CellID(Places.empireState)
        map.update(here) { $0.visitCount = 1 }
        map.update(there) { $0.visitCount = 2 }

        #expect(map[here]?.visitCount == 1)
        #expect(map.cellCount == 2)
        #expect(map.dirtyChunks == [here.chunk, there.chunk])

        let dirty = map.takeDirtyChunks()
        #expect(Set(dirty.map(\.id)) == [here.chunk, there.chunk])
        #expect(map.dirtyChunks.isEmpty)
        #expect(map[there]?.visitCount == 2)
    }
}

import Testing
@testable import StorageCore

@Suite struct MapLensTests {
    /// The 2 TB external on the reference Mac: GPT header gap, a 16.8 MB
    /// Microsoft Reserved partition and an APFS partition filling the rest.
    let twoTerabyte: [MapLens.Extent] = [
        .init(bytes: 17_408, magnifiable: false),
        .init(bytes: 16_777_216),
        .init(bytes: 2_000_381_222_912),
        .init(bytes: 1_000_000, magnifiable: false),
    ]

    /// The 500 GB internal drive: 524 MB ISC, 494 GB APFS, 5.4 GB Recovery.
    let internalDrive: [MapLens.Extent] = [
        .init(bytes: 24_576, magnifiable: false),
        .init(bytes: 524_288_000),
        .init(bytes: 494_384_795_648),
        .init(bytes: 5_368_664_064),
    ]

    let lens = MapLens()

    private func sum(_ widths: [Double]) -> Double { widths.reduce(0, +) }

    @Test func restingWidthsAreProportionalWithAFloorForSlivers() {
        let widths = lens.resting(internalDrive, width: 700)
        #expect(abs(sum(widths) - 700) < 1e-6)
        #expect(widths[0] < 0.1)
        #expect(widths[1] == lens.floor)
        // The Recovery partition is about 1% of the drive.
        #expect(abs(widths[3] - 7.5) < 0.2)
        #expect(widths[2] > 680)
    }

    @Test func restingWidthsSurviveEmptyAndDegenerateInput() {
        #expect(lens.resting([], width: 400).isEmpty)
        #expect(lens.resting(twoTerabyte, width: 0) == [0, 0, 0, 0])
        let zeros = lens.resting([.init(bytes: 0), .init(bytes: 0)], width: 10)
        #expect(zeros == [5, 5])
        // More slivers than the floor allows share the width.
        let crowded = lens.resting(Array(repeating: .init(bytes: 1), count: 10) + [.init(bytes: 1_000_000)], width: 20)
        #expect(abs(sum(crowded) - 20) < 1e-6)
        #expect(crowded.allSatisfy { $0 >= 0 })
    }

    @Test func theLoupeOpensASliverNearTheFocus() {
        let rest = lens.resting(twoTerabyte, width: 700)
        let open = lens.widths(twoTerabyte, width: 700, focus: 10, strength: 1)
        #expect(abs(sum(open) - 700) < 1e-6)
        #expect(open[1] == lens.opened)
        // Alignment filler never grows; it may give up its sliver of room.
        #expect(open[0] <= rest[0])
        #expect(open[2] < rest[2])
        // The 16.8 MB partition is drawn thousands of times larger than its share.
        let share = Double(twoTerabyte[1].bytes) / twoTerabyte.reduce(0) { $0 + Double($1.bytes) } * 700
        #expect(open[1] / share > 4_000)
    }

    @Test func theLoupeRestsWhenFarAwayOrOff() {
        let rest = lens.resting(internalDrive, width: 700)
        #expect(lens.widths(internalDrive, width: 700, focus: 350, strength: 1) == rest)
        #expect(lens.widths(internalDrive, width: 700, focus: 0, strength: 0) == rest)
        #expect(lens.widths(internalDrive, width: 700, focus: nil, strength: 1) == rest)
    }

    @Test func magnificationFallsOffSmoothlyAndKeepsTheOrder() {
        var previous = Double.infinity
        for focus in stride(from: 0.0, through: 200, by: 4) {
            let widths = lens.widths(internalDrive, width: 700, focus: focus, strength: 1)
            #expect(abs(sum(widths) - 700) < 1e-6)
            #expect(widths.allSatisfy { $0 >= 0 })
            #expect(widths[1] <= previous + 1e-9)
            previous = widths[1]
        }
        #expect(previous == lens.floor)
    }

    @Test func crowdedSliversShareTheAvailableRoom() {
        let crowded: [MapLens.Extent] = Array(repeating: .init(bytes: 1_000_000), count: 8) + [.init(bytes: 50_000_000)]
        let widths = lens.widths(crowded, width: 300, focus: 20, strength: 1)
        #expect(abs(sum(widths) - 300) < 1e-6)
        #expect(widths.allSatisfy { $0 >= 0 })
    }

    @Test func hitTestingAndPositionsFollowTheDrawnWidths() {
        let widths = lens.widths(twoTerabyte, width: 700, focus: 10, strength: 1)
        let starts = MapLens.starts(widths)
        #expect(MapLens.index(at: starts[1] + 1, widths: widths) == 1)
        #expect(MapLens.index(at: starts[2] + 1, widths: widths) == 2)
        #expect(MapLens.index(at: 701, widths: widths) == nil)
        #expect(MapLens.position(of: 0, in: twoTerabyte, widths: widths) == 0)
        let middle = MapLens.position(of: 17_408 + 8_388_608, in: twoTerabyte, widths: widths)
        #expect(abs(middle - (starts[1] + widths[1] / 2)) < 1e-6)
        let total = twoTerabyte.reduce(0) { $0 + $1.bytes }
        #expect(abs(MapLens.position(of: total, in: twoTerabyte, widths: widths) - 700) < 1e-6)
    }

    @Test func ticksSproutInsideAMagnifiedSliver() {
        let rest = lens.resting(twoTerabyte, width: 700)
        let open = lens.widths(twoTerabyte, width: 700, focus: 10, strength: 1)
        let inSliver = { (ticks: [MapLens.Tick]) in
            ticks.filter { $0.bytes > 17_408 && $0.bytes < 17_408 + 16_777_216 && $0.mark > 0.5 }
        }
        #expect(inSliver(lens.ticks(for: twoTerabyte, widths: rest)).isEmpty)
        let marks = inSliver(lens.ticks(for: twoTerabyte, widths: open))
        #expect(marks.count >= 4)
        #expect(marks.allSatisfy { $0.bytes.isMultiple(of: 1_000_000) })
        // The large partition keeps marks in round gigabytes.
        let large = lens.ticks(for: twoTerabyte, widths: open).filter { $0.bytes > 100_000_000_000 && $0.label > 0.99 }
        #expect(!large.isEmpty)
        #expect(large.allSatisfy { $0.bytes.isMultiple(of: 100_000_000_000) })
    }

    @Test func ticksAreOrderedInsideTheStripAndFadeContinuously() {
        let widths = lens.widths(internalDrive, width: 640, focus: 630, strength: 1)
        let ticks = lens.ticks(for: internalDrive, widths: widths)
        #expect(!ticks.isEmpty)
        #expect(zip(ticks, ticks.dropFirst()).allSatisfy { $0.x <= $1.x && $0.bytes < $1.bytes })
        #expect(ticks.allSatisfy { $0.x >= 0 && $0.x <= 640 && $0.mark > 0 && $0.mark <= 1 })

        // Opening the loupe a little more never changes a mark's opacity abruptly.
        func opacity(of value: UInt64, strength: Double) -> Double {
            let widths = lens.widths(internalDrive, width: 640, focus: 630, strength: strength)
            return lens.ticks(for: internalDrive, widths: widths).first { $0.bytes == value }?.mark ?? 0
        }
        let value: UInt64 = 495_500_000_000
        var last = opacity(of: value, strength: 0)
        for step in 1...40 {
            let next = opacity(of: value, strength: Double(step) / 40)
            #expect(abs(next - last) < 0.5)
            last = next
        }
        #expect(last == 1)
    }

    @Test func roundStepsAndRanks() {
        #expect(MapLens.roundStep(atLeast: 3) == 5)
        #expect(MapLens.roundStep(atLeast: 1_400_000) == 2_000_000)
        #expect(MapLens.rank(of: 300_000_000_000) == 100_000_000_000)
        #expect(MapLens.rank(of: 150_000_000) == 50_000_000)
        #expect(MapLens.rank(of: 7) == 1)
    }
}

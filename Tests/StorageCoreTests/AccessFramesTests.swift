import Foundation
import Testing
@testable import StorageCore

struct AccessFramesTests {
    private let strip = 577.0

    private func check(_ frames: [AccessFrames.Frame], in strip: Double) {
        for (before, after) in zip(frames, frames.dropFirst()) {
            #expect(before.end <= after.x + 0.000_001, "\(before) overlaps \(after)")
        }
        for frame in frames {
            #expect(frame.x >= -0.000_001, "\(frame) starts before the strip")
            #expect(frame.end <= strip + 0.000_001, "\(frame) runs past the strip")
            #expect(frame.width > 0, "\(frame) has no width")
        }
    }

    /// The recorded two-volume container, where three slivers share the
    /// first nine points of the tray, then the free floor.
    private var tray: (starts: [Double], widths: [Double]) {
        let widths = MapLens().resting([MapLens.Extent(bytes: 24_576), MapLens.Extent(bytes: 28_672),
                                        MapLens.Extent(bytes: 112_800_768), MapLens.Extent(bytes: 49_887_096_832)], width: strip)
        return (MapLens.starts(widths), widths)
    }

    @Test func neighbouringSliversEachGetTheirOwnFrame() {
        let (starts, widths) = tray
        #expect(starts == [0, 3, 6, 9])
        #expect(widths.prefix(3).allSatisfy { $0 == 3 })
        let frames = AccessFrames.layout(starts: starts, widths: widths, totalWidth: strip)
        #expect(frames == [AccessFrames.Frame(x: 0, width: 24), AccessFrames.Frame(x: 25, width: 24),
                           AccessFrames.Frame(x: 50, width: 24), AccessFrames.Frame(x: 75, width: 502)])
        check(frames, in: strip)
    }

    @Test func aWideBlockIsItsOwnFrame() {
        #expect(AccessFrames.layout(starts: [9], widths: [568], totalWidth: strip) == [AccessFrames.Frame(x: 9, width: 568)])
        // A block exactly a frame wide is one too.
        #expect(AccessFrames.layout(starts: [40], widths: [24], totalWidth: strip) == [AccessFrames.Frame(x: 40, width: 24)])
    }

    @Test func sliversAtTheFarEdgeArePushedBackInsideTheStrip() {
        // Each alone would be centred on itself; together the wide block
        // gives up 44 points of its right edge for them.
        let frames = AccessFrames.layout(starts: [0, 571, 574], widths: [571, 3, 3], totalWidth: strip)
        #expect(frames == [AccessFrames.Frame(x: 0, width: 527), AccessFrames.Frame(x: 528, width: 24),
                           AccessFrames.Frame(x: 553, width: 24)])
        check(frames, in: strip)
        // With room to the right, the same blocks stay where they fall.
        let roomy = AccessFrames.layout(starts: [0, 500, 503], widths: [500, 3, 3], totalWidth: strip)
        #expect(roomy == [AccessFrames.Frame(x: 0, width: 500), AccessFrames.Frame(x: 501, width: 24),
                          AccessFrames.Frame(x: 526, width: 24)])
        check(roomy, in: strip)
    }

    @Test func thinBlocksWithTooLittleRoomShareIt() {
        // A 23-point block after a sliver cannot hold a 24-point frame once
        // the sliver's has taken the start: each takes half of the 26 points.
        let pair = AccessFrames.layout(starts: [0, 3], widths: [3, 23], totalWidth: strip)
        #expect(pair == [AccessFrames.Frame(x: 0, width: 12.5), AccessFrames.Frame(x: 13.5, width: 12.5)])
        // Three slivers then a 60-point block: four frames in 69 points.
        let run = AccessFrames.layout(starts: [0, 3, 6, 9], widths: [3, 3, 3, 60], totalWidth: strip)
        #expect(run.map(\.width) == [16.5, 16.5, 16.5, 16.5])
        #expect(run.map(\.x) == [0, 17.5, 35, 52.5])
        check(run, in: strip)
    }

    @Test func aFrameTooSmallToShareStaysFullBesideItsBlock() {
        // Eleven frames in 54 points would be 4 each: less than the floor.
        let frames = AccessFrames.layout(starts: (0..<11).map { Double($0) * 3 }, widths: [3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 24],
                                         totalWidth: strip)
        #expect(frames.map(\.width) == Array(repeating: 24, count: 11))
        #expect(frames.last?.x == 250)
        check(frames, in: strip)
    }

    @Test func aCrowdedRowSharesTheWholeStrip() {
        let starts = (0..<40).map { Double($0) * 7.5 }
        let frames = AccessFrames.layout(starts: starts, widths: Array(repeating: 3, count: 40), totalWidth: 300)
        #expect(frames.count == 40)
        #expect(frames.allSatisfy { $0.width < 24 })
        check(frames, in: 300)
    }

    @Test func degenerateInputKeepsOneFramePerExtentOrNone() {
        #expect(AccessFrames.layout(starts: [], widths: [], totalWidth: strip).isEmpty)
        #expect(AccessFrames.layout(starts: [0, 1], widths: [0, 0], totalWidth: 0).isEmpty)
        // Zero-width extents still get a frame, so a caller can pair by position.
        check(AccessFrames.layout(starts: [0, 0], widths: [0, 0], totalWidth: strip), in: strip)
        // A strip narrower than a frame is shared rather than made negative.
        check(AccessFrames.layout(starts: [0, 5], widths: [5, 5], totalWidth: 10), in: 10)
        #expect(AccessFrames.layout(starts: [0], widths: [10], totalWidth: 10) == [AccessFrames.Frame(x: 0, width: 10)])
    }

    @Test func everyLayoutStaysInsideApartAndOnItsWideBlock() {
        // A fixed sequence of rows: blocks of many sizes in many orders.
        var state: UInt64 = 7
        func next(_ upper: UInt64) -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 33) % upper
        }
        for _ in 0..<2_000 {
            let count = Int(next(24)) + 1
            let extents = (0..<count).map { _ in MapLens.Extent(bytes: next(3) == 0 ? 0 : next(1_000) + (next(4) == 0 ? 50_000 : 0)) }
            let width = Double(next(400)) + 20
            let widths = MapLens().resting(extents, width: width)
            let starts = MapLens.starts(widths)
            let frames = AccessFrames.layout(starts: starts, widths: widths, totalWidth: width)
            #expect(frames.count == count)
            check(frames, in: width)
            for (block, frame) in zip(zip(starts, widths), frames) {
                // A frame wider than the minimum sits on a wide block, inside it.
                if frame.width > 24.000_001, block.1 >= 24 {
                    #expect(frame.x >= block.0 - 0.000_001, "\(frame) starts left of its block \(block)")
                    #expect(frame.end <= block.0 + block.1 + 0.000_001, "\(frame) runs past its block \(block)")
                }
            }
        }
    }
}

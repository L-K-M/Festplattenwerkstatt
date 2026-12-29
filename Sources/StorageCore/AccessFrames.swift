import Foundation

/// Where assistive technology puts its cursor over a strip drawn with
/// ``MapLens``: one frame per extent, wide enough to see, and none covering
/// another. A block thinner than a frame gets one anyway. Left to clamp
/// itself, three slivers at one end all landed on the same 24 points.
///
/// A wide block's frame is the block. A thin block's is `minimum` wide and
/// centred on it. Frames that would overlap the one before are pushed right,
/// which is right for a row of slivers at the start; frames that would run
/// past the end are pushed back, which is right for a row at the finish, and
/// a wide block gives up its right edge before it moves. When thin blocks
/// and the block after them have too little room between them for full
/// frames, they share what there is, as long as each keeps `floor` points.
public enum AccessFrames {
    public struct Frame: Equatable, Sendable {
        /// Distance from the start of the strip.
        public let x: Double
        public let width: Double

        public var end: Double { x + width }

        public init(x: Double, width: Double) {
            self.x = x
            self.width = width
        }
    }

    /// Below this, a frame is better beside its block at full width than a
    /// sliver of one on it.
    public static let floor = 8.0

    public static func layout(starts: [Double], widths: [Double], totalWidth: Double,
                              minimum: Double = 24, gap: Double = 1) -> [Frame] {
        let count = min(starts.count, widths.count)
        guard count > 0, totalWidth > 0 else { return [] }
        let minimum = min(max(minimum, 0), totalWidth)
        let gap = max(gap, 0)
        let floor = min(Self.floor, minimum)
        var frames: [Frame] = []
        frames.reserveCapacity(count)
        // The first of a run of thin blocks pushing each other right.
        var thinRun: Int?

        // Left to right.
        for index in 0..<count {
            let start = max(starts[index], 0)
            let block = max(widths[index], 0)
            let thin = block < minimum
            let cursor = frames.last.map { $0.end + gap } ?? 0
            let preferred = thin ? start + (block - minimum) / 2 : start
            let x = max(preferred, cursor)
            let end = min(start + block, totalWidth)

            if thin, cursor <= preferred {
                frames.append(Frame(x: preferred, width: minimum))
                thinRun = index
            } else if !thin, start + block - x >= minimum {
                // A wide block keeps to itself, giving up its left edge to what came before.
                frames.append(Frame(x: x, width: start + block - x))
                thinRun = nil
            } else if thin, thinRun == nil {
                // Pushed by a wide block, not by another sliver.
                frames.append(Frame(x: x, width: minimum))
                thinRun = index
            } else {
                // A run of thin blocks, with or without a wide block at its
                // end that they have left less than a frame.
                let first = thinRun ?? index
                let run = index - first + 1
                let left = first < frames.count ? frames[first].x : cursor
                let shared = min((end - left - Double(run - 1) * gap) / Double(run), minimum)
                if shared >= floor {
                    frames.removeSubrange(first...)
                    for offset in 0..<run {
                        frames.append(Frame(x: left + Double(offset) * (shared + gap), width: shared))
                    }
                    thinRun = nil
                } else {
                    frames.append(Frame(x: x, width: minimum))
                }
            }
        }

        // Right to left, only as far back as frames ran off the end.
        var limit = totalWidth
        var index = frames.count - 1
        while index >= 0 {
            let frame = frames[index]
            if frame.end <= limit { break }
            let start = max(starts[index], 0)
            let block = max(widths[index], 0)
            if block >= minimum, frame.x >= start {
                if limit - frame.x >= minimum {
                    // A wide block keeps its place and gives up its right edge.
                    frames[index] = Frame(x: frame.x, width: limit - frame.x)
                } else if limit - start >= minimum {
                    // Less than a frame of it is left: the frame sits at the block's end.
                    frames[index] = Frame(x: limit - minimum, width: minimum)
                } else {
                    // Squeezed from the right, as a run of thin blocks is from
                    // the left: the block and what follows share the rest.
                    let run = frames.count - index
                    let shared = min(minimum, (totalWidth - start - Double(run - 1) * gap) / Double(run))
                    if shared >= floor {
                        for offset in 0..<run {
                            frames[index + offset] = Frame(x: start + Double(offset) * (shared + gap), width: shared)
                        }
                        // What came before may now reach into the block.
                        limit = start - gap
                        index -= 1
                        continue
                    }
                    // Too little to share: a full frame beside the block.
                    frames[index] = Frame(x: limit - minimum, width: minimum)
                }
            } else {
                frames[index] = Frame(x: limit - frame.width, width: frame.width)
            }
            limit = frames[index].x - gap
            index -= 1
        }
        // Off the start as well: the whole row cannot hold its frames. They
        // share it out evenly, giving up their gaps first.
        if let first = frames.first, first.x < 0 {
            let count = Double(count)
            let room = (totalWidth - (count - 1) * gap) / count
            let shared = room >= 1 ? min(room, minimum) : totalWidth / count
            let stride = shared + (room > minimum ? gap : 0)
            return (0..<frames.count).map { Frame(x: Double($0) * stride, width: shared) }
        }
        return frames
    }
}

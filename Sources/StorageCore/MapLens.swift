import Foundation

/// Lays out a strip of extents along one axis for a proportional disk map.
///
/// At rest every extent is drawn at its true share of the width, except that
/// slivers keep a small floor so they stay visible. A loupe can open the
/// extents near a focus point to a readable width. The room comes from the
/// extents that can spare it, the order never changes and the widths always
/// add up to the strip's width. A scale drawn with ``ticks(for:widths:)``
/// warps with the strip, so the magnification is visible rather than hidden.
public struct MapLens: Sendable, Equatable {
    public struct Extent: Sendable, Equatable {
        public var bytes: UInt64
        /// Whether the extent keeps a visible floor and can be magnified.
        /// Alignment gaps and similar filler leave this off.
        public var magnifiable: Bool

        public init(bytes: UInt64, magnifiable: Bool = true) {
            self.bytes = bytes
            self.magnifiable = magnifiable
        }
    }

    /// One mark on the scale under the strip.
    public struct Tick: Sendable, Equatable {
        /// Offset from the start of the strip.
        public let bytes: UInt64
        public let x: Double
        /// 0 hides the mark, 1 draws it fully. Marks fade in as the local
        /// scale grows, so magnifying never makes them pop.
        public let mark: Double
        /// Opacity for the mark's label, using the same rule with more room.
        public let label: Double

        public init(bytes: UInt64, x: Double, mark: Double, label: Double) {
            self.bytes = bytes
            self.x = x
            self.mark = mark
            self.label = label
        }
    }

    /// Resting width of a magnifiable sliver.
    public var floor: Double
    /// Width a sliver opens to under the loupe.
    public var opened: Double
    /// Distance from the focus within which a sliver opens fully.
    public var inner: Double
    /// Distance from the focus beyond which nothing is magnified.
    public var outer: Double

    public init(floor: Double = 3, opened: Double = 72, inner: Double = 56, outer: Double = 132) {
        self.floor = floor
        self.opened = opened
        self.inner = inner
        self.outer = max(outer, inner)
    }

    /// True proportions, with magnifiable slivers raised to `floor`.
    public func resting(_ extents: [Extent], width: Double) -> [Double] {
        guard !extents.isEmpty else { return [] }
        guard width > 0 else { return extents.map { _ in 0 } }
        let total = extents.reduce(0.0) { $0 + Double($1.bytes) }
        guard total > 0 else { return extents.map { _ in width / Double(extents.count) } }

        let floored = extents.filter(\.magnifiable).count
        let floor = min(self.floor, width / Double(max(floored, 1)))
        var pinned = Set<Int>()
        var widths = extents.map { Double($0.bytes) / total * width }
        // Raise the slivers to the floor and rescale the rest until no
        // further extent drops below it. Each pass pins at least one extent.
        for _ in extents.indices {
            let room = width - Double(pinned.count) * floor
            let rest = extents.indices.filter { !pinned.contains($0) }.reduce(0.0) { $0 + Double(extents[$1].bytes) }
            for index in extents.indices where !pinned.contains(index) {
                widths[index] = rest > 0 ? Double(extents[index].bytes) / rest * room : 0
            }
            let low = extents.indices.filter {
                !pinned.contains($0) && extents[$0].magnifiable && widths[$0] < floor
            }
            guard !low.isEmpty else { break }
            for index in low {
                pinned.insert(index)
                widths[index] = floor
            }
        }
        return widths
    }

    /// Widths with the loupe at `focus`, measured on the resting layout.
    /// `strength` blends between rest (0) and full magnification (1).
    public func widths(_ extents: [Extent], width: Double, focus: Double?, strength: Double) -> [Double] {
        let rest = resting(extents, width: width)
        guard let focus, strength > 0, rest.count > 1 else { return rest }
        let strength = min(strength, 1)
        let starts = Self.starts(rest)
        var target = rest
        for index in extents.indices where extents[index].magnifiable {
            let lower = starts[index]
            let upper = lower + rest[index]
            let distance = focus < lower ? lower - focus : (focus > upper ? focus - upper : 0)
            target[index] = max(rest[index], opened * strength * falloff(distance))
        }
        let grown = extents.indices.filter { target[$0] > rest[$0] }
        guard !grown.isEmpty else { return rest }
        var growth = grown.reduce(0.0) { $0 + target[$1] - rest[$1] }
        let donors = extents.indices.filter { target[$0] == rest[$0] }
        let slack = donors.map { rest[$0] - (extents[$0].magnifiable ? min(floor, rest[$0]) : 0) }
        let available = slack.reduce(0, +)
        guard available > 0 else { return rest }
        if growth > available {
            let scale = available / growth
            for index in grown { target[index] = rest[index] + (target[index] - rest[index]) * scale }
            growth = available
        }
        for (donor, spare) in zip(donors, slack) {
            target[donor] = rest[donor] - spare * growth / available
        }
        return target
    }

    /// Smooth step from 1 inside `inner` to 0 beyond `outer`.
    public func falloff(_ distance: Double) -> Double {
        if distance <= inner { return 1 }
        if distance >= outer { return 0 }
        let t = (outer - distance) / (outer - inner)
        return t * t * (3 - 2 * t)
    }

    /// Leading edge of each extent.
    public static func starts(_ widths: [Double]) -> [Double] {
        var x = 0.0
        return widths.map { width in
            defer { x += width }
            return x
        }
    }

    /// The extent drawn under `x`, if any.
    public static func index(at x: Double, widths: [Double]) -> Int? {
        var start = 0.0
        for (index, width) in widths.enumerated() {
            if x >= start && x < start + width { return index }
            start += width
        }
        return nil
    }

    /// Where a byte offset lands on a strip drawn with `widths`.
    public static func position(of offset: UInt64, in extents: [Extent], widths: [Double]) -> Double {
        var start: UInt64 = 0
        var x = 0.0
        for (extent, width) in zip(extents, widths) {
            if offset < start + extent.bytes || extent.bytes == 0 && offset == start {
                guard extent.bytes > 0 else { return x }
                return x + Double(offset - start) / Double(extent.bytes) * width
            }
            start += extent.bytes
            x += width
        }
        return x
    }

    /// Scale marks for a strip drawn with `widths`. Inside each extent the
    /// marks are spaced for that extent's own magnification, so a sliver
    /// opened by the loupe gains marks in megabytes while its large
    /// neighbour keeps marks in gigabytes. A mark's opacity depends on the
    /// largest round step it belongs to, so marks fade in and out smoothly
    /// as the magnification changes.
    public func ticks(for extents: [Extent], widths: [Double], markSpacing: Double = 6, labelSpacing: Double = 60) -> [Tick] {
        var ticks: [Tick] = []
        var start: UInt64 = 0
        var x = 0.0
        for (extent, width) in zip(extents, widths) {
            defer {
                start += extent.bytes
                x += width
            }
            guard extent.bytes > 0, width > 0.5 else { continue }
            let density = width / Double(extent.bytes)
            // The finest marks drawn at all are half the full spacing apart.
            let step = Self.roundStep(atLeast: markSpacing / 2 / density)
            let end = start + extent.bytes
            var value = start.isMultiple(of: step) ? start : (start / step + 1) * step
            var budget = Int(width / (markSpacing / 2)) + 2
            while value < end, budget > 0 {
                let rank = Self.rank(of: value)
                let spacing = Double(rank) * density
                let mark = Self.ramp(spacing, from: markSpacing / 2, to: markSpacing)
                let label = Self.ramp(spacing, from: labelSpacing, to: labelSpacing * 1.4)
                if mark > 0 {
                    ticks.append(Tick(bytes: value, x: x + Double(value - start) * density, mark: mark, label: label))
                }
                let (next, overflow) = value.addingReportingOverflow(step)
                if overflow { break }
                value = next
                budget -= 1
            }
        }
        return ticks
    }

    private static func ramp(_ value: Double, from lower: Double, to upper: Double) -> Double {
        min(1, max(0, (value - lower) / (upper - lower)))
    }

    /// Steps of 1, 2 and 5 times a power of ten, in bytes.
    static let roundSteps: [UInt64] = {
        var steps: [UInt64] = []
        var decade: UInt64 = 1
        while decade <= 100_000_000_000_000_000 {
            steps += [decade, decade * 2, decade * 5]
            decade *= 10
        }
        return steps
    }()

    /// The smallest round step of at least `bytes`.
    static func roundStep(atLeast bytes: Double) -> UInt64 {
        roundSteps.first { Double($0) >= bytes } ?? roundSteps[roundSteps.count - 1]
    }

    /// The largest round step `value` is a multiple of. Zero ranks highest.
    public static func rank(of value: UInt64) -> UInt64 {
        guard value > 0 else { return roundSteps[roundSteps.count - 1] }
        return roundSteps.last { value.isMultiple(of: $0) } ?? 1
    }
}

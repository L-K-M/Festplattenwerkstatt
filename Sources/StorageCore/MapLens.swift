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
    ///
    /// In a crowded row, where every sliver within reach cannot open at
    /// once, the loupe narrows until what it opens fits. The block under
    /// the focus then still opens fully, instead of every sliver nearby
    /// opening a little. The reach changes smoothly with the focus.
    public func widths(_ extents: [Extent], width: Double, focus: Double?, strength: Double) -> [Double] {
        let rest = resting(extents, width: width)
        guard let focus, strength > 0, rest.count > 1 else { return rest }
        let strength = min(strength, 1)
        let starts = Self.starts(rest)
        let distances = extents.indices.map { index -> Double in
            let lower = starts[index]
            let upper = lower + rest[index]
            return focus < lower ? lower - focus : (focus > upper ? focus - upper : 0)
        }
        /// What each extent asks for with the loupe's radii scaled by
        /// `reach`, and the room each can lend. A large block keeps at least
        /// half its width, so it never looks smaller than the slivers it
        /// makes room for. A block the loupe is about to open lends less the
        /// closer it comes to opening, and nothing once it opens, so no
        /// block jumps between lending and growing.
        func layout(_ reach: Double) -> (target: [Double], lend: [Double]) {
            let inner = self.inner * reach
            let outer = max(self.outer * reach, inner + Self.narrowestFalloff)
            var target = [Double]()
            var lend = [Double]()
            target.reserveCapacity(extents.count)
            lend.reserveCapacity(extents.count)
            for index in extents.indices {
                guard extents[index].magnifiable else {
                    target.append(rest[index])
                    lend.append(rest[index])
                    continue
                }
                let desire = opened * strength * Self.falloff(distances[index], inner: inner, outer: outer)
                target.append(max(rest[index], desire))
                let spare = max(rest[index] - max(min(floor, rest[index]), rest[index] * Self.keptShare), 0)
                let closeness = rest[index] > 0 ? desire / rest[index] : 1
                lend.append(spare * min(max((1 - closeness) / Self.lendingFade, 0), 1))
            }
            return (target, lend)
        }
        /// The part of an extent's resting span that lies before the focus.
        func leftShare(_ index: Int) -> Double {
            guard rest[index] > 0 else { return starts[index] < focus ? 1 : 0 }
            return min(max((focus - starts[index]) / rest[index], 0), 1)
        }
        func fits(_ reach: Double) -> Bool {
            let (target, lend) = layout(reach)
            var growth = 0.0
            var available = 0.0
            for index in extents.indices {
                growth += target[index] - rest[index]
                available += lend[index]
            }
            return growth <= available
        }

        var reach = 1.0
        if !fits(1) {
            if fits(0) {
                var low = 0.0
                var high = 1.0
                for _ in 0..<24 {
                    let middle = (low + high) / 2
                    if fits(middle) { low = middle } else { high = middle }
                }
                reach = low
            } else {
                reach = 0
            }
        }
        let opening = layout(reach)
        var target = opening.target
        let lend = opening.lend
        let grown = extents.indices.filter { target[$0] > rest[$0] }
        guard !grown.isEmpty else { return rest }
        let donors = extents.indices.filter { lend[$0] > 0 }
        let slack = donors.map { lend[$0] }
        let available = slack.reduce(0, +)
        guard available > 0 else { return rest }
        var growth = grown.reduce(0.0) { $0 + target[$1] - rest[$1] }
        if growth > available {
            // Not even the narrowest loupe fits. The block at the focus opens
            // first and its neighbours share what is left. Toward an edge
            // between two blocks the priority passes smoothly to the next.
            // A block that is not opening passes its priority to the other.
            var priority = [Int: Double]()
            if let centre = Self.index(at: focus, widths: rest) {
                let t = rest[centre] > 0 ? min(max((focus - starts[centre]) / rest[centre], 0), 1) : 0.5
                let own = 0.5 + min(t, 1 - t)
                let neighbour = t < 0.5 ? centre - 1 : centre + 1
                let opening = Set(grown)
                switch (opening.contains(centre), extents.indices.contains(neighbour) && opening.contains(neighbour)) {
                case (true, true):
                    priority[centre] = own
                    priority[neighbour] = 1 - own
                case (true, false): priority[centre] = 1
                case (false, true): priority[neighbour] = 1
                case (false, false): break
                }
            }
            let firstClaim = grown.reduce(0.0) { $0 + (target[$1] - rest[$1]) * (priority[$1] ?? 0) }
            let claimScale = firstClaim > available ? available / firstClaim : 1
            let left = available - firstClaim * claimScale
            let remainder = growth - firstClaim
            let shareScale = remainder > 0 ? max(left, 0) / remainder : 0
            for index in grown {
                let wanted = target[index] - rest[index]
                let first = wanted * (priority[index] ?? 0)
                target[index] = rest[index] + first * claimScale + (wanted - first) * shareScale
            }
            growth = available
        }
        // Each side of the focus pays for the growth on its side where it
        // can; a side without room borrows from the other.
        let growthLeft = grown.reduce(0.0) { $0 + (target[$1] - rest[$1]) * leftShare($1) }
        let availableLeft = zip(donors, slack).reduce(0.0) { $0 + $1.1 * leftShare($1.0) }
        let availableRight = max(available - availableLeft, 0)
        var fromLeft = min(growthLeft, availableLeft)
        var fromRight = min(growth - growthLeft, availableRight)
        let shortfall = growth - fromLeft - fromRight
        if shortfall > 0 {
            let extra = min(shortfall, availableLeft - fromLeft)
            fromLeft += extra
            fromRight += shortfall - extra
        }
        for (donor, spare) in zip(donors, slack) {
            let left = spare * leftShare(donor)
            var given = 0.0
            if availableLeft > 0 { given += left * fromLeft / availableLeft }
            if availableRight > 0 { given += (spare - left) * fromRight / availableRight }
            target[donor] = rest[donor] - given
        }
        // Rounding can leave a hair below zero on an emptied filler.
        return target.map { max($0, 0) }
    }

    /// The focus for a pointer at `x`. The focus is measured on the resting
    /// layout while the pointer moves over the magnified one, so the focus
    /// is the resting place that the magnified layout it produces draws
    /// under the pointer: the same block, at the same relative position.
    /// Opening a sliver beside the pointer can slide that sliver under it,
    /// so the answer is found by iterating from `previous`, the last focus,
    /// which also keeps a block open while the pointer stays on it.
    public func focus(under x: Double, extents: [Extent], width: Double, previous: Double? = nil) -> Double {
        let rest = resting(extents, width: width)
        guard rest.count > 1, width > 0 else { return x }
        let restStarts = Self.starts(rest)
        let x = min(max(x, 0), width.nextDown)
        /// Where the layout drawn for `focus` puts the pointer, in resting
        /// coordinates.
        func place(_ focus: Double) -> (focus: Double, agrees: Bool) {
            let drawn = widths(extents, width: width, focus: focus, strength: 1)
            guard let under = Self.index(at: x, widths: drawn) else { return (focus, true) }
            let start = Self.starts(drawn)[under]
            let fraction = drawn[under] > 0 ? min(max((x - start) / drawn[under], 0), 1) : 0.5
            let next = min(restStarts[under] + fraction * rest[under], (restStarts[under] + rest[under]).nextDown)
            return (next, Self.index(at: focus, widths: rest) == under)
        }
        var focus = min(max(previous ?? x, 0), width.nextDown)
        var fallback: Double?
        for _ in 0..<32 {
            let (next, agrees) = place(focus)
            if agrees {
                fallback = focus
                // A thousandth of a point is far below what can be seen.
                if abs(next - focus) < 1e-3 { return next }
            }
            focus = next
        }
        // No settled answer, as when two neighbours keep trading places:
        // the last focus whose block was under the pointer.
        return fallback ?? focus
    }

    /// Where a point of the resting layout is drawn in `widths`.
    public static func drawnPosition(ofResting x: Double, rest: [Double], widths: [Double]) -> Double {
        var restStart = 0.0
        var drawnStart = 0.0
        for (resting, drawn) in zip(rest, widths) {
            if resting > 0, x < restStart + resting {
                return drawnStart + max(x - restStart, 0) / resting * drawn
            }
            restStart += resting
            drawnStart += drawn
        }
        return drawnStart
    }

    /// The share of its resting width a block keeps while lending room.
    static let keptShare = 0.5
    /// How far below its resting width a block's share of the loupe starts
    /// to reduce what it lends, as a fraction of that width.
    static let lendingFade = 0.25

    /// The narrowest the loupe's falloff gets in a crowded row, in points.
    static let narrowestFalloff = 16.0

    /// Smooth step from 1 inside `inner` to 0 beyond `outer`.
    public func falloff(_ distance: Double) -> Double {
        Self.falloff(distance, inner: inner, outer: outer)
    }

    private static func falloff(_ distance: Double, inner: Double, outer: Double) -> Double {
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

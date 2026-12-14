import StorageCore
import SwiftUI

/// A damped spring advanced once per frame.
struct Spring {
    var value: Double
    var velocity = 0.0
    var target: Double

    init(_ value: Double) {
        self.value = value
        target = value
    }

    var settled: Bool { abs(value - target) < 0.0005 && abs(velocity) < 0.005 }

    /// `response` is the period in seconds; `damping` 1 is critical.
    mutating func step(_ elapsed: Double, response: Double, damping: Double) {
        guard elapsed > 0, !settled else {
            if settled { snap() }
            return
        }
        let stiffness = pow(2 * .pi / response, 2)
        let friction = 4 * .pi * damping / response
        // Fixed sub-steps keep the integration stable when a frame is late.
        let count = max(1, Int((elapsed * 480).rounded(.up)))
        let h = elapsed / Double(count)
        for _ in 0..<count {
            velocity += (-stiffness * (value - target) - friction * velocity) * h
            value += velocity * h
        }
        if settled { snap() }
    }

    mutating func snap() {
        value = target
        velocity = 0
    }
}

/// Fixed vertical measurements of the drawing, in points.
enum CutawayMetrics {
    static let rulerLabel = 12.0
    static let rulerTicks = 7.0
    static var rulerBottom: Double { rulerLabel + rulerTicks }
    static let faceTop = 26.0
    static let face = 30.0
    static let edge = 6.0
    static let lift = 3.0
    static var slabBottom: Double { faceTop + face + edge }
    static let callout = 28.0
    static let trayFace = 28.0
    static let trayEdge = 5.0
    static var trayTop: Double { slabBottom + callout }
    static var detailHeight: Double { callout + trayFace + trayEdge }
    static let readoutGap = 9.0
    static let readout = 16.0
    /// The canvas reaches this far past the text column on each side, so
    /// focus rings and selection marks on the outermost blocks stay whole.
    static let margin = 7.0

    static func height(unfold: Double) -> Double {
        slabBottom + detailHeight * min(max(unfold, 0), 1) + readoutGap + readout
    }
}

/// The moving parts of one window's cutaway: both loupes, the detail's
/// unfold, the lift of selected blocks and the pointer. It lives with the
/// window rather than the inspector, so a selection change inside a device
/// animates from the previous state: a detail unfolds out of its partition
/// instead of simply appearing.
@MainActor
@Observable
final class CutawayMotion {
    enum RowKey: Hashable { case device, detail }

    struct Hover: Equatable {
        let row: RowKey
        let index: Int
    }

    struct Lens {
        var focus = Spring(0)
        var strength = Spring(0)
    }

    /// Drives the frame clock; observed so the clock stops when nothing moves.
    private(set) var running = false

    @ObservationIgnored private(set) var model: CutawayModel?
    @ObservationIgnored private(set) var shownDetail: CutawayModel.Row?
    @ObservationIgnored private(set) var shownParent: String?
    /// A fold is under way that will unfold another partition's detail.
    @ObservationIgnored private(set) var swapPending = false
    @ObservationIgnored private(set) var unfold = Spring(0)
    @ObservationIgnored private var lenses: [RowKey: Lens] = [.device: Lens(), .detail: Lens()]
    @ObservationIgnored private var lifts: [String: Spring] = [:]
    /// Detail blocks drop into the tray one after another as it opens.
    @ObservationIgnored private var drops: [String: Spring] = [:]
    @ObservationIgnored private var dropDelays: [String: Double] = [:]
    @ObservationIgnored private(set) var pointer: CGPoint?
    @ObservationIgnored private(set) var hover: Hover?
    @ObservationIgnored var reduceMotion = false
    /// For previews of an operation: no loupe and no lifted selection, so
    /// every block is drawn at its true share.
    @ObservationIgnored private(set) var trueScale = false
    @ObservationIgnored private var lastDate: Date?
    @ObservationIgnored private(set) var width = 0.0
    @ObservationIgnored private var settleCheck = false
    /// The last focus found under the pointer, per row; finding one walks
    /// the layout, so it is redone only when something it depends on changes.
    @ObservationIgnored private var focusCache: [RowKey: (x: Double, width: Double, row: CutawayModel.Row, focus: Double)] = [:]

    let lens = MapLens()

    var height: Double { CutawayMetrics.height(unfold: shownDetail == nil ? 0 : unfold.value) }

    /// Accepts a new model. A detail for a different partition folds the
    /// old one back into its block before the new one unfolds.
    /// Returns the sound the change deserves, if any.
    @discardableResult
    func update(_ next: CutawayModel?) -> WorkshopSounds.Cue? {
        defer { kick() }
        guard let next else {
            model = nil
            shownDetail = nil
            shownParent = nil
            unfold = Spring(0)
            return nil
        }
        var cue: WorkshopSounds.Cue?
        if model?.device.id != next.device.id {
            // A different device is a new drawing; nothing to fold.
            lifts = [:]
            drops = [:]
            dropDelays = [:]
            lenses = [.device: Lens(), .detail: Lens()]
            shownDetail = next.detail
            shownParent = next.detailParent
            unfold = Spring(next.detail == nil ? 0 : 1)
            swapPending = false
        } else if next.detail?.id == shownDetail?.id {
            shownDetail = next.detail ?? shownDetail
            shownParent = next.detail == nil ? shownParent : next.detailParent
            if next.detail != nil {
                swapPending = false
                unfold.target = 1
            }
        } else if shownDetail == nil {
            shownDetail = next.detail
            shownParent = next.detailParent
            unfold = Spring(0)
            unfold.target = 1
            lenses[.detail] = Lens()
            stageDrops()
            cue = .unfold
        } else {
            // Fold first; the swap happens in `advance` once folded, and
            // the new detail's own unfold sound plays then.
            unfold.target = 0
            swapPending = next.detail != nil
            cue = .fold
        }
        model = next
        for item in next.device.items {
            lifts["d:" + item.id, default: Spring(0)].target = item.id == next.device.selected && !trueScale ? 1 : 0
        }
        if let detail = next.detail {
            for item in detail.items {
                lifts["x:" + item.id, default: Spring(0)].target = item.id == detail.selected && !trueScale ? 1 : 0
            }
        }
        if reduceMotion {
            if swapPending {
                swap()
                cue = .unfold
            }
            unfold.snap()
            for key in lifts.keys { lifts[key]?.snap() }
        }
        return cue
    }

    func setPointer(_ location: CGPoint?) -> Hover? {
        pointer = location
        let next = location.flatMap(hit)
        let changed = next != hover
        hover = next
        kick()
        return changed ? next : nil
    }

    /// A settled drawing at true scale for an operation's preview.
    static func still(_ model: CutawayModel, width: Double) -> CutawayMotion {
        let motion = CutawayMotion()
        motion.reduceMotion = true
        motion.trueScale = true
        motion.width = max(width, 0)
        motion.update(model)
        return motion
    }

    /// Starts the frame clock if it is not already running.
    func kick() {
        settleCheck = false
        guard !running else { return }
        lastDate = nil
        running = true
    }

    private func swap() {
        guard let model else { return }
        shownDetail = model.detail
        shownParent = model.detailParent
        lenses[.detail] = Lens()
        swapPending = false
        unfold.target = model.detail == nil ? 0 : 1
        stageDrops()
        // With Reduce Motion the swap is immediate and `update` returns the
        // unfold cue itself.
        if model.detail != nil, !reduceMotion {
            Task { @MainActor in WorkshopSounds.shared.unfoldIfDue() }
        }
    }

    /// Raises the detail's blocks so they settle into the tray in order
    /// once it has mostly opened.
    private func stageDrops() {
        drops = [:]
        dropDelays = [:]
        guard !reduceMotion, let detail = shownDetail else { return }
        for (index, item) in detail.items.enumerated() {
            drops[item.id] = Spring(1)
            dropDelays[item.id] = 0.14 + 0.045 * Double(index)
        }
    }

    func drop(_ id: String) -> Double { drops[id]?.value ?? 0 }

    /// Advances every spring to `date`. Called once per frame.
    func advance(to date: Date) {
        let elapsed = lastDate.map { min(max(date.timeIntervalSince($0), 0), 1.0 / 20) } ?? 0
        lastDate = date
        guard let model, width > 0 else {
            // Nothing to draw yet; let the clock rest until a model or a
            // width arrives and kicks it again.
            stop()
            return
        }

        if swapPending, unfold.value < 0.03 { swap() }
        if !swapPending, unfold.target == 0, unfold.value < 0.003, model.detail == nil {
            shownDetail = nil
            shownParent = nil
            unfold.snap()
        }

        aim(.device, row: model.device)
        if let detail = shownDetail, unfold.value > 0.9 { aim(.detail, row: detail) } else {
            lenses[.detail]?.strength.target = 0
        }

        if reduceMotion {
            for key in lenses.keys {
                lenses[key]?.focus.snap()
                lenses[key]?.strength.snap()
            }
            unfold.snap()
            for key in lifts.keys { lifts[key]?.snap() }
            drops = [:]
            dropDelays = [:]
        } else {
            for key in lenses.keys {
                guard var lens = lenses[key] else { continue }
                // An invisible loupe jumps instead of sliding in from its last place.
                if lens.strength.value < 0.02 { lens.focus.snap() }
                lens.focus.step(elapsed, response: 0.14, damping: 1)
                let rising = lens.strength.target > lens.strength.value
                lens.strength.step(elapsed, response: rising ? 0.2 : 0.34, damping: 1)
                lenses[key] = lens
            }
            unfold.step(elapsed, response: unfold.target > 0.5 ? 0.42 : 0.26, damping: unfold.target > 0.5 ? 0.82 : 1)
            for key in lifts.keys { lifts[key]?.step(elapsed, response: 0.22, damping: 0.62) }
            for key in drops.keys {
                let wait = (dropDelays[key] ?? 0) - elapsed
                dropDelays[key] = wait
                if wait <= 0 { drops[key]?.target = 0 }
                drops[key]?.step(elapsed, response: 0.3, damping: 0.58)
            }
        }
        // The loupe moves blocks under a resting pointer; keep the hover true.
        if let pointer { hover = hit(pointer) }

        // A block still waiting for its turn to drop counts as moving.
        let still = unfold.settled && !swapPending && lifts.values.allSatisfy(\.settled)
            && drops.values.allSatisfy(\.settled) && dropDelays.values.allSatisfy { $0 <= 0 }
            && lenses.values.allSatisfy { $0.focus.settled && $0.strength.settled }
        if still { stop() }
    }

    /// Stops the clock on the next turn, so this frame still draws the
    /// final state, unless something kicks it first.
    private func stop() {
        guard !settleCheck else { return }
        settleCheck = true
        Task { @MainActor [weak self] in
            guard let self, self.settleCheck else { return }
            self.running = false
        }
    }

    /// Points the loupe at the pointer, or holds a selected sliver open.
    private func aim(_ key: RowKey, row: CutawayModel.Row) {
        guard var lens = lenses[key] else { return }
        let tracking = !trueScale && pointer.map { band(of: $0) == key } == true
        // The last focus only steers the next one while the pointer stays
        // on this row; coming back, the loupe starts from where it is.
        if !tracking { focusCache[key] = nil }
        if trueScale {
            lens.strength.target = 0
        } else if tracking, let pointer {
            lens.focus.target = focus(under: key == .device ? pointer.x : trayX(pointer.x), key: key, row: row)
            lens.strength.target = 1
        } else if let selected = row.selected, let index = row.items.firstIndex(where: { $0.id == selected }) {
            let rest = self.lens.resting(row.extents, width: width)
            if rest[index] < self.lens.opened {
                lens.focus.target = MapLens.starts(rest)[index] + rest[index] / 2
                lens.strength.target = 1
            } else {
                lens.strength.target = 0
            }
        } else {
            lens.strength.target = 0
        }
        lenses[key] = lens
    }

    /// The loupe's focus that draws its opened block under the pointer.
    private func focus(under x: Double, key: RowKey, row: CutawayModel.Row) -> Double {
        let cached = focusCache[key].flatMap { $0.width == width && $0.row == row ? $0 : nil }
        if let cached, cached.x == x { return cached.focus }
        let focus = lens.focus(under: x, extents: row.extents, width: width, previous: cached?.focus)
        focusCache[key] = (x, width, row, focus)
        return focus
    }

    // MARK: Geometry

    func widths(for key: RowKey, row: CutawayModel.Row) -> [Double] {
        let state = lenses[key] ?? Lens()
        return lens.widths(row.extents, width: width, focus: state.focus.value, strength: state.strength.value)
    }

    /// Widths once everything settles with no pointer: true scale, with the
    /// selected sliver held open. VoiceOver frames use this layout.
    func settledWidths(for row: CutawayModel.Row, width: Double) -> [Double] {
        guard let selected = row.selected, let index = row.items.firstIndex(where: { $0.id == selected }) else {
            return lens.resting(row.extents, width: width)
        }
        let rest = lens.resting(row.extents, width: width)
        return lens.widths(row.extents, width: width, focus: MapLens.starts(rest)[index] + rest[index] / 2, strength: 1)
    }

    /// The detail tray's frame at the current unfold.
    func trayFrame() -> CGRect? {
        guard let model, shownDetail != nil, let parentID = shownParent,
              let index = model.device.items.firstIndex(where: { $0.id == parentID }) else { return nil }
        let widths = widths(for: .device, row: model.device)
        let start = MapLens.starts(widths)[index]
        // The unfold spring may overshoot; the tray never grows past the strip.
        let p = min(max(unfold.value, 0), 1)
        let x = start + (0 - start) * p
        let w = widths[index] + (width - widths[index]) * p
        let y = CutawayMetrics.slabBottom + CutawayMetrics.callout * min(p, 1)
        return CGRect(x: x, y: y, width: max(w, 0), height: (CutawayMetrics.trayFace + CutawayMetrics.trayEdge) * min(max(p, 0), 1))
    }

    /// A point's position on the full-width detail strip, accounting for a
    /// tray that is still opening.
    private func trayX(_ x: Double) -> Double {
        guard let tray = trayFrame(), tray.width > 0 else { return x }
        return (x - tray.minX) * width / tray.width
    }

    /// The slab's band reaches a little below it: into the upper part of an
    /// open callout, which leads on to the tray's band, but never more than
    /// halfway to the readout line, which is text, not a target.
    private func band(of point: CGPoint) -> RowKey? {
        let opened = shownDetail == nil ? 0 : min(max(unfold.value, 0), 1)
        let below = min(CutawayMetrics.callout * 0.4, (CutawayMetrics.detailHeight * opened + CutawayMetrics.readoutGap) / 2)
        if point.y < CutawayMetrics.slabBottom + below { return .device }
        if shownDetail != nil, unfold.value > 0.9, point.y < CutawayMetrics.trayTop + CutawayMetrics.trayFace + CutawayMetrics.trayEdge + 4 {
            return .detail
        }
        return nil
    }

    /// The block under a point, measured on what was last drawn. Alignment
    /// filler is too thin to aim at, so it hands over to a neighbour.
    func hit(_ point: CGPoint) -> Hover? {
        guard let model, let key = band(of: point) else { return nil }
        let row = key == .device ? model.device : shownDetail
        // The margins beside the strip count as its outermost blocks, so
        // an edge sliver can be reached by overshooting onto it.
        let x = min(max(key == .device ? point.x : trayX(point.x), 0), max(width - 0.001, 0))
        guard let row, let index = MapLens.index(at: x, widths: widths(for: key, row: row)) else { return nil }
        guard row.items[index].material == .filler else { return Hover(row: key, index: index) }
        let neighbours = [index + 1, index - 1].filter { row.items.indices.contains($0) && row.items[$0].material != .filler }
        return neighbours.first.map { Hover(row: key, index: $0) }
    }

    func item(_ hover: Hover) -> CutawayModel.Item? {
        guard let model else { return nil }
        let row = hover.row == .device ? model.device : shownDetail
        guard let row, row.items.indices.contains(hover.index) else { return nil }
        return row.items[hover.index]
    }

    func setWidth(_ value: Double) {
        if value != width {
            width = value
            kick()
        }
    }

    func lift(_ key: String) -> Double { lifts[key]?.value ?? 0 }
    func strength(_ key: RowKey) -> Double { lenses[key]?.strength.value ?? 0 }
}

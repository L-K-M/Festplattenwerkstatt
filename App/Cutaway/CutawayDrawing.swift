import AppKit
import StorageCore
import SwiftUI

/// The disk drawn as a machined cross-section at true scale. Pointing along
/// it opens the slivers under a loupe; selecting a partition unfolds its
/// contents below, joined to their place on the disk by a callout.
///
/// The loupe is an inspection aid. A preview of an operation that changes a
/// disk must draw true scale with the loupe off.
struct CutawayDrawing: View {
    let model: CutawayModel
    let motion: CutawayMotion
    let select: (AttachmentID) -> Void
    /// Whether the map is the window's first responder.
    @State private var focused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        // Read focus and environment here, in body; the timeline's closure
        // runs later and would see stale values.
        let style = CutawayRenderer.Style(dark: colorScheme == .dark, active: appearsActive,
                                          focused: focused && appearsActive, increasedContrast: contrast == .increased)
        TimelineView(.animation(paused: !motion.running)) { timeline in
            let _ = motion.advance(to: timeline.date)
            Canvas { context, size in
                CutawayRenderer(motion: motion, style: style).draw(&context, size: size)
            }
            .frame(height: motion.height)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, -CutawayMetrics.margin)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { motion.setWidth($0 - 2 * CutawayMetrics.margin) }
        // Pointer, click and keys go through an AppKit responder, which
        // joins the window's key view loop and keeps first responder status
        // across selection changes the way the sidebar's outline does.
        .overlay {
            CutawayInput(
                hover: { location in
                    let point = location.map { CGPoint(x: $0.x - CutawayMetrics.margin, y: $0.y) }
                    if let hover = motion.setPointer(point), motion.item(hover)?.material != .filler {
                        WorkshopSounds.detent()
                    }
                },
                click: { location in
                    let point = CGPoint(x: location.x - CutawayMetrics.margin, y: location.y)
                    guard let hover = motion.hit(point), let item = motion.item(hover), let target = item.target else { return }
                    // The sound plays once the new selection arrives, so it
                    // can say what the click did. Clicking the selection
                    // changes nothing and stays silent.
                    let row = hover.row == .device ? model.device : model.detail
                    if item.id != row?.selected || row?.selectionInside == true {
                        WorkshopSounds.shared.arm()
                    }
                    select(target)
                },
                key: handle,
                focus: { focused = $0 }
            )
            .accessibilityHidden(true)
        }
        .onChange(of: model, initial: true) { _, next in
            // Only a click arms the sounds; anything else changes the map silently.
            let cue = motion.update(next) ?? .tick
            WorkshopSounds.shared.change(cue, thenUnfold: motion.swapPending)
        }
        .onChange(of: focused) { motion.kick() }
        .onChange(of: reduceMotion, initial: true) { _, value in motion.reduceMotion = value }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Disk map of \(model.device.title)"))
        .accessibilityChildren {
            CutawayAccessibilityElements(model: model, motion: motion, select: select)
        }
    }

    /// Arrow keys walk the blocks of the row holding the selection; Return
    /// or Down opens a partition's contents, Escape or Up returns to the
    /// enclosing object. Keys never arm the sounds, so walking the map
    /// quickly never chatters.
    private func handle(_ key: KeyEquivalent) -> KeyPress.Result {
        let detail = model.detail
        let inDetail = detail.map { $0.selected != nil || $0.selectedWhole } ?? false
        let row = inDetail ? detail ?? model.device : model.device
        let stops = row.items.filter(\.selectable)
        let current = stops.firstIndex { $0.id == row.selected }
        switch key {
        case .leftArrow, .rightArrow:
            guard !stops.isEmpty else { return .ignored }
            let next: Int = if let current {
                min(max(current + (key == .rightArrow ? 1 : -1), 0), stops.count - 1)
            } else {
                key == .rightArrow ? 0 : stops.count - 1
            }
            guard next != current, let target = stops[next].target else { return .handled }
            select(target)
        case .home, .end:
            guard let target = (key == .home ? stops.first : stops.last)?.target else { return .ignored }
            select(target)
        case .downArrow, .return:
            if !inDetail, model.device.selected != nil, let detail, detail.kind == .container {
                guard let target = detail.items.first(where: \.selectable)?.target ?? detail.target else { return .ignored }
                select(target)
            } else if model.device.selected == nil, let target = model.device.items.first(where: \.selectable)?.target {
                select(target)
            } else {
                return .ignored
            }
        case .upArrow, .escape:
            if inDetail, let selected = model.device.selected,
               let target = model.device.items.first(where: { $0.id == selected })?.target {
                select(target)
            } else if model.device.selected != nil, let target = model.device.target {
                select(target)
            } else {
                return .ignored
            }
        default:
            return .ignored
        }
        return .handled
    }
}

/// One VoiceOver element per block, laid out where the settled drawing
/// puts it. The elements follow the selection at once rather than the
/// fold and unfold that animate towards it, so VoiceOver never offers a
/// tray that is on its way out.
private struct CutawayAccessibilityElements: View {
    let model: CutawayModel
    let motion: CutawayMotion
    let select: (AttachmentID) -> Void

    private struct Element: Identifiable {
        let id: String
        /// The cursor's frame, in the strip's coordinates.
        let frame: CGRect
        let item: CutawayModel.Item
        let selected: Bool
        let row: CutawayModel.Row
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                let width = proxy.size.width - 2 * CutawayMetrics.margin
                ForEach(elements(width: width)) { element in
                    Color.clear
                        .frame(width: element.frame.width, height: element.frame.height)
                        .offset(x: element.frame.minX + CutawayMetrics.margin, y: element.frame.minY)
                        .accessibilityElement()
                        .accessibilityLabel(label(element))
                        .accessibilityValue(value(element))
                        .accessibilityAddTraits(traits(element))
                        .accessibilityAction {
                            if let target = element.item.target { select(target) }
                        }
                }
            }
        }
    }

    /// One element per block that is not alignment filler. Each frame is
    /// wide enough for VoiceOver's cursor and for tools that skip hairline
    /// elements, and clear of its neighbours': left to clamp itself, three
    /// slivers at one end all landed on the same 24 points.
    private func elements(width: Double) -> [Element] {
        typealias M = CutawayMetrics
        let device = model.device
        var result = row(device, widths: motion.settledWidths(for: device, width: width), totalWidth: width,
                         y: M.faceTop, height: M.face + M.edge, key: "d")
        if let detail = model.detail {
            result += row(detail, widths: motion.settledWidths(for: detail, width: width), totalWidth: width,
                          y: M.trayTop, height: M.trayFace + M.trayEdge, key: "x")
        }
        return result
    }

    private func row(_ row: CutawayModel.Row, widths: [Double], totalWidth: Double, y: Double, height: Double,
                     key: String) -> [Element] {
        let starts = MapLens.starts(widths)
        let frames = AccessFrames.layout(starts: starts, widths: widths, totalWidth: totalWidth)
        return zip(row.items, frames).compactMap { item, frame in
            guard item.material != .filler else { return nil }
            return Element(id: key + item.id, frame: CGRect(x: frame.x, y: y, width: frame.width, height: height),
                           item: item, selected: item.id == row.selected, row: row)
        }
    }

    /// Unallocated space selects nothing, so it reads as text, not a button.
    private func traits(_ element: Element) -> AccessibilityTraits {
        var traits: AccessibilityTraits = element.item.target == nil ? .isStaticText : .isButton
        if element.selected { traits.formUnion(.isSelected) }
        return traits
    }

    private func label(_ element: Element) -> String {
        element.item.kind.map { "\(element.item.title), \($0)" } ?? element.item.title
    }

    private func value(_ element: Element) -> String {
        let item = element.item
        switch item.material {
        case .free where element.row.kind == .container:
            return element.row.summary
        case .volume where element.row.kind == .container:
            let used = String(localized: "\(DisplayBytes.short(item.bytes)) used")
            return ([used] + (item.limits.map(CutawayRenderer.describe) ?? [])).joined(separator: ", ")
        default:
            if let offset = item.offset {
                return String(localized: "\(DisplayBytes.short(item.bytes)) at \(CutawayRenderer.offset(offset))")
            }
            return DisplayBytes.short(item.bytes)
        }
    }
}

/// The map's responder: a transparent view over the drawing that tracks
/// the pointer, takes clicks and keys, and becomes first responder on click
/// or through the key view loop.
private struct CutawayInput: NSViewRepresentable {
    let hover: (CGPoint?) -> Void
    let click: (CGPoint) -> Void
    let key: (KeyEquivalent) -> KeyPress.Result
    let focus: (Bool) -> Void

    func makeNSView(context: Context) -> Responder {
        let view = Responder()
        update(view)
        return view
    }

    func updateNSView(_ view: Responder, context: Context) { update(view) }

    private func update(_ view: Responder) {
        view.hover = hover
        view.click = click
        view.key = key
        view.focus = focus
    }

    final class Responder: NSView {
        var hover: (CGPoint?) -> Void = { _ in }
        var click: (CGPoint) -> Void = { _ in }
        var key: (KeyEquivalent) -> KeyPress.Result = { _ in .ignored }
        var focus: (Bool) -> Void = { _ in }
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
        override var focusRingType: NSFocusRingType {
            get { .none }
            set {}
        }

        override init(frame: NSRect) {
            super.init(frame: frame)
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) { nil }

        override func becomeFirstResponder() -> Bool {
            focus(true)
            return true
        }

        override func resignFirstResponder() -> Bool {
            focus(false)
            return true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // A rebuilt map inherits first responder status from nothing;
            // report the truth so the focus ring never lingers.
            focus(window?.firstResponder === self)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

        override func mouseEntered(with event: NSEvent) { hover(location(event)) }
        override func mouseMoved(with event: NSEvent) { hover(location(event)) }
        override func mouseExited(with event: NSEvent) { hover(nil) }

        /// The inspector scrolls the map under a resting pointer; keep the
        /// hover on whatever is under it now.
        override func scrollWheel(with event: NSEvent) {
            super.scrollWheel(with: event)
            guard let window else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            hover(bounds.contains(point) ? point : nil)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            hover(location(event))
        }

        override func mouseUp(with event: NSEvent) {
            let point = location(event)
            guard bounds.contains(point) else { return }
            click(point)
        }

        override func keyDown(with event: NSEvent) {
            let equivalent: KeyEquivalent? = switch event.specialKey {
            case .leftArrow?: .leftArrow
            case .rightArrow?: .rightArrow
            case .upArrow?: .upArrow
            case .downArrow?: .downArrow
            case .home?: .home
            case .end?: .end
            case .carriageReturn?, .enter?: .return
            default: event.keyCode == 53 ? .escape : nil
            }
            // Other keys continue up the responder chain, so Tab still moves
            // focus and menu shortcuts still work. A navigation key with
            // nowhere to go is absorbed quietly, as in a list.
            guard let equivalent else {
                super.keyDown(with: event)
                return
            }
            _ = key(equivalent)
        }
    }
}

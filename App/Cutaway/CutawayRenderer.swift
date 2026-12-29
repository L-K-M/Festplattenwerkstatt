import StorageCore
import SwiftUI

/// Draws one frame of the cutaway: the scale, the machined slab of the
/// device, the callout and the detail tray, then the readout line.
@MainActor
struct CutawayRenderer {
    struct Style {
        var dark: Bool
        var active: Bool
        var focused: Bool
        var increasedContrast: Bool
        /// In an operation's preview: the parts it affects, by item or row
        /// identifier. Selection marks give way to these.
        var affected: Set<String>?
        /// Replaces the readout line, for a still drawing.
        var caption: String?
    }

    let motion: CutawayMotion
    let style: Style
    typealias M = CutawayMetrics

    private var accent: Color { style.active ? .accentColor : Color(nsColor: .secondaryLabelColor) }
    private var preview: Bool { style.affected != nil }

    func draw(_ context: inout GraphicsContext, size: CGSize) {
        guard let model = motion.model, size.width > 2 * M.margin else { return }
        // Draw in the text column's coordinates; the margins hold rings and marks.
        context.translateBy(x: M.margin, y: 0)
        let size = CGSize(width: size.width - 2 * M.margin, height: size.height)
        let device = model.device
        let widths = motion.widths(for: .device, row: device)
        let starts = MapLens.starts(widths)

        drawRuler(&context, row: device, widths: widths)

        // Callout behind the slab so the slab's front edge overlaps it.
        let tray = motion.trayFrame()
        if let tray, let parent = motion.shownParent, let index = device.items.firstIndex(where: { $0.id == parent }) {
            drawCallout(&context, from: CGRect(x: starts[index], y: M.faceTop, width: widths[index], height: M.face + M.edge),
                        to: tray, material: device.items[index].material)
        }

        // Unselected blocks first so a lifted block's shadow falls on its neighbours.
        let order = device.items.indices.sorted { lhs, rhs in
            motion.lift("d:" + device.items[lhs].id) < motion.lift("d:" + device.items[rhs].id)
        }
        var faces = Path()
        for index in order {
            let item = device.items[index]
            let rect = CGRect(x: starts[index], y: M.faceTop, width: widths[index], height: M.face)
            let face = block(&context, item: item, rect: rect, edge: M.edge, lift: motion.lift("d:" + item.id),
                             first: index == 0, last: index == device.items.count - 1,
                             hovered: motion.hover == .init(row: .device, index: index),
                             selected: !preview && item.id == device.selected && !device.selectionInside,
                             open: !preview && item.id == device.selected && device.selectionInside)
            faces.addPath(face)
        }
        drawSpecular(&context, faces: faces, row: .device)
        if let affected = style.affected {
            if affected.contains(device.id) {
                markAffected(&context, CGRect(x: 0, y: M.faceTop, width: motion.width, height: M.face + M.edge))
            } else {
                for (index, item) in device.items.enumerated() where affected.contains(item.id) {
                    markAffected(&context, CGRect(x: starts[index], y: M.faceTop, width: widths[index], height: M.face + M.edge))
                }
            }
        }

        if let tray, let detail = motion.shownDetail {
            drawTray(&context, row: detail, frame: tray)
        }

        if style.focused { drawFocus(&context, model: model, starts: starts, widths: widths, tray: tray) }
        drawReadout(&context, size: size, model: model)
    }

    // MARK: Blocks

    /// Draws a machined block and returns its face for the light pass.
    @discardableResult
    private func block(_ context: inout GraphicsContext, item: CutawayModel.Item, rect: CGRect, edge: Double,
                       lift: Double, first: Bool, last: Bool, hovered: Bool, selected: Bool, open: Bool = false,
                       labels: Double = 1) -> Path {
        let kerfLeading = first ? 0 : 0.5
        let kerfTrailing = last ? 0 : 0.5
        var rect = rect
        rect.origin.x += kerfLeading
        rect.size.width = max(rect.width - kerfLeading - kerfTrailing, 0.5)
        let rise = M.lift * lift
        let face = CGRect(x: rect.minX, y: rect.minY - rise, width: rect.width, height: rect.height)
        let front = CGRect(x: rect.minX, y: face.maxY, width: rect.width, height: edge + rise)
        let outer = min(5, rect.width / 2)
        let inner = min(1.5, rect.width / 2)
        let leading = first ? outer : inner
        let trailing = last ? outer : inner
        let facePath = Path(roundedRect: face, cornerRadii: .init(topLeading: leading, bottomLeading: 0, bottomTrailing: 0, topTrailing: trailing))
        let frontPath = Path(roundedRect: front, cornerRadii: .init(topLeading: 0, bottomLeading: leading, bottomTrailing: trailing, topTrailing: 0))
        var whole = facePath
        whole.addPath(frontPath)

        if lift > 0.01 {
            context.drawLayer { layer in
                layer.addFilter(.shadow(color: .black.opacity(0.32 * min(lift, 1)), radius: 4 * lift, x: 0, y: 2.5 * lift))
                layer.fill(whole, with: .color(.black.opacity(0.4)))
            }
        }

        switch item.material {
        case let .partition(base, support):
            let color = support ? base.mix(with: style.dark ? .black : .white, by: style.dark ? 0.25 : 0.38) : base
            fillMachined(&context, face: facePath, faceRect: face, front: frontPath, frontRect: front, color: color)
            label(&context, item: item, in: face, color: color, opacity: labels)
        case let .volume(base):
            fillMachined(&context, face: facePath, faceRect: face, front: frontPath, frontRect: front, color: base)
            label(&context, item: item, in: face, color: base, opacity: labels)
        case .unallocated, .unattributed:
            let paper = Color(nsColor: .quaternaryLabelColor)
            context.fill(facePath, with: .color(paper))
            // A second coat darkens the front edge, as on the machined blocks.
            context.fill(frontPath, with: .color(paper))
            context.fill(frontPath, with: .color(paper.opacity(0.6)))
            hatch(&context, face, clip: facePath)
            context.stroke(whole, with: .color(.secondary.opacity(0.5)), lineWidth: 0.75)
            label(&context, item: item, in: face, color: nil, opacity: labels)
        case .filler:
            context.fill(whole, with: .color(Color(nsColor: .quaternaryLabelColor)))
        case .free:
            label(&context, item: item, in: face, color: nil, opacity: labels)
        }

        if style.increasedContrast, item.material != .free {
            context.stroke(whole, with: .color(.primary.opacity(0.6)), lineWidth: 1)
        }
        if hovered, item.material != .free, item.material != .filler {
            context.fill(facePath, with: .color(.white.opacity(style.dark ? 0.09 : 0.13)))
        }
        if selected {
            context.stroke(whole, with: .color(accent), lineWidth: 1.5)
            brackets(&context, around: face.union(front).insetBy(dx: -3, dy: -3))
        } else if open {
            // Pulled out of the slab to show what it holds; the selection
            // itself is marked in the detail below.
            context.stroke(whole, with: .color(.secondary.opacity(0.8)), lineWidth: 1)
        }
        return facePath
    }

    /// Anodised metal: a lit top face, a darker front edge and a bright
    /// chamfer where they meet the light.
    private func fillMachined(_ context: inout GraphicsContext, face: Path, faceRect: CGRect, front: Path, frontRect: CGRect, color: Color) {
        // Deep anodised tones keep white labels above 4.5:1 on the blues.
        let top = color.mix(with: .black, by: style.dark ? 0.16 : 0.1)
        let bottom = color.mix(with: .black, by: style.dark ? 0.34 : 0.28)
        context.fill(face, with: .linearGradient(Gradient(colors: [top, bottom]),
                                                 startPoint: CGPoint(x: faceRect.midX, y: faceRect.minY),
                                                 endPoint: CGPoint(x: faceRect.midX, y: faceRect.maxY)))
        context.fill(front, with: .linearGradient(Gradient(colors: [color.mix(with: .black, by: 0.5), color.mix(with: .black, by: 0.64)]),
                                                  startPoint: CGPoint(x: frontRect.midX, y: frontRect.minY),
                                                  endPoint: CGPoint(x: frontRect.midX, y: frontRect.maxY)))
        if faceRect.width > 4 {
            var chamfer = Path()
            chamfer.move(to: CGPoint(x: faceRect.minX + 2, y: faceRect.minY + 0.75))
            chamfer.addLine(to: CGPoint(x: faceRect.maxX - 2, y: faceRect.minY + 0.75))
            context.stroke(chamfer, with: .color(.white.opacity(style.dark ? 0.28 : 0.5)), lineWidth: 0.75)
        }
        var seam = Path()
        seam.move(to: CGPoint(x: faceRect.minX, y: faceRect.maxY))
        seam.addLine(to: CGPoint(x: faceRect.maxX, y: faceRect.maxY))
        context.stroke(seam, with: .color(.black.opacity(0.18)), lineWidth: 0.5)
    }

    /// Section hatching, the drafting mark for space with nothing in it.
    private func hatch(_ context: inout GraphicsContext, _ rect: CGRect, clip: Path) {
        context.drawLayer { layer in
            layer.clip(to: clip)
            var lines = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                lines.move(to: CGPoint(x: x, y: rect.maxY))
                lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 5
            }
            layer.stroke(lines, with: .color(.secondary.opacity(0.55)), lineWidth: 0.75)
        }
    }

    /// Corner marks around the selection, as on a drawing's detail.
    private func brackets(_ context: inout GraphicsContext, around rect: CGRect) {
        let arm = min(6, rect.width / 2)
        var marks = Path()
        for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0), (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                 (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0), (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
            marks.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
            marks.addLine(to: corner)
            marks.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
        }
        context.stroke(marks, with: .color(accent), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
    }

    private func label(_ context: inout GraphicsContext, item: CutawayModel.Item, in face: CGRect, color: Color?, opacity: Double) {
        let room = face.width - 12
        guard room > 18, opacity > 0.01 else { return }
        var context = context
        context.opacity *= opacity
        let ink = color.map { inkColor(on: $0, context: context) } ?? Color.primary
        let size = context.resolve(Text(DisplayBytes.short(item.bytes)).font(.system(size: 10).monospacedDigit()).foregroundStyle(ink.opacity(0.85)))
        let title = context.resolve(Text(item.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(ink))
        let titleSize = title.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 20))
        let sizeSize = size.measure(in: CGSize(width: CGFloat.greatestFiniteMagnitude, height: 20))
        let x = face.minX + 6
        if titleSize.width <= room, sizeSize.width <= room, face.height >= 26 {
            context.draw(title, at: CGPoint(x: x, y: face.midY - 1), anchor: .bottomLeading)
            context.draw(size, at: CGPoint(x: x, y: face.midY + 1), anchor: .topLeading)
        } else if titleSize.width + 6 + sizeSize.width <= room {
            context.draw(title, at: CGPoint(x: x, y: face.midY), anchor: .leading)
            context.draw(size, at: CGPoint(x: x + titleSize.width + 6, y: face.midY + 0.5), anchor: .leading)
        } else if titleSize.width <= room {
            context.draw(title, at: CGPoint(x: x, y: face.midY), anchor: .leading)
        } else if sizeSize.width <= room {
            context.draw(size, at: CGPoint(x: x, y: face.midY), anchor: .leading)
        }
    }

    /// White or near-black, whichever reads better on the block's face.
    private func inkColor(on color: Color, context: GraphicsContext) -> Color {
        let resolved = color.mix(with: .black, by: style.dark ? 0.25 : 0.19).resolve(in: context.environment)
        let luminance = 0.2126 * Double(resolved.linearRed) + 0.7152 * Double(resolved.linearGreen) + 0.0722 * Double(resolved.linearBlue)
        let againstWhite = 1.05 / (luminance + 0.05)
        let againstBlack = (luminance + 0.05) / 0.05
        return againstWhite >= againstBlack ? .white : Color(white: 0.08)
    }

    /// A work lamp over the bench: a soft highlight that follows the pointer.
    private func drawSpecular(_ context: inout GraphicsContext, faces: Path, row: CutawayMotion.RowKey) {
        guard let pointer = motion.pointer, motion.hover?.row == row else { return }
        let strength = motion.strength(row)
        context.drawLayer { layer in
            layer.clip(to: faces)
            layer.blendMode = .plusLighter
            let center = CGPoint(x: pointer.x, y: M.faceTop - 6)
            layer.fill(Path(CGRect(x: pointer.x - 140, y: 0, width: 280, height: M.slabBottom + 10)),
                       with: .radialGradient(Gradient(colors: [.white.opacity((style.dark ? 0.16 : 0.24) * max(strength, 0.5)), .clear]),
                                             center: center, startRadius: 0, endRadius: 110))
        }
    }

    // MARK: Scale

    private func drawRuler(_ context: inout GraphicsContext, row: CutawayModel.Row, widths: [Double]) {
        let width = motion.width
        let ticks = motion.lens.ticks(for: row.extents, widths: widths)
        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: M.rulerBottom))
        baseline.addLine(to: CGPoint(x: width, y: M.rulerBottom))
        context.stroke(baseline, with: .color(.secondary.opacity(0.45)), lineWidth: 0.5)
        for tick in ticks {
            var mark = Path()
            let length = 2.5 + 4.5 * tick.label
            mark.move(to: CGPoint(x: tick.x, y: M.rulerBottom - length))
            mark.addLine(to: CGPoint(x: tick.x, y: M.rulerBottom))
            context.stroke(mark, with: .color(.secondary.opacity(0.75 * tick.mark)), lineWidth: 0.75)
        }
        // Labels by importance: the largest round steps claim space first.
        var placed: [CGRect] = []
        let total = row.totalBytes
        let ends = [MapLens.Tick(bytes: 0, x: 0, mark: 1, label: 1), MapLens.Tick(bytes: total, x: width, mark: 1, label: 1)]
        let candidates = ends + ticks.filter { $0.label > 0.05 && $0.bytes != 0 }
            .sorted { MapLens.rank(of: $0.bytes) > MapLens.rank(of: $1.bytes) }
        for tick in candidates {
            let text = context.resolve(Text(tick.bytes == 0 ? "0" : DisplayBytes.short(tick.bytes))
                .font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary))
            let size = text.measure(in: CGSize(width: 200, height: 20))
            var frame = CGRect(x: tick.x - size.width / 2, y: 0, width: size.width, height: size.height)
            frame.origin.x = min(max(frame.minX, 0), max(width - size.width, 0))
            guard !placed.contains(where: { $0.insetBy(dx: -5, dy: 0).intersects(frame) }) else { continue }
            placed.append(frame)
            var faded = context
            faded.opacity = tick.label
            faded.draw(text, in: frame)
        }
    }

    // MARK: Detail

    private func drawCallout(_ context: inout GraphicsContext, from parent: CGRect, to tray: CGRect, material: CutawayModel.Material) {
        let p = min(max(motion.unfold.value, 0), 1)
        guard p > 0.01 else { return }
        var shape = Path()
        shape.move(to: CGPoint(x: parent.minX, y: parent.maxY))
        shape.addLine(to: CGPoint(x: parent.maxX, y: parent.maxY))
        shape.addLine(to: CGPoint(x: tray.maxX, y: tray.minY))
        shape.addLine(to: CGPoint(x: tray.minX, y: tray.minY))
        shape.closeSubpath()
        let tint: Color = switch material {
        case let .partition(color, _), let .volume(color): color
        default: .secondary
        }
        context.fill(shape, with: .linearGradient(Gradient(colors: [tint.opacity(0.22 * p), tint.opacity(0.06 * p)]),
                                                  startPoint: CGPoint(x: 0, y: parent.maxY), endPoint: CGPoint(x: 0, y: tray.minY)))
        var lines = Path()
        lines.move(to: CGPoint(x: parent.minX, y: parent.maxY))
        lines.addLine(to: CGPoint(x: tray.minX, y: tray.minY))
        lines.move(to: CGPoint(x: parent.maxX, y: parent.maxY))
        lines.addLine(to: CGPoint(x: tray.maxX, y: tray.minY))
        context.stroke(lines, with: .color(.secondary.opacity(0.6 * p)), lineWidth: 0.75)
    }

    private func drawTray(_ context: inout GraphicsContext, row: CutawayModel.Row, frame: CGRect) {
        let p = min(max(motion.unfold.value, 0), 1)
        guard frame.width > 1, frame.height > 1 else { return }
        var context = context
        context.opacity = min(1, p * 1.4)
        let scale = frame.width / max(motion.width, 1)
        let widths = motion.widths(for: .detail, row: row).map { $0 * scale }
        let starts = MapLens.starts(widths).map { $0 + frame.minX }
        let height = frame.height
        let faceHeight = M.trayFace * height / (M.trayFace + M.trayEdge)
        let edge = height - faceHeight

        // The tray: a container's walls with its free space as open floor.
        let walls = Path(roundedRect: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height), cornerRadius: 5)
        context.fill(walls, with: .color(.primary.opacity(style.dark ? 0.07 : 0.045)))
        context.stroke(walls, with: .color(row.selectedWhole ? accent : .secondary.opacity(0.55)), lineWidth: row.selectedWhole ? 1.5 : 0.75)

        let inset = 3.0 * p
        let order = row.items.indices.sorted { motion.lift("x:" + row.items[$0].id) < motion.lift("x:" + row.items[$1].id) }
        var faces = Path()
        // Labels wait until the tray has nearly opened, so a folding tray
        // never smears text.
        let labels = min(max((p - 0.72) / 0.28, 0), 1)
        for index in order {
            let item = row.items[index]
            let drop = motion.drop(item.id)
            let rect = CGRect(x: starts[index] + (index == 0 ? inset : 0), y: frame.minY + inset - 9 * drop,
                              width: max(widths[index] - (index == 0 ? inset : 0) - (index == row.items.count - 1 ? inset : 0), 0),
                              height: max(faceHeight - inset * 1.5, 0))
            var placed = context
            placed.opacity *= 1 - min(max(drop, 0), 1)
            faces.addPath(block(&placed, item: item, rect: rect, edge: max(edge - inset * 0.5, 0), lift: motion.lift("x:" + item.id),
                                first: index == 0, last: index == row.items.count - 1,
                                hovered: motion.hover == .init(row: .detail, index: index),
                                selected: !preview && item.id == row.selected, labels: labels))
        }
        drawSpecular(&context, faces: faces, row: .detail)
        if let affected = style.affected {
            if affected.contains(row.id) {
                markAffected(&context, frame, cornerRadius: 5)
            }
            for (index, item) in row.items.enumerated() where affected.contains(item.id) {
                markAffected(&context, CGRect(x: starts[index], y: frame.minY, width: widths[index], height: frame.height))
            }
        } else if p > 0.95 {
            drawLimits(&context, row: row, starts: starts, widths: widths, below: frame.maxY + 3.5)
        }
    }

    /// Marks a part an operation affects with hatching and a dashed
    /// outline, so it reads without colour as well.
    private func markAffected(_ context: inout GraphicsContext, _ rect: CGRect, cornerRadius: Double = 2) {
        let shape = Path(roundedRect: rect, cornerRadius: cornerRadius)
        context.drawLayer { layer in
            layer.clip(to: shape)
            var lines = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX {
                lines.move(to: CGPoint(x: x, y: rect.maxY))
                lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                x += 4
            }
            layer.stroke(lines, with: .color(accent.opacity(0.5)), lineWidth: 1)
        }
        context.stroke(Path(roundedRect: rect.insetBy(dx: -2.5, dy: -2.5), cornerRadius: cornerRadius + 2.5),
                       with: .color(accent), style: StrokeStyle(lineWidth: 1.5, dash: [4, 2.5]))
    }

    /// Dimension lines under the tray for the volume the readout describes:
    /// its reserve under its own block, and under the shared free floor how
    /// much of it the volume's quota still lets it take.
    private func drawLimits(_ context: inout GraphicsContext, row: CutawayModel.Row, starts: [Double], widths: [Double], below y: Double) {
        guard row.kind == .container, let index = limitsSubject(in: row),
              let limits = row.items[index].limits, case let .volume(color) = row.items[index].material else { return }
        let item = row.items[index]
        let ink = color.mix(with: style.dark ? .white : .black, by: 0.15)
        if let reserve = limits.reserve, item.bytes > 0 {
            let share = min(Double(reserve) / Double(item.bytes), 1)
            dimension(&context, from: starts[index], to: starts[index] + widths[index] * share, y: y, ink: ink, open: false)
        }
        if let quota = limits.quota, let floor = row.items.firstIndex(where: { $0.material == .free }), row.items[floor].bytes > 0 {
            let headroom = quota > item.bytes ? quota - item.bytes : 0
            let free = row.items[floor].bytes
            let share = min(Double(headroom) / Double(free), 1)
            dimension(&context, from: starts[floor], to: starts[floor] + widths[floor] * share, y: y, ink: ink, open: headroom > free)
        }
    }

    /// The tray volume whose limits are drawn: the one under the pointer,
    /// else the selected one while the pointer is elsewhere.
    private func limitsSubject(in row: CutawayModel.Row) -> Int? {
        if let hover = motion.hover {
            guard hover.row == .detail, row.items.indices.contains(hover.index) else { return nil }
            return row.items[hover.index].limits == nil ? nil : hover.index
        }
        guard let selected = row.selected, let index = row.items.firstIndex(where: { $0.id == selected }) else { return nil }
        return row.items[index].limits == nil ? nil : index
    }

    /// A drafting dimension: end stops joined by a line. An open end has an
    /// arrow instead, for a length that runs on past what is drawn.
    private func dimension(_ context: inout GraphicsContext, from start: Double, to end: Double, y: Double, ink: Color, open: Bool) {
        var path = Path()
        path.move(to: CGPoint(x: start, y: y - 3))
        path.addLine(to: CGPoint(x: start, y: y + 3))
        if end - start >= 2 {
            path.move(to: CGPoint(x: start, y: y))
            path.addLine(to: CGPoint(x: end, y: y))
            if open {
                // The barbs stay within the line on a very short span.
                let barb = min(4, end - start)
                path.move(to: CGPoint(x: end - barb, y: y - 2.5))
                path.addLine(to: CGPoint(x: end, y: y))
                path.addLine(to: CGPoint(x: end - barb, y: y + 2.5))
            } else {
                path.move(to: CGPoint(x: end, y: y - 3))
                path.addLine(to: CGPoint(x: end, y: y + 3))
            }
        }
        context.stroke(path, with: .color(ink), style: StrokeStyle(lineWidth: 1, lineCap: .round, lineJoin: .round))
    }

    // MARK: Focus and readout

    private func drawFocus(_ context: inout GraphicsContext, model: CutawayModel, starts: [Double], widths: [Double], tray: CGRect?) {
        var ring: CGRect?
        if let detail = motion.shownDetail, let tray, detail.selected != nil || detail.selectedWhole {
            if let selected = detail.selected, let index = detail.items.firstIndex(where: { $0.id == selected }) {
                let scale = tray.width / max(motion.width, 1)
                let w = motion.widths(for: .detail, row: detail).map { $0 * scale }
                ring = CGRect(x: tray.minX + MapLens.starts(w)[index], y: tray.minY - M.lift, width: w[index], height: tray.height + M.lift)
            } else {
                ring = tray
            }
        } else if let selected = model.device.selected, let index = model.device.items.firstIndex(where: { $0.id == selected }) {
            ring = CGRect(x: starts[index], y: M.faceTop - M.lift, width: widths[index], height: M.face + M.edge + M.lift)
        } else {
            ring = CGRect(x: 0, y: M.faceTop, width: motion.width, height: M.face + M.edge)
        }
        guard let ring else { return }
        context.stroke(Path(roundedRect: ring.insetBy(dx: -5, dy: -5), cornerRadius: 7),
                       with: .color(Color(nsColor: .keyboardFocusIndicatorColor)), lineWidth: 3)
    }

    private func drawReadout(_ context: inout GraphicsContext, size: CGSize, model: CutawayModel) {
        let y = size.height - M.readout
        if let caption = style.caption {
            let text = context.resolve(Text(caption).font(.system(size: 11)).foregroundStyle(.secondary))
            context.draw(text, in: CGRect(x: 0, y: y, width: size.width, height: M.readout))
            return
        }
        let line = readout(model: model)
        // Each side takes its longest wording that fits; only the last one
        // may end in an ellipsis. The facts are placed first, since the
        // enlargement is what the line exists to say.
        func fitting(_ texts: [Text], width: Double) -> (GraphicsContext.ResolvedText, Double) {
            let unbounded = CGSize(width: .greatestFiniteMagnitude, height: M.readout)
            let resolved = texts.map { context.resolve($0) }
            let chosen = resolved.first { $0.measure(in: unbounded).width <= width } ?? resolved[resolved.count - 1]
            return (chosen, min(chosen.measure(in: unbounded).width, width))
        }
        let (right, rightWidth) = fitting(line.facts.map { Text($0).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary) },
                                          width: size.width * 0.62)
        context.draw(right, in: CGRect(x: size.width - rightWidth, y: y, width: rightWidth, height: M.readout))
        let leftWidth = max(size.width - rightWidth - 12, 0)
        let (left, _) = fitting(line.titles.map { Text($0).font(.system(size: 11, weight: .medium)).foregroundStyle(.primary) },
                                width: leftWidth)
        context.draw(left, in: CGRect(x: 0, y: y, width: leftWidth, height: M.readout))
    }

    /// One readout line, each side as wordings from longest to shortest.
    struct Readout: Equatable {
        var titles: [String]
        var facts: [String]
    }

    /// The caliper display: what is under the pointer, else the selection,
    /// else the device. Exact figures stay in the table below.
    func readout(model: CutawayModel) -> Readout {
        if let hover = motion.hover, let item = motion.item(hover) {
            return describe(item, row: hover.row == .device ? model.device : motion.shownDetail ?? model.device, key: hover.row)
        }
        if let detail = motion.shownDetail, let selected = detail.selected, let item = detail.items.first(where: { $0.id == selected }) {
            return describe(item, row: detail, key: .detail)
        }
        if let detail = motion.shownDetail, detail.selectedWhole {
            return Readout(titles: [detail.title], facts: [detail.summary])
        }
        if let selected = model.device.selected, let item = model.device.items.first(where: { $0.id == selected }) {
            return describe(item, row: model.device, key: .device)
        }
        // At rest, name every partition, including the slivers too thin to
        // read; in a narrow window the sizes give way first, then the list
        // is cut between names.
        let parts = model.device.items.filter { !$0.isSpace }
        let sized = parts.map { "\($0.title) \(DisplayBytes.short($0.bytes))" }.joined(separator: " · ")
        return Readout(titles: [sized] + ReadoutWordings.list(parts.map(\.title)),
                       facts: [String(localized: "\(parts.count) partitions")])
    }

    private func describe(_ item: CutawayModel.Item, row: CutawayModel.Row, key: CutawayMotion.RowKey) -> Readout {
        var titles = [item.title]
        if let kind = item.kind { titles.insert("\(item.title) — \(kind)", at: 0) }
        var measure: String
        var short: String?
        switch item.material {
        case .free where row.kind == .container:
            measure = row.summary
        case .free:
            measure = String(localized: "\(DisplayBytes.short(item.bytes)) free")
        case .volume where row.kind == .container:
            measure = String(localized: "\(DisplayBytes.short(item.bytes)) used")
            if let limits = item.limits {
                // The limits give way first; the container section lists them.
                short = measure
                measure = ([measure] + Self.describe(limits)).joined(separator: " · ")
            }
        default:
            measure = DisplayBytes.short(item.bytes)
            if let offset = item.offset {
                // The offset gives way first; the table below keeps it.
                short = measure
                measure = String(localized: "\(DisplayBytes.short(item.bytes)) at \(Self.offset(offset))")
            }
        }
        var enlarged: String?
        if let index = row.items.firstIndex(of: item) {
            let drawn = motion.widths(for: key, row: row)[index]
            let ratio = drawn / trueWidth(item, in: row)
            if ratio >= 4, ratio.isFinite {
                enlarged = String(localized: "drawn \(Self.magnification(ratio))× larger")
            }
        }
        // The enlargement is the point of the line, so it stays when the
        // measure gives way; the last wording is a bare fact.
        return Readout(titles: titles, facts: ReadoutWordings.facts(measure: measure, short: short, enlarged: enlarged))
    }

    static func offset(_ bytes: UInt64) -> String { bytes == 0 ? "0" : DisplayBytes.short(bytes) }

    static func describe(_ limits: CutawayModel.Limits) -> [String] {
        var parts: [String] = []
        if let quota = limits.quota { parts.append(String(localized: "quota \(DisplayBytes.short(quota))")) }
        if let reserve = limits.reserve { parts.append(String(localized: "reserve \(DisplayBytes.short(reserve))")) }
        return parts
    }

    /// Two significant figures: 93, 4,300, 120,000.
    static func magnification(_ ratio: Double) -> String {
        let digits = max(0, Int(log10(ratio)) - 1)
        let unit = pow(10, Double(digits))
        return Int((ratio / unit).rounded() * unit).formatted()
    }

    private func trueWidth(_ item: CutawayModel.Item, in row: CutawayModel.Row) -> Double {
        let total = Double(row.totalBytes)
        guard total > 0 else { return 1 }
        return max(Double(item.bytes) / total * motion.width, 1e-9)
    }
}

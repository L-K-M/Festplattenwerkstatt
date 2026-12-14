import AppKit
import StorageCore
import SwiftUI

/// Der Rohling: the new image as a blank cartridge whose height is its
/// logical size on a log scale from 128 MB to 4 TB. Dragging its lip sizes
/// it, snapping to the presets; the size field stays the primary control.
/// An ASIF is glass with the starting file at the bottom, a raw image is
/// solid because its file is as long as the image from the start, and an
/// encrypted image wears a hatched lid. A saved image is sealed.
struct ImageBlankView: View {
    let bytes: UInt64
    /// The size beside the lip, in the draft's own unit.
    let label: String
    let range: ClosedRange<UInt64>
    let format: ImageFormat
    let encrypted: Bool
    let sealed: Bool
    let enabled: Bool
    let binaryUnits: Bool
    /// A size chosen by dragging, with the unit to show it in.
    let choose: (UInt64, ImageUnit) -> Void
    /// One detent up or down, for VoiceOver's adjustable action.
    let step: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var dragging = false
    @State private var snapped: UInt64?

    static let size = CGSize(width: 214, height: 300)

    var body: some View {
        let position = BlankScale.position(of: bytes)
        BlankDrawing(position: position, fill: format == .raw ? 1 : 0, lid: encrypted || sealed ? 1 : 0,
                     seal: sealed ? 1 : 0, range: range, detents: BlankScale.detents(binary: binaryUnits), label: label, beyond: bytes > BlankScale.maximum,
                     hatchedLid: encrypted, dragging: dragging, crossfade: reduceMotion, enabled: enabled,
                     dark: colorScheme == .dark, increasedContrast: contrast == .increased)
            .animation(dragging || reduceMotion ? nil : .smooth(duration: 0.3), value: position)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .easeInOut(duration: 0.4), value: format)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.35, bounce: 0.2), value: encrypted || sealed)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0.35), value: sealed)
            .frame(width: Self.size.width, height: Self.size.height)
            .contentShape(Rectangle())
            .gesture(drag, isEnabled: enabled)
            .pointerStyle(enabled ? .rowResize : nil)
            .accessibilityElement()
            .accessibilityLabel(Text("Image Size"))
            .accessibilityValue(Text(spokenValue))
            .accessibilityHint(Text("Steps between common sizes. The size field takes any size."))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(true)
                case .decrement: step(false)
                @unknown default: break
                }
            }
    }

    /// The size, then what the drawing shows that the value alone would
    /// not: the hatched lid and the seal.
    private var spokenValue: String {
        var parts = [label]
        if encrypted { parts.append(String(localized: "Encrypted")) }
        if sealed { parts.append(String(localized: "Saved")) }
        return parts.joined(separator: ", ")
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                dragging = true
                let raw = BlankGeometry.position(atY: value.location.y)
                // Holding Option sizes freely, without the detents.
                let free = NSEvent.modifierFlags.contains(.option)
                let detent = free ? nil : BlankScale.detent(near: raw, length: BlankGeometry.travel, binary: binaryUnits, in: range)
                if detent != snapped {
                    if detent != nil { WorkshopSounds.detent() }
                    snapped = detent
                }
                if let detent {
                    choose(detent, BlankScale.unit(for: detent, binary: binaryUnits))
                } else {
                    let size = BlankScale.rounded(BlankScale.bytes(at: raw), binary: binaryUnits, in: range)
                    choose(size.bytes, size.unit)
                }
            }
            .onEnded { _ in
                dragging = false
                snapped = nil
            }
    }
}

/// Where things sit in the blank's drawing.
enum BlankGeometry {
    static let top = 16.0
    static let bottom = 284.0
    /// The body never shrinks below this, so even 128 MB is an object.
    static let minimumBody = 14.0
    static let travel = bottom - top - minimumBody
    static let scaleX = 60.0
    static let slot = (x: 66.0, width: 70.0)
    static let lipOverhang = 5.0

    static func y(of position: Double) -> Double {
        bottom - minimumBody - min(max(position, 0), 1) * travel
    }

    static func position(atY y: Double) -> Double {
        min(max((bottom - minimumBody - y) / travel, 0), 1)
    }
}

/// The drawing, animatable so the body's height, the solid fill, the lid
/// and the seal move smoothly between states.
private struct BlankDrawing: View, @MainActor Animatable {
    var position: Double
    var fill: Double
    var lid: Double
    var seal: Double
    let range: ClosedRange<UInt64>
    let detents: [UInt64]
    let label: String
    let beyond: Bool
    let hatchedLid: Bool
    let dragging: Bool
    let crossfade: Bool
    let enabled: Bool
    let dark: Bool
    let increasedContrast: Bool

    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>> {
        get { AnimatablePair(AnimatablePair(position, fill), AnimatablePair(lid, seal)) }
        set {
            position = newValue.first.first
            fill = newValue.first.second
            lid = newValue.second.first
            seal = newValue.second.second
        }
    }

    var body: some View {
        Canvas { context, size in
            let accent = Color.accentColor
            let ink = Color.primary
            let faint = ink.opacity(increasedContrast ? 0.6 : 0.35)
            let g = BlankGeometry.self
            let slot = CGRect(x: g.slot.x, y: g.top - 6, width: g.slot.width, height: g.bottom - g.top + 6)

            // The scale: labelled decades, minor marks at 2× and 5×, and a
            // notch for every size the lip snaps to.
            var spine = Path()
            spine.move(to: CGPoint(x: g.scaleX, y: g.y(of: 0)))
            spine.addLine(to: CGPoint(x: g.scaleX, y: g.y(of: 1)))
            context.stroke(spine, with: .color(faint), lineWidth: 1)
            for mark in BlankScale.marks {
                let y = g.y(of: BlankScale.position(of: mark))
                var tick = Path()
                tick.move(to: CGPoint(x: g.scaleX - 6, y: y))
                tick.addLine(to: CGPoint(x: g.scaleX, y: y))
                context.stroke(tick, with: .color(faint), lineWidth: 1)
                context.draw(Text(DisplayBytes.short(mark)).font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary),
                             at: CGPoint(x: g.scaleX - 9, y: y), anchor: .trailing)
            }
            var minor = Path()
            for decade in [100_000_000.0, 1e9, 1e10, 1e11, 1e12] {
                for factor in [2.0, 5.0] {
                    let bytes = decade * factor
                    guard bytes > Double(BlankScale.minimum), bytes < Double(BlankScale.maximum) else { continue }
                    let y = g.y(of: BlankScale.position(of: UInt64(bytes)))
                    minor.move(to: CGPoint(x: g.scaleX - 3, y: y))
                    minor.addLine(to: CGPoint(x: g.scaleX, y: y))
                }
            }
            context.stroke(minor, with: .color(faint.opacity(0.7)), lineWidth: 0.75)
            for detent in detents where range.contains(detent) {
                let y = g.y(of: BlankScale.position(of: detent))
                var notch = Path()
                notch.move(to: CGPoint(x: g.scaleX + 1, y: y - 2.5))
                notch.addLine(to: CGPoint(x: g.scaleX + 4.5, y: y))
                notch.addLine(to: CGPoint(x: g.scaleX + 1, y: y + 2.5))
                notch.closeSubpath()
                context.fill(notch, with: .color(accent.opacity(0.8)))
            }

            // The slot for the whole scale, with sizes above what this file
            // system can take hatched out. Below its minimum the lip simply
            // stops, and the size field says why.
            let slotShape = Path(roundedRect: slot, cornerRadius: 6)
            context.fill(slotShape, with: .color(ink.opacity(dark ? 0.06 : 0.035)))
            context.stroke(slotShape, with: .color(faint), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            let high = g.y(of: BlankScale.position(of: range.upperBound))
            var excluded: [CGRect] = []
            if range.upperBound < BlankScale.maximum {
                excluded.append(CGRect(x: slot.minX, y: slot.minY, width: slot.width, height: max(high - slot.minY, 0)))
            }
            for band in excluded where band.height > 1 {
                context.drawLayer { layer in
                    layer.clip(to: Path(band))
                    layer.stroke(Self.hatch(band, spacing: 5), with: .color(faint.opacity(0.8)), lineWidth: 0.75)
                }
            }

            // The body: glass for an ASIF, filled solid for a raw image.
            let top = g.y(of: position)
            let body = CGRect(x: g.slot.x, y: top, width: g.slot.width, height: g.bottom - top)
            let bodyShape = Path(roundedRect: body, cornerRadius: 5)
            let opacity = enabled ? 1.0 : 0.45
            context.fill(bodyShape, with: .color(accent.opacity((dark ? 0.2 : 0.12) * opacity)))
            if crossfade {
                context.fill(bodyShape, with: .color(accent.opacity(0.72 * fill * opacity)))
            } else if fill > 0 {
                let height = body.height * fill
                let solid = CGRect(x: body.minX, y: body.maxY - height, width: body.width, height: height)
                context.drawLayer { layer in
                    layer.clip(to: bodyShape)
                    layer.fill(Path(solid), with: .color(accent.opacity(0.72 * opacity)))
                }
            }
            // The file an ASIF starts as: a sliver at the bottom.
            if fill < 1 {
                let sliver = CGRect(x: body.minX + 3, y: body.maxY - 5, width: body.width - 6, height: 2.5)
                context.fill(Path(roundedRect: sliver, cornerRadius: 1), with: .color(accent.opacity(0.95 * (1 - fill) * opacity)))
            }
            // A sheen down the left edge reads as glass.
            let sheen = CGRect(x: body.minX + 4, y: body.minY + 6, width: 5, height: max(body.height - 12, 0))
            context.fill(Path(roundedRect: sheen, cornerRadius: 2.5),
                         with: .linearGradient(Gradient(colors: [.white.opacity(dark ? 0.22 : 0.55), .white.opacity(0)]),
                                               startPoint: CGPoint(x: sheen.minX, y: sheen.minY), endPoint: CGPoint(x: sheen.maxX, y: sheen.maxY)))
            context.stroke(bodyShape, with: .color(accent.opacity(0.85 * opacity)), lineWidth: increasedContrast ? 1.75 : 1.25)

            // The lid: it slides down onto the body, hatched when the
            // image is encrypted. With Reduce Motion it fades in place.
            if lid > 0.001 {
                let lift = crossfade ? 0 : (1 - lid) * 18
                let cap = CGRect(x: body.minX - 2, y: top - 11 - lift, width: body.width + 4, height: 11)
                let capShape = Path(roundedRect: cap, cornerRadius: 3)
                let capOpacity = crossfade ? lid : min(lid * 1.4, 1)
                context.drawLayer { layer in
                    layer.opacity = capOpacity
                    layer.fill(capShape, with: .color(dark ? Color(white: 0.28) : Color(white: 0.9)))
                    if hatchedLid {
                        layer.drawLayer { inner in
                            inner.clip(to: capShape)
                            inner.stroke(Self.hatch(cap, spacing: 3.5), with: .color(accent.opacity(0.9)), lineWidth: 1)
                        }
                    }
                    layer.stroke(capShape, with: .color(accent.opacity(0.9)), lineWidth: 1.25)
                }
            }

            // The seal: a band across lid and body once the image is saved.
            if seal > 0.001 {
                let band = CGRect(x: body.minX - 3, y: top - 4, width: body.width + 6, height: 9)
                context.drawLayer { layer in
                    layer.opacity = seal
                    layer.fill(Path(roundedRect: band, cornerRadius: 2), with: .color(accent))
                    layer.draw(Text(Image(systemName: "checkmark")).font(.system(size: 7, weight: .black)).foregroundStyle(.white),
                               at: CGPoint(x: band.midX, y: band.midY))
                }
            }

            // The lip, the handle for dragging.
            if lid < 0.999 {
                let lip = CGRect(x: body.minX - g.lipOverhang, y: top - 3, width: body.width + 2 * g.lipOverhang, height: 6)
                let lipShape = Path(roundedRect: lip, cornerRadius: 3)
                context.drawLayer { layer in
                    layer.opacity = 1 - lid
                    layer.fill(lipShape, with: .color(dragging ? accent : (dark ? Color(white: 0.42) : Color(white: 0.97))))
                    layer.stroke(lipShape, with: .color(accent.opacity(0.9)), lineWidth: 1)
                    var grip = Path()
                    for offset in [-6.0, 0, 6] {
                        grip.move(to: CGPoint(x: lip.midX + offset, y: lip.minY + 1.75))
                        grip.addLine(to: CGPoint(x: lip.midX + offset, y: lip.maxY - 1.75))
                    }
                    layer.stroke(grip, with: .color(dragging ? .white : accent.opacity(0.8)), lineWidth: 1)
                }
            }
            if beyond {
                var arrow = Path()
                arrow.move(to: CGPoint(x: body.midX - 6, y: g.top - 2))
                arrow.addLine(to: CGPoint(x: body.midX, y: g.top - 8))
                arrow.addLine(to: CGPoint(x: body.midX + 6, y: g.top - 2))
                context.stroke(arrow, with: .color(accent), lineWidth: 1.5)
            }

            // The size, beside the lip.
            let labelY = min(max(top, g.top + 6), g.bottom - 8)
            context.draw(Text(label).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(ink.opacity(enabled ? 1 : 0.5)),
                         at: CGPoint(x: body.maxX + g.lipOverhang + 6, y: labelY), anchor: .leading)
        }
        .accessibilityHidden(true)
    }

    /// Diagonal lines filling a rectangle.
    static func hatch(_ rect: CGRect, spacing: Double) -> Path {
        var path = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
        return path
    }
}

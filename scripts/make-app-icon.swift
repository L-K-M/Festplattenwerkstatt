// Renders the Festplattenwerkstatt app icon into an asset catalog.
//
//   swift scripts/make-app-icon.swift App/Assets.xcassets/AppIcon.appiconset
//
// The drawing is vector, so each size is rendered directly rather than
// downscaled. Run it only when the design changes; the PNGs are checked in.

import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// A cog outline: trapezoidal teeth around a hub.
private func gearPath(center: CGPoint, radius: CGFloat, teeth: Int) -> CGPath {
    let path = CGMutablePath()
    let root = radius * 0.78
    let step = CGFloat.pi * 2 / CGFloat(teeth)
    for i in 0..<teeth {
        let a0 = CGFloat(i) * step
        let a1 = a0 + step * 0.30
        let a2 = a0 + step * 0.50
        let a3 = a0 + step * 0.80
        let p0 = CGPoint(x: center.x + cos(a0) * root, y: center.y + sin(a0) * root)
        let p1 = CGPoint(x: center.x + cos(a1) * radius, y: center.y + sin(a1) * radius)
        let p2 = CGPoint(x: center.x + cos(a2) * radius, y: center.y + sin(a2) * radius)
        let p3 = CGPoint(x: center.x + cos(a3) * root, y: center.y + sin(a3) * root)
        if i == 0 { path.move(to: p0) } else { path.addLine(to: p0) }
        path.addLine(to: p1)
        path.addLine(to: p2)
        path.addLine(to: p3)
    }
    path.closeSubpath()
    return path
}

private func drawIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setAllowsAntialiasing(true)
    ctx.interpolationQuality = .high

    let inset = s * 0.055
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.2237
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Tile with a drop shadow.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.014), blur: s * 0.035, color: color(0, 0, 0, 0.38))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0.07, 0.10, 0.14))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Slate background.
    if let background = CGGradient(colorsSpace: space,
                                   colors: [color(0.23, 0.29, 0.36), color(0.06, 0.09, 0.13)] as CFArray,
                                   locations: [0, 1]) {
        ctx.drawLinearGradient(background, start: CGPoint(x: rect.minX, y: rect.maxY),
                               end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    }

    // Brushed platter.
    let center = CGPoint(x: s * 0.46, y: s * 0.55)
    let platter = s * 0.30
    if let metal = CGGradient(colorsSpace: space,
                              colors: [color(0.97, 0.98, 0.99), color(0.78, 0.83, 0.88), color(0.52, 0.58, 0.65)] as CFArray,
                              locations: [0, 0.55, 1]) {
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: center.x - platter, y: center.y - platter,
                                  width: platter * 2, height: platter * 2))
        ctx.clip()
        ctx.drawRadialGradient(metal, startCenter: CGPoint(x: center.x - platter * 0.35, y: center.y + platter * 0.4),
                               startRadius: 0, endCenter: center, endRadius: platter * 1.25, options: [])
        ctx.restoreGState()
    }

    // Grooves.
    ctx.setLineWidth(s * 0.006)
    ctx.setStrokeColor(color(0.20, 0.25, 0.31, 0.45))
    for factor in [0.92, 0.80, 0.68, 0.55] as [CGFloat] {
        ctx.strokeEllipse(in: CGRect(x: center.x - platter * factor, y: center.y - platter * factor,
                                     width: platter * factor * 2, height: platter * factor * 2))
    }

    // Amber arc: the one accent, marking activity.
    ctx.setLineWidth(s * 0.022)
    ctx.setLineCap(.round)
    ctx.setStrokeColor(color(0.91, 0.64, 0.24))
    ctx.addArc(center: center, radius: platter * 0.86, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
    ctx.strokePath()

    // Spindle.
    ctx.setFillColor(color(0.13, 0.17, 0.22))
    ctx.fillEllipse(in: CGRect(x: center.x - platter * 0.15, y: center.y - platter * 0.15,
                               width: platter * 0.30, height: platter * 0.30))
    ctx.setFillColor(color(0.42, 0.48, 0.55))
    ctx.fillEllipse(in: CGRect(x: center.x - platter * 0.09, y: center.y - platter * 0.09,
                               width: platter * 0.18, height: platter * 0.18))

    // Workshop gear.
    let gearCenter = CGPoint(x: s * 0.74, y: s * 0.27)
    let gearRadius = s * 0.14
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.008), blur: s * 0.02, color: color(0, 0, 0, 0.4))
    ctx.addPath(gearPath(center: gearCenter, radius: gearRadius, teeth: 8))
    ctx.setFillColor(color(0.91, 0.64, 0.24))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.setFillColor(color(0.10, 0.13, 0.17))
    ctx.fillEllipse(in: CGRect(x: gearCenter.x - gearRadius * 0.34, y: gearCenter.y - gearRadius * 0.34,
                               width: gearRadius * 0.68, height: gearRadius * 0.68))
    ctx.setFillColor(color(0.91, 0.64, 0.24))
    ctx.fillEllipse(in: CGRect(x: gearCenter.x - gearRadius * 0.16, y: gearCenter.y - gearRadius * 0.16,
                               width: gearRadius * 0.32, height: gearRadius * 0.32))

    ctx.restoreGState()
    return ctx.makeImage()
}

private func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

private struct Slot {
    let name: String
    let pixels: Int
}

private let slots: [Slot] = [
    Slot(name: "icon_16x16.png", pixels: 16),
    Slot(name: "icon_16x16@2x.png", pixels: 32),
    Slot(name: "icon_32x32.png", pixels: 32),
    Slot(name: "icon_32x32@2x.png", pixels: 64),
    Slot(name: "icon_128x128.png", pixels: 128),
    Slot(name: "icon_128x128@2x.png", pixels: 256),
    Slot(name: "icon_256x256.png", pixels: 256),
    Slot(name: "icon_256x256@2x.png", pixels: 512),
    Slot(name: "icon_512x512.png", pixels: 512),
    Slot(name: "icon_512x512@2x.png", pixels: 1024)
]

private let entries: [(idiom: String, size: String, scale: String, name: String)] = [
    ("mac", "16x16", "1x", "icon_16x16.png"),
    ("mac", "16x16", "2x", "icon_16x16@2x.png"),
    ("mac", "32x32", "1x", "icon_32x32.png"),
    ("mac", "32x32", "2x", "icon_32x32@2x.png"),
    ("mac", "128x128", "1x", "icon_128x128.png"),
    ("mac", "128x128", "2x", "icon_128x128@2x.png"),
    ("mac", "256x256", "1x", "icon_256x256.png"),
    ("mac", "256x256", "2x", "icon_256x256@2x.png"),
    ("mac", "512x512", "1x", "icon_512x512.png"),
    ("mac", "512x512", "2x", "icon_512x512@2x.png")
]

let arguments = CommandLine.arguments
guard arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make-app-icon.swift <AppIcon.appiconset directory>\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

for slot in slots {
    guard let image = drawIcon(size: slot.pixels) else { continue }
    write(image, to: output.appendingPathComponent(slot.name))
}

let images = entries.map { entry in
    "    { \"idiom\": \"\(entry.idiom)\", \"size\": \"\(entry.size)\", \"scale\": \"\(entry.scale)\", \"filename\": \"\(entry.name)\" }"
}.joined(separator: ",\n")
let catalog = """
{
  "images" : [
\(images)
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

"""
try catalog.write(to: output.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(slots.count) icon files to \(output.path)")

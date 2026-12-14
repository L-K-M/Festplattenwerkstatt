import AppKit
import PDFKit
import StorageCore
import SwiftUI

/// One printed sticker per plated drive: the plate large enough to read
/// across a desk, the drive's name and capacity, and the serial number's
/// last characters for checking the sticker against the drive.
struct DriveLabel: Identifiable {
    let id: DiskID
    let plate: DevicePlate
    let name: String
    let capacity: String
    let origin: String?
}

extension InventorySnapshot {
    /// Labels for every connected drive that has a plate, by name.
    func driveLabels() -> [DriveLabel] {
        let plates = plates()
        return physicalDevices.compactMap { node -> DriveLabel? in
            guard let plate = plates[node.disk]?.plate else { return nil }
            var origin: String?
            if case let .observed(identity) = node.identity { origin = identity.origin }
            return DriveLabel(id: node.disk, plate: plate, name: displayName(for: node),
                              capacity: node.size.map(DisplayBytes.short) ?? "", origin: origin)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

/// A sheet of labels, 3.5 by 1.25 inches each, two across.
struct DriveLabelSheet: View {
    let labels: [DriveLabel]
    static let labelSize = CGSize(width: 252, height: 90)
    static let gap = 12.0

    var body: some View {
        let columns = [GridItem(.fixed(Self.labelSize.width), spacing: Self.gap),
                       GridItem(.fixed(Self.labelSize.width), spacing: Self.gap)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: Self.gap) {
            ForEach(labels) { label in
                DriveLabelView(label: label)
                    .frame(width: Self.labelSize.width, height: Self.labelSize.height)
            }
        }
        .environment(\.colorScheme, .light)
    }
}

struct DriveLabelView: View {
    let label: DriveLabel

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            PlateView(plate: label.plate, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(label.name).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                Text(label.capacity).font(.system(size: 11)).monospacedDigit()
                if let origin = label.origin {
                    Text(origin).font(.system(size: 8)).foregroundStyle(Color(white: 0.3)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .foregroundStyle(Color.black)
        .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(white: 0.75), style: StrokeStyle(lineWidth: 0.5, dash: [3, 2])))
    }
}

@MainActor
enum DriveLabelPrinter {
    /// Shows the standard print panel for a sheet of labels.
    static func print(_ labels: [DriveLabel], window: NSWindow?) {
        let info = NSPrintInfo.shared.copy() as? NSPrintInfo ?? NSPrintInfo()
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        // Half-inch margins leave room for two labels across on both Letter
        // and A4, so the sheet prints at true size instead of being shrunk.
        info.leftMargin = 36
        info.rightMargin = 36
        info.topMargin = 36
        info.bottomMargin = 36
        guard let data = document(labels, info: info), let pdf = PDFDocument(data: data) else { return }
        // Each page already carries its margins.
        let printing = info.copy() as? NSPrintInfo ?? info
        printing.leftMargin = 0
        printing.rightMargin = 0
        printing.topMargin = 0
        printing.bottomMargin = 0
        // Pages print at true size; turned to landscape in the print
        // panel, they rotate rather than lose rows off the sheet.
        guard let operation = pdf.printOperation(for: printing, scalingMode: .pageScaleNone, autoRotate: true) else { return }
        operation.jobTitle = String(localized: "Drive Labels")
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        if let window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    /// The labels as a PDF of whole pages. SwiftUI draws shapes and canvases
    /// in layers that a printed view leaves out, so the sheet is rendered
    /// as vector drawing first.
    static func document(_ labels: [DriveLabel], info: NSPrintInfo) -> Data? {
        guard !labels.isEmpty else { return nil }
        let paper = info.paperSize
        let width = paper.width - info.leftMargin - info.rightMargin
        let height = paper.height - info.topMargin - info.bottomMargin
        let step = DriveLabelSheet.labelSize.height + DriveLabelSheet.gap
        let rows = max(1, Int((height + DriveLabelSheet.gap) / step))
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: paper)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        for start in stride(from: 0, to: labels.count, by: rows * 2) {
            let page = Array(labels[start..<min(start + rows * 2, labels.count)])
            let renderer = ImageRenderer(content: DriveLabelSheet(labels: page).frame(width: width, alignment: .topLeading))
            context.beginPDFPage(nil)
            renderer.render { size, draw in
                context.saveGState()
                context.translateBy(x: info.leftMargin, y: paper.height - info.topMargin - size.height)
                draw(context)
                context.restoreGState()
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}

import Foundation

/// The size scale of the New Disk Image blank: a log scale from 128 MB to
/// 4 TB, with detents at the size presets and a few round sizes above them.
public enum BlankScale {
    public static let minimum: UInt64 = 128_000_000
    public static let maximum: UInt64 = 4_000_000_000_000

    /// Sizes the blank snaps to while dragging and steps between with the
    /// arrow keys: the presets, then round sizes up to 2 TB.
    public static let detents: [UInt64] = [
        700_000_000, 1_000_000_000, 8_000_000_000, 10_000_000_000, 25_000_000_000, 50_000_000_000,
        100_000_000_000, 250_000_000_000, 500_000_000_000, 1_000_000_000_000, 2_000_000_000_000,
    ]

    /// Labelled marks on the scale beside the blank.
    public static let marks: [UInt64] = [
        128_000_000, 1_000_000_000, 10_000_000_000, 100_000_000_000, 1_000_000_000_000, 4_000_000_000_000,
    ]

    /// Sizes the blank can take for a file system: 256 MB to 50 GB for
    /// ExFAT and MS-DOS, the whole scale otherwise.
    public static func range(for filesystem: ImageFilesystem) -> ClosedRange<UInt64> {
        filesystem.isBasicData ? 256_000_000...50_000_000_000 : minimum...maximum
    }

    /// 0 at 128 MB, 1 at 4 TB; sizes off the scale are clamped.
    public static func position(of bytes: UInt64) -> Double {
        let clamped = min(max(bytes, minimum), maximum)
        return log(Double(clamped) / Double(minimum)) / log(Double(maximum) / Double(minimum))
    }

    /// The unrounded size at a position on the scale.
    public static func bytes(at position: Double) -> Double {
        Double(minimum) * pow(Double(maximum) / Double(minimum), min(max(position, 0), 1))
    }

    /// A size someone would choose near `bytes`, in the unit family the
    /// draft uses. Decimal sizes keep three significant figures, in MB below
    /// 1 GB and GB above. Binary sizes are whole MiB below 1 GiB, half GiB
    /// to 10 GiB and whole GiB above, so every size is a whole byte count.
    public static func rounded(_ bytes: Double, binary: Bool, in range: ClosedRange<UInt64>) -> (bytes: UInt64, unit: ImageUnit) {
        // NaN passes min and max untouched and would trap below.
        let value = bytes.isNaN ? Double(range.lowerBound) : min(max(bytes, Double(range.lowerBound)), Double(range.upperBound))
        let unit: ImageUnit
        let step: Double
        if binary {
            unit = value < Double(ImageUnit.GiB.multiplier) ? .MiB : .GiB
            let units = value / Double(unit.multiplier)
            step = unit == .MiB ? Double(ImageUnit.MiB.multiplier) * max(1, pow(10, floor(log10(units)) - 2))
                : Double(ImageUnit.GiB.multiplier) * (units < 10 ? 0.5 : 1)
        } else {
            unit = value < Double(ImageUnit.GB.multiplier) ? .MB : .GB
            let units = value / Double(unit.multiplier)
            step = Double(unit.multiplier) * pow(10, floor(log10(units)) - 2)
        }
        var result = UInt64((value / step).rounded() * step)
        // Rounding must not leave the range it was clamped to.
        while result > range.upperBound { result -= UInt64(step) }
        while result < range.lowerBound { result += UInt64(step) }
        return (result, unit)
    }

    /// The detents in a unit family: the decimal presets, or the same
    /// numbers of MiB and GiB for someone sizing in binary units (1 and 2 TB
    /// become 1024 and 2048 GiB), so a detent never switches the draft to the
    /// other family.
    public static func detents(binary: Bool) -> [UInt64] {
        guard binary else { return detents }
        return detents.map { bytes in
            if bytes < 1_000_000_000 { return bytes / 1_000_000 * ImageUnit.MiB.multiplier }
            if bytes < 1_000_000_000_000 { return bytes / 1_000_000_000 * ImageUnit.GiB.multiplier }
            return bytes / 1_000_000_000_000 * 1024 * ImageUnit.GiB.multiplier
        }
    }

    /// The unit a detent or step is shown in: MB or MiB below 1 GB or GiB.
    public static func unit(for bytes: UInt64, binary: Bool) -> ImageUnit {
        binary ? (bytes < ImageUnit.GiB.multiplier ? .MiB : .GiB) : (bytes < ImageUnit.GB.multiplier ? .MB : .GB)
    }

    /// The detent within `zone` points of a position, on a track `length`
    /// points long, nearest first.
    public static func detent(near position: Double, length: Double, zone: Double = 4,
                              binary: Bool, in range: ClosedRange<UInt64>) -> UInt64? {
        guard length > 0 else { return nil }
        return detents(binary: binary).filter(range.contains)
            .map { ($0, abs(Self.position(of: $0) - position) * length) }
            .filter { $0.1 <= zone }
            .min { $0.1 < $1.1 }?.0
    }

    /// The next detent or end of the range above or below a size. The ends
    /// are rounded inside the range in the unit family, so a step to 128 MB
    /// in MiB lands on 123 MiB rather than 122.0703125 MiB.
    public static func step(from bytes: UInt64, up: Bool, binary: Bool, in range: ClosedRange<UInt64>) -> UInt64? {
        let ends = [range.lowerBound, range.upperBound].map { rounded(Double($0), binary: binary, in: range).bytes }
        let stops = [ends[0]] + detents(binary: binary).filter(range.contains) + [ends[1]]
        return up ? stops.first { $0 > bytes } : stops.last { $0 < bytes }
    }
}

/// What the app has measured about new images on a macOS build, so the
/// blank can state a starting file length only where one was recorded.
public enum ImageFootprint {
    /// The file length of a new 50 GB ASIF with one APFS volume, plain or
    /// encrypted, as recorded on the reference build; nil anywhere else.
    public static func recordedStartingLength(format: ImageFormat, filesystem: ImageFilesystem, encrypted: Bool,
                                              logicalBytes: UInt64, build: String) -> UInt64? {
        guard format == .asif, filesystem == .apfs, build == "26A434", logicalBytes == 50_000_000_000 else { return nil }
        return encrypted ? 16_793_600 : 16_777_216
    }
}

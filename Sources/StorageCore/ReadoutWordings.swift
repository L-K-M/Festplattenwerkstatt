import Foundation

/// Wordings for the readout under the disk map, longest first. The line
/// takes the first wording of each list that fits, so a list has to arrive
/// at something short enough for a narrow window. Until it did, the last
/// wording was cut with an ellipsis in the middle of a word: “drawn 440'000×
/// lar…”.
public enum ReadoutWordings {
    /// The facts of a block: its measure with the enlargement, the shorter
    /// measure with it, the enlargement alone, then each measure. The
    /// enlargement comes before the measures on its own, because it is what
    /// the line exists to say and the measures are in the table below.
    public static func facts(measure: String? = nil, short: String? = nil, enlarged: String? = nil) -> [String] {
        var wordings: [String] = []
        // Without an enlargement the first two are the measures themselves.
        for wording in [measure.map { [$0, enlarged].compactMap { $0 }.joined(separator: " · ") },
                        short.map { [$0, enlarged].compactMap { $0 }.joined(separator: " · ") }, enlarged, measure, short]
        .compactMap({ $0 }) where !wordings.contains(wording) {
            wordings.append(wording)
        }
        return wordings
    }

    /// A list such as the names of every partition, then the same list cut
    /// after each earlier item and marked with an ellipsis, then its first
    /// item. A cut falls between items, never inside a name.
    public static func list(_ items: [String], separator: String = " · ") -> [String] {
        guard items.count > 1 else { return items }
        return [items.joined(separator: separator)]
            + (2..<items.count).reversed().map { items.prefix($0).joined(separator: separator) + separator + "…" }
            + [items[0]]
    }
}

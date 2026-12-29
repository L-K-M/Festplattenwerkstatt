import Foundation
import Testing
@testable import StorageCore

struct ReadoutWordingsTests {
    @Test func theFactsGiveWayOnePartAtATime() {
        let wordings = ReadoutWordings.facts(measure: "29 KB used · quota 1 GB", short: "29 KB used",
                                             enlarged: "drawn 440'000× larger")
        #expect(wordings == ["29 KB used · quota 1 GB · drawn 440'000× larger", "29 KB used · drawn 440'000× larger",
                             "drawn 440'000× larger", "29 KB used · quota 1 GB", "29 KB used"])
        // The enlargement alone is a whole line on its own at the 650 pt minimum.
        #expect(wordings[2].utf8.count < 30)
    }

    @Test func factsRepeatNothingAndEndWithWhatTheyHave() {
        #expect(ReadoutWordings.facts(measure: "50 GB at 20 KB", short: "50 GB") == ["50 GB at 20 KB", "50 GB"])
        #expect(ReadoutWordings.facts(measure: "49.89 GB free, shared by 2 volumes") == ["49.89 GB free, shared by 2 volumes"])
        #expect(ReadoutWordings.facts(short: "25 KB used", enlarged: "drawn 9× larger") == ["25 KB used · drawn 9× larger", "drawn 9× larger", "25 KB used"])
        #expect(ReadoutWordings.facts(measure: "same", short: "same") == ["same"])
        #expect(ReadoutWordings.facts().isEmpty)
        // The last wording is always a bare fact.
        #expect(ReadoutWordings.facts(measure: "a", short: "b", enlarged: "c").last == "b")
    }

    @Test func aListIsCutBetweenItsItems() {
        let names = ["iBoot System Container", "APFS Physical Store", "Recovery", "Preboot"]
        #expect(ReadoutWordings.list(names) == [
            "iBoot System Container · APFS Physical Store · Recovery · Preboot",
            "iBoot System Container · APFS Physical Store · Recovery · …",
            "iBoot System Container · APFS Physical Store · …",
            "iBoot System Container",
        ])
        #expect(ReadoutWordings.list(["EFI", "Recovery"]) == ["EFI · Recovery", "EFI"])
        #expect(ReadoutWordings.list(["EFI"]) == ["EFI"])
        #expect(ReadoutWordings.list([]).isEmpty)
        // No wording ends inside an item.
        for wording in ReadoutWordings.list(names).dropFirst() {
            #expect(wording.hasSuffix("…") || names.contains(wording))
        }
    }
}

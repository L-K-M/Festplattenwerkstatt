import Foundation
import StorageCore
import Testing

/// The string catalog is the app's only localization: every user-visible
/// string in `App/` resolves through it, and Xcode rewrites it on build.
/// These checks keep it in the state the German pass left it in.
struct StringCatalogTests {
    /// Package.swift sits at the root of the repository, three levels above
    /// this file, and the catalog with the app's resources.
    private var file: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Localizable.xcstrings")
    }

    @Test func keysAreUniqueAndInScalarsOrderAsXcodeWritesThem() throws {
        #expect(try CatalogText.problems(in: try text()).isEmpty)
    }

    @Test func everyKeyHasGermanThatTakesTheSameArguments() throws {
        let catalog = try catalog()
        #expect(catalog["sourceLanguage"] as? String == "en")
        #expect(catalog["version"] as? String == "1.0")
        #expect(CatalogGerman.problems(in: catalog).isEmpty)
    }

    /// The keys German spells as English does. Adding one means deciding on
    /// purpose that it needs no translation; one that leaves the catalog, or
    /// gets a German wording, leaves this list as well.
    private let sameInGerman: Set = [
        "%@ (%@)", "Apple Boot", "Apple Sparse Image (ASIF)", "Core Storage", "Format",
        "MS-DOS (FAT12)", "MS-DOS (FAT16)", "MS-DOS (FAT32)", "Mac OS Extended", "Master Boot Record",
        "Microsoft Basic Data", "Microsoft Reserved", "Name", "Partition", "Reserve", "Reserve %@",
        "Volume", "Volumes",
    ]

    @Test func onlyTheListedKeysReadTheSameInGerman() throws {
        let same = CatalogGerman.sameAsKey(in: try catalog())
        #expect(same.subtracting(sameInGerman).sorted() == [], "translate these, or list them on purpose")
        #expect(sameInGerman.subtracting(same).sorted() == [], "these are listed and no longer the same")
    }

    private func text() throws -> String {
        try #require(String(data: Data(contentsOf: file), encoding: .utf8))
    }

    private func catalog() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text().utf8)) as? [String: Any])
    }
}

/// Broken copies of a catalog, each of which once passed or hung.
struct StringCatalogRegressionTests {
    private let key = "%@ free, shared by %lld volumes"

    private func catalog(_ strings: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: ["sourceLanguage": "en", "version": "1.0", "strings": strings])
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func german(_ wording: String, state: String = "translated") -> [String: Any] {
        ["localizations": ["de": ["stringUnit": ["state": state, "value": wording]]]]
    }

    private func arguments(_ conversions: [Int: String]) -> Result<FormatArguments, FormatArguments.Problem> {
        .success(FormatArguments(conversions: conversions))
    }

    @Test func argumentPositionsAndConversionsAreCompared() {
        let english = FormatArguments.parsing(key)
        #expect(english == arguments([1: "%@", 2: "%lld"]))
        // Unsafe: the byte count would be formatted as a number and the count as text.
        #expect(FormatArguments.parsing("%2$@ frei, %1$lld Volumes") != english)
        // Safe: each argument still gets its own conversion.
        #expect(FormatArguments.parsing("%2$lld Volumes, %1$@ frei") == english)
    }

    @Test func literalPercentsAreNotConversions() {
        for text in ["%%d", "75% free", "50%", "100%,", "%%", "Shares are 100%"] {
            #expect(FormatArguments.parsing(text) == arguments([:]), "\(text)")
        }
        #expect(FormatArguments.parsing("%%d of %lld") == arguments([1: "%lld"]))
        #expect(FormatArguments.parsing("%lld%%") == arguments([1: "%lld"]))
    }

    @Test func badIndicesMixedIndexingAndStarsAreRefused() {
        #expect(FormatArguments.parsing("%0$@") == .failure(.badIndex(0)))
        #expect(FormatArguments.parsing("%3$@ and %1$@") == .failure(.badIndex(3)))
        #expect(FormatArguments.parsing("%999999999999999999$@") == .failure(.badIndex(Int.max)))
        #expect(FormatArguments.parsing("%@ and %1$@") == .failure(.mixedIndexing))
        #expect(FormatArguments.parsing("%1$@ and %@") == .failure(.mixedIndexing))
        #expect(FormatArguments.parsing("%1$@ and %1$lld") == .failure(.conflicting(1)))
        #expect(FormatArguments.parsing("%*d") == .failure(.star))
        #expect(FormatArguments.parsing("%.*f") == .failure(.star))
        #expect(FormatArguments.parsing("%1$*2$d") == .failure(.star))
        // The same position twice with the same conversion is fine.
        #expect(FormatArguments.parsing("%1$@ and again %1$@") == arguments([1: "%@"]))
    }

    @Test func lengthIsPartOfTheConversion() {
        let conversions = ["%lld", "%ld", "%hd", "%d", "%@", "%lu"]
        for left in conversions {
            for right in conversions {
                #expect((FormatArguments.parsing(left) == FormatArguments.parsing(right)) == (left == right))
            }
        }
        // Flags, width and precision are presentation; the argument is the same.
        #expect(FormatArguments.parsing("%-10.2lld") == arguments([1: "%lld"]))
    }

    @Test func anEmptyOrUnfinishedTranslationIsAProblem() throws {
        #expect(CatalogGerman.problems(in: try catalog(["Name": ["localizations": ["de": [:]]]])) == [.noWording("Name", "de")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": german("")])) == [.emptyWording("Name", "de")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": ["localizations": ["de": ["stringUnit": ["state": "translated"]]]]]))
               == [.emptyWording("Name", "de")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": ["localizations": [:]]])) == [.noGerman("Name")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": german("Name", state: "new")])) == [.notTranslated("Name", "de", "new")])
    }

    @Test func duplicateAndUnsortedKeysAreProblems() throws {
        let entry = #"{"localizations":{"de":{"stringUnit":{"state":"translated","value":"x"}}}}"#
        let duplicate = #"{"sourceLanguage":"en","version":"1.0","strings":{"a":\#(entry),"a":\#(entry)}}"#
        #expect(try CatalogText.problems(in: duplicate) == [.duplicate("a")])
        let unsorted = #"{"sourceLanguage":"en","version":"1.0","strings":{"b":\#(entry),"c":\#(entry),"a":\#(entry)}}"#
        #expect(try CatalogText.problems(in: unsorted) == [.outOfOrder("a")])
        // The catalog's other top-level keys come first and are skipped.
        let sorted = #"{"sourceLanguage":"en","version":"1.0","strings":{"a":\#(entry),"b":\#(entry)}}"#
        #expect(try CatalogText.problems(in: sorted).isEmpty)
    }

    @Test func aKeyListedTwiceInsideAnEntryIsAProblem() throws {
        // JSONSerialization keeps one of the two wordings and says nothing.
        let unit = #"{"state":"translated","value":"x"}"#
        let twice = #"{"strings":{"a":{"localizations":{"de":{"stringUnit":\#(unit)},"de":{"stringUnit":\#(unit)}}}}}"#
        #expect(try CatalogText.problems(in: twice) == [.duplicateInside("strings › a › localizations", "de")])
        let value = #"{"strings":{"a":{"localizations":{"de":{"stringUnit":{"value":"x","state":"translated","value":"y"}}}}}}"#
        #expect(try CatalogText.problems(in: value) == [.duplicateInside("strings › a › localizations › de › stringUnit", "value")])
        // After the strings, where the key scan has already stopped.
        let version = #"{"strings":{"a":{}},"version":"1.0","version":"1.1"}"#
        #expect(try CatalogText.problems(in: version) == [.duplicateInside("the catalog", "version")])
        // The same key in two objects, or twice as a value, is not a repeat.
        let apart = #"{"strings":{"a":{"de":{"x":"x"},"en":{"x":"x"}},"b":[{"x":1},{"x":1},"x","x"]},"version":"1.0"}"#
        #expect(try CatalogText.problems(in: apart).isEmpty)
        // A key listed twice in the table itself is still named once, as that.
        #expect(try CatalogText.problems(in: #"{"strings":{"a":{},"a":{}}}"#) == [.duplicate("a")])
    }

    @Test func aWordingLeftInEnglishIsFound() throws {
        let form: [String: Any] = ["variations": ["plural": [
            "one": ["stringUnit": ["state": "translated", "value": "%lld Partition"]],
            "other": ["stringUnit": ["state": "translated", "value": "%lld partitions"]],
        ]]]
        let catalog = try catalog([
            "Name": german("Name"), "Close": german("Schließen"), "Eject": german("Eject"),
            "%lld partitions": ["localizations": ["de": form]],
            "bad": false, "Empty": ["localizations": [:]],
        ])
        #expect(CatalogGerman.sameAsKey(in: catalog) == ["Name", "Eject", "%lld partitions"])
    }

    @Test func aGermanWordingThatChangesAnArgumentIsAProblem() throws {
        #expect(CatalogGerman.problems(in: try catalog([key: german("%2$@ frei, %1$lld Volumes")]))
               == [.placeholders(key, "de", "argument 1: %lld instead of %@; argument 2: %@ instead of %lld")])
        #expect(CatalogGerman.problems(in: try catalog([key: german("%2$lld Volumes, %1$@ frei")])).isEmpty)
        #expect(CatalogGerman.problems(in: try catalog([key: german("%1$@ frei")])) == [.placeholders(key, "de", "argument 2 is missing")])
        #expect(CatalogGerman.problems(in: try catalog([key: german("%@ frei")])) == [.placeholders(key, "de", "argument 2 is missing")])
        #expect(CatalogGerman.problems(in: try catalog([key: german("%1$@ frei, %lld Volumes")]))
               == [.placeholders(key, "de", "mixes numbered and unnumbered placeholders")])
        #expect(CatalogGerman.problems(in: try catalog([key: german("%@ frei, gemeinsam genutzt von %ld Volumes")]))
               == [.placeholders(key, "de", "argument 2: %ld instead of %lld")])
        #expect(CatalogGerman.problems(in: try catalog([key: german("%@ frei, gemeinsam genutzt von %*d Volumes")]))
               == [.placeholders(key, "de", "takes a width or precision from an argument")])
        // A literal percent is not an argument, in either language.
        #expect(CatalogGerman.problems(in: try catalog(["75% free": german("75% frei"), "%%d": german("%%d")])).isEmpty)
        #expect(CatalogGerman.problems(in: try catalog(["75% free": german("%@ frei")]))
               == [.placeholders("75% free", "de", "argument 1 is extra")])
    }

    @Test func pluralFormsKeepTheirArgumentsAndTheirNumber() throws {
        func forms(_ one: String, _ other: String) -> [String: Any] {
            ["variations": ["plural": ["one": ["stringUnit": ["state": "translated", "value": one]],
                                      "other": ["stringUnit": ["state": "translated", "value": other]]]]]
        }
        let complete: [String: Any] = ["localizations": ["de": forms("%lld Partition", "%lld Partitionen"),
                                                         "en": forms("%lld partition", "%lld partitions")]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": complete])).isEmpty)
        // A form the source language distinguishes needs a German wording.
        let fewer: [String: Any] = ["localizations": ["de": ["variations": ["plural": ["other": ["stringUnit": ["state": "translated", "value": "%lld Partitionen"]]]]],
                                                         "en": forms("%lld partition", "%lld partitions")]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": fewer])) == [.missingForms("%lld partitions", "plural")])
        // A form that drops its argument, or is empty.
        let dropped: [String: Any] = ["localizations": ["de": forms("%lld Partition", "Partitionen")]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": dropped]))
               == [.placeholders("%lld partitions", "de (plural.other)", "argument 1 is missing")])
        let blank: [String: Any] = ["localizations": ["de": forms("%lld Partition", "")]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": blank])) == [.emptyWording("%lld partitions", "de (plural.other)")])
    }

    @Test func oneMalformedEntryDoesNotTurnTheChecksOff() throws {
        // Read as a whole, "bad": false made the strings table nothing, and
        // the missing German and the changed argument passed with it.
        let catalog = try catalog([
            "bad": false,
            "Name": ["localizations": [:]],
            "%@ at %@": german("%1$@ bei %2$lld"),
        ])
        #expect(CatalogGerman.problems(in: catalog) == [
            .placeholders("%@ at %@", "de", "argument 2: %lld instead of %@"),
            .noGerman("Name"),
            .malformed("bad", "is not an object"),
        ])
        // The keys of the same catalog are in order and unique, which is what hid it.
        let text = #"{"strings":{"%@ at %@":{"localizations":{"de":{"stringUnit":{"state":"translated","value":"%1$@ bei %2$lld"}}}},"Name":{"localizations":{}},"bad":false}}"#
        #expect(try CatalogText.problems(in: text).isEmpty)
    }

    @Test func anEmptyOrMissingStringsTableIsAProblem() throws {
        #expect(CatalogGerman.problems(in: try catalog([:])) == [.stringsEmpty])
        #expect(CatalogGerman.problems(in: ["strings": 1]) == [.stringsMissing])
        #expect(CatalogGerman.problems(in: ["version": "1.0"]) == [.stringsMissing])
        #expect(try CatalogText.problems(in: #"{"sourceLanguage":"en","version":"1.0","strings":{}}"#) == [.stringsEmpty])
    }

    @Test func aBlankWordingIsAProblem() throws {
        for blank in [" ", "   ", "\n\t", " \u{00A0} "] {
            #expect(CatalogGerman.problems(in: try catalog(["Name": german(blank)])) == [.emptyWording("Name", "de")],
                    "\(blank.debugDescription)")
        }
        let form: [String: Any] = ["variations": ["plural": ["other": ["stringUnit": ["state": "translated", "value": " "]]]]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": ["localizations": ["de": form]]]))
               == [.emptyWording("%lld partitions", "de (plural.other)")])
    }

    @Test func aMalformedPartIsNamedAndTheRestIsStillChecked() throws {
        // A key's entry from its German and, optionally, its English localization.
        func entry(_ german: Any, english: Any? = nil) -> [String: Any] {
            var localizations: [String: Any] = ["de": german]
            if let english { localizations["en"] = english }
            return ["localizations": localizations]
        }
        func unit(_ wording: String) -> [String: Any] { ["state": "translated", "value": wording] }
        let plain: [String: Any] = ["stringUnit": unit("Name")]
        #expect(CatalogGerman.problems(in: try catalog(["Name": entry(plain)])) == [])
        #expect(CatalogGerman.problems(in: try catalog(["Name": ["localizations": "de"]]))
               == [.malformed("Name", "has localizations that are not an object")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": entry("Name")]))
               == [.malformed("Name", "has German that is not an object")])
        #expect(CatalogGerman.problems(in: try catalog(["Name": entry(["stringUnit": "Name"])]))
               == [.malformed("Name", "has German with a string that is not an object")])
        // German is still checked when English is not an object.
        #expect(CatalogGerman.problems(in: try catalog(["%@": entry(["stringUnit": unit("%lld")], english: 1)]))
               == [.malformed("%@", "has English that is not an object"), .placeholders("%@", "de", "argument 1: %lld instead of %@")])
        // The plain string is still checked when the variations are not an object.
        let misplaced: [String: Any] = ["stringUnit": unit("%lld"), "variations": 5]
        #expect(CatalogGerman.problems(in: try catalog(["%@": entry(misplaced)]))
               == [.malformed("%@", "has German with variations that are not an object"), .placeholders("%@", "de", "argument 1: %lld instead of %@")])
        // One malformed form beside a wrong one, which is still checked.
        let forms: [String: Any] = ["variations": ["plural": ["one": 7, "other": ["stringUnit": unit("Partitionen")]]]]
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": entry(forms)])) == [
            .malformed("%lld partitions", "has German with a plural.one form that is not an object"),
            .placeholders("%lld partitions", "de (plural.other)", "argument 1 is missing"),
        ])
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": entry(["variations": ["plural": ["other": ["stringUnit": 5]]]])]))
               == [.malformed("%lld partitions", "has German with a plural.other string that is not an object")])
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": entry(["variations": ["plural": 5]])]))
               == [.malformed("%lld partitions", "has German with plural variations that are not an object")])
        // A form without a string is a form with nothing in it, not a malformed one.
        #expect(CatalogGerman.problems(in: try catalog(["%lld partitions": entry(["variations": ["plural": ["other": [:]]]])]))
               == [.emptyWording("%lld partitions", "de (plural.other)")])
    }

    @Test(.timeLimit(.minutes(1))) func malformedTextFailsInsteadOfHanging() {
        let entry = #"{"localizations":{"de":{"stringUnit":{"state":"translated","value":"x"}}}}"#
        let cases = [
            // A value's string that never closes.
            #"{"sourceLanguage":"en","strings":{"a":{"de":{"value":"unterminated}}}}"#,
            // An escape JSON does not know.
            #"{"strings":{"a":{"x":"\q"}}}"#,
            // A key without a value.
            #"{"strings":{"a":}}"#,
            // A top-level object without its strings, and one that never gets a value.
            #"{"strings""#, "{",
            // A container that never closes, and a number that runs off the end.
            #"{"strings":{"a":{\#(entry)"#, #"{"strings":{"a":12"#,
            // A string that ends in its escape, and a key that never closes.
            #"{"strings":{"a":"x\"#, #"{"strings":{"a"#
        ]
        for text in cases {
            #expect(throws: CatalogText.Malformed.self, "\(text)") { try CatalogText.problems(in: text) }
        }
    }
}

/// The arguments a format string takes, by index: “%@ free, shared by %lld
/// volumes” takes one object and one long long. Positions are resolved, so a
/// German wording that numbers what English leaves to order compares equal
/// when each argument gets the same conversion, and never when one gets
/// another's. A percent followed by a conversion letter is a conversion, as
/// in C; a wording that means a literal writes “%%”.
struct FormatArguments: Equatable {
    enum Problem: Error, Equatable, CustomStringConvertible {
        /// A numbered and an unnumbered conversion in one wording.
        case mixedIndexing
        /// Position 0, or a position that leaves a gap before it.
        case badIndex(Int)
        /// One position formatted two ways in one wording.
        case conflicting(Int)
        /// A width or precision taken from an argument.
        case star

        var description: String {
            switch self {
            case .mixedIndexing: "mixes numbered and unnumbered placeholders"
            case let .badIndex(index): "numbers a placeholder \(index)"
            case let .conflicting(index): "formats argument \(index) two ways"
            case .star: "takes a width or precision from an argument"
            }
        }
    }

    /// The conversion for each argument, counted from 1, with its length: "%@", "%lld".
    let conversions: [Int: String]

    static func parsing(_ text: String) -> Result<FormatArguments, Problem> {
        let bytes = Array(text.utf8)
        func digit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
        var index = 0
        var numbered: Bool?
        var next = 1
        var conversions: [Int: String] = [:]
        while index < bytes.count {
            guard bytes[index] == 0x25 /* % */ else { index += 1; continue }
            var cursor = index + 1
            // “%%” is a literal percent, whatever follows it.
            if cursor < bytes.count, bytes[cursor] == 0x25 { index = cursor + 1; continue }
            // A position, “2$”, when digits lead and a dollar follows.
            var end = cursor
            while end < bytes.count, digit(bytes[end]) { end += 1 }
            var position: Int?
            if end > cursor, end < bytes.count, bytes[end] == 0x24 {
                // More digits than any wording has arguments: a bad index, below.
                position = end - cursor > 9 ? Int.max : bytes[cursor..<end].reduce(0) { $0 * 10 + Int($1 - 0x30) }
                cursor = end + 1
            }
            // Flags, width and precision. A space after the percent makes this
            // an ordinary word, “75% free”, not a space flag.
            while cursor < bytes.count, [0x23, 0x30, 0x2D, 0x2B].contains(bytes[cursor]) { cursor += 1 }
            if cursor < bytes.count, bytes[cursor] == 0x2A { return .failure(.star) }
            while cursor < bytes.count, digit(bytes[cursor]) { cursor += 1 }
            if cursor < bytes.count, bytes[cursor] == 0x2E {
                cursor += 1
                if cursor < bytes.count, bytes[cursor] == 0x2A { return .failure(.star) }
                while cursor < bytes.count, digit(bytes[cursor]) { cursor += 1 }
            }
            // The length belongs to the conversion: "%ld" and "%lld" take different arguments.
            var length: [UInt8] = []
            if cursor < bytes.count, [0x68, 0x6C, 0x71, 0x7A, 0x74, 0x6A, 0x4C].contains(bytes[cursor]) {
                length = [bytes[cursor]]
                cursor += 1
                if bytes[cursor - 1] != 0x4C, cursor < bytes.count, bytes[cursor] == bytes[cursor - 1] {
                    length.append(bytes[cursor])
                    cursor += 1
                }
            }
            guard cursor < bytes.count,
                  [0x40, 0x64, 0x69, 0x75, 0x66, 0x46, 0x65, 0x45, 0x67, 0x47, 0x61, 0x41, 0x78, 0x58, 0x6F, 0x63, 0x73, 0x70]
                    .contains(bytes[cursor]) else { index += 1; continue } // “75% free”: a literal percent
            let conversion = String(decoding: [0x25] + length + [bytes[cursor]], as: UTF8.self)
            if let position {
                if numbered == false { return .failure(.mixedIndexing) }
                numbered = true
                guard position >= 1 else { return .failure(.badIndex(position)) }
                if let earlier = conversions[position], earlier != conversion { return .failure(.conflicting(position)) }
                conversions[position] = conversion
            } else {
                if numbered == true { return .failure(.mixedIndexing) }
                numbered = false
                conversions[next] = conversion
                next += 1
            }
            index = cursor + 1
        }
        if !conversions.isEmpty, Set(conversions.keys) != Set(1...conversions.count) {
            return .failure(.badIndex(conversions.keys.max() ?? 0))
        }
        return .success(FormatArguments(conversions: conversions))
    }
}

/// What is wrong with a catalog, one case per finding, so a test can name it.
enum CatalogProblem: Equatable, CustomStringConvertible {
    /// A key that sorts before the one listed before it.
    case outOfOrder(String)
    /// A key listed twice.
    case duplicate(String)
    /// A key listed twice in an object other than the strings table: where, and which.
    case duplicateInside(String, String)
    case noGerman(String)
    /// A localization without any wording.
    case noWording(String, String)
    /// An empty or blank wording; the name says where, a language or a language and its plural form.
    case emptyWording(String, String)
    /// A wording whose state is not “translated”.
    case notTranslated(String, String, String)
    /// A variation the source language has and German lacks a form of.
    case missingForms(String, String)
    /// A wording that takes other arguments than its key.
    case placeholders(String, String, String)
    /// The catalog has no strings object.
    case stringsMissing
    /// The strings object has no keys.
    case stringsEmpty
    /// A part of a key's entry that is not the shape the catalog format
    /// defines: the key, and which part.
    case malformed(String, String)

    var description: String {
        switch self {
        case let .outOfOrder(key): "“\(key)” is out of order"
        case let .duplicate(key): "“\(key)” is listed twice"
        case let .duplicateInside(place, key): "“\(key)” is listed twice in \(place)"
        case let .noGerman(key): "“\(key)” has no German"
        case let .noWording(key, place): "“\(key)” (\(place)) has no wording"
        case let .emptyWording(key, place): "“\(key)” (\(place)) is empty or blank"
        case let .notTranslated(key, place, state): "“\(key)” (\(place)) is \(state), not translated"
        case let .missingForms(key, kind): "“\(key)” has no German \(kind) form"
        case let .placeholders(key, place, problem): "“\(key)” (\(place)) \(problem)"
        case .stringsMissing: "the catalog has no strings object"
        case .stringsEmpty: "the catalog has no strings"
        case let .malformed(key, part): "“\(key)” \(part)"
        }
    }
}

/// The catalog's text: its keys in the order the file lists them, which
/// `JSONSerialization` forgets. Malformed text throws; the scanner never
/// stays where it was, where a caller could go round forever.
struct CatalogText {
    enum Malformed: Error {
        case expected(String, at: Int)
    }

    private let bytes: [UInt8]
    private var index = 0
    /// The objects and arrays around the index, innermost last. An object
    /// has the keys read in it so far; `key` is the latest, for its path.
    private var open: [(keys: Set<String>?, key: String?)] = []
    private var repeats: [CatalogProblem] = []

    private init(_ text: String) { bytes = Array(text.utf8) }

    /// Keys listed twice or out of Unicode scalar order, which is how Xcode
    /// writes them. Throws when the text is not a catalog.
    static func problems(in text: String) throws -> [CatalogProblem] {
        var scanner = CatalogText(text)
        let listed = try scanner.stringKeys()
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let strings = (object as? [String: Any])?["strings"] as? [String: Any] else {
            throw Malformed.expected("JSON with a strings object", at: 0)
        }
        var result: [CatalogProblem] = []
        var keys: [String] = []
        var seen: Set<String> = []
        for key in listed where seen.insert(key).inserted { keys.append(key) }
        var listings: [String: Int] = [:]
        for key in listed { listings[key, default: 0] += 1 }
        for key in keys where listings[key, default: 0] > 1 { result.append(.duplicate(key)) }
        // JSONSerialization drops the repeats. Any other disagreement means
        // the text was misread, which is not a catalog that passes.
        guard keys.count == strings.count else {
            throw Malformed.expected("\(strings.count) keys, as many as JSONSerialization reads", at: 0)
        }
        for (before, after) in zip(keys, keys.dropFirst()) where precedes(after, before) {
            result.append(.outOfOrder(after))
        }
        // A catalog with nothing in it would pass every other check.
        if strings.isEmpty { result.append(.stringsEmpty) }
        var whole = CatalogText(text)
        try whole.value()
        return result + whole.repeats
    }

    private static func precedes(_ lhs: String, _ rhs: String) -> Bool {
        Array(lhs.unicodeScalars).lexicographicallyPrecedes(Array(rhs.unicodeScalars)) { $0.value < $1.value }
    }

    /// The keys of the top-level `strings` object, in the order of the text.
    private mutating func stringKeys() throws -> [String] {
        try expect("{")
        while true {
            if match("}") { throw Malformed.expected("a strings object", at: index) }
            let key = try string()
            try expect(":")
            if key == "strings" { break }
            try value()
            if match("}") { throw Malformed.expected("a strings object", at: index) }
            try expect(",")
        }
        try expect("{")
        var keys: [String] = []
        while true {
            if match("}") { return keys }
            keys.append(try string())
            try expect(":")
            try value()
            if match("}") { return keys }
            try expect(",")
        }
    }

    private mutating func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    /// True when `literal` comes next, whitespace aside.
    private mutating func match(_ literal: String) -> Bool {
        skipWhitespace()
        let wanted = Array(literal.utf8)
        guard Array(bytes[index..<min(index + wanted.count, bytes.count)]) == wanted else { return false }
        index += wanted.count
        return true
    }

    private mutating func expect(_ literal: String) throws {
        if !match(literal) { throw Malformed.expected(literal, at: index) }
    }

    /// A JSON string, decoded, leaving the index after its closing quote.
    private mutating func string() throws -> String {
        skipWhitespace()
        guard index < bytes.count, bytes[index] == 0x22 else { throw Malformed.expected("a quoted string", at: index) }
        var end = index + 1
        while end < bytes.count {
            if bytes[end] == 0x5C { end += 2; continue }
            if bytes[end] == 0x22 { break }
            end += 1
        }
        guard end < bytes.count, bytes[end] == 0x22 else { throw Malformed.expected("a closing quote", at: index) }
        guard let value = try? JSONSerialization.jsonObject(with: Data(bytes[index...end]), options: .fragmentsAllowed) as? String else {
            throw Malformed.expected("a valid string", at: index)
        }
        index = end + 1
        return value
    }

    /// Takes a key of the innermost object, and records it when that object has it already.
    private mutating func note(_ key: String) {
        guard let last = open.indices.last else { return }
        let path = open.dropLast().compactMap(\.key)
        // The strings table's own keys are compared in `problems`.
        if open[last].keys?.insert(key).inserted == false, path != ["strings"] {
            repeats.append(.duplicateInside(path.isEmpty ? "the catalog" : path.joined(separator: " › "), key))
        }
        open[last].key = key
    }

    /// Steps over one value: a string, a number, an object or an array.
    /// It returns having advanced, or it throws.
    private mutating func value() throws {
        skipWhitespace()
        guard index < bytes.count else { throw Malformed.expected("a value", at: index) }
        switch bytes[index] {
        case 0x22:
            _ = try string()
        case 0x7B, 0x5B:
            open = []
            while true {
                guard index < bytes.count else { throw Malformed.expected("a closing bracket", at: index) }
                switch bytes[index] {
                case 0x7B: open.append(([], nil))
                case 0x5B: open.append((nil, nil))
                case 0x7D, 0x5D: open.removeLast()
                case 0x22:
                    let text = try string()
                    // Only an object's key has a colon after it.
                    if match(":") { note(text) }
                    continue
                default: break
                }
                index += 1
                if open.isEmpty { return }
            }
        default:
            let start = index
            while index < bytes.count, ![0x2C, 0x7D, 0x5D].contains(bytes[index]) { index += 1 }
            // Nothing read here is a value missing, as in `{"a":}`.
            guard index > start else { throw Malformed.expected("a value", at: start) }
            guard index < bytes.count else { throw Malformed.expected("the end of a value", at: start) }
        }
    }
}

/// Every localization of every key, as `JSONSerialization` keeps it. Each
/// part is read on its own: a malformed entry is reported and the rest are
/// still checked. Cast as a whole, a single `"bad": false` turned the
/// strings table into nothing and every check off.
enum CatalogGerman {
    typealias Dict = [String: Any]

    static func problems(in catalog: Dict) -> [CatalogProblem] {
        guard let strings = catalog["strings"] as? Dict else { return [.stringsMissing] }
        var result: [CatalogProblem] = strings.isEmpty ? [.stringsEmpty] : []
        for key in strings.keys.sorted() {
            guard let entry = strings[key] as? Dict else { result.append(.malformed(key, "is not an object")); continue }
            guard let value = entry["localizations"] else { result.append(.noGerman(key)); continue }
            guard let localizations = value as? Dict else {
                result.append(.malformed(key, "has localizations that are not an object"))
                continue
            }
            guard let value = localizations["de"] else { result.append(.noGerman(key)); continue }
            guard let german = value as? Dict else {
                result.append(.malformed(key, "has German that is not an object"))
                continue
            }
            // A language's code, its name for a message, and its localization.
            var languages = [("de", "German", german)]
            if let value = localizations["en"] {
                if let english = value as? Dict { languages.append(("en", "English", english)) }
                else { result.append(.malformed(key, "has English that is not an object")) }
            }
            for (code, name, forms) in languages {
                let (wordings, faults) = wordings(forms)
                result += faults.map { .malformed(key, "has \(name) with \($0)") }
                if wordings.isEmpty, faults.isEmpty { result.append(.noWording(key, code)) }
                for (form, unit) in wordings {
                    let place = form.map { "\(code) (\($0))" } ?? code
                    guard let wording = unit["value"] as? String,
                          !wording.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        result.append(.emptyWording(key, place))
                        continue
                    }
                    if (unit["state"] as? String) != "translated" {
                        result.append(.notTranslated(key, place, (unit["state"] as? String) ?? "without a state"))
                    }
                    if let problem = mismatch(FormatArguments.parsing(key), FormatArguments.parsing(wording)) {
                        result.append(.placeholders(key, place, problem))
                    }
                }
            }
            // A form the source language distinguishes needs a German one.
            let source = variations(languages.last?.2 ?? [:]).kinds
            let germanForms = variations(german).kinds
            for kind in source.keys.sorted() where Set((germanForms[kind] ?? [:]).keys) != Set((source[kind] ?? [:]).keys) {
                result.append(.missingForms(key, kind))
            }
        }
        return result
    }

    /// The keys with a German wording, or a form of one, that repeats the key:
    /// left in English, or a word both languages spell alike.
    static func sameAsKey(in catalog: Dict) -> Set<String> {
        let strings = catalog["strings"] as? Dict ?? [:]
        return Set(strings.keys.filter { key in
            guard let german = ((strings[key] as? Dict)?["localizations"] as? Dict)?["de"] as? Dict else { return false }
            return wordings(german).wordings.contains { $0.unit["value"] as? String == key }
        })
    }

    /// A localization's wordings: its plain string, then each form of each
    /// variation, named “plural.other”. Returns with them the parts that are
    /// not the shape the format defines.
    private static func wordings(_ forms: Dict) -> (wordings: [(form: String?, unit: Dict)], faults: [String]) {
        var result: [(String?, Dict)] = []
        var faults: [String] = []
        if let value = forms["stringUnit"] {
            if let unit = value as? Dict { result.append((nil, unit)) }
            else { faults.append("a string that is not an object") }
        }
        let parsed = variations(forms)
        faults += parsed.faults
        for kind in parsed.kinds.keys.sorted() {
            for category in (parsed.kinds[kind] ?? [:]).keys.sorted() {
                if let unit = parsed.kinds[kind]?[category] { result.append(("\(kind).\(category)", unit)) }
            }
        }
        return (result, faults)
    }

    /// The forms of each variation of a localization: “plural”, then “one”,
    /// then its string. A form holds its string in a `stringUnit`, as the
    /// localization itself does; one without it is a form with nothing in it.
    private static func variations(_ forms: Dict) -> (kinds: [String: [String: Dict]], faults: [String]) {
        guard let value = forms["variations"] else { return ([:], []) }
        guard let variations = value as? Dict else { return ([:], ["variations that are not an object"]) }
        var kinds: [String: [String: Dict]] = [:]
        var faults: [String] = []
        for kind in variations.keys.sorted() {
            guard let categories = variations[kind] as? Dict else {
                faults.append("\(kind) variations that are not an object")
                continue
            }
            var units: [String: Dict] = [:]
            for category in categories.keys.sorted() {
                guard let form = categories[category] as? Dict else {
                    faults.append("a \(kind).\(category) form that is not an object")
                    continue
                }
                guard let value = form["stringUnit"] else { units[category] = [:]; continue }
                if let unit = value as? Dict { units[category] = unit }
                else { faults.append("a \(kind).\(category) string that is not an object") }
            }
            kinds[kind] = units
        }
        return (kinds, faults)
    }

    /// How a wording's arguments differ from its key's, or nil when they
    /// agree: for each index, the same conversion and length.
    private static func mismatch(_ expected: Result<FormatArguments, FormatArguments.Problem>,
                                 _ found: Result<FormatArguments, FormatArguments.Problem>) -> String? {
        switch (expected, found) {
        case let (.success(wanted), .success(actual)) where wanted == actual:
            return nil
        case let (_, .failure(problem)):
            return problem.description
        case let (.success(wanted), .success(actual)):
            var differences: [String] = []
            for argument in Set(wanted.conversions.keys).union(actual.conversions.keys).sorted() {
                switch (wanted.conversions[argument], actual.conversions[argument]) {
                case (_?, nil): differences.append("argument \(argument) is missing")
                case (nil, _?): differences.append("argument \(argument) is extra")
                case let (wanted?, actual?) where wanted != actual:
                    differences.append("argument \(argument): \(actual) instead of \(wanted)")
                default: break
                }
            }
            return differences.joined(separator: "; ")
        case (.failure, _):
            return "takes arguments its key cannot"
        }
    }
}

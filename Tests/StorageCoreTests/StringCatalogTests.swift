import Foundation
import StorageCore
import Testing

/// The string catalog is the app's only localization: every user-visible
/// string in `App/` resolves through it, and Xcode rewrites it on build.
/// These checks keep it in the state the German pass left it in.
struct StringCatalogTests {
    private typealias Dict = [String: Any]

    /// Package.swift sits at the root of the repository, three levels above
    /// this file, and the catalog with the app's resources.
    private var file: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Resources/Localizable.xcstrings")
    }

    private func text() throws -> String {
        let data = try Data(contentsOf: file)
        return try #require(String(data: data, encoding: .utf8))
    }

    private func catalog() throws -> Dict {
        guard let catalog = try JSONSerialization.jsonObject(with: Data(text().utf8)) as? Dict else {
            throw ReadError.malformed
        }
        #expect(catalog["sourceLanguage"] as? String == "en")
        #expect(catalog["version"] as? String == "1.0")
        return catalog
    }

    private func strings() throws -> Dict {
        try #require(catalog()["strings"] as? Dict)
    }

    @Test func keysStayInScalarsOrderAsXcodeWritesThem() throws {
        let keys = try orderedKeys()
        #expect(Set(keys) == Set(try strings().keys))
        let sorted = keys.sorted {
            Array($0.unicodeScalars).lexicographicallyPrecedes(Array($1.unicodeScalars)) { $0.value < $1.value }
        }
        #expect(keys == sorted)
    }

    @Test func everyKeyHasGerman() throws {
        for (key, value) in try strings() {
            let localizations = try #require((value as? Dict)?["localizations"] as? Dict, "“\(key)” has no localizations")
            #expect(localizations["de"] != nil, "“\(key)” has no German")
        }
    }

    @Test func germanKeepsEveryPlaceholderAndPluralForm() throws {
        for (key, value) in try strings() {
            let localizations = try #require((value as? Dict)?["localizations"] as? Dict, "“\(key)” has no localizations")
            let german = try #require(localizations["de"] as? Dict, "“\(key)” has no German")
            let english = localizations["en"] as? Dict
            let expected = specifiers(in: key)
            var languages = [("de", german)]
            if let english { languages.append(("en", english)) }
            for (language, forms) in languages {
                if let unit = forms["stringUnit"] as? Dict, let wording = unit["value"] as? String {
                    #expect(specifiers(in: wording) == expected,
                            "“\(key)” (\(language)) has \(specifiers(in: wording)); the key has \(expected)")
                }
                if let variations = forms["variations"] as? [String: [String: [String: Any]]] {
                    for (kind, categories) in variations {
                        for (category, form) in categories {
                            let unit = try #require(form["stringUnit"] as? Dict, "“\(key)” (\(language)) has no \(kind) wording")
                            let wording = try #require(unit["value"] as? String)
                            #expect(specifiers(in: wording) == expected,
                                    "“\(key)” (\(language), \(kind), \(category)) has \(specifiers(in: wording)); the key has \(expected)")
                        }
                    }
                }
            }
            // A plural the source language distinguishes needs a German form.
            for (kind, categories) in (english?["variations"] as? [String: [String: [String: Any]]]) ?? [:] {
                let forms = Set(categories.keys).sorted()
                let germanForms = Set(((german["variations"] as? [String: [String: [String: Any]]])?[kind] ?? [:]).keys).sorted()
                #expect(germanForms == forms, "“\(key)” has \(kind) forms \(forms) in English and \(germanForms) in German")
            }
        }
    }

    /// The keys of the `strings` object in the order the file lists them.
    /// `JSONSerialization` forgets that order, so this reads the text.
    private func orderedKeys() throws -> [String] {
        let scanner = TextScanner(try text())
        scanner.skipWhitespace()
        guard scanner.match("{") else { throw ReadError.malformed }
        // The catalog's other top-level keys come first.
        while true {
            scanner.skipWhitespace()
            if scanner.match("}") { throw ReadError.missingField("strings") }
            let key = try scanner.string()
            guard scanner.skipWhitespaceThen(":") else { throw ReadError.malformed }
            if key == "strings" { break }
            guard scanner.value() else { throw ReadError.malformed }
            scanner.skipWhitespace()
            _ = scanner.match(",")
        }
        scanner.skipWhitespace()
        guard scanner.match("{") else { throw ReadError.malformed }
        var keys: [String] = []
        while true {
            scanner.skipWhitespace()
            if scanner.match("}") { return keys }
            keys.append(try scanner.string())
            guard scanner.skipWhitespaceThen(":"), scanner.value() else { throw ReadError.malformed }
            scanner.skipWhitespace()
            _ = scanner.match(",")
        }
    }

    /// The conversions a format string takes, in order: `%@`, `%lld`, `%1$@`.
    /// Positions are dropped, since German may number what English leaves
    /// to order.
    private func specifiers(in text: String) -> [String] {
        let pattern = /%(?:(\d+)\$)?(?:[-+ 0#]*\d*(?:\.\d+)?)?(?:hh|h|ll|l|q|z|t|L)?[@diufFeEgGxXosc]/
        return text.matches(of: pattern).map { match in
            // The conversion without its position: “%1$@” and “%@” agree.
            if let position = match.output.1 {
                return String(match.output.0).replacingOccurrences(of: position + "$", with: "")
            }
            return String(match.output.0)
        }
    }
}

/// Steps through JSON text, keeping the order of the keys.
private final class TextScanner {
    private let bytes: [UInt8]
    private var index = 0

    init(_ text: String) { bytes = Array(text.utf8) }

    func skipWhitespace() {
        while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    func skipWhitespaceThen(_ literal: String) -> Bool {
        skipWhitespace()
        return match(literal)
    }

    func match(_ literal: String) -> Bool {
        let wanted = Array(literal.utf8)
        guard Array(bytes[index..<min(index + wanted.count, bytes.count)]) == wanted else { return false }
        index += wanted.count
        return true
    }

    /// A JSON string, decoded, leaving the index after its closing quote.
    func string() throws -> String {
        guard index < bytes.count, bytes[index] == 0x22 else { throw ReadError.malformed }
        var end = index + 1
        while end < bytes.count {
            if bytes[end] == 0x5C { end += 2; continue }
            if bytes[end] == 0x22 { break }
            end += 1
        }
        guard end < bytes.count else { throw ReadError.malformed }
        defer { index = end + 1 }
        return try #require(JSONSerialization.jsonObject(with: Data(bytes[index...end]), options: .fragmentsAllowed) as? String)
    }

    /// Steps over one value: a string, a number, an object or an array.
    /// False when the text ends inside a value.
    func value() -> Bool {
        skipWhitespace()
        guard index < bytes.count else { return false }
        switch bytes[index] {
        case 0x22:
            _ = try? string()
            return true
        case 0x7B, 0x5B:
            var depth = 0
            while index < bytes.count {
                switch bytes[index] {
                case 0x7B, 0x5B: depth += 1
                case 0x7D, 0x5D:
                    depth -= 1
                    if depth == 0 { index += 1; return true }
                case 0x22:
                    _ = try? string()
                    continue
                default: break
                }
                index += 1
            }
            return false
        default:
            while index < bytes.count, ![0x2C, 0x7D, 0x5D].contains(bytes[index]) { index += 1 }
            return true
        }
    }
}

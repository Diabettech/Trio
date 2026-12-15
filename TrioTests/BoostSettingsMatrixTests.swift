import Foundation
import Testing
@testable import Trio

/// Block a of the Boost settings matrix (blocks b to f are BoostConfigurationMatrixTests in
/// BoostV5Core): every Boost setting read from the stored preferences file is the value the person
/// saved, and a setting missing from the file is its default.
///
/// AAPS case C1: a dosing limit read through Simple Mode came back as its factory default whatever the
/// person had set, and nothing failed because the default was a plausible value. Trio has no Simple
/// Mode; the same failure here would come from the hand-written decoder in Preferences.swift, where a
/// key left out of it, decoded as the wrong type, read from the wrong key or clamped to a range that
/// excludes ordinary values reads as the default with no error. The keys are taken from the struct, so
/// a Boost setting added later is covered without editing this file.
@Suite("Boost settings matrix: read path") struct BoostSettingsMatrixTests {
    /// Written as true on every save; a file without it migrates boostMaxIOB, so a stored false is
    /// never read back (Preferences.swift).
    private let notRoundTripped: Set<String> = ["boostMaxIOBMigrated"]

    private func boostKeys() -> [(name: String, defaultValue: Any)] {
        Mirror(reflecting: Preferences()).children.compactMap { child in
            guard let name = child.label, name.hasPrefix("boost"), !notRoundTripped.contains(name) else { return nil }
            return (name, child.value)
        }
    }

    private func defaultFile() throws -> [String: Any] {
        let data = try JSONCoding.encoder.encode(Preferences())
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func read(_ file: [String: Any], _ name: String) throws -> Any? {
        let prefs = try JSONCoding.decoder.decode(Preferences.self, from: JSONSerialization.data(withJSONObject: file))
        return Mirror(reflecting: prefs).children.first { $0.label == name }?.value
    }

    /// Whether a value read from the struct equals one stored in the file.
    private func matches(_ read: Any?, _ stored: Any) -> Bool {
        if let d = read as? Decimal, let n = stored as? NSDecimalNumber {
            return abs(NSDecimalNumber(decimal: d - n.decimalValue).doubleValue) < 1E-9
        }
        if let m = read as? BoostMode, let s = stored as? String { return m.rawValue == s }
        return read.map { String(describing: $0) } == String(describing: stored)
    }

    /// Values other than the default to store, as the file holds them. A range clamp may change some;
    /// a key passes when any one reads back as stored.
    private func candidates(_ defaultValue: Any) -> [Any] {
        switch defaultValue {
        case let b as Bool: return [!b]
        case let i as Int: return [i + 1]
        case let d as Decimal:
            return [d + 0.5, d - 0.5, d + 1, d - 1, d * 2, d / 2, d * 1.1, d * 0.9, 0.5, 1].filter { $0 != d }
                .map { NSDecimalNumber(decimal: $0) }
        case is [String]: return [["matrix"]]
        case let m as BoostMode: return BoostMode.allCases.filter { $0 != m }.map(\.rawValue)
        default: return []
        }
    }

    @Test("Every Boost setting saved at a value other than its default reads back as saved") func roundTrip() throws {
        let keys = boostKeys()
        // 60 after Boost dynamic ISF settings were removed, 8 December 2026; 59 after the tight-ramp trial
        // switch was removed, 15 December 2026.
        #expect(keys.count >= 59)
        let file = try defaultFile()
        var bad: [String] = []
        for (name, defaultValue) in keys {
            guard file[name] != nil else {
                bad.append("\(name): not written to the preferences file")
                continue
            }
            let options = candidates(defaultValue)
            if options.isEmpty { bad.append("\(name): no test value for \(type(of: defaultValue))") }
            var stored = file
            let readBack = try options.contains { option in
                stored[name] = option
                return matches(try read(stored, name), option)
            }
            if !options.isEmpty, !readBack {
                bad.append("\(name): none of \(options) read back as stored (default \(defaultValue))")
            }
        }
        #expect(bad.isEmpty, "Boost settings not read back as saved:\n\(bad.joined(separator: "\n"))")
    }

    @Test("A Boost setting missing from a file of non-default values reads as its default") func missingKeyIsDefault() throws {
        let keys = boostKeys()
        var full = try defaultFile()
        for (name, defaultValue) in keys {
            if let option = candidates(defaultValue).first { full[name] = option }
        }
        var bad: [String] = []
        for (name, defaultValue) in keys {
            var file = full
            file.removeValue(forKey: name)
            let value = try read(file, name)
            if value.map({ String(describing: $0) }) != String(describing: defaultValue) {
                bad.append("\(name): missing key read as \(String(describing: value)), default \(defaultValue)")
            }
        }
        #expect(bad.isEmpty, "Boost settings whose missing key is not the default:\n\(bad.joined(separator: "\n"))")
    }
}

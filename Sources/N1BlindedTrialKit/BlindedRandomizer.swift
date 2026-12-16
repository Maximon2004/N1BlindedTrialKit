import Foundation

/// Randomization generators, code canonicalization, and deferred-key JSON parsing for blinded N-of-1 trials.
public enum BlindedRandomizer {
    /// Maximum allowed byte size when importing an external deferred key JSON file (1 MiB).
    public static let maxKeyImportBytes = 1_048_576

    /// Returns the ordered set of blinded codes for a given `BlindingMode` and trial duration.
    public static func codes(for mode: BlindingMode, durationDays: Int) -> [String] {
        switch mode {
        case .twoBottleCodes:
            return ["Code A", "Code B"]
        case .envelopePerDay:
            let count = max(2, durationDays)
            let width = count >= 100 ? 3 : 2
            return (1...count).map { String(format: "#%0\(width)d", $0) }
        }
    }

    /// Normalizes user-entered or externally imported codes into canonical form (`#01` / `Code A`).
    public static func canonicalCode(_ raw: String, mode: BlindingMode) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        switch mode {
        case .envelopePerDay:
            let digitsOnly = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
            if let num = Int(digitsOnly.trimmingCharacters(in: .whitespacesAndNewlines)), num > 0 {
                return num >= 100 ? String(format: "#%03d", num) : String(format: "#%02d", num)
            }
            return trimmed
        case .twoBottleCodes:
            let lower = trimmed.lowercased()
            if lower == "a" || lower == "code a" || lower == "code_a" || lower == "bottle a" {
                return "Code A"
            }
            if lower == "b" || lower == "code b" || lower == "code_b" || lower == "bottle b" {
                return "Code B"
            }
            return trimmed
        }
    }

    /// Generates an exactly balanced, shuffled Condition A / Condition B sequence across numbered envelopes (`#01`–`#NN`).
    ///
    /// For even `days` (e.g. 14), guarantees exact `days / 2` active and `days / 2` placebo assignments;
    /// for odd `days`, the two arms differ by at most 1.
    public static func generateBalancedEnvelopeSequence<G: RandomNumberGenerator>(
        days: Int,
        using generator: inout G
    ) -> [String: BlindedArm] {
        let total = max(2, days)
        let extraActive = (total % 2 == 1) ? (Bool.random(using: &generator) ? 1 : 0) : 0
        let activeCount = (total / 2) + extraActive
        let placeboCount = total - activeCount

        var arms = Array(repeating: BlindedArm.active, count: activeCount)
            + Array(repeating: BlindedArm.placebo, count: placeboCount)
        arms.shuffle(using: &generator)

        let envelopeCodes = codes(for: .envelopePerDay, durationDays: total)
        var result: [String: BlindedArm] = [:]
        for (code, arm) in zip(envelopeCodes, arms) {
            result[code] = arm
        }
        return result
    }

    /// Generates a balanced envelope sequence using `SystemRandomNumberGenerator`.
    public static func generateBalancedEnvelopeSequence(days: Int) -> [String: BlindedArm] {
        var rng = SystemRandomNumberGenerator()
        return generateBalancedEnvelopeSequence(days: days, using: &rng)
    }

    /// Generates a randomized complementary assignment for `Code A` and `Code B` (one active, one placebo).
    public static func generateTwoBottleAssignment<G: RandomNumberGenerator>(
        using generator: inout G
    ) -> [String: BlindedArm] {
        let aIsActive = Bool.random(using: &generator)
        return [
            "Code A": aIsActive ? .active : .placebo,
            "Code B": aIsActive ? .placebo : .active,
        ]
    }

    /// Generates a complementary two-bottle assignment using `SystemRandomNumberGenerator`.
    public static func generateTwoBottleAssignment() -> [String: BlindedArm] {
        var rng = SystemRandomNumberGenerator()
        return generateTwoBottleAssignment(using: &rng)
    }

    /// Loads and parses a deferred JSON key file from disk with a 1 MiB size guardrail.
    public static func parseKeyJSON(from url: URL, mode: BlindingMode) throws -> [String: BlindedArm] {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           size > maxKeyImportBytes {
            throw BlindedKeyImportError.fileTooLarge
        }
        let data = try Data(contentsOf: url)
        return try parseKeyJSON(data, mode: mode)
    }

    /// Parses a deferred key JSON payload in either flat (`{"#01": "condition_a", ...}`)
    /// or wrapped (`{"key": {...}}` / `{"assignments": {...}}`) form.
    public static func parseKeyJSON(_ data: Data, mode: BlindingMode) throws -> [String: BlindedArm] {
        guard data.count <= maxKeyImportBytes else {
            throw BlindedKeyImportError.fileTooLarge
        }
        guard let jsonObj = try? JSONSerialization.jsonObject(with: data, options: []),
              let rootDict = jsonObj as? [String: Any] else {
            throw BlindedKeyImportError.invalidJSONFormat
        }

        let rawMap: [String: String]
        if let nested = (rootDict["key"] as? [String: String]) ?? (rootDict["assignments"] as? [String: String]) {
            rawMap = nested
        } else if let direct = rootDict as? [String: String] {
            rawMap = direct
        } else {
            throw BlindedKeyImportError.invalidJSONFormat
        }

        guard !rawMap.isEmpty else {
            throw BlindedKeyImportError.emptyKeyMap
        }

        var parsed: [String: BlindedArm] = [:]
        for (rawCode, rawArm) in rawMap {
            let code = canonicalCode(rawCode, mode: mode)
            guard !code.isEmpty else { continue }
            let armNorm = rawArm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch armNorm {
            case "condition_a", "bedingung_a", "a", "active", "wirkstoff", "intervention", "treatment":
                parsed[code] = .active
            case "condition_b", "bedingung_b", "b", BlindedArm.placebo.rawValue, "control", "kontrolle":
                parsed[code] = .placebo
            default:
                throw BlindedKeyImportError.invalidArmValue(rawArm)
            }
        }

        guard !parsed.isEmpty else {
            throw BlindedKeyImportError.emptyKeyMap
        }
        return parsed
    }

    // MARK: - Internal Serialization Helpers

    static func normalizeKeyMap(_ map: [String: BlindedArm], mode: BlindingMode) -> [String: BlindedArm] {
        var result: [String: BlindedArm] = [:]
        for (code, arm) in map {
            let canonical = canonicalCode(code, mode: mode)
            if !canonical.isEmpty {
                result[canonical] = arm
            }
        }
        return result
    }

    static func encodeKeyMap(_ map: [String: BlindedArm], mode: BlindingMode) -> String {
        let normalized = normalizeKeyMap(map, mode: mode).mapValues(\.rawValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalized),
              let str = String(data: data, encoding: .utf8) else {
            return ""
        }
        return str
    }

    static func decodeRawKeyPayload(_ payload: String, mode: BlindingMode) -> [String: BlindedArm]? {
        guard let data = payload.data(using: .utf8),
              let raw = try? JSONDecoder().decode([String: String].self, from: data) else {
            return nil
        }
        var result: [String: BlindedArm] = [:]
        for (code, armRaw) in raw {
            let canonical = canonicalCode(code, mode: mode)
            if !canonical.isEmpty, let arm = BlindedArm(rawValue: armRaw) {
                result[canonical] = arm
            }
        }
        return result
    }
}

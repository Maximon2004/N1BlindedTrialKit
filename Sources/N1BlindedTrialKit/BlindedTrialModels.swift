import Foundation

/// Self-blinding randomization scheme for an N-of-1 crossover trial.
public enum BlindingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// One numbered envelope/packet per day (e.g. `#01`–`#14`), shuffled with balanced arm counts.
    case envelopePerDay = "envelope_per_day"
    /// Two blinded containers (`Code A` / `Code B`) assigned to complementary trial arms.
    case twoBottleCodes = "two_bottle_codes"

    public var id: String { rawValue }
}

/// True condition assigned to a blinded code (strictly hidden while `isUnblinded == false`).
public enum BlindedArm: String, CaseIterable, Identifiable, Codable, Sendable {
    case active = "active"
    case placebo = "placebo"

    public var id: String { rawValue }
}

/// Daily participant guess recorded to evaluate blinding integrity after unblinding.
public enum BlindedUserGuess: String, CaseIterable, Identifiable, Codable, Sendable {
    case active = "active"
    case placebo = "placebo"
    case unsure = "unsure"

    public var id: String { rawValue }
}

/// Errors thrown while importing or validating a deferred randomization key JSON payload.
public enum BlindedKeyImportError: LocalizedError, Equatable, Sendable {
    case fileTooLarge
    case invalidJSONFormat
    case emptyKeyMap
    case invalidArmValue(String)

    public var errorDescription: String? {
        switch self {
        case .fileTooLarge:
            return "Key JSON exceeds the 1 MB safety limit."
        case .invalidJSONFormat:
            return "Invalid key JSON format. Expected a mapping like {\"#01\": \"condition_a\", \"#02\": \"condition_b\"}."
        case .emptyKeyMap:
            return "The key map must assign at least one code."
        case .invalidArmValue(let raw):
            return "Unsupported condition '\(raw)'. Expected 'condition_a' or 'condition_b'."
        }
    }
}

/// Single day's blinded intake record within a `BlindedTrialConfig`.
///
/// Stores only the blinded code taken and optional participant guess — never the unblinded condition.
public struct BlindedDailyRecord: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let date: Date
    public let dateKey: String
    public let codeTaken: String
    public let takenAt: Date
    public let userGuess: BlindedUserGuess
    public let notes: String

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        codeTaken: String,
        takenAt: Date = Date(),
        userGuess: BlindedUserGuess = .unsure,
        notes: String = "",
        calendar: Calendar = .current
    ) {
        let start = calendar.startOfDay(for: date)
        self.id = id
        self.date = start
        self.dateKey = DateFormatters.dateKey(from: start, calendar: calendar)
        self.codeTaken = codeTaken
        self.takenAt = takenAt
        self.userGuess = userGuess
        self.notes = notes
    }
}

/// Neutral daily biometric and subjective observation joined against blinded intake records by `dateKey`.
public struct DailyObservation: Identifiable, Equatable, Codable, Sendable {
    public var id: String { dateKey }

    public let date: Date
    public let dateKey: String
    public let updatedAt: Date

    // Objective biometric metrics
    public let totalSleepMinutes: Double?
    public let sleepOnset: Date?
    public let restingHRBpm: Double?
    public let hrvSDNNMs: Double?

    // Subjective self-report ratings (1–5 scale)
    public let energy: Double?
    public let focus: Double?
    public let mood: Double?
    public let stress: Double?

    public init(
        date: Date,
        updatedAt: Date = Date(),
        totalSleepMinutes: Double? = nil,
        sleepOnset: Date? = nil,
        restingHRBpm: Double? = nil,
        hrvSDNNMs: Double? = nil,
        energy: Double? = nil,
        focus: Double? = nil,
        mood: Double? = nil,
        stress: Double? = nil,
        calendar: Calendar = .current
    ) {
        let start = calendar.startOfDay(for: date)
        self.date = start
        self.dateKey = DateFormatters.dateKey(from: start, calendar: calendar)
        self.updatedAt = updatedAt
        self.totalSleepMinutes = totalSleepMinutes
        self.sleepOnset = sleepOnset
        self.restingHRBpm = restingHRBpm
        self.hrvSDNNMs = hrvSDNNMs
        self.energy = energy
        self.focus = focus
        self.mood = mood
        self.stress = stress
    }
}

/// Configuration, daily intake log, and zero-leak key state for a self-blinded N-of-1 trial.
///
/// **Zero-Leak Invariant**: The serialized assignment map (`sealedKeyPayload`) is encapsulated and
/// strictly gated behind `isUnblinded == true`. No evaluation report, lookup helper, or CSV export
/// may inspect or reveal condition assignments while `isUnblinded == false`.
public struct BlindedTrialConfig: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var title: String
    public var activeLabel: String
    public var placeboLabel: String
    public var startDate: Date
    public var durationDays: Int
    public var blindingMode: BlindingMode
    public private(set) var isUnblinded: Bool
    public private(set) var unblindedAt: Date?
    public private(set) var deferredKeyPending: Bool
    /// Generic metric identifiers tracked alongside core outcomes (e.g. `"pvt_median_rt"`, `"dsst_correct"`).
    public var enabledMetricIDs: [String]
    public var metricTimingHint: String?
    public let createdAt: Date
    public var records: [BlindedDailyRecord]

    /// JSON-encoded `[String: String]` mapping canonicalized code -> internal condition key.
    /// Encapsulated so callers cannot accidentally read the mapping before `isUnblinded == true`.
    private var sealedKeyPayload: String

    public init(
        id: UUID = UUID(),
        title: String,
        activeLabel: String = "Condition A",
        placeboLabel: String = "Condition B",
        startDate: Date = Date(),
        durationDays: Int = 14,
        blindingMode: BlindingMode = .envelopePerDay,
        deferredKeyPending: Bool = false,
        enabledMetricIDs: [String] = [],
        metricTimingHint: String? = nil,
        records: [BlindedDailyRecord] = [],
        createdAt: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.id = id
        self.title = title
        self.activeLabel = activeLabel
        self.placeboLabel = placeboLabel
        self.startDate = calendar.startOfDay(for: startDate)
        self.durationDays = max(2, durationDays)
        self.blindingMode = blindingMode
        self.isUnblinded = false
        self.unblindedAt = nil
        self.sealedKeyPayload = ""
        self.deferredKeyPending = deferredKeyPending
        self.enabledMetricIDs = enabledMetricIDs
        self.metricTimingHint = metricTimingHint
        self.createdAt = createdAt
        self.records = records
    }

    // MARK: - Schedule & Progress

    /// Inclusive final day of the trial (`startDate + durationDays - 1`).
    public func endDate(calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: startDate)
        return calendar.date(byAdding: .day, value: max(1, durationDays) - 1, to: start) ?? start
    }

    /// Inclusive final day of the trial in the current calendar.
    public var endDate: Date {
        endDate(calendar: .current)
    }

    /// Natural unlock activates once the local calendar day is strictly after `endDate`.
    public func canUnlockNaturally(asOf referenceDate: Date = Date(), calendar: Calendar = .current) -> Bool {
        let today = calendar.startOfDay(for: referenceDate)
        let end = calendar.startOfDay(for: endDate(calendar: calendar))
        return today > end
    }

    /// Number of remaining days until natural unlock (`0` when ready to unlock).
    public func daysUntilNaturalUnlock(asOf referenceDate: Date = Date(), calendar: Calendar = .current) -> Int {
        let today = calendar.startOfDay(for: referenceDate)
        let end = calendar.startOfDay(for: endDate(calendar: calendar))
        guard today <= end else { return 0 }
        let diff = calendar.dateComponents([.day], from: today, to: end).day ?? 0
        return max(1, diff + 1)
    }

    /// Returns the 1-based trial day index if `date` falls within `[startDate, endDate]`.
    public func dayNumber(on date: Date, calendar: Calendar = .current) -> Int? {
        let target = calendar.startOfDay(for: date)
        let start = calendar.startOfDay(for: startDate)
        let diff = calendar.dateComponents([.day], from: start, to: target).day ?? 0
        guard diff >= 0, diff < durationDays else { return nil }
        return diff + 1
    }

    /// Whether the trial is actively collecting blinded observations on `date`.
    public func isActive(on date: Date, calendar: Calendar = .current) -> Bool {
        !isUnblinded && dayNumber(on: date, calendar: calendar) != nil
    }

    /// Ordered codes available for daily logging under this trial's `blindingMode`.
    public var availableCodes: [String] {
        BlindedRandomizer.codes(for: blindingMode, durationDays: durationDays)
    }

    /// Indicates whether a non-empty sealed key is already stored locally (without revealing its contents).
    public var hasStoredSealedKey: Bool {
        !deferredKeyPending && !sealedKeyPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Daily records sorted chronologically by `dateKey`.
    public var sortedRecords: [BlindedDailyRecord] {
        records.sorted { $0.dateKey < $1.dateKey }
    }

    /// Returns the intake record for a specific `yyyy-MM-dd` day key, if logged.
    public func record(forDateKey dateKey: String) -> BlindedDailyRecord? {
        records.first { $0.dateKey == dateKey }
    }

    /// Suggested next code for logging on `date` (avoids reusing already logged envelopes in envelope mode).
    public func suggestedCode(for date: Date, calendar: Calendar = .current) -> String {
        switch blindingMode {
        case .twoBottleCodes:
            return availableCodes.first ?? "Code A"
        case .envelopePerDay:
            let used = Set(records.map { BlindedRandomizer.canonicalCode($0.codeTaken, mode: .envelopePerDay) })
            if let dayIdx = dayNumber(on: date, calendar: calendar), dayIdx >= 1, dayIdx <= availableCodes.count {
                let dayCode = availableCodes[dayIdx - 1]
                if !used.contains(dayCode) {
                    return dayCode
                }
            }
            if let firstUnused = availableCodes.first(where: { !used.contains($0) }) {
                return firstUnused
            }
            return availableCodes.first ?? "#01"
        }
    }

    // MARK: - Zero-Leak Key Management

    /// Seals an assignment map into `sealedKeyPayload` while keeping `isUnblinded == false`.
    public mutating func sealKeyMap(_ assignments: [String: BlindedArm]) {
        sealedKeyPayload = BlindedRandomizer.encodeKeyMap(assignments, mode: blindingMode)
        deferredKeyPending = false
        isUnblinded = false
        unblindedAt = nil
    }

    /// Unblinds using the locally stored sealed key. Returns `false` if no valid key is stored.
    @discardableResult
    public mutating func unblindWithStoredKey(at date: Date = Date()) -> Bool {
        guard !deferredKeyPending,
              let decoded = BlindedRandomizer.decodeRawKeyPayload(sealedKeyPayload, mode: blindingMode),
              !decoded.isEmpty else {
            return false
        }
        isUnblinded = true
        unblindedAt = date
        return true
    }

    /// Stores a deferred key provided after trial completion and immediately unblinds the trial.
    @discardableResult
    public mutating func unblindWithDeferredKey(_ assignments: [String: BlindedArm], at date: Date = Date()) -> Bool {
        let normalized = BlindedRandomizer.normalizeKeyMap(assignments, mode: blindingMode)
        guard !normalized.isEmpty else { return false }
        sealedKeyPayload = BlindedRandomizer.encodeKeyMap(normalized, mode: blindingMode)
        deferredKeyPending = false
        isUnblinded = true
        unblindedAt = date
        return true
    }

    /// **Zero-Leak Gate**: Returns the decoded code -> arm mapping ONLY when `isUnblinded == true`.
    public func revealedKeyMap() -> [String: BlindedArm]? {
        guard isUnblinded else { return nil }
        return BlindedRandomizer.decodeRawKeyPayload(sealedKeyPayload, mode: blindingMode)
    }

    /// **Zero-Leak Gate**: Returns the revealed condition for a code ONLY when `isUnblinded == true`.
    public func revealedArm(for code: String) -> BlindedArm? {
        guard isUnblinded, let map = revealedKeyMap() else { return nil }
        let canonical = BlindedRandomizer.canonicalCode(code, mode: blindingMode)
        return map[canonical]
    }

    /// Returns human-readable arm label (`activeLabel` / `placeboLabel`) ONLY when `isUnblinded == true`.
    public func revealedArmLabel(for arm: BlindedArm) -> String? {
        guard isUnblinded else { return nil }
        switch arm {
        case .active:
            let trimmed = activeLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Condition A" : trimmed
        case .placebo:
            let trimmed = placeboLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Condition B" : trimmed
        }
    }
}

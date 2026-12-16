import Foundation

// MARK: - Extensible Custom Metric Slot

/// Single custom endpoint value linked to a trial day (e.g. PVT median reaction time, DSST count, or pain score).
public struct BlindedCustomMetricValue: Equatable, Sendable {
    public let metricID: String
    public let title: String
    public let unit: String
    public let higherIsBetter: Bool
    public let value: Double

    public init(
        metricID: String,
        title: String,
        unit: String = "",
        higherIsBetter: Bool = true,
        value: Double
    ) {
        self.metricID = metricID
        self.title = title
        self.unit = unit
        self.higherIsBetter = higherIsBetter
        self.value = value
    }
}

/// Extensible provider protocol allowing arbitrary daily endpoints (cognitive tasks, lab markers,
/// symptom scales) to feed directly into N-of-1 Condition A vs. Condition B evaluations.
public protocol BlindedCustomMetricProvider: Sendable {
    func metrics(forDateKey dateKey: String) -> [BlindedCustomMetricValue]
}

/// Default no-op provider when no custom daily endpoints are supplied.
public struct EmptyBlindedMetricProvider: BlindedCustomMetricProvider {
    public init() {}

    public func metrics(forDateKey dateKey: String) -> [BlindedCustomMetricValue] { [] }
}

// MARK: - Joined Observation & Statistical Report Models

/// Single trial day joined with daily observations and optional custom metrics.
///
/// **Zero-Leak Invariant**: `condition` is strictly `nil` while `trial.isUnblinded == false`.
public struct BlindedJoinedDay: Identifiable, Equatable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String
    public let codeTaken: String
    public let condition: BlindedArm?
    public let userGuess: BlindedUserGuess
    public let sleepDurationMin: Double?
    public let sleepOnsetISO: String?
    /// Minutes offset relative to local midnight, wrapped to `[-720, +720)` so 23:30 = -30 and 00:30 = +30.
    public let sleepOnsetMinutesFromMidnight: Double?
    public let rhrBpm: Double?
    public let hrvMs: Double?
    public let energy: Double?
    public let focus: Double?
    public let mood: Double?
    public let stress: Double?
    public let customMetrics: [BlindedCustomMetricValue]
}

/// Descriptive summary statistics for a single trial arm.
public struct BlindedArmStats: Equatable, Sendable {
    public let n: Int
    public let mean: Double
    public let sd: Double?
    public let median: Double

    public init(n: Int, mean: Double, sd: Double?, median: Double) {
        self.n = n
        self.mean = mean
        self.sd = sd
        self.median = median
    }
}

/// Condition A vs. Condition B comparison for a single outcome metric.
public struct BlindedMetricComparison: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let unit: String
    public let higherIsBetter: Bool
    public let isClockTime: Bool
    public let decimals: Int
    public let active: BlindedArmStats?
    public let placebo: BlindedArmStats?
    public let absoluteDelta: Double?
    public let percentDelta: Double?
    public let cohensD: Double?

    /// Low-sample guardrail (`n < 5` in either arm) to discourage over-interpreting noisy N-of-1 effects.
    public var hasLowSampleWarning: Bool {
        (active?.n ?? 0) < 5 || (placebo?.n ?? 0) < 5
    }

    public var hasAnyData: Bool {
        (active?.n ?? 0) > 0 || (placebo?.n ?? 0) > 0
    }

    /// Formats a single arm's mean ± SD (or circular `HH:mm ± Xm` for clock-time metrics).
    public func formatStat(_ stats: BlindedArmStats?) -> String {
        guard let stats else { return "—" }
        if isClockTime {
            let meanClock = BlindedStudyEngine.formatMinutesFromMidnight(stats.mean)
            if let sd = stats.sd {
                return "\(meanClock) ± \(Int(sd.rounded()))m"
            }
            return meanClock
        }
        let meanStr = String(format: "%.\(decimals)f", stats.mean)
        let suffix = unit.isEmpty ? "" : " \(unit)"
        if let sd = stats.sd {
            let sdStr = String(format: "%.\(decimals)f", sd)
            return "\(meanStr) ± \(sdStr)\(suffix)"
        }
        return "\(meanStr)\(suffix)"
    }

    /// Formats the Condition A minus Condition B difference with optional relative percentage change.
    public func formatDelta() -> String {
        guard let absoluteDelta else { return "—" }
        let sign = absoluteDelta >= 0 ? "+" : ""
        if isClockTime {
            return "\(sign)\(Int(absoluteDelta.rounded())) min"
        }
        let absStr = String(format: "%.\(decimals)f", absoluteDelta)
        let suffix = unit.isEmpty ? "" : " \(unit)"
        if let percentDelta {
            let pctSign = percentDelta >= 0 ? "+" : ""
            return "\(sign)\(absStr)\(suffix) (\(pctSign)\(String(format: "%.1f", percentDelta))%)"
        }
        return "\(sign)\(absStr)\(suffix)"
    }
}

/// Quantifies how well blinding held by comparing daily participant guesses against revealed arms.
public struct BlindingIntegrityResult: Equatable, Sendable {
    public let totalAssignedDays: Int
    public let guessedDays: Int
    public let correctGuesses: Int
    public let unsureDays: Int
    /// Percentage of non-unsure days where `userGuess` matched the revealed condition (`0...100`),
    /// or `nil` if the participant answered `.unsure` on all assigned days.
    public let accuracyPct: Double?
}

/// Complete post-unblinding evaluation summary for a self-blinded N-of-1 trial.
public struct BlindedStudyReport: Equatable, Sendable {
    public let trialID: UUID
    public let trialTitle: String
    public let activeLabel: String
    public let placeboLabel: String
    public let joinedDays: [BlindedJoinedDay]
    public let activeDayCount: Int
    public let placeboDayCount: Int
    public let unassignedDayCount: Int
    public let comparisons: [BlindedMetricComparison]
    public let blindingIntegrity: BlindingIntegrityResult

    /// Trial-level low-sample caution triggered when either arm has fewer than 5 assigned days.
    public var hasLowSampleCaution: Bool {
        activeDayCount < 5 || placeboDayCount < 5
    }
}

// MARK: - Evaluation Engine

/// Pure-Foundation statistical engine for self-blinded N-of-1 crossover trials.
public enum BlindedStudyEngine {
    /// Joins logged blinded intake records with `DailyObservation` records and optional custom metrics.
    ///
    /// **Zero-Leak Invariant**: While `trial.isUnblinded == false`, `condition` is strictly `nil`.
    public static func joinDailyObservations(
        trial: BlindedTrialConfig,
        observations: [DailyObservation],
        metricProvider: BlindedCustomMetricProvider = EmptyBlindedMetricProvider(),
        calendar: Calendar = .current
    ) -> [BlindedJoinedDay] {
        let observationByKey = Dictionary(
            observations.map { ($0.dateKey, $0) },
            uniquingKeysWith: { first, second in
                first.updatedAt >= second.updatedAt ? first : second
            }
        )

        return trial.sortedRecords.map { record in
            let linked = observationByKey[record.dateKey]
            let condition = trial.isUnblinded ? trial.revealedArm(for: record.codeTaken) : nil
            let onsetDate = linked?.sleepOnset
            let onsetISO = onsetDate.map { DateFormatters.isoUTC(from: $0) }
            let onsetMinutes = onsetDate.map { minutesFromMidnight(for: $0, calendar: calendar) }

            return BlindedJoinedDay(
                dateKey: record.dateKey,
                codeTaken: record.codeTaken,
                condition: condition,
                userGuess: record.userGuess,
                sleepDurationMin: linked?.totalSleepMinutes,
                sleepOnsetISO: onsetISO,
                sleepOnsetMinutesFromMidnight: onsetMinutes,
                rhrBpm: linked?.restingHRBpm,
                hrvMs: linked?.hrvSDNNMs,
                energy: linked?.energy,
                focus: linked?.focus,
                mood: linked?.mood,
                stress: linked?.stress,
                customMetrics: metricProvider.metrics(forDateKey: record.dateKey)
            )
        }
    }

    /// Computes full Condition A vs. Condition B comparison statistics and Blinding Integrity score.
    ///
    /// **Zero-Leak Gate**: Strictly returns `nil` while `trial.isUnblinded == false`.
    public static func evaluate(
        trial: BlindedTrialConfig,
        observations: [DailyObservation],
        metricProvider: BlindedCustomMetricProvider = EmptyBlindedMetricProvider(),
        calendar: Calendar = .current
    ) -> BlindedStudyReport? {
        guard trial.isUnblinded else { return nil }

        let joined = joinDailyObservations(
            trial: trial,
            observations: observations,
            metricProvider: metricProvider,
            calendar: calendar
        )

        let activeDays = joined.filter { $0.condition == .active }
        let placeboDays = joined.filter { $0.condition == .placebo }
        let unassignedCount = joined.filter { $0.condition == nil }.count

        var comparisons: [BlindedMetricComparison] = [
            makeComparison(
                id: "sleep_duration",
                title: "Sleep Duration",
                unit: "min",
                higherIsBetter: true,
                isClockTime: false,
                decimals: 0,
                activeValues: activeDays.compactMap(\.sleepDurationMin),
                placeboValues: placeboDays.compactMap(\.sleepDurationMin)
            ),
            makeComparison(
                id: "sleep_onset",
                title: "Sleep Onset",
                unit: "",
                higherIsBetter: false,
                isClockTime: true,
                decimals: 0,
                activeValues: activeDays.compactMap(\.sleepOnsetMinutesFromMidnight),
                placeboValues: placeboDays.compactMap(\.sleepOnsetMinutesFromMidnight)
            ),
            makeComparison(
                id: "hrv",
                title: "HRV (SDNN)",
                unit: "ms",
                higherIsBetter: true,
                isClockTime: false,
                decimals: 1,
                activeValues: activeDays.compactMap(\.hrvMs),
                placeboValues: placeboDays.compactMap(\.hrvMs)
            ),
            makeComparison(
                id: "rhr",
                title: "Overnight RHR",
                unit: "bpm",
                higherIsBetter: false,
                isClockTime: false,
                decimals: 1,
                activeValues: activeDays.compactMap(\.rhrBpm),
                placeboValues: placeboDays.compactMap(\.rhrBpm)
            ),
            makeComparison(
                id: "energy",
                title: "Energy (1–5)",
                unit: "",
                higherIsBetter: true,
                isClockTime: false,
                decimals: 2,
                activeValues: activeDays.compactMap(\.energy),
                placeboValues: placeboDays.compactMap(\.energy)
            ),
            makeComparison(
                id: "focus",
                title: "Focus (1–5)",
                unit: "",
                higherIsBetter: true,
                isClockTime: false,
                decimals: 2,
                activeValues: activeDays.compactMap(\.focus),
                placeboValues: placeboDays.compactMap(\.focus)
            ),
            makeComparison(
                id: "mood",
                title: "Mood (1–5)",
                unit: "",
                higherIsBetter: true,
                isClockTime: false,
                decimals: 2,
                activeValues: activeDays.compactMap(\.mood),
                placeboValues: placeboDays.compactMap(\.mood)
            ),
            makeComparison(
                id: "stress",
                title: "Stress (1–5)",
                unit: "",
                higherIsBetter: false,
                isClockTime: false,
                decimals: 2,
                activeValues: activeDays.compactMap(\.stress),
                placeboValues: placeboDays.compactMap(\.stress)
            ),
        ]

        // Append any extensible custom metrics discovered across joined days in stable encounter order
        var customOrder: [String] = []
        var customMeta: [String: BlindedCustomMetricValue] = [:]
        var activeCustom: [String: [Double]] = [:]
        var placeboCustom: [String: [Double]] = [:]

        for day in joined {
            for metric in day.customMetrics {
                if customMeta[metric.metricID] == nil {
                    customOrder.append(metric.metricID)
                    customMeta[metric.metricID] = metric
                }
                if day.condition == .active {
                    activeCustom[metric.metricID, default: []].append(metric.value)
                } else if day.condition == .placebo {
                    placeboCustom[metric.metricID, default: []].append(metric.value)
                }
            }
        }

        for metricID in customOrder {
            guard let meta = customMeta[metricID] else { continue }
            comparisons.append(
                makeComparison(
                    id: "custom_\(metricID)",
                    title: meta.title,
                    unit: meta.unit,
                    higherIsBetter: meta.higherIsBetter,
                    isClockTime: false,
                    decimals: 1,
                    activeValues: activeCustom[metricID] ?? [],
                    placeboValues: placeboCustom[metricID] ?? []
                )
            )
        }

        let assignedDays = joined.filter { $0.condition != nil }
        let unsureDays = assignedDays.filter { $0.userGuess == .unsure }.count
        let guessedDays = assignedDays.filter { $0.userGuess != .unsure }
        let correctGuesses = guessedDays.filter { day in
            guard let cond = day.condition else { return false }
            return (cond == .active && day.userGuess == .active)
                || (cond == .placebo && day.userGuess == .placebo)
        }.count
        let accuracyPct: Double? = guessedDays.isEmpty
            ? nil
            : (Double(correctGuesses) / Double(guessedDays.count)) * 100.0

        let integrity = BlindingIntegrityResult(
            totalAssignedDays: assignedDays.count,
            guessedDays: guessedDays.count,
            correctGuesses: correctGuesses,
            unsureDays: unsureDays,
            accuracyPct: accuracyPct
        )

        return BlindedStudyReport(
            trialID: trial.id,
            trialTitle: trial.title,
            activeLabel: trial.revealedArmLabel(for: .active) ?? "Condition A",
            placeboLabel: trial.revealedArmLabel(for: .placebo) ?? "Condition B",
            joinedDays: joined,
            activeDayCount: activeDays.count,
            placeboDayCount: placeboDays.count,
            unassignedDayCount: unassignedCount,
            comparisons: comparisons,
            blindingIntegrity: integrity
        )
    }

    // MARK: - Statistical Primitives

    /// Computes sample count, arithmetic mean, Bessel-corrected sample SD (`n - 1`), and median.
    public static func computeArmStats(_ values: [Double]) -> BlindedArmStats? {
        guard !values.isEmpty else { return nil }
        let n = values.count
        let mean = values.reduce(0.0, +) / Double(n)
        let sorted = values.sorted()
        let median: Double = {
            if n % 2 == 1 {
                return sorted[n / 2]
            }
            return (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
        }()
        let sd: Double? = {
            guard n >= 2 else { return nil }
            let sumSq = values.reduce(0.0) { acc, val in
                let d = val - mean
                return acc + d * d
            }
            return sqrt(sumSq / Double(n - 1))
        }()
        return BlindedArmStats(n: n, mean: mean, sd: sd, median: median)
    }

    /// Computes pooled-SD Cohen's d (`(mean_active - mean_placebo) / s_pooled`).
    /// Returns `nil` if either arm has fewer than 2 observations or if pooled SD is zero.
    public static func computeCohensD(active: [Double], placebo: [Double]) -> Double? {
        guard let a = computeArmStats(active),
              let p = computeArmStats(placebo),
              a.n >= 2, p.n >= 2,
              let sdA = a.sd, let sdP = p.sd else {
            return nil
        }
        let df = Double(a.n + p.n - 2)
        guard df > 0 else { return nil }
        let pooledVar = (Double(a.n - 1) * sdA * sdA + Double(p.n - 1) * sdP * sdP) / df
        guard pooledVar > 0 else { return nil }
        let pooledSD = sqrt(pooledVar)
        guard pooledSD > 1e-12 else { return nil }
        return (a.mean - p.mean) / pooledSD
    }

    private static func makeComparison(
        id: String,
        title: String,
        unit: String,
        higherIsBetter: Bool,
        isClockTime: Bool,
        decimals: Int,
        activeValues: [Double],
        placeboValues: [Double]
    ) -> BlindedMetricComparison {
        let aStats = computeArmStats(activeValues)
        let pStats = computeArmStats(placeboValues)
        let absDelta: Double? = {
            guard let a = aStats, let p = pStats else { return nil }
            return a.mean - p.mean
        }()
        let pctDelta: Double? = {
            guard !isClockTime,
                  let delta = absDelta,
                  let p = pStats,
                  abs(p.mean) > 1e-9 else { return nil }
            return (delta / abs(p.mean)) * 100.0
        }()
        let d = computeCohensD(active: activeValues, placebo: placeboValues)

        return BlindedMetricComparison(
            id: id,
            title: title,
            unit: unit,
            higherIsBetter: higherIsBetter,
            isClockTime: isClockTime,
            decimals: decimals,
            active: aStats,
            placebo: pStats,
            absoluteDelta: absDelta,
            percentDelta: pctDelta,
            cohensD: d
        )
    }

    // MARK: - Circular Midnight Clock-Time Helpers

    /// Maps a local clock time onto a midnight-centered signed minute offset in `[-720, +720)`.
    ///
    /// Evening bedtimes wrap to negative offsets (e.g. `23:30` -> `-30`, `22:30` -> `-90`) while
    /// early-morning times remain positive (`00:30` -> `+30`), allowing clean averaging across midnight.
    public static func minutesFromMidnight(for date: Date, calendar: Calendar = .current) -> Double {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let rawMinutes = Double((comps.hour ?? 0) * 60 + (comps.minute ?? 0))
        return rawMinutes >= 720.0 ? rawMinutes - 1440.0 : rawMinutes
    }

    /// Formats a signed offset in minutes from midnight back into 24-hour `HH:mm` clock notation.
    public static func formatMinutesFromMidnight(_ offsetMinutes: Double) -> String {
        var wrapped = Int(offsetMinutes.rounded()) % 1440
        if wrapped < 0 {
            wrapped += 1440
        }
        return String(format: "%02d:%02d", wrapped / 60, wrapped % 60)
    }
}

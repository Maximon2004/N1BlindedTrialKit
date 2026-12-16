import Foundation
import N1BlindedTrialKit
import XCTest

private struct DeterministicSeededRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct MockPVTMetricProvider: BlindedCustomMetricProvider {
    let medianRTByDate: [String: Double]

    func metrics(forDateKey dateKey: String) -> [BlindedCustomMetricValue] {
        guard let rt = medianRTByDate[dateKey] else { return [] }
        return [
            BlindedCustomMetricValue(
                metricID: "pvt_median_rt",
                title: "PVT Median RT",
                unit: "ms",
                higherIsBetter: false,
                value: rt
            ),
        ]
    }
}

final class BlindedN1StudyTests: XCTestCase {
    private var utcCalendar: Calendar!

    override func setUp() {
        super.setUp()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        utcCalendar = cal
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        let components = DateComponents(
            calendar: utcCalendar,
            timeZone: utcCalendar.timeZone,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute
        )
        return utcCalendar.date(from: components)!
    }

    // MARK: - 1. Balanced Randomization & Reproducibility

    func testBalancedEnvelopeRandomizationEvenAndOddDays() {
        var rng = DeterministicSeededRNG(seed: 42)
        let seq14 = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 14, using: &rng)
        XCTAssertEqual(seq14.count, 14)
        XCTAssertEqual(seq14.values.filter { $0 == .active }.count, 7)
        XCTAssertEqual(seq14.values.filter { $0 == .placebo }.count, 7)
        XCTAssertNotNil(seq14["#01"])
        XCTAssertNotNil(seq14["#14"])

        // Deterministic RNG produces identical sequence for the same seed
        var rngRepeat = DeterministicSeededRNG(seed: 42)
        let seq14Repeat = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 14, using: &rngRepeat)
        XCTAssertEqual(seq14, seq14Repeat)

        let seq15 = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 15, using: &rng)
        XCTAssertEqual(seq15.count, 15)
        let active15 = seq15.values.filter { $0 == .active }.count
        let placebo15 = seq15.values.filter { $0 == .placebo }.count
        XCTAssertEqual(active15 + placebo15, 15)
        XCTAssertEqual(abs(active15 - placebo15), 1)

        // Minimum clamp of 2 days and 3-digit formatting for >= 100 days
        let seqMin = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 1, using: &rng)
        XCTAssertEqual(seqMin.count, 2)
        let codes100 = BlindedRandomizer.codes(for: .envelopePerDay, durationDays: 100)
        XCTAssertEqual(codes100.first, "#001")
        XCTAssertEqual(codes100.last, "#100")
    }

    func testTwoBottleRandomizationIsStrictlyComplementary() {
        var rng = DeterministicSeededRNG(seed: 1337)
        var sawActiveA = false
        var sawPlaceboA = false

        for _ in 0..<20 {
            let map = BlindedRandomizer.generateTwoBottleAssignment(using: &rng)
            XCTAssertEqual(map.count, 2)
            XCTAssertNotEqual(map["Code A"], map["Code B"])
            XCTAssertEqual(Set(map.values), [.active, .placebo])
            if map["Code A"] == .active { sawActiveA = true }
            if map["Code A"] == .placebo { sawPlaceboA = true }
        }

        XCTAssertTrue(sawActiveA)
        XCTAssertTrue(sawPlaceboA)
    }

    // MARK: - 2. Zero-Leak Invariant While Sealed

    func testZeroLeakWhileTrialIsSealed() {
        let start = makeDate(year: 2026, month: 3, day: 1)
        var trial = BlindedTrialConfig(
            title: "Magnesium Glycinate N=1",
            activeLabel: "Magnesium 400mg",
            placeboLabel: "Placebo",
            startDate: start,
            durationDays: 14,
            blindingMode: .envelopePerDay,
            calendar: utcCalendar
        )

        var rng = DeterministicSeededRNG(seed: 7)
        let keyMap = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 14, using: &rng)
        trial.sealKeyMap(keyMap)

        let record = BlindedDailyRecord(
            date: start,
            codeTaken: "#01",
            userGuess: .active,
            calendar: utcCalendar
        )
        trial.records.append(record)

        let observation = DailyObservation(
            date: start,
            hrvSDNNMs: 68.0,
            energy: 4,
            focus: 5,
            mood: 4,
            stress: 2,
            calendar: utcCalendar
        )

        // Strictly zero leak across model, evaluation engine, and CSV export
        XCTAssertFalse(trial.isUnblinded)
        XCTAssertTrue(trial.hasStoredSealedKey)
        XCTAssertNil(trial.revealedKeyMap())
        XCTAssertNil(trial.revealedArm(for: "#01"))
        XCTAssertNil(trial.revealedArmLabel(for: .active))
        XCTAssertNil(trial.revealedArmLabel(for: .placebo))
        XCTAssertNil(BlindedStudyEngine.evaluate(trial: trial, observations: [observation], calendar: utcCalendar))
        XCTAssertNil(
            BlindedCSVExporter.encodeCSV(
                trial: trial,
                observations: [observation],
                participantCode: "SUBJ-01",
                calendar: utcCalendar
            )
        )

        let joined = BlindedStudyEngine.joinDailyObservations(
            trial: trial,
            observations: [observation],
            calendar: utcCalendar
        )
        XCTAssertEqual(joined.count, 1)
        XCTAssertNil(joined.first?.condition)
        XCTAssertEqual(joined.first?.codeTaken, "#01")

        // Natural unlock is blocked on startDate and endDate, unlocked on endDate + 1
        let endDate = trial.endDate(calendar: utcCalendar)
        XCTAssertFalse(trial.canUnlockNaturally(asOf: start, calendar: utcCalendar))
        XCTAssertFalse(trial.canUnlockNaturally(asOf: endDate, calendar: utcCalendar))
        XCTAssertEqual(trial.daysUntilNaturalUnlock(asOf: start, calendar: utcCalendar), 14)
        XCTAssertEqual(trial.daysUntilNaturalUnlock(asOf: endDate, calendar: utcCalendar), 1)

        let dayAfterEnd = utcCalendar.date(byAdding: .day, value: 1, to: endDate)!
        XCTAssertTrue(trial.canUnlockNaturally(asOf: dayAfterEnd, calendar: utcCalendar))
        XCTAssertEqual(trial.daysUntilNaturalUnlock(asOf: dayAfterEnd, calendar: utcCalendar), 0)
    }

    // MARK: - 3. Schedule & Suggested Code Selection

    func testScheduleQueriesAndSuggestedCodeAvoidsReuse() {
        let start = makeDate(year: 2026, month: 4, day: 1)
        let day2 = makeDate(year: 2026, month: 4, day: 2)
        let day5 = makeDate(year: 2026, month: 4, day: 5)

        var trial = BlindedTrialConfig(
            title: "Envelope Suggestion Check",
            startDate: start,
            durationDays: 4,
            blindingMode: .envelopePerDay,
            calendar: utcCalendar
        )

        XCTAssertEqual(trial.dayNumber(on: start, calendar: utcCalendar), 1)
        XCTAssertEqual(trial.dayNumber(on: day2, calendar: utcCalendar), 2)
        XCTAssertNil(trial.dayNumber(on: day5, calendar: utcCalendar))
        XCTAssertTrue(trial.isActive(on: start, calendar: utcCalendar))
        XCTAssertFalse(trial.isActive(on: day5, calendar: utcCalendar))
        XCTAssertEqual(trial.suggestedCode(for: start, calendar: utcCalendar), "#01")

        // Log #02 out of order on day 1; day 2 should fall back to first unused (#01)
        trial.records.append(BlindedDailyRecord(date: start, codeTaken: "2", calendar: utcCalendar))
        XCTAssertEqual(trial.suggestedCode(for: day2, calendar: utcCalendar), "#01")

        let twoBottle = BlindedTrialConfig(
            title: "Two Bottle Check",
            startDate: start,
            durationDays: 4,
            blindingMode: .twoBottleCodes,
            calendar: utcCalendar
        )
        XCTAssertEqual(twoBottle.suggestedCode(for: start, calendar: utcCalendar), "Code A")
    }

    // MARK: - 4. Deferred Key JSON Parsing & Unblinding

    func testDeferredKeyZeroKnowledgeFlowAndJSONUnblinding() throws {
        let start = makeDate(year: 2026, month: 5, day: 1)
        let day2 = makeDate(year: 2026, month: 5, day: 2)

        var trial = BlindedTrialConfig(
            title: "Creatine Blinded",
            activeLabel: "Creatine 5g",
            placeboLabel: "Maltodextrin",
            startDate: start,
            durationDays: 4,
            blindingMode: .twoBottleCodes,
            deferredKeyPending: true,
            calendar: utcCalendar
        )

        trial.records = [
            BlindedDailyRecord(date: start, codeTaken: "Code A", userGuess: .active, calendar: utcCalendar),
            BlindedDailyRecord(date: day2, codeTaken: "Code B", userGuess: .placebo, calendar: utcCalendar),
        ]

        XCTAssertFalse(trial.hasStoredSealedKey)
        XCTAssertTrue(trial.deferredKeyPending)
        XCTAssertFalse(trial.unblindWithStoredKey())
        XCTAssertNil(BlindedStudyEngine.evaluate(trial: trial, observations: [], calendar: utcCalendar))

        // Parse deferred JSON with German alias & shorthand keys
        let json = Data(#"{"assignments": {"a": "wirkstoff", "b": "placebo"}}"#.utf8)
        let parsed = try BlindedRandomizer.parseKeyJSON(json, mode: .twoBottleCodes)
        XCTAssertEqual(parsed, ["Code A": .active, "Code B": .placebo])

        XCTAssertTrue(trial.unblindWithDeferredKey(parsed))
        XCTAssertTrue(trial.isUnblinded)
        XCTAssertFalse(trial.deferredKeyPending)
        XCTAssertNotNil(trial.unblindedAt)
        XCTAssertEqual(trial.revealedArm(for: "Code A"), .active)
        XCTAssertEqual(trial.revealedArm(for: "Code B"), .placebo)
        XCTAssertEqual(trial.revealedArmLabel(for: .active), "Creatine 5g")
        XCTAssertEqual(trial.revealedArmLabel(for: .placebo), "Maltodextrin")
    }

    func testKeyJSONParserVariantsAndValidationErrors() throws {
        // Flat envelope JSON with shorthand numbers and bilingual condition aliases
        let flatEnvelope = Data(##"{"1": "condition_a", "#2": "kontrolle", "03": "intervention", "4": "bedingung_b"}"##.utf8)
        let parsedEnvelope = try BlindedRandomizer.parseKeyJSON(flatEnvelope, mode: .envelopePerDay)
        XCTAssertEqual(parsedEnvelope, [
            "#01": .active,
            "#02": .placebo,
            "#03": .active,
            "#04": .placebo,
        ])

        // Wrapped under "key"
        let wrappedKey = Data(#"{"key": {"bottle a": "treatment", "bottle b": "control"}}"#.utf8)
        let parsedWrapped = try BlindedRandomizer.parseKeyJSON(wrappedKey, mode: .twoBottleCodes)
        XCTAssertEqual(parsedWrapped, ["Code A": .active, "Code B": .placebo])

        // Invalid arm throws structured error
        let badArm = Data(#"{"Code A": "mystery"}"#.utf8)
        XCTAssertThrowsError(try BlindedRandomizer.parseKeyJSON(badArm, mode: .twoBottleCodes)) { err in
            XCTAssertEqual(err as? BlindedKeyImportError, .invalidArmValue("mystery"))
        }

        // Empty map throws .emptyKeyMap
        let emptyMap = Data("{}".utf8)
        XCTAssertThrowsError(try BlindedRandomizer.parseKeyJSON(emptyMap, mode: .envelopePerDay)) { err in
            XCTAssertEqual(err as? BlindedKeyImportError, .emptyKeyMap)
        }

        // Malformed JSON throws .invalidJSONFormat
        let malformed = Data("[1, 2, 3]".utf8)
        XCTAssertThrowsError(try BlindedRandomizer.parseKeyJSON(malformed, mode: .envelopePerDay)) { err in
            XCTAssertEqual(err as? BlindedKeyImportError, .invalidJSONFormat)
        }

        // Payload over 1 MiB throws .fileTooLarge
        let oversized = Data(repeating: 0x20, count: BlindedRandomizer.maxKeyImportBytes + 1)
        XCTAssertThrowsError(try BlindedRandomizer.parseKeyJSON(oversized, mode: .envelopePerDay)) { err in
            XCTAssertEqual(err as? BlindedKeyImportError, .fileTooLarge)
        }
    }

    // MARK: - 5. Arm Aggregation, Cohen's d, Blinding Integrity & Extensible Metrics

    func testActiveVsPlaceboAggregationCohensDAndBlindingIntegrity() throws {
        let baseDate = makeDate(year: 2026, month: 6, day: 1)

        var trial = BlindedTrialConfig(
            title: "L-Theanine N=1",
            activeLabel: "L-Theanine",
            placeboLabel: "Placebo",
            startDate: baseDate,
            durationDays: 6,
            blindingMode: .envelopePerDay,
            enabledMetricIDs: ["pvt_median_rt"],
            calendar: utcCalendar
        )
        trial.sealKeyMap([
            "#01": .active,
            "#02": .active,
            "#03": .active,
            "#04": .placebo,
            "#05": .placebo,
            "#06": .placebo,
        ])

        // Exact values chosen for straightforward hand verification:
        // Active HRV:  [60, 64, 68] -> mean = 64, sample SD = 4.0
        // Placebo HRV: [50, 54, 58] -> mean = 54, sample SD = 4.0
        // Pooled SD = 4.0 -> Cohen's d = (64 - 54) / 4.0 = +2.50
        let specs: [(offset: Int, code: String, guess: BlindedUserGuess, hrv: Double, rhr: Double, sleep: Double, stress: Double, pvt: Double)] = [
            (0, "#01", .active,  60.0, 54.0, 450.0, 1.0, 240.0), // correct guess
            (1, "#02", .placebo, 64.0, 52.0, 460.0, 2.0, 245.0), // wrong guess
            (2, "#03", .unsure,  68.0, 53.0, 470.0, 2.0, 250.0), // unsure (excluded from denominator)
            (3, "#04", .placebo, 50.0, 58.0, 420.0, 4.0, 275.0), // correct guess
            (4, "#05", .active,  54.0, 60.0, 430.0, 4.0, 280.0), // wrong guess
            (5, "#06", .unsure,  58.0, 59.0, 440.0, 3.0, 285.0), // unsure
        ]

        var observations: [DailyObservation] = []
        var pvtMap: [String: Double] = [:]

        for spec in specs {
            let day = utcCalendar.date(byAdding: .day, value: spec.offset, to: baseDate)!
            let dateKey = DateFormatters.dateKey(from: day, calendar: utcCalendar)

            trial.records.append(
                BlindedDailyRecord(date: day, codeTaken: spec.code, userGuess: spec.guess, calendar: utcCalendar)
            )
            observations.append(
                DailyObservation(
                    date: day,
                    totalSleepMinutes: spec.sleep,
                    restingHRBpm: spec.rhr,
                    hrvSDNNMs: spec.hrv,
                    energy: spec.offset < 3 ? 4 : 3,
                    focus: spec.offset < 3 ? 5 : 3,
                    mood: 4,
                    stress: spec.stress,
                    calendar: utcCalendar
                )
            )
            pvtMap[dateKey] = spec.pvt
        }

        XCTAssertTrue(trial.unblindWithStoredKey())

        let provider = MockPVTMetricProvider(medianRTByDate: pvtMap)
        let report = try XCTUnwrap(
            BlindedStudyEngine.evaluate(
                trial: trial,
                observations: observations,
                metricProvider: provider,
                calendar: utcCalendar
            )
        )

        XCTAssertEqual(report.activeDayCount, 3)
        XCTAssertEqual(report.placeboDayCount, 3)
        XCTAssertEqual(report.unassignedDayCount, 0)
        XCTAssertTrue(report.hasLowSampleCaution) // 3 < 5 per arm

        // HRV verification
        let hrv = try XCTUnwrap(report.comparisons.first(where: { $0.id == "hrv" }))
        XCTAssertEqual(hrv.title, "HRV (SDNN)")
        XCTAssertEqual(hrv.active?.n, 3)
        XCTAssertEqual(hrv.placebo?.n, 3)
        XCTAssertTrue(hrv.hasLowSampleWarning)
        XCTAssertEqual(try XCTUnwrap(hrv.active?.mean), 64.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.active?.sd), 4.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.active?.median), 64.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.placebo?.mean), 54.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.absoluteDelta), 10.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.percentDelta), (10.0 / 54.0) * 100.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(hrv.cohensD), 2.5, accuracy: 1e-6)

        // Stress verification: active = [1, 2, 2] avg 5/3; placebo = [4, 4, 3] avg 11/3
        let stress = try XCTUnwrap(report.comparisons.first(where: { $0.id == "stress" }))
        XCTAssertEqual(try XCTUnwrap(stress.active?.mean), 5.0 / 3.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(stress.placebo?.mean), 11.0 / 3.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(stress.absoluteDelta), -2.0, accuracy: 1e-6)

        // Extensible custom metric slot (PVT Median RT)
        let pvt = try XCTUnwrap(report.comparisons.first(where: { $0.id == "custom_pvt_median_rt" }))
        XCTAssertEqual(pvt.title, "PVT Median RT")
        XCTAssertEqual(try XCTUnwrap(pvt.active?.mean), 245.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(pvt.placebo?.mean), 280.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(pvt.cohensD), -7.0, accuracy: 1e-6) // (245 - 280) / 5.0 = -7.0

        // Blinding Integrity: 2 correct out of 4 non-unsure guesses = 50.0% (2 unsure days)
        XCTAssertEqual(report.blindingIntegrity.totalAssignedDays, 6)
        XCTAssertEqual(report.blindingIntegrity.guessedDays, 4)
        XCTAssertEqual(report.blindingIntegrity.correctGuesses, 2)
        XCTAssertEqual(report.blindingIntegrity.unsureDays, 2)
        XCTAssertEqual(try XCTUnwrap(report.blindingIntegrity.accuracyPct), 50.0, accuracy: 1e-6)
    }

    // MARK: - 6. Circular Midnight Clock-Time Averaging & Low-Sample Guardrail

    func testCircularMidnightClockTimeAveragingAndFormatting() throws {
        // 23:30 (-30 min) and 00:30 (+30 min) must average cleanly to 00:00 (0 min), not 12:00
        let bedtimeBeforeMidnight = makeDate(year: 2026, month: 7, day: 1, hour: 23, minute: 30)
        let bedtimeAfterMidnight = makeDate(year: 2026, month: 7, day: 2, hour: 0, minute: 30)

        XCTAssertEqual(BlindedStudyEngine.minutesFromMidnight(for: bedtimeBeforeMidnight, calendar: utcCalendar), -30.0, accuracy: 1e-6)
        XCTAssertEqual(BlindedStudyEngine.minutesFromMidnight(for: bedtimeAfterMidnight, calendar: utcCalendar), 30.0, accuracy: 1e-6)
        XCTAssertEqual(BlindedStudyEngine.formatMinutesFromMidnight(-30.0), "23:30")
        XCTAssertEqual(BlindedStudyEngine.formatMinutesFromMidnight(0.0), "00:00")
        XCTAssertEqual(BlindedStudyEngine.formatMinutesFromMidnight(30.0), "00:30")

        let base = makeDate(year: 2026, month: 7, day: 1)
        var trial = BlindedTrialConfig(
            title: "Melatonin Sleep Onset",
            startDate: base,
            durationDays: 10,
            blindingMode: .envelopePerDay,
            calendar: utcCalendar
        )
        var keyMap: [String: BlindedArm] = [:]
        var observations: [DailyObservation] = []

        // 5 active days averaging 23:00 (-60 min), 5 placebo days crossing midnight averaging 00:00 (0 min)
        let activeTimes = [(22, 45), (23, 0), (23, 15), (22, 50), (23, 10)]
        let placeboTimes = [(23, 30), (0, 30), (23, 45), (0, 15), (0, 0)]

        for i in 0..<5 {
            let activeDate = utcCalendar.date(byAdding: .day, value: i, to: base)!
            let code = String(format: "#%02d", i + 1)
            keyMap[code] = .active
            trial.records.append(BlindedDailyRecord(date: activeDate, codeTaken: code, calendar: utcCalendar))
            let onset = makeDate(year: 2026, month: 7, day: 1 + i, hour: activeTimes[i].0, minute: activeTimes[i].1)
            observations.append(DailyObservation(date: activeDate, sleepOnset: onset, calendar: utcCalendar))
        }
        for i in 0..<5 {
            let placeboDate = utcCalendar.date(byAdding: .day, value: 5 + i, to: base)!
            let code = String(format: "#%02d", 6 + i)
            keyMap[code] = .placebo
            trial.records.append(BlindedDailyRecord(date: placeboDate, codeTaken: code, calendar: utcCalendar))
            let onset = makeDate(year: 2026, month: 7, day: 6 + i, hour: placeboTimes[i].0, minute: placeboTimes[i].1)
            observations.append(DailyObservation(date: placeboDate, sleepOnset: onset, calendar: utcCalendar))
        }

        trial.sealKeyMap(keyMap)
        XCTAssertTrue(trial.unblindWithStoredKey())

        let report = try XCTUnwrap(
            BlindedStudyEngine.evaluate(trial: trial, observations: observations, calendar: utcCalendar)
        )

        // n == 5 per arm clears the low-sample guardrail
        XCTAssertFalse(report.hasLowSampleCaution)
        let sleepOnset = try XCTUnwrap(report.comparisons.first(where: { $0.id == "sleep_onset" }))
        XCTAssertFalse(sleepOnset.hasLowSampleWarning)
        XCTAssertEqual(try XCTUnwrap(sleepOnset.active?.mean), -60.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sleepOnset.placebo?.mean), 0.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(sleepOnset.absoluteDelta), -60.0, accuracy: 1e-6)
        XCTAssertNil(sleepOnset.percentDelta) // Clock-time metrics omit percent delta
        XCTAssertTrue(sleepOnset.formatStat(sleepOnset.active).hasPrefix("23:00"))
        XCTAssertTrue(sleepOnset.formatStat(sleepOnset.placebo).hasPrefix("00:00"))
        XCTAssertEqual(sleepOnset.formatDelta(), "-60 min")
    }

    func testStatisticalPrimitivesEdgeCases() {
        XCTAssertNil(BlindedStudyEngine.computeArmStats([]))

        let single = BlindedStudyEngine.computeArmStats([42.0])
        XCTAssertEqual(single?.n, 1)
        XCTAssertEqual(single?.mean, 42.0)
        XCTAssertEqual(single?.median, 42.0)
        XCTAssertNil(single?.sd)

        // Even-count median averages the two middle values
        let even = BlindedStudyEngine.computeArmStats([10.0, 20.0, 30.0, 40.0])
        XCTAssertEqual(even?.median, 25.0)

        // Cohen's d returns nil for n < 2 or zero pooled variance
        XCTAssertNil(BlindedStudyEngine.computeCohensD(active: [10.0], placebo: [20.0, 22.0]))
        XCTAssertNil(BlindedStudyEngine.computeCohensD(active: [5.0, 5.0, 5.0], placebo: [3.0, 3.0, 3.0]))
    }

    // MARK: - 7. CSV Export Columns, Custom Metrics & OWASP Formula-Injection Escaping

    func testUnblindedCSVExportColumnsAndFormulaInjectionEscaping() throws {
        let day = makeDate(year: 2026, month: 8, day: 15)
        var trial = BlindedTrialConfig(
            title: "+SUM(A1:A2), Malicious",
            activeLabel: "Active",
            placeboLabel: "Placebo",
            startDate: day,
            durationDays: 2,
            blindingMode: .twoBottleCodes,
            enabledMetricIDs: ["pvt_median_rt"],
            calendar: utcCalendar
        )
        trial.sealKeyMap(["Code A": .active, "Code B": .placebo])
        trial.records.append(
            BlindedDailyRecord(date: day, codeTaken: "Code A", userGuess: .active, calendar: utcCalendar)
        )

        let observation = DailyObservation(
            date: day,
            totalSleepMinutes: 455.0,
            restingHRBpm: 54.5,
            hrvSDNNMs: 66.2,
            energy: 4,
            focus: 5,
            mood: 4,
            stress: 1,
            calendar: utcCalendar
        )
        let dateKey = DateFormatters.dateKey(from: day, calendar: utcCalendar)
        let provider = MockPVTMetricProvider(medianRTByDate: [dateKey: 248.5])

        // Blocked while sealed (Zero-Leak Gate)
        XCTAssertNil(
            BlindedCSVExporter.encodeCSV(
                trial: trial,
                observations: [observation],
                participantCode: "=EVIL()",
                metricProvider: provider,
                calendar: utcCalendar
            )
        )

        XCTAssertTrue(trial.unblindWithStoredKey())
        let csv = try XCTUnwrap(
            BlindedCSVExporter.encodeCSV(
                trial: trial,
                observations: [observation],
                participantCode: "=CMD|'calc'!A0",
                metricProvider: provider,
                calendar: utcCalendar
            )
        )

        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(
            lines[0],
            "participant_code,trial_title,date,code_taken,condition_unblinded,user_guess,sleep_duration_min,sleep_onset,rhr_bpm,hrv_ms,energy,focus,mood,stress,pvt_median_rt"
        )
        // Formula injection neutralized with leading single quote and RFC-4180 quoting
        XCTAssertTrue(lines[1].hasPrefix("'=CMD|'calc'!A0,\"'+SUM(A1:A2), Malicious\",2026-08-15,"))
        XCTAssertTrue(lines[1].contains(",Code A,active,active,455.00,,54.50,66.20,4,5,4,1,248.50"))

        // Verify all OWASP formula trigger prefixes and filename sanitization
        XCTAssertEqual(BlindedCSVExporter.csvEscape("=1+1"), "'=1+1")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("+1+1"), "'+1+1")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("-1+1"), "'-1+1")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("@SUM(A1)"), "'@SUM(A1)")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("\tcmd"), "'\tcmd")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("\rcmd"), "\"'\rcmd\"")
        XCTAssertEqual(BlindedCSVExporter.csvEscape("quote\"here"), "\"quote\"\"here\"")

        let filename = BlindedCSVExporter.suggestedFilename(
            participantCode: "SUBJ 01 / A",
            trialTitle: "Magnesium + Sleep!",
            date: day,
            calendar: utcCalendar
        )
        XCTAssertEqual(filename, "n1_blinded_SUBJ_01_A_Magnesium_Sleep_2026-08-15.csv")
    }
}

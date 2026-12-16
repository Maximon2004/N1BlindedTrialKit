# N1BlindedTrialKit

[![Swift Tests](https://github.com/Maximon2004/N1BlindedTrialKit/actions/workflows/tests.yml/badge.svg)](https://github.com/Maximon2004/N1BlindedTrialKit/actions/workflows/tests.yml)

A lightweight, pure-Foundation Swift package for running and evaluating **self-blinded N-of-1 crossover experiments** on Apple platforms (macOS 14+ / iOS 17+).

Extracted from a personal self-tracking project to explore clean randomization, blinding logic, and local-first privacy in Swift. It is built for everyday, acute interventions that can realistically be blinded at home (such as caffeinated vs. decaf coffee, magnesium, or L-theanine), helping reduce expectation bias without relying on external servers.

> **Disclaimer:** Personal open-source learning & prototyping project — **not a medical device** and not validated for clinical decision-making.

## Demo (from the N=1 iOS App)

<p align="left">
  <img src="docs/screenshots/01-blinded-setup.png" width="260" alt="Blinded N=1 Trial Setup" />
  &nbsp;
  <img src="docs/screenshots/02-protocols-overview.png" width="260" alt="Protocols Overview with Blinded N=1 Entry" />
</p>

## Core Principles

- **Testable, Balanced Randomization**: Supports both per-day numbered envelopes (`#01`–`#NN`, guaranteeing exact `n/2` balance on even durations and `±1` on odd durations) and complementary two-container (`Code A` / `Code B`) designs. All generators accept any Swift `RandomNumberGenerator` so unit tests stay 100% reproducible.
- **Zero-Leak Invariant**: The serialized randomization key (`sealedKeyPayload`) is encapsulated inside `BlindedTrialConfig`. While `isUnblinded == false`, every condition lookup (`revealedKeyMap()`, `revealedArm(for:)`, `revealedArmLabel(for:)`), the statistical engine (`BlindedStudyEngine.evaluate(...)`), and the CSV exporter (`BlindedCSVExporter.encodeCSV(...)`) strictly return `nil`, and joined daily observations mask `condition` to `nil`.
- **Deferred Zero-Knowledge Unblinding**: Supports workflows where a friend or helper prepares the labels, holds the allocation key until the experiment ends, and supplies a validated JSON key file (`{"#01": "condition_a", ...}`, `{"key": ...}`, or `{"assignments": ...}`) with a 1 MiB size guardrail.
- **Statistical Engine & Guardrails**:
  - Per-condition descriptive statistics (active days vs. placebo days: `n`, mean, Bessel-corrected sample SD, median)
  - Pooled-SD Cohen's *d* effect sizes
  - Low-sample guardrail (`n < 5` days per condition) to flag noisy N-of-1 estimates
  - Circular midnight-centered clock-time averaging (`[-720, +720)` min) so bedtimes crossing midnight (e.g., `23:30` and `00:30`) average cleanly to `00:00`
  - **Blinding Integrity Score**: Evaluates daily self-guesses (`active` / `placebo` / `unsure`) against revealed assignments to check whether blinding actually held (chance ≈ 50%)
  - Extensible `BlindedCustomMetricProvider` protocol for arbitrary daily endpoints (cognitive tasks, subjective ratings, wearable metrics)
- **Privacy-by-Design & Safe Export**: Zero network calls, zero third-party dependencies, no persistence lock-in (value types only), and RFC-4180 CSV export with OWASP spreadsheet formula-injection neutralization (`=`, `+`, `-`, `@`, `\t`, `\r`).

## Package Structure

```text
Sources/N1BlindedTrialKit/
├── BlindedTrialModels.swift   # BlindingMode, BlindedArm, BlindedTrialConfig, BlindedDailyRecord, DailyObservation
├── BlindedRandomizer.swift    # BalancedEnvelope & TwoBottle generators + deferred-key JSON parser
├── BlindedStudyEngine.swift   # Arm stats, pooled Cohen's d, circular clock-time averaging, Blinding Integrity
├── BlindedCSVExporter.swift   # Zero-leak-gated CSV export with OWASP formula-injection protection
└── DateFormatters.swift       # Locale-independent yyyy-MM-dd and ISO-8601 UTC formatters
```

## Quickstart

<details>
<summary>Show Swift Usage Example</summary>

```swift
import Foundation
import N1BlindedTrialKit

// 1. Configure a 14-day self-blinded crossover trial and seal a balanced randomization key
let startDate = Calendar.current.startOfDay(for: Date())
var trial = BlindedTrialConfig(
    title: "Magnesium Glycinate vs. Placebo",
    activeLabel: "Magnesium 400mg",
    placeboLabel: "Placebo",
    startDate: startDate,
    durationDays: 14,
    blindingMode: .envelopePerDay
)
let keyMap = BlindedRandomizer.generateBalancedEnvelopeSequence(days: 14)
trial.sealKeyMap(keyMap)

// 2. Log blinded daily intake records and neutral daily observations
let day1 = startDate
trial.records.append(
    BlindedDailyRecord(date: day1, codeTaken: "#01", userGuess: .unsure)
)
let observations = [
    DailyObservation(
        date: day1,
        totalSleepMinutes: 455,
        restingHRBpm: 54.0,
        hrvSDNNMs: 68.5,
        energy: 4,
        focus: 4,
        mood: 4,
        stress: 2
    )
]

// While sealed, evaluation and CSV export are strictly blocked (Zero-Leak Gate)
assert(BlindedStudyEngine.evaluate(trial: trial, observations: observations) == nil)
assert(BlindedCSVExporter.encodeCSV(trial: trial, observations: observations, participantCode: "SUBJ-01") == nil)

// 3. Unblind after study completion (either via stored sealed key or deferred JSON key)
trial.unblindWithStoredKey()

// 4. Compute statistical report and export formula-injection-safe CSV
if let report = BlindedStudyEngine.evaluate(trial: trial, observations: observations) {
    print("Active days: \(report.activeDayCount), Placebo days: \(report.placeboDayCount)")
    print("Low-sample caution: \(report.hasLowSampleCaution)")
    print("Blinding guess accuracy: \(report.blindingIntegrity.accuracyPct.map { String(format: "%.1f%%", $0) } ?? "N/A")")
}

if let csv = BlindedCSVExporter.encodeCSV(
    trial: trial,
    observations: observations,
    participantCode: "SUBJ-01"
) {
    print(csv)
}
```

</details>

## Running Tests

Requires Swift 5.9+ (macOS 14+):

```bash
swift test
```

All tests run purely in memory with zero external dependencies or database setup.

## License

MIT — see [LICENSE](LICENSE).

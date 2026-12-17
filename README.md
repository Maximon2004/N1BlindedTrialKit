# N1BlindedTrialKit

**A personal research and software project exploring randomisation, blinding and individual responses to everyday interventions.**

### Background & Motivation

How can we distinguish the actual effects of an intervention from our own expectations?

This question motivated me to explore the methodology behind blinded N-of-1 crossover experiments and translate these principles into a digital tool.

As a Biomedical Sciences undergraduate, I developed this project to deepen my understanding of experimental design, data analysis and the potential of digital technologies in research.

The project explores how individuals can systematically collect and evaluate observations while reducing potential sources of bias.

### Key Concepts

- **Randomisation** — Assigning interventions in a balanced, randomised sequence.
- **Blinding** — Keeping intervention assignments concealed until the experiment is unblinded.
- **Data collection** — Recording physiological and subjective observations.
- **Statistical analysis** — Comparing outcomes and calculating effect sizes.
- **Data privacy** — Processing data locally without external servers.

*This is an independent educational prototype. It has not been clinically validated.*

## Inside the N=1 iOS app

The **Blinded N=1** option opens the setup for a blinded comparison. The **Caffeine Timing Log** is a separate observational example. All values shown are synthetic demo data.

| Protocol overview | Blinded A/B setup | Caffeine log |
| :---: | :---: | :---: |
| <img src="docs/screenshots/01-protocols-overview.webp" width="240" alt="Protocols tab with the Blinded N=1 option and active caffeine log" /> | <img src="docs/screenshots/03-blinded-setup.webp" width="240" alt="Setup for a 14-day comparison using numbered envelopes or two coded bottles" /> | <img src="docs/screenshots/02-caffeine-log.webp" width="240" alt="Day five of the caffeine log with adherence, sleep trends and heart rate variability" /> |

## Technical details

[![Swift Tests](https://github.com/Maximon2004/N1BlindedTrialKit/actions/workflows/tests.yml/badge.svg)](https://github.com/Maximon2004/N1BlindedTrialKit/actions/workflows/tests.yml)

- **Balanced Randomization**: Supports two practical at-home setups — numbered daily envelopes (`#01`–`#NN`) with a fair 50/50 split across active and placebo days, or two labeled containers (`Code A` / `Code B`).
- **Strict Blinding (No Accidental Peeking)**: Condition assignments stay locked throughout the trial, and both statistical analysis and CSV export remain disabled until the study is intentionally unblinded.
- **Helper / Zero-Knowledge Mode**: A friend or helper can prepare the samples, hold the randomization key as a small JSON file, and share it only after the trial ends to unblind the results.
- **Built-in Analysis & Guardrails**:
  - Active vs. Placebo comparison (averages, spread, and effect size via Cohen's *d*)
  - Low-sample warning when fewer than 5 days per condition are logged
  - Accurate bedtime averaging across midnight (e.g., `23:30` and `00:30` average to `00:00`)
  - Blinding Integrity check (compares daily guesses against actual assignments to see if blinding really held)
- **Local-First Privacy & Clean Export**: Runs completely offline with no external servers or third-party dependencies, and exports clean CSV files ready for Excel, R, or Python.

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

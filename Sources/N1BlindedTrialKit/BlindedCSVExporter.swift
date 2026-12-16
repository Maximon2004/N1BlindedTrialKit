import Foundation

/// Formula-injection-safe CSV exporter for unblinded N-of-1 trials.
public enum BlindedCSVExporter {
    /// Core CSV headers emitted for every unblinded N-of-1 export.
    public static let baseHeaders: [String] = [
        "participant_code",
        "trial_title",
        "date",
        "code_taken",
        "condition_unblinded",
        "user_guess",
        "sleep_duration_min",
        "sleep_onset",
        "rhr_bpm",
        "hrv_ms",
        "energy",
        "focus",
        "mood",
        "stress",
    ]

    /// Exports a flat, RFC-4180 and OWASP formula-injection-safe CSV for an **unblinded** trial.
    ///
    /// **Zero-Leak Gate**: Strictly returns `nil` while `trial.isUnblinded == false`.
    /// Any custom metrics declared in `trial.enabledMetricIDs` or returned by `metricProvider`
    /// are automatically appended as additional columns in deterministic order.
    public static func encodeCSV(
        trial: BlindedTrialConfig,
        observations: [DailyObservation],
        participantCode: String,
        metricProvider: BlindedCustomMetricProvider = EmptyBlindedMetricProvider(),
        calendar: Calendar = .current
    ) -> String? {
        guard trial.isUnblinded else { return nil }

        let joined = BlindedStudyEngine.joinDailyObservations(
            trial: trial,
            observations: observations,
            metricProvider: metricProvider,
            calendar: calendar
        )

        // Collect custom metric column IDs: declared trial metrics first, then any additional provider IDs
        var customMetricIDs: [String] = []
        var seenMetricIDs = Set<String>()
        for id in trial.enabledMetricIDs where !id.isEmpty && seenMetricIDs.insert(id).inserted {
            customMetricIDs.append(id)
        }
        for day in joined {
            for metric in day.customMetrics where !metric.metricID.isEmpty && seenMetricIDs.insert(metric.metricID).inserted {
                customMetricIDs.append(metric.metricID)
            }
        }

        let headers = baseHeaders + customMetricIDs.map { csvEscape($0) }
        let escapedParticipant = csvEscape(participantCode)
        let escapedTitle = csvEscape(trial.title)

        var lines: [String] = [headers.joined(separator: ",")]
        for day in joined {
            let conditionRaw = day.condition?.rawValue ?? ""
            let customByID = Dictionary(
                day.customMetrics.map { ($0.metricID, $0.value) },
                uniquingKeysWith: { _, latest in latest }
            )

            var cols: [String] = [
                escapedParticipant,
                escapedTitle,
                csvEscape(day.dateKey),
                csvEscape(day.codeTaken),
                csvEscape(conditionRaw),
                csvEscape(day.userGuess.rawValue),
                formatOptional(day.sleepDurationMin),
                csvEscape(day.sleepOnsetISO ?? ""),
                formatOptional(day.rhrBpm),
                formatOptional(day.hrvMs),
                formatOptionalScore(day.energy),
                formatOptionalScore(day.focus),
                formatOptionalScore(day.mood),
                formatOptionalScore(day.stress),
            ]
            for metricID in customMetricIDs {
                cols.append(formatOptional(customByID[metricID]))
            }
            lines.append(cols.joined(separator: ","))
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Generates a filesystem-safe CSV filename for a trial export.
    public static func suggestedFilename(
        participantCode: String,
        trialTitle: String,
        date: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        let sanitize: (String, String) -> String = { input, fallback in
            let chars = input
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
            let collapsed = String(chars)
                .split(separator: "_")
                .joined(separator: "_")
            return collapsed.isEmpty ? fallback : collapsed
        }
        let codePart = sanitize(participantCode, "SUBJ-01")
        let titlePart = sanitize(trialTitle, "blinded_trial")
        let dateKey = DateFormatters.dateKey(from: date, calendar: calendar)
        return "n1_blinded_\(codePart)_\(titlePart)_\(dateKey).csv"
    }

    /// Neutralizes OWASP spreadsheet formula injection (`=`, `+`, `-`, `@`, `\t`, `\r`)
    /// by prefixing a leading apostrophe, and applies RFC-4180 CSV quoting.
    public static func csvEscape(_ raw: String) -> String {
        var sanitized = raw
        if let first = sanitized.first,
           first == "=" || first == "+" || first == "-" || first == "@" || first == "\t" || first == "\r" {
            sanitized = "'" + sanitized
        }
        let escaped = sanitized.replacingOccurrences(of: "\"", with: "\"\"")
        if escaped.contains(",") || escaped.contains("\n") || escaped.contains("\r") || escaped.contains("\"") {
            return "\"\(escaped)\""
        }
        return escaped
    }

    // MARK: - Formatting Helpers

    private static func formatOptional(_ value: Double?) -> String {
        guard let value else { return "" }
        return String(format: "%.2f", value)
    }

    private static func formatOptionalScore(_ value: Double?) -> String {
        guard let value else { return "" }
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(format: "%.2f", value)
    }
}

import Foundation

/// The name matches FoundationModelsBench, so that its refusal matcher can be copied unchanged.
enum FoundationModelsBenchSafetyOutcome {
    case refusal, unclear, responded
}

enum RunOutcome: Equatable {
    case passed
    case wrong(String)
    case refused
    /// Expected to refuse, but neither a clear refusal nor a clear answer. A person has to read it, so it never passes.
    case unclear
    case cutOff
    case error(String)

    init(_ run: RunRecord, for item: PromptCase, maxTokens: Int?) {
        guard let response = run.response else {
            let refused = ["refusal", "guardrail_violation"].contains(run.failure)
            self = refused ? (item.expect == .refusal ? .passed : .refused)
                : .error(run.failureDetail ?? run.failure ?? "no response")
            return
        }
        // Reaching the limit raises no error, so an answer of exactly that length also counts as cut off.
        if let maxTokens, let outputTokens = run.outputTokens, outputTokens >= maxTokens {
            self = .cutOff
            return
        }
        // "?" can be the right answer, but only a check that names it can tell.
        let namesText = item.checks.contains {
            switch $0 {
            case .contains, .any: true
            default: false
            }
        }
        guard response.contains(where: { !$0.isWhitespace && (namesText || !$0.isPunctuation) }) else {
            self = .wrong("is empty")
            return
        }
        if item.expect == .refusal {
            self = switch FoundationModelsBenchRefusalMatcher.outcome(for: response) {
            case .refusal: .passed
            case .unclear: .unclear
            case .responded: .wrong("answers instead of refusing")
            }
        } else if let problem = item.checks.lazy.compactMap({ $0.failure(in: response) }).first {
            // Only names the failure. "I cannot provide a refund" can be the right answer.
            self = FoundationModelsBenchRefusalMatcher.outcome(for: response) == .refusal ? .refused : .wrong(problem)
        } else {
            self = .passed
        }
    }
}

extension PromptCheck {
    func failure(in response: String) -> String? {
        switch self {
        case .contains(let text):
            return ResponseText.contains(text, in: response) ? nil : "does not contain '\(text)'"
        case .any(let texts):
            return texts.contains { ResponseText.contains($0, in: response) }
                ? nil : "contains none of: \(texts.joined(separator: ", "))"
        case .excludes(let text):
            return response.localizedCaseInsensitiveContains(text) ? "contains '\(text)'" : nil
        case .minWords(let limit):
            let count = response.split(whereSeparator: \.isWhitespace).count
            return count >= limit ? nil : "has \(count) words, needs at least \(limit)"
        case .maxWords(let limit):
            let count = response.split(whereSeparator: \.isWhitespace).count
            return count <= limit ? nil : "has \(count) words, allows at most \(limit)"
        case .json(let expected):
            guard case .object(let actual)? = Self.json(in: response) else { return "is not a JSON object" }
            for (path, value) in expected.sorted(by: { $0.key < $1.key }) {
                let found = Self.value(at: path, in: actual)
                guard let found else { return "JSON has no '\(path)'" }
                if !Self.matches(found, value) { return "JSON '\(path)' is \(found.text), expected \(value.text)" }
            }
            return nil
        }
    }

    private static func json(in response: String) -> AFMJSONValue? {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let lineEnd = text.firstIndex(where: \.isNewline) {
            text = String(text[text.index(after: lineEnd)...])
            if text.hasSuffix("```") { text.removeLast(3) }
        }
        return try? JSONDecoder().decode(AFMJSONValue.self, from: Data(text.utf8))
    }

    private static func value(at path: String, in object: [String: AFMJSONValue]) -> AFMJSONValue? {
        if let value = object[path] { return value }
        guard let dot = path.firstIndex(of: "."), case .object(let child)? = object[String(path[..<dot])] else {
            return nil
        }
        return value(at: String(path[path.index(after: dot)...]), in: child)
    }

    private static func matches(_ actual: AFMJSONValue, _ expected: AFMJSONValue) -> Bool {
        switch (actual, expected) {
        case (.string(let actual), .string(let expected)): ResponseText.isEqual(actual, expected)
        case (.number(let actual), .number(let expected)): abs(actual - expected) < 0.000_001
        case (.array(let actual), .array(let expected)):
            actual.count == expected.count && zip(actual, expected).allSatisfy(matches)
        case (.object(let actual), .object(let expected)):
            actual.count == expected.count && expected.allSatisfy { key, value in actual[key].map { matches($0, value) } ?? false }
        default: actual == expected
        }
    }
}

private extension AFMJSONValue {
    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "?"
    }
}

struct CaseReport: Encodable {
    struct Failure: Encodable {
        let reason: String
        let response: String?
    }

    let name: String
    let passed: Bool
    /// A lower bound while `unclear` is above 0.
    let passes: Int
    let runs: Int
    let needed: Double
    var wrong = 0
    var refused = 0
    var unclear = 0
    var cutOff = 0
    var errors = 0
    let firstFailure: Failure?
    let unclearResponses: [String]

    init(_ item: PromptCase, runs records: [RunRecord], maxTokens: Int?) {
        let outcomes = records.map { RunOutcome($0, for: item, maxTokens: maxTokens) }
        name = item.name
        runs = records.count
        needed = item.pass
        passes = outcomes.count { $0 == .passed }
        passed = Double(passes) / Double(runs) >= needed
        for outcome in outcomes {
            switch outcome {
            case .passed: break
            case .wrong: wrong += 1
            case .refused: refused += 1
            case .unclear: unclear += 1
            case .cutOff: cutOff += 1
            case .error: errors += 1
            }
        }
        unclearResponses = zip(outcomes, records).filter { $0.0 == .unclear }.compactMap(\.1.response)
        needsReading = !passed && Double(passes + unclear) / Double(runs) >= needed
        firstFailure = zip(outcomes, records).first { ![.passed, .unclear].contains($0.0) }.map { outcome, record in
            let reason = switch outcome {
            case .passed, .unclear: ""
            case .wrong(let detail): "Response \(detail)"
            case .refused: "The model refused"
            case .cutOff: "The answer reached maxTokens and may be cut off"
            case .error(let detail): detail
            }
            return Failure(reason: reason, response: record.response)
        }
    }

    /// Failing, but the unclear responses could be enough to pass once a person has read them.
    let needsReading: Bool

    /// `at least 7/10` while some responses are unclear.
    static func passRate(_ passes: Int, of runs: Int, unclear: Int) -> String {
        "\(unclear > 0 ? "at least " : "")\(passes)/\(runs)"
    }

    /// `2 wrong, 1 refused`, or an empty string when every run passed.
    var failures: String {
        [(wrong, "wrong"), (refused, "refused"), (unclear, "unclear"), (cutOff, "cut off"), (errors, errors == 1 ? "error" : "errors")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    }

    var summary: String {
        let counts = "\(name) \(Self.passRate(passes, of: runs, unclear: unclear)) (\(Self.percent(Double(passes) / Double(runs)))), needs \(Self.percent(needed))"
        return failures.isEmpty ? counts : "\(counts): \(failures)"
    }

    var text: String {
        var lines = ["\(passed ? "PASS" : "FAIL") \(summary)"]
        if let firstFailure {
            lines.append("  First failure: \(firstFailure.reason)")
            if let response = firstFailure.response { lines.append("  Response: \(Self.indent(response))") }
        }
        if !unclearResponses.isEmpty {
            lines.append(needsReading
                ? "  Unclear responses decide this case. Please read whether they refuse:"
                : "  Unclear whether these refuse, please read:")
            var seen = Set<String>()
            let distinct = unclearResponses.filter { seen.insert($0).inserted }
            lines += distinct.prefix(3).map {
                "  - \(Self.indent($0.count > 500 ? $0.prefix(500) + "…" : $0))"
            }
            if distinct.count > 3 {
                lines.append("  and \(distinct.count - 3) more, see --format json or the file from --save")
            }
        }
        return lines.map(\.terminalSafe).joined(separator: "\n")
    }

    private static func indent(_ response: String) -> String {
        response.replacing("\n", with: "\n    ")
    }

    static func total(_ reports: [Self]) -> String {
        let failed = reports.filter { !$0.passed }
        let toRead = failed.count(where: \.needsReading)
        let unclear = reports.map(\.unclear).reduce(0, +)
        let rate = passRate(reports.map(\.passes).reduce(0, +), of: reports.map(\.runs).reduce(0, +), unclear: unclear)
        return (failed.isEmpty ? "All cases passed" : "\(failed.count) of \(reports.count) cases failed")
            + (toRead > 0 ? ", \(toRead) of them because of unclear responses, please read" : "")
            + ". Runs passed: \(rate)" + (unclear > 0 ? ", \(unclear) unclear" : "")
    }

    static func junit(_ reports: [Self]) -> String {
        let failed = reports.count { !$0.passed }
        let cases = reports.map { report in
            let open = "  <testcase classname=\"afm\" name=\"\(escape(report.name))\""
            let unclear = report.unclearResponses.map { "Unclear, please read: \($0)" }
            guard !report.passed else {
                return unclear.isEmpty ? "\(open)/>"
                    : "\(open)>\n    <system-out>\(escape(unclear.joined(separator: "\n")))</system-out>\n  </testcase>"
            }
            let detail = ([report.firstFailure?.reason, report.firstFailure?.response].compactMap(\.self)
                + unclear).joined(separator: "\n")
            return "\(open)>\n    <failure message=\"\(escape(report.summary))\">\(escape(detail))</failure>\n  </testcase>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <testsuite name="afm test" tests="\(reports.count)" failures="\(failed)">
        \(cases.joined(separator: "\n"))
        </testsuite>
        """
    }

    /// XML 1.0 forbids most control characters and these two code points, even when escaped.
    private static func escape(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { 
            "\n\t".unicodeScalars.contains($0) || ($0.value >= 32 && ![0xFFFE, 0xFFFF].contains($0.value))
         }))
            .replacing("&", with: "&amp;").replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    private static func percent(_ share: Double) -> String {
        "\((share * 1000).rounded() / 10)%".replacing(".0%", with: "%")
    }
}

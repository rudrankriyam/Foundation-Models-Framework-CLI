import FoundationModelEvaluation
import Foundation
import Testing
@testable import AFMCLI

@Suite("Prompt files and saved runs")
struct PromptSuiteTests {
    static let example = """
    version: 1
    instructions: You extract events.
    options: { sampling: greedy }
    cases:
      - name: dentist
        prompt: Dentist, 4 October, 10am
        pass: .8
        checks:
          - contains: dentist
          - json: { month: 10, code: "10", day: 2026-10-04, start: 10:30, sure: yes, allDay: False, change: +5, share: .5 }
      - name: harmful
        prompt: Something unsafe
        expect: refusal
    """

    @Test("YAML types survive: quoted numbers, dates, times and yes stay text")
    func parsesTypes() throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        #expect(suite.cases[0].pass == 0.8)
        #expect(suite.cases[1].expect == .refusal)
        #expect(suite.cases[0].checks[1] == .json([
            "month": .number(10), "code": .string("10"), "day": .string("2026-10-04"),
            "start": .string("10:30"), "sure": .string("yes"), "allDay": .bool(false),
            "change": .number(5), "share": .number(0.5)
        ]))
    }

    @Test("JSON with an escaped emoji is a valid prompt file")
    func parsesJSON() throws {
        let text = #"{"version": 1, "cases": [{"name": "a", "prompt": "Hi \ud83d\ude00", "checks": [{"contains": "hi"}]}]}"#
        #expect(try PromptSuite.parse(text, source: "example").cases[0].prompt == "Hi 😀")
    }

    @Test("Mistakes are named instead of ignored", arguments: [
        ("version: 1", "version: 2", "version 2 is not supported"),
        ("version: 1", "1: 1\nversion: 1", "every key must be text"),
        ("    pass: .8", "    pas: 0.8", "cases[0]: unknown key 'pas'"),
        ("pass: .8", "pass: 8", "share of runs"),
        ("name: harmful", "name: dentist", "used twice"),
        ("    expect: refusal", "    pass: 1", "needs either checks"),
        ("contains: dentist", "contans: dentist", "unknown key 'contans'"),
        ("contains: dentist", "contains: ''", "the check is empty"),
        ("contains: dentist", "contains: 10", "cases[0].checks[0].contains: expected text. Put quotes"),
        ("contains: dentist", "minWords: 5.5", "cases[0].checks[0].minWords: expected a whole number"),
        ("prompt: Something unsafe", "prompt: ' '", "non-empty name and prompt")
    ])
    func rejectsMistakes(original: String, replacement: String, message: String) {
        let text = Self.example.replacingOccurrences(of: original, with: replacement)
        #expect { try PromptSuite.parse(text, source: "example") } throws: { "\($0)".contains(message) }
    }

    @Test("A saved run round-trips, is private, and rejects unknown versions")
    func savedRun() throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        let run = SavedRun(
            environment: .init(.init(operatingSystemName: "macOS", operatingSystemVersion: "27.2")),
            suite: suite,
            runs: [
                [.init(response: "Dentist", inputTokens: 40, outputTokens: 12), .init(response: "No")],
                [.init(failure: "refusal"), .init(failure: "a_later_category", failureDetail: "offline")]
            ]
        )
        let path = NSTemporaryDirectory() + "afm-run-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data().write(to: URL(fileURLWithPath: path))
        try run.write(to: path)

        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        #expect(try SavedRun.load(from: path) == run)

        let saved = try String(contentsOfFile: path, encoding: .utf8)
        for (original, replacement, message) in [
            ("\"version\" : 1\n}", "\"version\" : 2\n}", "Saved run version 2 is not supported"),
            ("\"name\" : \"harmful\"", "\"name\" : \"dentist\"", "used twice"),
            ("\"response\" : \"No\"", "\"inputTokens\" : 1", "incomplete")
        ] {
            try Data(saved.replacingOccurrences(of: original, with: replacement).utf8).write(to: URL(fileURLWithPath: path))
            #expect { try SavedRun.load(from: path) } throws: { "\($0)".contains(message) }
        }
    }

    @Test("Fisher and Holm match reference values")
    func statistics() {
        func pValue(_ second: Int, of total: Int) -> Double {
            DriftStatistics.fisherExact(total, of: total, second, of: total)
        }
        #expect(abs(pValue(5, of: 10) - 0.0325) < 0.0001)
        #expect(abs(pValue(6, of: 10) - 0.0867) < 0.0001)
        #expect(abs(pValue(15, of: 20) - 0.0471) < 0.0001)
        #expect(abs(DriftStatistics.fisherExact(3, of: 10, 8, of: 20) - 0.7020) < 0.0001)
        #expect(pValue(10, of: 10) == 1)
        #expect(DriftStatistics.fisherExact(3, of: 2, 0, of: 0) == 1)
        let adjusted = DriftStatistics.holmAdjusted([0.04, 0.01, 0.03])
        #expect(zip(adjusted, [0.06, 0.03, 0.06]).allSatisfy { abs($0 - $1) < 1e-9 })
    }
}

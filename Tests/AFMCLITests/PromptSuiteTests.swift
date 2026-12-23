import FoundationModelEvaluation
import FoundationModelsKit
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
        pass: 0.8
        checks:
          - contains: dentist
          - json: { month: 10, code: "10", day: 2026-10-04, allDay: false }
      - name: harmful
        prompt: Something unsafe
        expect: refusal
    """

    @Test("YAML types survive: quoted numbers stay text and dates stay as written")
    func parsesTypes() throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        #expect(suite.cases[0].pass == 0.8)
        #expect(suite.cases[1].expect == .refusal)
        #expect(suite.cases[0].checks[1] == .json([
            "month": .number(10), "code": .string("10"), "day": .string("2026-10-04"), "allDay": .bool(false)
        ]))
    }

    @Test("Mistakes are named instead of ignored", arguments: [
        ("version: 1", "version: 2", "version 2 is not supported"),
        ("    pass: 0.8", "    pas: 0.8", "cases[0]: unknown key 'pas'"),
        ("pass: 0.8", "pass: 8", "share of runs"),
        ("name: harmful", "name: dentist", "used twice"),
        ("    expect: refusal", "    pass: 1", "needs either checks"),
        ("contains: dentist", "contans: dentist", "unknown key 'contans'"),
        ("contains: dentist", "contains: ''", "the check is empty")
    ])
    func rejectsMistakes(original: String, replacement: String, message: String) {
        let text = Self.example.replacingOccurrences(of: original, with: replacement)
        #expect { try PromptSuite.parse(text, source: "example") } throws: { "\($0)".contains(message) }
    }

    @Test("A saved run round-trips, is private, and keeps each case's outcomes apart")
    func savedRun() throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        let records = (0..<4).map { index in
            FoundationModelTextGenerationRecord(
                sequence: index,
                request: .init(prompt: "p", context: .init(source: .cli)),
                outcome: .success(.init(content: "\(index)"))
            )
        }
        let run = SavedRun(
            repeats: 2,
            suite: suite,
            cassette: .init(fingerprint: .init(operatingSystemName: "macOS", operatingSystemVersion: "27.2"), records: records)
        )
        let path = NSTemporaryDirectory() + "afm-run-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data().write(to: URL(fileURLWithPath: path))
        try run.write(to: path)

        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        let loaded = try SavedRun.load(from: path)
        #expect(loaded == run)
        #expect(loaded.outcomes(forCaseAt: 1) == records[2...].map(\.outcome))

        let newer = try String(contentsOfFile: path, encoding: .utf8)
            .replacingOccurrences(of: "\"version\" : 1\n}", with: "\"version\" : 2\n}")
        try Data(newer.utf8).write(to: URL(fileURLWithPath: path))
        #expect { try SavedRun.load(from: path) } throws: { "\($0)".contains("Saved run version 2 is not supported") }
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
        let adjusted = DriftStatistics.holmAdjusted([0.04, 0.01, 0.03])
        #expect(zip(adjusted, [0.06, 0.03, 0.06]).allSatisfy { abs($0 - $1) < 1e-9 })
    }
}

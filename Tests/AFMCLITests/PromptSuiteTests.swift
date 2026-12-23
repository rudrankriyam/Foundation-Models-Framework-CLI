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
        let twice = text.replacing("\"checks\"", with: "\"checks\": [], \"checks\"")
        #expect { try PromptSuite.parse(twice, source: "example") } throws: { "\($0)".contains("Duplicate object key") }
    }

    @Test("A run that cannot be put in place is kept and named")
    func keepsUnsavedRun() throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        let run = SavedRun(
            environment: .init(.init(operatingSystemName: "macOS", operatingSystemVersion: "27.2")),
            suite: suite, runs: suite.cases.map { _ in [.init(response: "kept")] }
        )
        let taken = NSTemporaryDirectory() + "afm-taken-\(UUID().uuidString).json"
        try Data("other".utf8).write(to: URL(fileURLWithPath: taken))
        defer { try? FileManager.default.removeItem(atPath: taken) }
        for destination in [taken, NSTemporaryDirectory() + "afm-missing-\(UUID().uuidString)/run.json"] {
            let error = try #require(#expect(throws: (any Error).self) { try run.write(to: destination) })
            #expect("\(error)".contains(destination))
            let path = try #require("\(error)".components(separatedBy: "The run is kept in ").last)
            defer { try? FileManager.default.removeItem(atPath: path) }
            #expect(try SavedRun.load(from: path) == run)
        }
        #expect(try String(contentsOfFile: taken, encoding: .utf8) == "other")
    }

    @Test("Nested aliases stop at a limit instead of filling the memory")
    func limitsAliases() {
        let levels = (1...12).map { level in
            "a\(level): &a\(level) [\(Array(repeating: level == 1 ? "x" : "*a\(level - 1)", count: 10).joined(separator: ", "))]"
        }
        #expect { try PromptSuite.parse(levels.joined(separator: "\n"), source: "example") } throws: {
            "\($0)".contains("more than 100,000 values")
        }
        #expect { try PromptSuite.parse(String(repeating: "- ", count: 900) + "x", source: "example") } throws: {
            "\($0)".contains("more than 100 levels")
        }
        let big = "a: &a \(String(repeating: "x", count: 1_000_000))\nb: [\(Array(repeating: "*a", count: 30).joined(separator: ", "))]"
        #expect { try PromptSuite.parse(big, source: "example") } throws: { "\($0)".contains("20 MB of text") }
    }

    @Test("A bad --save path stops the run before the model is used")
    func checksSavePathFirst() throws {
        let path = NSTemporaryDirectory() + "afm-prompts-\(UUID().uuidString).yaml"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try Data(Self.example.utf8).write(to: URL(fileURLWithPath: path))
        for save in [path, NSTemporaryDirectory() + "afm-missing/run.json"] {
            let result = try runAFM("test", path, "--save", save)
            #expect(result.status == 2)
            #expect(result.stderr.contains("Cannot save to"))
        }
        #expect(try String(contentsOfFile: path, encoding: .utf8) == Self.example)

        let plan = try runAFM("test", path, "--dry-run")
        #expect(plan.status == 0)
        #expect(plan.stdout.hasPrefix("[dry-run] afm test: 2 cases, 10 runs each\n  dentist\n  harmful"))
        let json = try runAFM("test", path, "--dry-run", "--output", "json")
        #expect(json.stdout.contains("\"status\" : \"dry_run\""))
        #expect(try runAFM("test", path, "--dry-run", "--output", "json", "--format", "junit").status == 64)
    }

    @Test("Mistakes are named instead of ignored", arguments: [
        ("version: 1", "version: 2", "version 2 is not supported"),
        ("name: harmful", #"name: "a\tb""#, "line breaks, tabs or control characters"),
        ("name: harmful", #"name: "a\rPASS b""#, "line breaks, tabs or control characters"),
        ("month: 10", "month: 1e999", "a number is too large"),
        ("prompt: Something unsafe", "prompt: {{name}}", "line 12: a key must be plain text. Put quotes around"),
        ("instructions: You extract events.", "instructions: {{role}}", "line 2: a key must be plain text"),
        ("contains: dentist", "contains: {{word}}", "line 9: a key must be plain text"),
        ("month: 10", "[a]: 1", "line 10: a key must be plain text"),
        ("    pass: .8", "    pas: 0.8", "case 'dentist': unknown key 'pas'"),
        ("pass: .8", "pass: 8", "share of runs"),
        ("name: harmful", "name: dentist", "used twice"),
        ("    expect: refusal", "    pass: 1", "needs either checks"),
        ("contains: dentist", "contans: dentist", "unknown key 'contans'"),
        ("contains: dentist", "contains: ''", "the check is empty"),
        ("contains: dentist", "contains: 10", "case 'dentist', check 1.contains: expected text. Put quotes"),
        ("contains: dentist", "minWords: 5.5", "case 'dentist', check 1.minWords: expected a whole number"),
        ("prompt: Something unsafe", "prompt: ' '", "non-empty name and prompt"),
        ("prompt: Something unsafe", "prompt:", "case 'harmful'.prompt: is empty"),
        ("prompt: Something unsafe", "prompt: {name}", "case 'harmful'.prompt: expected text. Put quotes")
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

    @Test("Three timeouts in a row stop the test, two do not")
    func stopsWhenModelIsStuck() async throws {
        let suite = try PromptSuite.parse(Self.example, source: "example")
        let command = try TestCommand.parse(["prompts.yaml"])
        var answers = 0
        let (runs, reports) = await command.runCases(of: suite, repeats: 4, format: .json) { _ in
            answers += 1
            return [1, 2, 4, 5, 6].contains(answers) ? RunRecord(failure: "timeout") : RunRecord(response: "Dentist")
        }
        #expect(answers == 6)
        #expect(runs.map(\.count) == [4, 2])
        #expect(reports.count == 1)
    }

    @Test("A long name is cut to the width of the terminal", arguments: [("abcdef", "abcde"), ("歯医者の予約", "歯医"), ("ab", "ab")])
    func fitsColumns(name: String, expected: String) {
        #expect(name.fitting(columns: 5) == expected)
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

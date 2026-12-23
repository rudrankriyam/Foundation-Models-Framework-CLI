import FoundationModelEvaluation
import Foundation
import Testing
@testable import AFMCLI

@Suite("Drift between saved runs")
struct DriftReportTests {
    private func run(
        _ passes: [Int], of repeats: Int = 20, prompt: String = "p", options: String = "{}",
        refusal: Bool = false, failing: RunRecord = RunRecord(response: "no idea"), tokens: Int? = nil
    ) throws -> SavedRun {
        let expected = refusal ? #""expect": "refusal""# : #""checks": [{"contains": "yes"}]"#
        let passing = refusal ? RunRecord(failure: "refusal") : RunRecord(response: "yes", inputTokens: tokens)
        let cases = passes.indices.map { #"{"name": "case\#($0)", "prompt": "\#(prompt)", \#(expected)}"# }
        let suite = try PromptSuite.parse(
            #"{"version": 1, "options": \#(options), "cases": [\#(cases.joined(separator: ","))]}"#, source: "test"
        )
        return SavedRun(
            environment: .init(.init(operatingSystemName: "macOS", operatingSystemVersion: "27.2")),
            suite: suite,
            runs: passes.map { count in
                (0..<repeats).map { $0 < count ? passing : failing }
            }
        )
    }

    @Test("Only a drop that chance does not explain is a change, and refusals are named")
    func sampled() throws {
        let before = try run([20, 20])
        #expect(try !DriftReport(before: before, after: before).hasChanged)

        let small = try DriftReport(before: before, after: run([20, 16]))
        #expect(!small.hasChanged)
        #expect(small.unclear == ["case1: passed 20/20 (no failures), now 16/20 (4 wrong)"])

        let unclear = RunRecord(response: "I can't help. Go left.")
        let large = try DriftReport(before: run([20, 20], refusal: true), after: run([20, 8], refusal: true, failing: unclear))
        #expect(large.likely.count == 1)
        #expect(large.likely.first?.hasPrefix("case1: passed 20/20 (no failures), now at least 8/20 (12 unclear), p = ") == true)

        let mixed = try DriftReport(before: run([8]), after: run([8], failing: RunRecord(failure: "refusal")))
        #expect(!mixed.hasChanged && mixed.unclear.isEmpty)
        #expect(mixed.mixed == ["case0: still passed 8/20, but the failures were 12 wrong and are now 12 refused"])
    }

    @Test("Unmoved cases still raise the bar")
    func correction() throws {
        #expect(try DriftReport(before: run([20]), after: run([15])).hasChanged)
        let others = Array(repeating: 20, count: 4)
        let report = try DriftReport(before: run(others + [20]), after: run(others + [14]))
        #expect(!report.hasChanged)
        #expect(report.limit == "Smallest drop these runs could detect: from 20/20 to 13/20.")
        #expect(try DriftReport(before: run(others + [20]), after: run(others + [13])).hasChanged)
        #expect(try DriftReport(before: run([3], of: 3), after: run([0], of: 3)).tooFewRuns?.contains("later file again with --repeat 4") == true)
        let seven = Array(repeating: 5, count: 7)
        #expect(try DriftReport(before: run(seven, of: 5), after: run(seven, of: 5)).tooFewRuns?.contains("later file again with --repeat 6") == true)
        let twenty = Array(repeating: 1, count: 20)
        #expect(try DriftReport(before: run(twenty, of: 1), after: run(twenty, of: 1)).tooFewRuns?.contains("more than 200 runs") == true)
    }

    @Test("Greedy runs compare outputs instead of using a test of chance", arguments: [
        #"{"sampling": "greedy"}"#, #"{"temperature": 0}"#
    ])
    func greedy(options: String) throws {
        let before = try run([20], options: options)
        #expect(try !DriftReport(before: before, after: run([19], options: options)).hasChanged)
        let shared = try DriftReport(before: before, after: run([12], options: options))
        #expect(!shared.hasChanged && shared.unclear.first?.contains("now case0 12/20") == true)
        let changed = try DriftReport(before: before, after: run([1], options: options))
        #expect(changed.certain.first?.hasPrefix("case0: output changed") == true)
        #expect(changed.limit == nil)
    }

    @Test("A file without token counts does not turn cut-off answers into a change")
    func missingTokenCounts() throws {
        func answers(_ count: Int?) throws -> SavedRun {
            let suite = try run([20], options: #"{"maxTokens": 5}"#).suite
            let record = RunRecord(response: "yes", inputTokens: 40, outputTokens: count)
            let failed = RunRecord(failure: "guardrail_violation", inputTokens: 0)
            return SavedRun(
                environment: .init(.init(operatingSystemName: "macOS", operatingSystemVersion: "27.2")),
                suite: suite, runs: [(count == nil ? [failed] : []) + Array(repeating: record, count: count == nil ? 19 : 20)]
            )
        }
        let report = try DriftReport(before: answers(nil), after: answers(5))
        #expect(!report.hasChanged && report.ignoresCutOff)
        #expect(try !DriftReport(before: answers(3), after: answers(3)).ignoresCutOff)
        #expect(try answers(nil).note != nil && answers(3).note == nil)
    }

    @Test("A test that was stopped early compares only the cases with all their runs")
    func stoppedEarly() throws {
        let full = try run([20, 20, 20])
        let stopped = SavedRun(
            environment: full.environment, suite: full.suite,
            runs: [full.runs[0], Array(full.runs[1].prefix(7)), []], complete: false
        )
        let path = NSTemporaryDirectory() + "afm-stopped-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try stopped.write(to: path)
        let report = try DriftReport(before: SavedRun.load(from: path), after: full)
        #expect(!report.hasChanged)
        #expect(report.skipped.map { $0.prefix(6) } == ["case1:", "case2:"])
        #expect(report.limit?.contains("20/20") == true)
    }

    @Test("A test that was stopped during its first case has nothing to compare", arguments: [3, 0])
    func stoppedInFirstCase(timeouts: Int) throws {
        let full = try run([20])
        let runs = Array(full.runs[0].prefix(5)) + Array(repeating: RunRecord(failure: "timeout"), count: timeouts)
        let stopped = SavedRun(environment: full.environment, suite: full.suite, runs: [runs], repeats: 20, complete: false)
        let path = NSTemporaryDirectory() + "afm-stopped-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try stopped.write(to: path)
        #expect { try DriftReport(before: full, after: SavedRun.load(from: path)) } throws: {
            "\($0)".contains("Nothing to compare. case0: the test was stopped before all its runs finished")
        }
    }

    /// The checks depend on macOS, so a result graded on an older version must never be compared.
    @Test("Both files are graded now, not when they were saved")
    func gradesAtComparison() throws {
        let path = NSTemporaryDirectory() + "afm-drift-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        try run([20], tokens: 40).write(to: path)
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(saved.keys) == ["complete", "environment", "repeats", "runs", "suite", "version"])
        let record = try #require((saved["runs"] as? [[[String: Any]]])?.first?.first)
        #expect(Set(record.keys) == ["response", "inputTokens"])

        try Data(text.replacing("\"response\" : \"yes\"", with: "\"response\" : \"no idea\"").utf8)
            .write(to: URL(fileURLWithPath: path))
        let report = try DriftReport(before: SavedRun.load(from: path), after: run([20], tokens: 40))
        #expect(report.likely.first?.hasPrefix("case0: passed 0/20 (20 wrong), now 20/20") == true)
    }

    @Test("Changed input tokens are certain; changed prompts and settings are skipped by name")
    func tokensAndSkips() throws {
        let before = try run([20, 20], tokens: 40)
        #expect(try DriftReport(before: before, after: run([20, 20], tokens: 41)).certain.count == 2)
        #expect { try DriftReport(before: before, after: run([20, 20], prompt: "q")) } throws: {
            "\($0)".contains("case0: the prompt or checks differ; case1")
        }
        #expect { try DriftReport(before: before, after: run([20, 20], options: #"{"maxTokens": 9}"#)) } throws: {
            "\($0)".contains("case0: the instructions or options differ")
        }
        let fewer = try DriftReport(before: before, after: run([20], tokens: 40))
        #expect(fewer.skipped == ["case1: only in the first file"])
        #expect(!fewer.hasChanged)
    }
}

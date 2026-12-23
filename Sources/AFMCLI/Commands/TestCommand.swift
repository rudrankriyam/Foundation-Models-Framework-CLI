import ArgumentParser
import Foundation
import FoundationModelEvaluation
import FoundationModels
import FoundationModelsKit

struct TestCommand: AsyncParsableCommand {
    enum Format: String, CaseIterable, ExpressibleByArgument {
        case text, json, junit
    }

    static let configuration = CommandConfiguration(
        commandName: "test",
        abstract: "Check that your prompts still work on this Mac's on-device model.",
        discussion: """
        Runs every case in a prompt file several times, each in a new session, and compares the share of \
        passing runs with what the case needs.

        --save keeps the run so a later macOS version can be compared with it. The saved file contains your \
        prompts and the model's responses. Only your user account can read it.

        Exit codes: 0 every case passed, 1 a case failed, 2 the tests could not run, 64 the prompt file or \
        an option is wrong.
        """
    )

    @Argument(help: "Prompt file, YAML or JSON.")
    var file: String

    @Option(name: .customLong("repeat"), help: "Runs per case. Default: 10, or 20 with --save.")
    var repeats: Int?

    @Option(help: "Write the prompts and responses to a new file.")
    var save: String?

    @Option(help: "Output format: text, json or junit.")
    var format: Format = .text

    @Flag(help: "Print every unclear response in full.")
    var verbose = false

    func validate() throws {
        if let repeats, repeats < 1 {
            throw ValidationError("--repeat must be at least 1")
        }
    }

    func run() async throws {
        let suite = try PromptSuite.load(from: file)
        let repeats = repeats ?? (save == nil ? 10 : 20)
        do {
            _ = try requireFoundationModelsAvailability()
            if let save { try requireNewFile(at: save) }
        } catch {
            throw couldNotRun(error)
        }

        if format == .text {
            print("Running \(suite.cases.count) \(suite.cases.count == 1 ? "case" : "cases"), \(repeats) runs each")
        }
        let environment = RunEnvironment(.current)
        var runs: [[RunRecord]] = []
        var reports: [CaseReport] = []
        for item in suite.cases {
            var records: [RunRecord] = []
            for _ in 0..<repeats {
                records.append(await respond(to: item.prompt, in: suite))
            }
            let report = CaseReport(item, runs: records, maxTokens: suite.options?.maxTokens)
            runs.append(records)
            reports.append(report)
            if format == .text {
                print(report.text)
                if verbose {
                    report.unclearResponses.forEach { print("  Unclear: \($0.replacing("\n", with: "\n    "))") }
                }
                fflush(stdout)
            }
        }

        let passed = reports.allSatisfy(\.passed)
        switch format {
        case .text:
            print(CaseReport.total(reports))
        case .json:
            try CLIOutput.emit(
                payload: Payload(passed: passed, summary: CaseReport.total(reports), environment: environment, cases: reports),
                human: "",
                options: CLIOutputOptions(format: .json, pretty: true)
            )
        case .junit:
            print(CaseReport.junit(reports))
        }
        if let save {
            do {
                try SavedRun(environment: environment, suite: suite, runs: runs).write(to: save)
            } catch {
                throw couldNotRun(error)
            }
        }
        if !passed { throw ExitCode(1) }
    }

    private struct Payload: Encodable {
        let passed: Bool
        let summary: String
        let environment: RunEnvironment
        let cases: [CaseReport]
    }

    private func respond(to prompt: String, in suite: PromptSuite) async -> RunRecord {
        let session = LanguageModelSession(model: .default, instructions: suite.instructions)
        var record = RunRecord()
        do {
            record.response = try await session.respond(
                to: prompt,
                options: (suite.options?.generationOptions ?? FoundationModelGenerationOptions()).foundationModelsValue
            ).content
        } catch {
            record.failure = (FoundationModelErrorProjection.project(error)?.category ?? .unknown).rawValue
            record.failureDetail = afmErrorMessage(for: error)
        }
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            record.inputTokens = session.usage.input.totalTokenCount
            record.outputTokens = session.usage.output.totalTokenCount
        }
        #endif
        return record
    }

    /// A baseline cannot be collected again after macOS updates, so never replace a file.
    private func requireNewFile(at path: String) throws {
        let path = expandedPathString(path)
        guard !FileManager.default.fileExists(atPath: path) else {
            throw ValidationError("\(path) already exists. Choose a new file for --save")
        }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: folder) else {
            throw ValidationError("Cannot write to \(folder)")
        }
    }

    private func couldNotRun(_ error: any Error) -> ExitCode {
        CLIOutput.emitError(error, format: .text)
        return ExitCode(2)
    }
}

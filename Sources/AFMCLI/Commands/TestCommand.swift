import ArgumentParser
import Foundation
import FoundationModelEvaluation
import FoundationModels
import FoundationModelsKit

/// A mistake in a file is not a mistake in the command line, so do not print the usage text.
func readingFiles<Value>(_ read: () throws -> Value) throws -> Value {
    do {
        return try read()
    } catch {
        CLIOutput.emitError(error, format: .text)
        throw ExitCode(64)
    }
}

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
        prompts and the model's responses. Only your user account can read it. The json and junit formats also \
        contain full responses, so check them before you upload them from CI.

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

    @Option(help: "Output format: text, json or junit. Default: text. --output json works too.")
    var format: Format?

    @OptionGroup var options: GlobalCommandOptions

    private var resolvedFormat: Format {
        format ?? (options.output == .json ? .json : .text)
    }

    func validate() throws {
        if format != nil, options.output != nil {
            throw ValidationError("Use either --format or --output")
        }
        if options.pretty, resolvedFormat != .json {
            throw ValidationError("--pretty is only valid with JSON output")
        }
        if let repeats, repeats < 1 {
            throw ValidationError("--repeat must be at least 1")
        }
    }

    func run() async throws {
        let suite = try readingFiles { try PromptSuite.load(from: file) }
        let repeats = repeats ?? (save == nil ? 10 : 20)
        let format = resolvedFormat
        let plan = "\(suite.cases.count) \(suite.cases.count == 1 ? "case" : "cases"), \(repeats) runs each"
        if options.dryRun {
            let names = suite.cases.map(\.name)
            try CLIOutput.emit(
                payload: DryRun(cases: names, runs: repeats),
                human: (["[dry-run] afm test: \(plan)"] + names.map { "  \($0)" }).joined(separator: "\n"),
                options: CLIOutputOptions(format: format == .json ? .json : .text, pretty: true)
            )
            return
        }
        do {
            if let save { try requireNewFile(at: save) }
            _ = try requireFoundationModelsAvailability()
        } catch {
            throw couldNotRun(error)
        }

        let environment = RunEnvironment(.current)
        if format == .text {
            print("Running \(plan)" + (options.verbose ? " on \(environment.summary)" : ""))
            fflush(stdout)
        }
        var runs: [[RunRecord]] = []
        var reports: [CaseReport] = []
        for item in suite.cases {
            var records: [RunRecord] = []
            for index in 1...repeats {
                showProgress(of: item.name, run: index, of: repeats)
                records.append(await respond(to: item.prompt, in: suite))
            }
            if isatty(STDERR_FILENO) == 1 { fputs("\r\u{1B}[2K", stderr) }
            let report = CaseReport(item, runs: records, maxTokens: suite.options?.maxTokens)
            runs.append(records)
            reports.append(report)
            if format == .text {
                print(report.text)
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

    private func showProgress(of name: String, run: Int, of repeats: Int) {
        if isatty(STDERR_FILENO) == 1 {
            fputs("\r\u{1B}[2K\(name.prefix(50)): run \(run) of \(repeats)", stderr)
        } else if run == 1 {
            fputs("\(name): \(repeats) runs\n", stderr)
        }
    }

    private struct DryRun: Encodable {
        let status = "dry_run"
        let command = "test"
        let cases: [String]
        let runs: Int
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
        }
        #endif
        if let response = record.response { record.outputTokens = await tokenCount(of: response) }
        return record
    }

    /// Counts the text itself. `session.usage` reports up to twice as many output tokens as the limit applies to.
    private func tokenCount(of response: String) async -> Int? {
        guard #available(macOS 26.4, *),
              let total = try? await SystemLanguageModel.default.tokenCount(for: response),
              let overhead = try? await SystemLanguageModel.default.tokenCount(for: "") else { return nil }
        return total - overhead
    }

    /// A baseline cannot be collected again after macOS updates, so never replace a file.
    private func requireNewFile(at path: String) throws {
        let path = expandedPathString(path)
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else {
            let reason = errno == EEXIST ? "it already exists. Choose a new file" : String(cString: strerror(errno))
            throw ValidationError("Cannot save to \(path): \(reason)")
        }
        close(file)
        unlink(path)
    }

    private func couldNotRun(_ error: any Error) -> ExitCode {
        CLIOutput.emitError(error, format: .text)
        return ExitCode(2)
    }
}

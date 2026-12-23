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
        contain full responses, so check them before you upload them from CI. Ctrl-C saves the runs that finished.

        Exit codes: 0 every case passed, 1 a case failed, 2 the tests could not run, 64 the prompt file or \
        an option is wrong. Ctrl-C ends it by the signal, which a shell shows as 130.
        """
    )

    @Argument(help: "Prompt file, YAML or JSON.")
    var file: String

    @Option(name: .customLong("repeat"), help: "Runs per case. Default: 10, or 20 with --save.")
    var repeats: Int?

    @Option(help: "Write the prompts and responses to a new file.")
    var save: String?

    @Option(help: "Seconds to wait for one answer. A longer one counts as an error, and three in a row stop the test. Default: 120.")
    var timeout = 120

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
        if options.dryRun, resolvedFormat == .junit {
            throw ValidationError("--dry-run has no results to write as junit")
        }
        if let repeats, repeats < 1 {
            throw ValidationError("--repeat must be at least 1")
        }
        guard (1...86_400).contains(timeout) else {
            throw ValidationError("--timeout must be between 1 and 86400 seconds")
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
        let test = Task {
            await runCases(of: suite, repeats: repeats, format: format) { await respondInTime(to: $0, in: suite) }
        }
        let interrupt = cancelOnInterrupt(test)
        let (runs, reports) = await test.value
        interrupt?.cancel()
        let complete = reports.count == suite.cases.count
        let result = SavedRun(environment: environment, suite: suite, runs: runs, repeats: repeats, complete: complete)
        if let note = result.note { fputs("\(note)\n", stderr) }
        guard complete else {
            let finished = runs.joined().count
            var failure = ExitCode(2)
            if !test.isCancelled {
                fputs("The last \(Self.timeoutLimit) answers took longer than \(timeout) seconds each.\n", stderr)
            }
            if let save, finished > 0 {
                do {
                    try result.write(to: save)
                    fputs("Stopped. \(finished) runs are saved in \(save).\n", stderr)
                } catch {
                    failure = couldNotRun(error)
                }
            } else {
                fputs("Stopped. Nothing was saved.\n", stderr)
            }
            if test.isCancelled {
                // Ending by the signal also stops a shell script that runs afm.
                signal(SIGINT, SIG_DFL)
                raise(SIGINT)
            }
            throw failure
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
                try result.write(to: save)
            } catch {
                throw couldNotRun(error)
            }
        }
        if !passed { throw ExitCode(1) }
    }

    /// So many in a row mean that the model is stuck.
    private static let timeoutLimit = 3

    /// Every case has a list of runs, but only finished cases have a report.
    func runCases(
        of suite: PromptSuite, repeats: Int, format: Format, answer: (String) async -> RunRecord?
    ) async -> ([[RunRecord]], [CaseReport]) {
        var timeouts = 0
        var runs = Array(repeating: [RunRecord](), count: suite.cases.count)
        var reports: [CaseReport] = []
        for (position, item) in suite.cases.enumerated() {
            for index in 1...repeats {
                showProgress(of: item.name, run: index, of: repeats)
                guard timeouts < Self.timeoutLimit, let record = await answer(item.prompt), !Task.isCancelled else {
                    clearProgress()
                    return (runs, reports)
                }
                runs[position].append(record)
                timeouts = record.failure == "timeout" ? timeouts + 1 : 0
            }
            clearProgress()
            let report = CaseReport(item, runs: runs[position], maxTokens: suite.options?.maxTokens)
            reports.append(report)
            if format == .text {
                print(report.text)
                fflush(stdout)
            }
        }
        return (runs, reports)
    }

    /// Ctrl-C stays ignored afterwards, so it cannot cut off the saved file. A background job ignores it from the start.
    private func cancelOnInterrupt(_ test: Task<([[RunRecord]], [CaseReport]), Never>) -> (any DispatchSourceSignal)? {
        let previous = signal(SIGINT, SIG_IGN)
        if unsafeBitCast(previous, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { return nil }
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        source.setEventHandler { test.cancel() }
        source.resume()
        return source
    }

    private func clearProgress() {
        if isatty(STDERR_FILENO) == 1 { fputs("\r\u{1B}[2K", stderr) }
    }

    private func showProgress(of name: String, run: Int, of repeats: Int) {
        if isatty(STDERR_FILENO) == 1 {
            var size = winsize()
            let columns = ioctl(STDERR_FILENO, UInt(TIOCGWINSZ), &size) == 0 && size.ws_col > 0 ? Int(size.ws_col) : 80
            let count = ": run \(run) of \(repeats)"
            fputs("\r\u{1B}[2K\(name.fitting(columns: min(50, columns - count.count - 1)))\(count)", stderr)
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

    /// Nil when the test was stopped. Does not wait for the model to notice that it was cancelled.
    private func respondInTime(to prompt: String, in suite: PromptSuite) async -> RunRecord? {
        let (results, continuation) = AsyncStream<RunRecord>.makeStream()
        let answer = Task { continuation.yield(await respond(to: prompt, in: suite)) }
        let timer = Task {
            try await Task.sleep(for: .seconds(timeout))
            continuation.yield(RunRecord(failure: "timeout", failureDetail: "No answer within \(timeout) seconds (--timeout)"))
        }
        defer {
            answer.cancel()
            timer.cancel()
        }
        return await results.first { _ in true }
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
        try SavedRun.createNewFile(at: path).close()
        unlink(path)
    }

    private func couldNotRun(_ error: any Error) -> ExitCode {
        CLIOutput.emitError(error, format: .text)
        return ExitCode(2)
    }
}

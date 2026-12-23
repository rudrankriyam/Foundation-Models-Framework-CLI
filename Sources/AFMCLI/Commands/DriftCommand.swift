import ArgumentParser
import Foundation

struct DriftCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "drift",
        abstract: "Compare two saved test runs, for example from before and after a macOS update.",
        discussion: """
        Reads two files written by afm test --save. It separates real changes from the variation between \
        repeated runs, and does not call the model.

        --verbose also shows the first response of each case when it differs. Different wording is not a change.

        Exit codes: 0 no change found, 1 something changed, 2 too few runs to tell, 64 a file cannot be read or nothing can be compared.
        """
    )

    @Argument(help: "The earlier saved run.")
    var before: String

    @Argument(help: "The later saved run.")
    var after: String

    @OptionGroup var options: GlobalCommandOptions

    func validate() throws {
        guard options.output != .json, !options.pretty, !options.dryRun else {
            throw ValidationError("drift only reads files and prints text, so --output json, --pretty and --dry-run do not apply")
        }
    }

    func run() throws {
        let (before, after, report) = try readingFiles {
            let (before, after) = (try SavedRun.load(from: before), try SavedRun.load(from: after))
            return (before, after, try DriftReport(before: before, after: after))
        }

        show("Before: \(description(of: before))")
        show("After:  \(description(of: after))")
        if before.environment.device != after.environment.device || before.environment.locale != after.environment.locale {
            show("The Mac or its language settings differ, so a change may not come from macOS.")
        }
        for (title, lines) in [
            ("Changed", report.certain),
            ("Likely changed", report.likely),
            ("Different output, same result", report.wording),
            ("Same pass rate, different failures (not counted as a change)", report.mixed),
            ("Moved, but could be chance", report.unclear),
            ("Skipped", report.skipped)
        ] where !lines.isEmpty {
            show("\n\(title)\n" + lines.map { "  \($0)" }.joined(separator: "\n"))
        }
        if options.verbose { printResponses(before, after) }
        if report.ignoresCutOff {
            show("\nCut-off answers are not counted, because a file has no token counts for its answers.")
        }
        if report.hasChanged {
            show("\nSomething changed.")
        } else if let neededRuns = report.neededRuns {
            show("\nCannot tell: too few runs. Save both files with --repeat \(neededRuns) or more.")
            throw ExitCode(2)
        } else if !report.wording.isEmpty {
            let count = report.wording.count
            show("\nOutput changed in \(count) \(count == 1 ? "case" : "cases"); every result is the same.")
        } else {
            show("\nNo change found.")
        }
        if let limit = report.limit { show(limit) }
        if report.hasChanged { throw ExitCode(1) }
    }

    /// Saved runs can come from someone else.
    private func show(_ text: String) {
        print(text.terminalSafe)
    }

    private func description(of run: SavedRun) -> String {
        "\(run.environment.summary), \(run.runs[0].count) runs per case"
    }

    private func printResponses(_ before: SavedRun, _ after: SavedRun) {
        for (item, runs) in zip(after.suite.cases, after.runs) {
            guard let index = before.suite.cases.firstIndex(of: item) else { continue }
            let (old, new) = (before.runs[index][0], runs[0])
            guard old.response != new.response else { continue }
            show("\n\(item.name)\n  Before: \(old.response ?? old.failure ?? "")\n  After:  \(new.response ?? new.failure ?? "")")
        }
    }
}

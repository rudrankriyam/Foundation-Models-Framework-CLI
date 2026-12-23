import ArgumentParser
import Foundation

struct DriftReport {
    private(set) var certain: [String] = []
    private(set) var likely: [String] = []
    private(set) var wording: [String] = []
    private(set) var mixed: [String] = []
    private(set) var unclear: [String] = []
    private(set) var skipped: [String] = []
    private(set) var limit: String?
    /// Set when even a drop from every run to none would not count.
    private(set) var tooFewRuns: String?
    private(set) var ignoresCutOff = false

    var hasChanged: Bool { !certain.isEmpty || !likely.isEmpty }

    private struct Pair {
        let item: PromptCase
        let before: [RunRecord]
        let after: [RunRecord]
    }

    init(before: SavedRun, after: SavedRun) throws {
        let pairs = matchCases(before, after)
        guard !pairs.isEmpty else {
            throw ValidationError("Nothing to compare. \(skipped.joined(separator: "; "))")
        }

        compare("Context size", before.environment.contextSize, after.environment.contextSize)
        compare("Model variant", before.environment.modelVariant, after.environment.modelVariant)
        for pair in pairs {
            compare(
                "\(pair.item.name): input tokens",
                // A run that failed reports 0 input tokens.
                pair.before.first { $0.response != nil }?.inputTokens, pair.after.first { $0.response != nil }?.inputTokens
            )
        }

        // Without token counts in both files, cut-off answers would show up in only one of them.
        var maxTokens = after.suite.options?.maxTokens
        let hasCounts = pairs.flatMap { $0.before + $0.after }.allSatisfy { $0.response == nil || $0.outputTokens != nil }
        if maxTokens != nil, !hasCounts { (maxTokens, ignoresCutOff) = (nil, true) }
        if after.suite.options?.sampling == .greedy || after.suite.options?.temperature == 0 {
            compareGreedy(pairs, maxTokens: maxTokens)
        } else {
            compareSampled(pairs, maxTokens: maxTokens)
        }
    }

    private mutating func matchCases(_ before: SavedRun, _ after: SavedRun) -> [Pair] {
        let sameSettings = before.suite.instructions == after.suite.instructions
            && before.suite.options == after.suite.options
        let old = Dictionary(uniqueKeysWithValues: zip(before.suite.cases.map(\.name), zip(before.suite.cases, before.runs)))
        var pairs: [Pair] = []
        for (item, runs) in zip(after.suite.cases, after.runs) {
            guard let (oldItem, oldRuns) = old[item.name] else {
                skipped.append("\(item.name): only in the second file")
                continue
            }
            if !sameSettings {
                skipped.append("\(item.name): the instructions or options differ")
            } else if oldItem != item {
                skipped.append("\(item.name): the prompt or checks differ")
            } else if oldRuns.count < before.runs[0].count || runs.count < after.runs[0].count {
                skipped.append("\(item.name): the test was stopped before all its runs finished")
            } else {
                pairs.append(Pair(item: item, before: oldRuns, after: runs))
            }
        }
        let names = Set(after.suite.cases.map(\.name))
        skipped += before.suite.cases.map(\.name).filter { !names.contains($0) }.map { "\($0): only in the first file" }
        return pairs
    }

    private mutating func compare<Value: Equatable>(_ label: String, _ before: Value?, _ after: Value?) {
        guard let before, let after, before != after else { return }
        certain.append("\(label): \(before), now \(after)")
    }

    /// Greedy repeats are near-copies, not independent samples, so no test of chance applies.
    private mutating func compareGreedy(_ pairs: [Pair], maxTokens: Int?) {
        for pair in pairs {
            let before = CaseReport(pair.item, runs: pair.before, maxTokens: maxTokens)
            let after = CaseReport(pair.item, runs: pair.after, maxTokens: maxTokens)
            if !Self.commonest(pair.before).isDisjoint(with: Self.commonest(pair.after)) {
                if before.passed != after.passed {
                    unclear.append("\(before.summary), now \(after.summary). The most common output is the same")
                }
            } else if before.passed == after.passed {
                wording.append("\(after.name): output changed, but it still \(after.passed ? "passes" : "fails")")
            } else {
                certain.append("\(after.name): output changed, passed \(CaseReport.passRate(before.passes, of: before.runs, unclear: before.unclear)), now \(after.summary)")
            }
        }
    }

    /// The most frequent output, or several when they tie.
    private static func commonest(_ runs: [RunRecord]) -> Set<String?> {
        let counts = Dictionary(grouping: runs) { $0.response ?? $0.failure }.mapValues(\.count)
        let most = counts.values.max()
        return Set(counts.filter { $0.value == most }.keys)
    }

    /// One test per case, on the pass count. The other counts are parts of the same runs, so they only explain it.
    private mutating func compareSampled(_ pairs: [Pair], maxTokens: Int?) {
        let reports = pairs.map { pair in
            (before: CaseReport(pair.item, runs: pair.before, maxTokens: maxTokens),
             after: CaseReport(pair.item, runs: pair.after, maxTokens: maxTokens))
        }
        // Unmoved cases stay in the list. Dropping them would choose the tests after seeing the data.
        let adjusted = DriftStatistics.holmAdjusted(reports.map {
            DriftStatistics.fisherExact($0.before.passes, of: $0.before.runs, $0.after.passes, of: $0.after.runs)
        })
        for ((before, after), pValue) in zip(reports, adjusted) {
            let rates = [before, after].map { CaseReport.passRate($0.passes, of: $0.runs, unclear: $0.unclear) }
            let failures = [before, after].map { $0.failures.isEmpty ? "no failures" : $0.failures }
            if before.passes * after.runs == after.passes * before.runs {
                if before.runs == after.runs, failures[0] != failures[1] {
                    mixed.append("\(after.name): still passed \(rates[1]), but the failures were \(failures[0]) and are now \(failures[1])")
                }
                continue
            }
            let line = "\(after.name): passed \(rates[0]) (\(failures[0])), now \(rates[1]) (\(failures[1]))"
            if pValue < 0.05 {
                likely.append("\(line), p = \(String(format: "%.2g", pValue))")
            } else {
                unclear.append(line)
            }
        }
        let (old, new) = (pairs[0].before.count, pairs[0].after.count)
        limit = Self.limit(cases: pairs.count, before: old, after: new)
        guard limit == nil else { return }
        // The earlier file cannot be saved again after an update, so first look for a way that keeps it.
        if let runs = stride(from: new, through: 200, by: 1).first(where: { Self.limit(cases: pairs.count, before: old, after: $0) != nil }) {
            tooFewRuns = "Save the later file again with --repeat \(runs) or more."
        } else {
            let runs = (1...).first { Self.limit(cases: pairs.count, before: $0, after: $0) != nil } ?? old
            tooFewRuns = "The earlier file has only \(old) \(old == 1 ? "run" : "runs") per case. It cannot be saved again after a macOS update, "
                + "so use --repeat \(runs) or more next time."
        }
    }

    /// The smallest drop from a perfect score that would have counted, for the case that moved most.
    private static func limit(cases: Int, before: Int, after: Int) -> String? {
        let largest = (0..<after).last {
            DriftStatistics.fisherExact(before, of: before, $0, of: after) * Double(cases) < 0.05
        }
        guard let largest else { return nil }
        let drop = "Smallest drop these runs could detect: from \(before)/\(before) to \(largest)/\(after)."
        return largest * 2 < after ? "\(drop) Save both runs with a higher --repeat to detect smaller drops." : drop
    }
}

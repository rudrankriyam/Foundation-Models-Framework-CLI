import Foundation

enum DriftStatistics {
    /// Two-sided Fisher exact test: how often chance alone gives a split at least this uneven.
    /// Impossible counts, such as 3 of 2, are no evidence of a change and return 1.
    static func fisherExact(_ first: Int, of firstTotal: Int, _ second: Int, of secondTotal: Int) -> Double {
        guard 0 <= first, first <= firstTotal, 0 <= second, second <= secondTotal else { return 1 }
        let successes = first + second
        let total = firstTotal + secondTotal
        func logChoose(_ count: Int, _ chosen: Int) -> Double {
            lgamma(Double(count + 1)) - lgamma(Double(chosen + 1)) - lgamma(Double(count - chosen + 1))
        }
        func probability(_ value: Int) -> Double {
            exp(logChoose(firstTotal, value) + logChoose(secondTotal, successes - value) - logChoose(total, successes))
        }
        let observed = probability(first) * (1 + 1e-9)
        return min(1, (max(0, successes - secondTotal)...min(firstTotal, successes))
            .map(probability).filter { $0 <= observed }.reduce(0, +))
    }

    /// Holm correction, so that testing many cases does not raise the overall chance of a false alarm.
    static func holmAdjusted(_ values: [Double]) -> [Double] {
        var adjusted = values
        var largest = 0.0
        for (rank, index) in values.indices.sorted(by: { values[$0] < values[$1] }).enumerated() {
            largest = max(largest, min(1, values[index] * Double(values.count - rank)))
            adjusted[index] = largest
        }
        return adjusted
    }
}

import Foundation

/// Compares model text by whole words and numbers, so punctuation, case, plurals, and common
/// spellings of the same time or date do not decide a result.
enum ResponseText {
    static func contains(_ phrase: String, in text: String) -> Bool {
        // Words in these scripts have no spaces between them, or carry endings.
        let isUnspaced = phrase.contains(
            /[\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]/
        )
        let expected = tokens(phrase)
        return [true, false].contains { joiningLists in
            if isUnspaced || expected.isEmpty || hasSymbols(phrase) {
                return containsLiteral(phrase, in: joinThousands(text, joiningLists: joiningLists), wholeWords: !isUnspaced)
            }
            return containsWords(expected, in: tokens(text, joiningLists: joiningLists))
        }
    }

    private static func containsWords(_ expected: [String], in actual: [String]) -> Bool {
        guard actual.count >= expected.count else { return false }
        return (0...(actual.count - expected.count)).contains { start in
            zip(actual[start...], expected).allSatisfy(isSameWord)
        }
    }

    /// Same words in the same order. Timestamps must keep their requested format.
    static func isEqual(_ actual: String, _ expected: String) -> Bool {
        let actual = actual.trimmingCharacters(in: .whitespacesAndNewlines)
        if expected.wholeMatch(of: /\d{4}-\d{2}-\d{2} \d{2}:\d{2}/) != nil {
            return actual == expected
        }
        let words = tokens(expected)
        guard !words.isEmpty, !hasSymbols(expected) else {
            return actual.lowercased() == expected.lowercased()
        }
        return !hasSymbols(actual) && tokens(actual) == words
    }

    /// `C++`, `$20` and `50%` lose their meaning as plain words.
    private static func hasSymbols(_ phrase: String) -> Bool {
        phrase.contains(/[\p{S}#%&@*\/\\_]/)
    }

    /// Finds the exact text, but not `$20` in `$200` or `5%` in `1.5%`.
    private static func containsLiteral(_ phrase: String, in text: String, wholeWords: Bool) -> Bool {
        let phrase = joinThousands(phrase.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let first = phrase.first, let last = phrase.last else { return false }
        let letter = wholeWords ? "\\p{L}" : ""
        let start = first.isNumber || (wholeWords && first.isLetter) ? "(?<![\(letter)\\p{N}])(?<!\\d[.,])" : ""
        let end = if last.isNumber || (wholeWords && last.isLetter) {
            "(?![\(letter)\\p{N}])(?![.,]\\d)"
        } else {
            wholeWords ? "(?!\(NSRegularExpression.escapedPattern(for: String(last))))" : ""
        }
        return text.range(
            of: start + NSRegularExpression.escapedPattern(for: phrase) + end,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// Reads `1,000`, `1.000` and `1 000` as 1000. `101,102` can also be a list, so callers try both readings.
    private static func joinThousands(_ text: String, joiningLists: Bool = true) -> String {
        text.replacing(/(^|[^\d.,])(\d{1,3}([.,\u{A0}\u{202F} ])\d{3}(?:\3\d{3})*)(?![.,]?\d)/) { match in
            let groups = match.2.split { !$0.isNumber }.map(String.init)
            let mayBeList = !groups.dropFirst().contains("000") && (match.3 == " " || groups[0].count == 3)
            return match.1 + groups.joined(separator: mayBeList && !joiningLists ? " " : "")
        }
    }

    private static func tokens(_ text: String, joiningLists: Bool = true) -> [String] {
        let months =
            "january|february|march|april|may|june|july|august|september|october|november|december"
        var value = joinThousands(fold(text), joiningLists: joiningLists)
        // A hyphen after a letter or digit joins or separates. Any other one before a digit is a minus.
        value.replace(/([\p{L}\p{N}])-(?=\d)/) { "\($0.1) " }
        value.replace(/\b0?(\d{1,2})(?::00)?\s?([ap])\.?\s?m\b\.?/) { "\($0.1)\($0.2)m" }
        value.replace(/\b0?(\d{1,2}:\d{2})\s?([ap])\.?\s?m\b\.?/) { "\($0.1)\($0.2)m" }
        value.replace(/\b(\d{1,2})(?:st|nd|rd|th)\b/) { "\($0.1)" }
        value.replace(/\b(jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec)\b\.?/) { match in
            months.split(separator: "|").first { $0.hasPrefix(match.1.prefix(3)) } ?? match.1
        }
        value = value.replacingOccurrences(
            of: "\\b(\\d{1,2})(?: of)? (\(months))\\b", with: "$2 $1", options: .regularExpression)
        value = value.replacingOccurrences(
            of: "\\b(\(months)) 0(\\d)\\b", with: "$1 $2", options: .regularExpression)
        return value.matches(of: /-?\d+(?:[.,:]\d+)*[a-z]*|\p{Latin}[\p{Latin}\d]*[+#]*|[[\p{L}\p{M}]--\p{Latin}]+/).map { String($0.0) }
    }

    private static func fold(_ text: String) -> String {
        text
            .replacing(/[\u{2018}\u{2019}\u{02BC}]/, with: "'")
            .replacing("\u{2212}", with: "-")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
            .replacing(/\bcan't\b|\bcannot\b/, with: "can not")
            .replacing(/\bwon't\b/, with: "will not")
            .replacing("n't", with: " not")
            .replacing(/'s\b/, with: "")
    }

    private static func isSameWord(_ first: String, _ second: String) -> Bool {
        first == second || isPlural(first, of: second) || isPlural(second, of: first)
    }

    private static func isPlural(_ plural: String, of word: String) -> Bool {
        guard word.count > 2, plural.hasSuffix("s"), word.allSatisfy(\.isLetter), !word.hasSuffix("s") || plural.hasSuffix("es") else {
            return false
        }
        let takesES = ["s", "x", "z", "ch", "sh", "o"].contains { word.hasSuffix($0) }
        return plural == word + "s" || (takesES && plural == word + "es")
            || (word.hasSuffix("y") && plural == word.dropLast() + "ies")
    }
}

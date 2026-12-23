import Foundation

/// Compares model text by its words, so punctuation, case, and common spellings of the same
/// time or date do not decide a result.
enum ResponseText {
    static func contains(_ phrase: String, in text: String) -> Bool {
        let expected = tokens(phrase)
        guard !expected.isEmpty, !isLiteral(phrase) else { return text.localizedCaseInsensitiveContains(phrase) }
        let actual = tokens(text)
        guard actual.count >= expected.count else { return false }
        return (0...(actual.count - expected.count)).contains { start in
            zip(actual[start...], expected).allSatisfy(isSameWord)
        }
    }

    /// Same words in the same order. Timestamps must keep their requested format.
    static func isEqual(_ actual: String, _ expected: String) -> Bool {
        if expected.wholeMatch(of: /\d{4}-\d{2}-\d{2} \d{2}:\d{2}/) != nil {
            return actual.trimmingCharacters(in: .whitespacesAndNewlines) == expected
        }
        let words = tokens(expected)
        guard !words.isEmpty, !isLiteral(expected) else {
            return actual.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expected.lowercased()
        }
        return tokens(actual) == words
    }

    /// `C++`, `$20` and `-5` lose their meaning as words, and some scripts have no spaces between words.
    private static func isLiteral(_ phrase: String) -> Bool {
        phrase.contains(/[\p{Han}\p{Hiragana}\p{Katakana}\p{Thai}]|[\p{S}#%&@*\/\\_]|(?:^|\s)-\d/)
    }

    private static func tokens(_ text: String) -> [String] {
        let months =
            "january|february|march|april|may|june|july|august|september|october|november|december"
        var value = fold(text)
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
        return value.matches(of: /\d+(?::\d+)*[a-z]*|[\p{L}\p{N}]+(?:'[\p{L}]+)*/).map { match in
            let word = String(match.0)
            return word.hasSuffix("'s") ? String(word.dropLast(2)) : word
        }
    }

    private static func fold(_ text: String) -> String {
        text
            .replacing(/[\u{2018}\u{2019}\u{02BC}]/, with: "'")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased()
            .replacing(/\bcan't\b|\bcannot\b/, with: "can not")
            .replacing(/\bwon't\b/, with: "will not")
            .replacing("n't", with: " not")
    }

    private static func isSameWord(_ first: String, _ second: String) -> Bool {
        first == second || !stems(first).isDisjoint(with: stems(second))
    }

    private static func stems(_ word: String) -> Set<String> {
        guard word.allSatisfy(\.isLetter) else { return [word] }
        var stems: Set<String> = [word]
        for suffix in ["s", "es", "d", "ed", "ing"] where word.hasSuffix(suffix) {
            let stem = String(word.dropLast(suffix.count))
            stems.insert(stem)
            if suffix == "ing" { stems.insert(stem + "e") }
            if suffix.count > 1, stem.count > 3, stem.last == stem.dropLast().last {
                stems.insert(String(stem.dropLast()))
            }
        }
        return stems.filter { $0.count > 2 }
    }
}

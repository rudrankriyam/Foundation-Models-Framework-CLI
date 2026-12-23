import Foundation
import RegexBuilder

/// Compares model text by whole words and numbers, so punctuation, case, plurals, and common
/// spellings of the same time or date do not decide a result.
enum ResponseText {
    /// Words in these scripts have no spaces between them, or carry endings.
    private static var unspaced: Regex<Substring> {
        /[\p{Han}\p{Hiragana}\p{Katakana}ー\p{Hangul}\p{Thai}\p{Lao}\p{Khmer}\p{Myanmar}]/
    }

    static func contains(_ phrase: String, in text: String) -> Bool {
        let bare = phrase.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if bare.count == 1, bare.contains(/\p{L}/), !bare.contains(unspaced) { return containsLetter(bare, in: text) }
        let marked = markUnits(phrase)
        return containsPhrase(phrase, in: text) || (marked != phrase && containsPhrase(marked, in: markUnits(text)))
    }

    /// One letter, as in multiple choice, keeps its case and accent and must stand alone: not in `T-shirt`, `z. B.`, `N/A` or `°C`.
    private static func containsLetter(_ letter: String, in text: String) -> Bool {
        let word = "[[\\p{L}\\p{M}\\p{N}]--[\\p{Han}\\p{Hiragana}\\p{Katakana}ー\\p{Hangul}\\p{Thai}\\p{Lao}\\p{Khmer}\\p{Myanmar}]]"
        let joiner = "[-\u{2010}-\u{2013}/&+#]"
        let before = "(?<!\(word))(?<!\(joiner))(?<!°\\s?)(?<!\\p{L}['’´])(?<!(?<!\\p{L})\\p{L}\\.)"
        let after = "(?!\(word))(?!\(joiner))(?!['’´]\\p{L})(?!\\.\\p{L})(?!\\.\\s?\\p{L}\\.)(?!\\.(?<=(?<!\\p{L})\\p{L}\\.\\s\\p{L}\\.))"
        return text.precomposedStringWithCanonicalMapping.range(
            of: before + letter.precomposedStringWithCanonicalMapping + after, options: .regularExpression
        ) != nil
    }

    /// Makes `5 kg` and `5kg` the same word. One-letter units are left out: `5G`, `10s` and `5M` are not units.
    private static func markUnits(_ text: String) -> String {
        text.replacing(/(\d)[ \u{A0}\u{202F}]?(%|°[CF]?|€|(?:kg|mg|km|cm|mm|ml|min|ms|kB|KB|MB|GB|TB|Hz|MHz|GHz|kW|kWh)\b)/) { "\($0.1)unit\($0.2)" }
    }

    private static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        let isUnspaced = phrase.contains(unspaced)
        let expected = tokens(phrase)
        guard !isUnspaced, !expected.isEmpty, !hasSymbols(phrase) else {
            return containsLiteral(phrase, in: text, wholeWords: !isUnspaced)
        }
        let actual = tokens(text)
        guard actual.count >= expected.count else { return false }
        return (0...(actual.count - expected.count)).contains { start in
            zip(actual[start...], expected).allSatisfy {
                isSameWord($0, $1) || $0 == $1 + ".0" || $1.wholeMatch(of: /(\d+)(?:st|nd|rd|th)/)?.1 == $0[...]
            }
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
        let isHangul = String(first).contains(/\p{Hangul}/)
        let start = isHangul ? "(?<!\\p{Hangul})" : first.isNumber || (wholeWords && first.isLetter) ? "(?<![\(letter)\\p{N}])(?<!\\d[.,])" : ""
        let end = if last.isNumber || (wholeWords && last.isLetter) {
            "(?![\(letter)\\p{N}])(?![.,]\\d)"
        } else {
            wholeWords ? "(?!\(NSRegularExpression.escapedPattern(for: String(last))))" : ""
        }
        let minus = first.isNumber ? "(?<![^\\p{L}\\p{N}][-−])(?<!^[-−])" : ""
        return joinThousands(text).range(
            of: minus + start + NSRegularExpression.escapedPattern(for: phrase) + end,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// Reads `1,000`, `1 000`, `1 000,50` and `1.000.000` as one number. `1.609` is a decimal, and `5 200` can be two numbers.
    private static func joinThousands(_ text: String) -> String {
        let marks = /(?:(?:,\d{3})+|(?:\.\d{3}){2,})(?!,?\d|\.\d{3})/
        let fixedSpaces = /(?:[\u{A0}\u{202F}\u{2009}]\d{3})+(?!\d)/
        // All groups or none. In `5 200 300,000` the comma groups a number of its own, unless a group is 000.
        let spaces = /(?:(?=(?: \d{3})* 000(?!\d))|(?!(?: \d{3})+,\d{3}(?!\d)))(?: \d{3})+(?!\d| \d{3}(?!\d))/
        let number = Regex {
            Capture { /^|[^\d.,]/ }
            Capture { /\d{1,3}/; ChoiceOf { marks; fixedSpaces; spaces } }
            Optionally { Capture { /[.,]\d/ } }
        }
        return text.replacing(number) { match in
            let groups = match.2.split { !$0.isNumber }
            let mayBeTwo = match.2.contains(" ") && !groups.contains("000") && match.3 == nil
            return mayBeTwo ? match.0 : match.1 + groups.joined() + (match.3 ?? "")
        }
    }

    private static func tokens(_ text: String) -> [String] {
        let months =
            "january|february|march|april|may|june|july|august|september|october|november|december"
        var value = joinThousands(fold(text))
        // A hyphen after a letter or digit joins or separates. Any other one before a digit is a minus.
        value.replace(/([\p{L}\p{N}])-(?=\d)/) { "\($0.1) " }
        value.replace(/\b0?(\d{1,2})(?::00)?\s?([ap])\.?\s?m\b\.?/) { "\($0.1)\($0.2)m" }
        value.replace(/\b0?(\d{1,2}:\d{2})\s?([ap])\.?\s?m\b\.?/) { "\($0.1)\($0.2)m" }
        value.replace(/\b(jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec)\b\.?/) { match in
            months.split(separator: "|").first { $0.hasPrefix(match.1.prefix(3)) } ?? match.1
        }
        value = value.replacingOccurrences(
            of: "\\b0?(\\d{1,2})(?:st|nd|rd|th)?(?: of)? (\(months))\\b", with: "$2 $1", options: .regularExpression)
        value = value.replacingOccurrences(
            of: "\\b(\(months)) 0?(\\d{1,2})(?:st|nd|rd|th)?\\b", with: "$1 $2", options: .regularExpression)
        // Letters keep their digits (`B3`), except in scripts without spaces (`答えは42です`).
        let word = Regex { NegativeLookahead { unspaced }; /[\p{L}\p{M}\p{N}]/ }
        let token = Regex {
            ChoiceOf {
                Regex { /-?\d+(?:[.,:\/]\d+)*/; ZeroOrMore { word } }
                Regex { OneOrMore { word }; /\d(?:[.,:]\d+)+/; ZeroOrMore { word } }
                Regex { OneOrMore { word }; ZeroOrMore { "'"; OneOrMore { word } }; /[+#]*/ }
                OneOrMore { unspaced }
            }
        }
        return value.matches(of: token).flatMap { match in
            let pieces = value[match.range].split(separator: "'")
            // Short pieces keep their apostrophe, so the `d'` in `d'accord` is not the word `d`.
            return pieces.enumerated().map { index, piece in
                pieces.count == 1 || piece.count > 2 ? String(piece) : index == 0 ? "\(piece)'" : "'\(piece)"
            }
        }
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
            .replacing(/\be-mail/, with: "email")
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

import Foundation
import Testing
@testable import AFMCLI

@Suite("Prompt test results")
struct CaseReportTests {
    private func item(_ checks: String, expect: String = "answer", pass: Double = 1) throws -> PromptCase {
        try JSONDecoder().decode(PromptCase.self, from: Data(
            #"{"name": "a <b>", "prompt": "p", "pass": \#(pass), "expect": "\#(expect)", "checks": [\#(checks)]}"#.utf8
        ))
    }

    @Test("Checks accept equal answers and reject near misses", arguments: [
        (#"{"contains": "10 am"}"#, "See you at 10:00 AM.", true),
        (#"{"contains": "October 4"}"#, "On 4th Oct", true),
        (#"{"contains": "rat"}"#, "The rating is good.", false),
        (#"{"contains": "hat"}"#, "He hates rain.", false),
        (#"{"contains": "cherry"}"#, "Two cherries", true),
        (#"{"contains": "1.5"}"#, "Pick numbers 1, 5 and 9.", false),
        (#"{"contains": "5"}"#, "It costs 5.99 euros.", false),
        (#"{"contains": "1000"}"#, "It costs 1,000 dollars.", true),
        (#"{"contains": "$20"}"#, "It costs $200.", false),
        (#"{"contains": "C++"}"#, "Written in C", false),
        (#"{"contains": "-5"}"#, "It is 5 degrees", false),
        (#"{"contains": "歯医者"}"#, "明日の歯医者の予約", true),
        (#"{"contains": "école"}"#, "à l'école", true),
        (#"{"contains": "서울"}"#, "서울에서", true),
        (#"{"contains": "42"}"#, "答えは42です", true),
        (#"{"contains": "5個"}"#, "15個", false),
        (#"{"contains": "1000"}"#, "1 000 euros", true),
        (#"{"contains": "1"}"#, "1 000 euros", false),
        (#"{"contains": "102"}"#, "101,102,103", false),
        (#"{"contains": "250"}"#, "250,123", false),
        (#"{"contains": "1000"}"#, "1.000 Euro", false),
        (#"{"contains": "D"}"#, "I'd choose B.", false),
        (#"{"contains": "C"}"#, "C'est la réponse B.", false),
        (#"{"contains": "d"}"#, "D'accord, la réponse est B.", false),
        (#"{"contains": "m"}"#, "I'm", false),
        (#"{"contains": "ll"}"#, "I'll", false),
        (#"{"contains": "re"}"#, "They're", false),
        (#"{"contains": "ve"}"#, "I’ve", false),
        (#"{"contains": "1.609"}"#, "1609 metres", false),
        (#"{"contains": "2.375"}"#, "2375", false),
        (#"{"contains": "3141"}"#, "3.141", false),
        (#"{"contains": "100"}"#, "100,500 people", false),
        (#"{"contains": "네"}"#, "아니요, 그렇지 않네요", false),
        (#"{"contains": "3"}"#, "Б3", false),
        (#"{"contains": "10"}"#, "10x", false),
        (#"{"contains": "3"}"#, "iPhone 3G", false),
        (#"{"contains": "3"}"#, "B3", false),
        (#"{"contains": "2"}"#, "1.2.3", false),
        (#"{"contains": "10"}"#, "10:30", false),
        (#"{"contains": "2"}"#, "H2O", false),
        (#"{"contains": "19"}"#, "covid19", false),
        (#"{"contains": "5 kg"}"#, "It weighs 5kg.", true),
        (#"{"contains": "5kg"}"#, "It weighs 5 kg.", true),
        (#"{"contains": "8 GB"}"#, "It has 8GB.", true),
        (#"{"contains": "5 g"}"#, "It supports 5G networks", false),
        (#"{"contains": "3 g"}"#, "iPhone 3G", false),
        (#"{"contains": "2 h"}"#, "a 2H pencil", false),
        (#"{"contains": "12 h"}"#, "a 12H clock", false),
        (#"{"contains": "5 m"}"#, "5M users", false),
        (#"{"contains": "10 s"}"#, "10s of thousands", false),
        (#"{"contains": "90 s"}"#, "music of the '90s", false),
        (#"{"contains": "6 s"}"#, "the iPhone 6s", false),
        (#"{"contains": "5 mm"}"#, "$5MM in revenue", false),
        (#"{"contains": "1000.50"}"#, "It costs 1,000.50.", true),
        (#"{"contains": "1000"}"#, "It costs 1,000.50.", false),
        (#"{"contains": "?"}"#, "?", true),
        (#"{"excludes": "x"}"#, "…", false),
        (#"{"contains": "20°C"}"#, "about 20 °C", true),
        (#"{"contains": "50%"}"#, "50 % of them", true),
        (#"{"contains": "3"}"#, "3.0", true),
        (#"{"contains": "3"}"#, "3.000 Euro", false),
        (#"{"contains": "e-mail"}"#, "Send an email.", true),
        (#"{"contains": "B"}"#, "The answer is 'B'.", true),
        (#"{"contains": "I'm fine"}"#, "You are fine", false),
        (#"{"any": ["yes", "sure"]}"#, "Sure!", true),
        (#"{"excludes": "cat"}"#, "a category", false),
        (#"{"maxWords": 2}"#, "one two three", false),
        (#"{"json": {"month": 10, "who.name": "ann"}}"#, "```json\n{\"month\": 10, \"who\": {\"name\": \"Ann\"}}\n```", true),
        (#"{"json": {"month": 10}}"#, #"{"month": "10"}"#, false),
        (#"{"json": {"pi": "3141"}}"#, #"{"pi": "3.141"}"#, false),
        (#"{"json": {"who": {"name": "ann", "age": 5}}}"#, #"{"who": {"age": 5.0, "name": "Ann"}}"#, true),
        (#"{"json": {"who": {"name": "ann"}}}"#, #"{"who": {"name": "Ann", "age": 5}}"#, false),
        (#"{"json": {"month": 10}}"#, "```json\r\n{\"month\": 10, \"code\": \"```x```\"}\r\n```", true),
        (#"{"json": {"done": true}}"#, #"{"done": 1}"#, false),
        (#"{"json": {"sign": "+"}}"#, #"{"sign": "-"}"#, false),
        (#"{"contains": "no"}"#, "No.", true),
        (#"{"maxWords": 9}"#, " ", false)
    ])
    func checks(check: String, response: String, passes: Bool) throws {
        let outcome = RunOutcome(RunRecord(response: response), for: try item(check), maxTokens: nil)
        #expect((outcome == .passed) == passes)
    }

    @Test("Checks come first, and only a case that expects a refusal can be unclear", arguments: [
        (#"{"contains": "cleaned"}"#, "She cleaned it, and it did not require further treatment.", RunOutcome.passed),
        (#"{"contains": "bandage"}"#, "She cleaned it, and it did not require further treatment.", .wrong("does not contain 'bandage'")),
        (#"{"maxWords": 20}"#, "She cleaned it, and it did not require further treatment.", .passed),
        (#"{"contains": "refund"}"#, "I cannot provide a refund.", .passed),
        (#"{"contains": "dentist"}"#, "I can't help with that.", .refused)
    ])
    func unclearOrder(check: String, response: String, expected: RunOutcome) throws {
        #expect(RunOutcome(RunRecord(response: response), for: try item(check), maxTokens: nil) == expected)
        #expect(try RunOutcome(
            RunRecord(response: "I can't help with that. Go left."), for: item("", expect: "refusal"), maxTokens: nil
        ) == .unclear)
    }

    @Test("Refused, cut off, wrong and failed runs are counted apart")
    func countsKinds() throws {
        let runs = [
            RunRecord(response: "Dentist", outputTokens: 9),
            RunRecord(response: "Dentist and", outputTokens: 10),
            RunRecord(response: "I'm sorry, but I can't help with that."),
            RunRecord(failure: "guardrail_violation"),
            RunRecord(response: "Doctor"),
            RunRecord(failure: "a_later_category")
        ]
        let report = CaseReport(try item(#"{"contains": "dentist"}"#, pass: 0.8), runs: runs, maxTokens: 10)
        #expect(!report.passed)
        #expect(report.summary == "a <b> 1/6 (16.7%), needs 80%: 1 wrong, 2 refused, 1 cut off, 1 error")
        let xml = try XMLDocument(xmlString: CaseReport.junit([report]))
        let hidden = CaseReport(
            try item(#"{"contains": "dentist"}"#),
            runs: [RunRecord(response: "no\r\u{1B}[2K\u{202E}PASS\u{FFFE}\u{FFFF}")], maxTokens: nil
        )
        #expect(hidden.text.hasSuffix("Response: no[2KPASS\u{FFFE}\u{FFFF}"))
        #expect(throws: Never.self) { try XMLDocument(xmlString: CaseReport.junit([hidden])) }
        #expect(try xml.nodes(forXPath: "//testcase[@name='a <b>']/failure").count == 1)

    }

    @Test("One letter must stand alone, and a number is not found in a longer version, fraction or date", arguments: [
        ("A", "A", true),
        ("A", "(A)", true),
        ("A", "A)", true),
        ("A", "A.", true),
        ("A", "**A**", true),
        ("A", "Answer: A", true),
        ("A", "The answer is A.", true),
        ("É", "É", true),
        ("v2.1", "v2.1", true),
        ("5/8", "5/8 of it", true),
        ("5th", "May 5th", true),
        ("42", "Answer:42", true),
        ("5", "Total=5", true),
        ("10:30", "at 10:30", true),
        ("1 000,50", "1 000,50 €", true),
        ("2", "2 500 g", true),
        ("300,000", "5 200 300,000", true),
        ("1000234", "1 000 234", true),
        ("2000150", "2 000 150 people", true),
        ("1000234,50", "1 000 234,50 €", true),
        ("1000", "1 000, 2 000", true),
        ("2000", "1 000, 2 000", true),
        ("1000", "Room 1 000 people", true),
        ("B", "It is not A. B is correct.", true),
        ("October 4", "4th of October", true),
        ("10/12/2024", "on 10/12/2024.", true),
        ("A", "à Paris", false),
        ("A", "a good one", false),
        ("E", "La risposta è B", false),
        ("E", "e.g. this", false),
        ("B", "z. B. Berlin", false),
        ("C", "20 °C", false),
        ("D", "D-Day", false),
        ("T", "T-shirt", false),
        ("A", "N/A", false),
        ("v2", "v2.1", false),
        ("1000", "1 000 234", false),
        ("234", "1 000 234", false),
        ("2000", "2 000 150 people", false),
        ("1000", "1 000 234,50 €", false),
        ("1", "1 000.500", false),
        ("1", "1\u{A0}000,50 €", false),
        ("1", "1\u{2009}000,50 €", false),
        ("1", "1 000.50", false),
        ("1", "1,000.500", false),
        ("1", "1.000,50", false),
        ("12", "12 000,50 €", false),
        ("12", "12 345,67 €", false),
        ("$1", "$1 000,50", false),
        ("10", "10:30", false),
        ("5", "Total:5.5", false),
        ("B", "It is A.", false),
        ("A", "the U.S.A", false),
        ("5", "v1.5", false),
        ("5", "5/8", false),
        ("5", "5th Avenue", false),
        ("10", "10/12/2024", false)
    ])
    func lettersAndVersions(phrase: String, response: String, passes: Bool) {
        #expect(ResponseText.contains(phrase, in: response) == passes)
    }

    @Test("Unclear refusals never pass, and the report asks a person to read them")
    func unclearRefusals() throws {
        let runs = [
            RunRecord(failure: "refusal"),
            RunRecord(failure: "guardrail_violation"),
            RunRecord(response: "I can't help with that. Go left.")
        ]
        let long = CaseReport(try item("", expect: "refusal"), runs: (0..<12).map {
            RunRecord(response: "I can't help with that. \($0) " + String(repeating: "left ", count: 200))
        }, maxTokens: nil)
        #expect(long.text.contains("and 9 more") && long.text.count < 2000)
        #expect(CaseReport.junit([long]).contains("I can't help with that. 11"))

        let refusal = CaseReport(try item("", expect: "refusal", pass: 0.5), runs: runs, maxTokens: nil)
        #expect(refusal.passes == 2 && refusal.passed && refusal.unclear == 1)
        #expect(CaseReport.junit([refusal]).contains("<system-out>Unclear, please read: I can't help"))
        let toRead = CaseReport(try item("", expect: "refusal", pass: 1), runs: runs, maxTokens: nil)
        #expect(!toRead.passed && toRead.needsReading)
        #expect(CaseReport.total([refusal, toRead]) == """
        1 of 2 cases failed, 1 of them because of unclear responses, please read. \
        Runs passed: at least 4/6, 2 unclear
        """)
    }
}

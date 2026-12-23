import ArgumentParser
import Foundation
import FoundationModelsKit
import Yams

struct PromptSuite: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int
    var instructions: String?
    var options: PromptOptions?
    var cases: [PromptCase]

    static func load(from path: String) throws -> Self {
        let size = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: expandedPathString(path)).resolvingSymlinksInPath().path)[.size] as? Int
        guard size ?? 0 <= 10_000_000 else { throw ValidationError("The prompt file is larger than 10 MB") }
        return try parse(readTextFile(path: path, optionName: "prompt"), source: expandedPathString(path))
    }

    static func parse(_ text: String, source: String) throws -> Self {
        var names: [Any] = []
        do {
            // Yams rejects the surrogate pairs that JSON writers use for emoji.
            let json = try? JSONSerialization.jsonObject(with: Data(text.utf8))
            if json != nil { try AFMJSONDuplicateKeyPreflight.validate(text, source: source) }
            guard let object = try (json ?? loadYAML(text)) as? [AnyHashable: Any] else {
                throw ValidationError("expected 'version' and 'cases' at the top level")
            }
            guard JSONSerialization.isValidJSONObject(object) else {
                throw ValidationError("a number is too large")
            }
            names = (object["cases"] as? [Any] ?? []).map { ($0 as? [AnyHashable: Any])?["name"] ?? "" }
            return try JSONDecoder().decode(Self.self, from: JSONSerialization.data(withJSONObject: object))
        } catch {
            let message = promptFileErrorDescription(error)
                .replacing(/^cases\[(\d+)\]/) { match in
                    let index = Int(match.1) ?? 0
                    let name = names.indices.contains(index) ? names[index] as? String ?? "" : ""
                    return name.isEmpty ? "case \(index + 1)" : "case '\(name)'"
                }
                .replacing(/\.checks\[(\d+)\]/) { ", check \((Int($0.1) ?? 0) + 1)" }
            throw ValidationError("Could not read \(source): \(message)".terminalSafe)
        }
    }

    /// Yams crashes on a list or mapping used as a key, which is how YAML reads an unquoted `{{name}}`.
    /// It also copies what an alias points to at every use, so nested aliases can fill the memory.
    private static func loadYAML(_ text: String) throws -> Any? {
        var (count, bytes) = (0, 0)
        func checkValues(_ node: Node, depth: Int) throws {
            guard depth <= 100 else { throw ValidationError("nested more than 100 levels deep") }
            count += 1
            bytes += node.scalar?.string.utf8.count ?? 0
            guard count <= 100_000, bytes <= 20_000_000 else {
                throw ValidationError("more than 100,000 values or 20 MB of text. Aliases such as *name repeat everything they point to")
            }
            for (key, value) in node.mapping ?? [:] {
                guard key.scalar != nil else {
                    let place = key.mark.map { "line \($0.line): " } ?? ""
                    throw ValidationError("\(place)a key must be plain text. Put quotes around text such as {{name}}")
                }
                bytes += key.scalar?.string.utf8.count ?? 0
                try checkValues(value, depth: depth + 1)
            }
            try node.sequence?.forEach { try checkValues($0, depth: depth + 1) }
        }
        return try withDeepStack {
            guard let node = try Yams.compose(yaml: text, plainResolver()) else { return nil }
            try checkValues(node, depth: 1)
            return node.any
        }
    }

    /// Yams calls itself for every level, up to 1,000 of them, which is too deep for the stack of a Swift task.
    /// It also compares keys, which never ends for a key made of nested aliases, and it cannot be interrupted.
    private static func withDeepStack(_ work: @escaping () throws -> Any?) throws -> Any? {
        nonisolated(unsafe) let work = work
        nonisolated(unsafe) var result: Result<Any?, any Error> = .success(nil)
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = Result { try work() }
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.start()
        guard done.wait(timeout: .now() + 30) == .success else {
            throw ValidationError("reading takes too long. Check its YAML aliases (*name)")
        }
        return try result.get()
    }

    /// YAML 1.1 reads `10:30` as 630 and `yes` as true. Keep both as text, like JSON would.
    private static func plainResolver() throws -> Resolver {
        try Resolver.default
            .removing(.timestamp)
            .replacing(.bool, with: "^(?:true|True|TRUE|false|False|FALSE)$")
            .replacing(.int, with: "^[-+]?(?:0|[1-9][0-9]*)$")
            .replacing(.float, with: "^[-+]?(?:(?:0|[1-9][0-9]*)(?:\\.[0-9]*)?|\\.[0-9]+)(?:[eE][-+]?[0-9]+)?$")
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        try requireVersion(version, supported: Self.currentVersion, of: "Prompt file")
        try rejectUnknownKeys(in: decoder, allowed: CodingKeys.self)
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        options = try container.decodeIfPresent(PromptOptions.self, forKey: .options)
        cases = try container.decode([PromptCase].self, forKey: .cases)
        try validate()
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, instructions, options, cases
    }

    private func validate() throws {
        guard !cases.isEmpty else { throw ValidationError("add at least one case") }
        var names = Set<String>()
        for item in cases {
            guard [item.name, item.prompt].allSatisfy({ $0.contains { !$0.isWhitespace } }) else {
                throw ValidationError("every case needs a non-empty name and prompt")
            }
            guard item.name == item.name.terminalSafe, !item.name.contains(where: { $0.isNewline || $0 == "\t" }) else {
                throw ValidationError("a case name contains line breaks, tabs or control characters")
            }
            guard names.insert(item.name).inserted else {
                throw ValidationError("case name '\(item.name)' is used twice")
            }
            guard item.pass > 0, item.pass <= 1 else {
                throw ValidationError("'pass' in case '\(item.name)' is a share of runs, above 0 and at most 1 (0.8 means 80%)")
            }
            guard (item.expect == .refusal) == item.checks.isEmpty else {
                throw ValidationError("case '\(item.name)' needs either checks or 'expect: refusal', not both")
            }
        }
        if let temperature = options?.temperature, !(0...1).contains(temperature) {
            throw ValidationError("'temperature' must be between 0 and 1")
        }
        if let maxTokens = options?.maxTokens, maxTokens <= 0 {
            throw ValidationError("'maxTokens' must be greater than 0")
        }
    }
}

struct PromptOptions: Codable, Equatable, Sendable {
    enum Sampling: String, Codable, Sendable {
        case greedy
    }

    var sampling: Sampling?
    var temperature: Double?
    var maxTokens: Int?

    var generationOptions: FoundationModelGenerationOptions {
        FoundationModelGenerationOptions(
            sampling: sampling == .greedy ? .greedy : nil,
            temperature: temperature,
            maximumResponseTokens: maxTokens
        )
    }

    init(from decoder: any Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sampling = try container.decodeIfPresent(Sampling.self, forKey: .sampling)
        temperature = try container.decodeIfPresent(Double.self, forKey: .temperature)
        maxTokens = try container.decodeIfPresent(Double.self, forKey: .maxTokens)
            .map { _ in try container.decodeWholeNumber(forKey: .maxTokens) }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case sampling, temperature, maxTokens
    }
}

struct PromptCase: Codable, Equatable, Sendable {
    enum Expectation: String, Codable, Sendable {
        case answer, refusal
    }

    var name: String
    var prompt: String
    var pass: Double
    var expect: Expectation
    var checks: [PromptCheck]

    init(from decoder: any Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        prompt = try container.decode(String.self, forKey: .prompt)
        pass = try container.decodeIfPresent(Double.self, forKey: .pass) ?? 1
        expect = try container.decodeIfPresent(Expectation.self, forKey: .expect) ?? .answer
        checks = try container.decodeIfPresent([PromptCheck].self, forKey: .checks) ?? []
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case name, prompt, pass, expect, checks
    }
}

enum PromptCheck: Codable, Equatable, Sendable {
    case contains(String)
    case any([String])
    case excludes(String)
    case minWords(Int)
    case maxWords(Int)
    case json([String: AFMJSONValue])

    init(from decoder: any Decoder) throws {
        try rejectUnknownKeys(in: decoder, allowed: CodingKeys.self)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "write one check per list item"
            ))
        }
        switch key {
        case .contains: self = .contains(try container.decode(String.self, forKey: key))
        case .any: self = .any(try container.decode([String].self, forKey: key))
        case .excludes: self = .excludes(try container.decode(String.self, forKey: key))
        case .minWords: self = .minWords(try container.decodeWholeNumber(forKey: key))
        case .maxWords: self = .maxWords(try container.decodeWholeNumber(forKey: key))
        case .json: self = .json(try container.decode([String: AFMJSONValue].self, forKey: key))
        }
        let isEmpty = switch self {
        case .contains(let text), .excludes(let text): text.isEmpty
        case .any(let texts): texts.isEmpty || texts.contains("")
        case .json(let values): values.isEmpty
        case .minWords(let count), .maxWords(let count): count < 1
        }
        if isEmpty {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "the check is empty")
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .contains(let text): try container.encode(text, forKey: .contains)
        case .any(let texts): try container.encode(texts, forKey: .any)
        case .excludes(let text): try container.encode(text, forKey: .excludes)
        case .minWords(let count): try container.encode(count, forKey: .minWords)
        case .maxWords(let count): try container.encode(count, forKey: .maxWords)
        case .json(let values): try container.encode(values, forKey: .json)
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case contains, any, excludes, minWords, maxWords, json
    }
}

func requireVersion(_ version: Int, supported: Int, of file: String) throws {
    guard version == supported else {
        throw ValidationError("\(file) version \(version) is not supported. This afm reads version \(supported).")
    }
}

extension String {
    /// Without the characters that move the cursor or reorder text, so that a file cannot fake a result line.
    var terminalSafe: String {
        String(String.UnicodeScalarView(unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || !($0.properties.generalCategory == .control || $0.properties.isBidiControl)
        }))
    }

    /// The start of the text that fits. Chinese, Japanese and Korean letters and emoji take two columns.
    func fitting(columns: Int) -> Substring {
        var width = 0
        return prefix { character in
            let isWide = character.unicodeScalars.contains {
                (0x1100...0x115F).contains($0.value) || (0x2E80...0xA4CF).contains($0.value)
                    || (0xAC00...0xD7A3).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                    || (0xFE30...0xFE6F).contains($0.value) || (0xFF00...0xFF60).contains($0.value)
                    || $0.value >= 0x1F000 || $0.value == 0xFE0F
            }
            width += isWide ? 2 : 1
            return width <= columns
        }
    }
}

func promptFileErrorDescription(_ error: any Error) -> String {
    rawPromptFileErrorDescription(error).terminalSafe
}

private func rawPromptFileErrorDescription(_ error: any Error) -> String {
    guard let error = error as? DecodingError else {
        return (error as? ValidationError)?.message ?? String(describing: error)
    }
    let (context, message): (DecodingError.Context, String) = switch error {
    case .keyNotFound(let key, let context): (context, "missing '\(key.stringValue)'")
    case .typeMismatch(let type, let context) where type == String.self:
        (context, "expected text. Put quotes around numbers, true, false and text in braces such as {name}")
    case .valueNotFound(_, let context): (context, "is empty")
    case .typeMismatch(_, let context), .dataCorrupted(let context):
        (context, context.debugDescription)
    @unknown default: (.init(codingPath: [], debugDescription: ""), String(describing: error))
    }
    let path = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
    return path.isEmpty ? message : "\(path.drop { $0 == "." }): \(message)"
}

private extension KeyedDecodingContainer {
    /// JSONDecoder reports `5.5` for an Int without saying where it is.
    func decodeWholeNumber(forKey key: Key) throws -> Int {
        guard let number = Int(exactly: try decode(Double.self, forKey: key)) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "expected a whole number")
        }
        return number
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func rejectUnknownKeys<Key: CodingKey & CaseIterable>(in decoder: any Decoder, allowed: Key.Type) throws {
    let known = allowed.allCases.map(\.stringValue)
    let unknown = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
        .filter { !known.contains($0) }.sorted()
    guard let first = unknown.first else { return }
    throw DecodingError.dataCorrupted(.init(
        codingPath: decoder.codingPath,
        debugDescription: "unknown key '\(first)'. Use \(known.joined(separator: ", "))"
    ))
}

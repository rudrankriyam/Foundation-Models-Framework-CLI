import ArgumentParser
import Foundation
import FoundationModelEvaluation

struct SavedRun: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    /// False when the test was stopped early. The last cases then have fewer runs, or none.
    let complete: Bool
    /// How many runs each case was meant to have.
    let repeats: Int
    let environment: RunEnvironment
    let suite: PromptSuite
    /// One list per case in `suite`, holding one record per repeat.
    let runs: [[RunRecord]]
    private(set) var note: String?

    init(environment: RunEnvironment, suite: PromptSuite, runs: [[RunRecord]], repeats: Int? = nil, complete: Bool = true) {
        version = Self.currentVersion
        self.complete = complete
        self.repeats = repeats ?? runs.first?.count ?? 0
        self.environment = environment
        self.suite = suite
        self.runs = runs
        if suite.options?.maxTokens != nil, runs.joined().contains(where: { $0.response != nil && $0.outputTokens == nil }) {
            note = "Cut-off answers cannot be noticed, because some answers have no token count (needs macOS 26.4)."
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        try requireVersion(version, supported: Self.currentVersion, of: "Saved run")
        complete = try container.decode(Bool.self, forKey: .complete)
        environment = try container.decode(RunEnvironment.self, forKey: .environment)
        suite = try container.decode(PromptSuite.self, forKey: .suite)
        runs = try container.decode([[RunRecord]].self, forKey: .runs)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        repeats = try container.decodeIfPresent(Int.self, forKey: .repeats) ?? runs.first?.count ?? 0
        guard runs.count == suite.cases.count, repeats > 0,
              runs.allSatisfy({ [repeats, complete] in $0.count == repeats || (!complete && $0.count < repeats) }),
              runs.joined().allSatisfy({ ($0.response == nil) != ($0.failure == nil) }) else {
            throw ValidationError("the saved run is incomplete")
        }
    }

    static func load(from path: String) throws -> Self {
        let text = try readFileInput(path: path, optionName: "saved run").value
        do {
            try AFMJSONDuplicateKeyPreflight.validate(text, source: path)
            return try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        } catch {
            throw ValidationError("Could not read saved run \(expandedPathString(path)): \(promptFileErrorDescription(error))")
        }
    }

    /// Saved runs hold prompts and responses, so only the owner may read them.
    /// If the file cannot be written, the run goes to a temporary file, because it may be impossible to repeat.
    func write(to path: String) throws {
        let destination = URL(fileURLWithPath: expandedPathString(path))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let partial = destination.deletingLastPathComponent().appending(path: ".afm-\(UUID().uuidString)").path
        do {
            defer { unlink(partial) }
            try Self.writeNewFile(data, at: partial)
            if renamex_np(partial, destination.path, UInt32(RENAME_EXCL)) != 0 {
                // Some network disks cannot rename without replacing.
                guard errno == ENOTSUP else { throw Self.cannotSave(to: destination.path) }
                try Self.writeNewFile(data, at: destination.path)
            }
        } catch {
            let temporary = FileManager.default.temporaryDirectory.appending(path: "afm-\(UUID().uuidString).json").path
            guard (try? Self.writeNewFile(data, at: temporary)) != nil else { throw error }
            let reason = promptFileErrorDescription(error).replacing(partial, with: destination.path)
            throw ValidationError("\(reason). The run is kept in \(temporary)")
        }
    }

    private static func writeNewFile(_ data: Data, at path: String) throws {
        let file = try createNewFile(at: path)
        do {
            try file.write(contentsOf: data)
            try file.close()
        } catch {
            unlink(path)
            throw error
        }
    }

    private static func cannotSave(to path: String) -> ValidationError {
        let reason = errno == EEXIST ? "it already exists. Choose a new file" : String(cString: strerror(errno))
        return ValidationError("Cannot save to \(path): \(reason)")
    }

    /// Never replaces a file.
    static func createNewFile(at path: String) throws -> FileHandle {
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard file >= 0 else { throw cannotSave(to: path) }
        return FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }
}

/// afm's own copy of these fields, so that a saved run stays readable when the Kit's types change.
struct RunEnvironment: Codable, Equatable, Sendable {
    var operatingSystem: String
    var operatingSystemBuild: String?
    var device: String?
    var modelVariant: String?
    var contextSize: Int?
    var locale: String

    init(_ fingerprint: FoundationModelRuntimeFingerprint) {
        operatingSystem = "\(fingerprint.operatingSystemName) \(fingerprint.operatingSystemVersion)"
        operatingSystemBuild = fingerprint.operatingSystemBuild
        device = fingerprint.deviceModelIdentifier
        modelVariant = fingerprint.modelVariant
        contextSize = fingerprint.contextSize
        locale = fingerprint.localeIdentifier
    }

    var summary: String {
        [
            operatingSystem + (operatingSystemBuild.map { " (\($0))" } ?? ""),
            device, modelVariant, contextSize.map { "context \($0)" }
        ].compactMap(\.self).joined(separator: ", ")
    }
}

struct RunRecord: Codable, Equatable, Sendable {
    var response: String?
    /// The Kit's error category as text. A later category must not make this file unreadable.
    var failure: String?
    var failureDetail: String?
    var inputTokens: Int?
    var outputTokens: Int?
}

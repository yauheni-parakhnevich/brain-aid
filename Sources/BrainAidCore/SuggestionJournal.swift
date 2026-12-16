import Foundation

/// Every suggestion call, one JSON object per line, in a file per local day
/// (`YYYY-MM-DD.jsonl`): what triggered it, the transcript the model saw,
/// what it returned and what was shown, for later analysis. Written whether
/// or not a recording is running.
public enum SuggestionJournal {
    /// What the run itself doesn't know.
    public struct Context: Sendable {
        public var contextFolder: String
        public var contextPrompt: String
        public var model: String
        public var recordingFolder: String?
        public var recordingStartedAt: Date?
        /// Sources in use: "folder", "vault".
        public var sources: [String]
        public init(contextFolder: String, contextPrompt: String, model: String,
                    recordingFolder: String?, recordingStartedAt: Date?, sources: [String] = ["folder", "vault"]) {
            self.contextFolder = contextFolder; self.contextPrompt = contextPrompt; self.model = model
            self.recordingFolder = recordingFolder; self.recordingStartedAt = recordingStartedAt; self.sources = sources
        }
    }

    public struct FactEntry: Codable, Equatable, Sendable {
        public var text: String
        public var note: String?
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// When the trigger fired.
        public var time: Date
        /// Seconds since the recording started, if one was.
        public var elapsed: Double?
        public var recordingFolder: String?
        /// "question" or "manual".
        public var trigger: String
        public var question: String?
        public var contextFolder: String
        public var contextPrompt: String
        /// Sources in use: "folder" (the context folder), "vault" (vault search).
        public var sources: [String]
        public var model: String
        /// From the trigger firing to the call starting (queued behind another).
        public var waitSeconds: Double
        /// From the call starting (search included) to its answer.
        public var callSeconds: Double
        public var transcript: String
        /// Notes whose text the model was shown.
        public var notesShown: [String]
        public var answers: [String]
        public var questions: [String]
        public var facts: [FactEntry]
        /// The model's raw output.
        public var output: String?
        public var error: String?
    }

    public static func entry(_ run: SuggestionRun, _ ctx: Context) -> Entry {
        var question: String?
        var kind = "manual"
        if case .question(let q) = run.trigger { question = q; kind = "question" }
        let s = run.suggestion
        func round(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
        return Entry(time: run.firedAt,
                     elapsed: ctx.recordingStartedAt.map { round(run.firedAt.timeIntervalSince($0)) },
                     recordingFolder: ctx.recordingFolder, trigger: kind, question: question,
                     contextFolder: ctx.contextFolder, contextPrompt: ctx.contextPrompt, sources: ctx.sources,
                     model: ctx.model,
                     waitSeconds: round(run.startedAt.timeIntervalSince(run.firedAt)),
                     callSeconds: round(run.finishedAt.timeIntervalSince(run.startedAt)),
                     transcript: run.request.transcript, notesShown: run.request.allowedNotes.sorted(),
                     answers: s?.answers ?? [], questions: s?.questions ?? [],
                     facts: (s?.facts ?? []).map { FactEntry(text: $0.text, note: $0.note) },
                     output: run.output, error: run.error)
    }

    /// One line of JSON, newline-terminated.
    public static func line(_ run: SuggestionRun, _ ctx: Context) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        enc.dateEncodingStrategy = .iso8601
        let data = (try? enc.encode(entry(run, ctx))) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    public static func fileName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date) + ".jsonl"
    }

    /// `~/Library/Application Support/brain-aid/journal`.
    public static var defaultDir: URL { BrainAidConfig.supportDir.appendingPathComponent("journal", isDirectory: true) }

    /// Best effort: a failure never affects the UI. Each line is a single
    /// O_APPEND write, so concurrent appenders don't interleave.
    public static func append(_ line: String, dir: URL, date: Date) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let path = dir.appendingPathComponent(fileName(for: date)).path
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = UnixSocket.writeAll(fd, Data(line.utf8))
    }
}

extension JSONDecoder {
    /// Reads journal lines.
    public static var journal: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}

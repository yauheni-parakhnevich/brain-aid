import Foundation
import BrainAidCore

func suggestionJournalTests() async {
    await asyncSuite("Suggester runs") {
        let runner = GatedRunner()
        let runs = Collector<SuggestionRun>()
        let s = Suggester(runner: runner, onState: { _ in }, onRun: { runs.add($0) })
        let fired = Date(timeIntervalSince1970: 50)
        await s.request(.question("Budget?"), firedAt: fired) {
            SuggestionRequest(system: "", input: "in", allowedNotes: ["b.md", "a.md"], transcript: "Others: Budget?")
        }
        expect(await waitUntil { runner.waiting == 1 })
        runner.release(#"{"answers":["$400K"],"questions":["Who signs?"],"facts":[]}"#)
        expect(await waitUntil { runs.items.count == 1 }, "a finished call is reported")
        let r = runs.items[0]
        expectEqual(r.trigger, .question("Budget?"))
        expectEqual(r.firedAt, fired)
        expectEqual(r.request.transcript, "Others: Budget?")
        expect(r.output?.contains("Who signs?") == true, "raw output kept")
        expectEqual(r.suggestion?.answers, ["$400K"])
        expectEqual(r.suggestion?.questions, [], "the logged suggestion is what was shown")
        expect(r.error == nil, "no error")
        expect(r.startedAt >= fired && r.finishedAt >= r.startedAt, "timestamps in order")

        await s.request(.manual, build: req2("x"))
        expect(await waitUntil { runner.waiting == 1 })
        await s.request(.manual, build: req2("y"))          // pre-empts x: x is not reported
        expect(await waitUntil { runner.waiting == 1 && runner.inputs.count == 3 })
        runner.release("plain words")
        expect(await waitUntil { runs.items.count == 2 }, "the pre-empting call is reported")
        expectEqual(runs.items.count, 2, "the cancelled call is not")
        expectEqual(runs.items[1].suggestion?.raw, "plain words")
    }

    suite("SuggestionJournal") {
        let run = SuggestionRun(
            trigger: .question("What is the budget?"),
            firedAt: Date(timeIntervalSince1970: 1_000), startedAt: Date(timeIntervalSince1970: 1_000.5),
            finishedAt: Date(timeIntervalSince1970: 1_004),
            request: SuggestionRequest(system: "S", input: "I", allowedNotes: ["z.md", "a.md"], transcript: "Others: What is the budget?"),
            output: #"{"answers":["$400K"]}"#,
            suggestion: Suggestion(answers: ["$400K"], questions: [], facts: [Fact(text: "CFO approved", note: "a.md")]),
            error: nil)
        let ctx = SuggestionJournal.Context(contextFolder: "A", contextPrompt: "Coach Q&A", model: "sonnet",
                                            recordingFolder: "/rec/1", recordingStartedAt: Date(timeIntervalSince1970: 940),
                                            sources: ["folder"])
        let line = SuggestionJournal.line(run, ctx)
        expect(!line.dropLast().contains("\n") && line.hasSuffix("\n"), "one JSON line")
        let e = try! JSONDecoder.journal.decode(SuggestionJournal.Entry.self, from: Data(line.utf8))
        expectEqual(e.trigger, "question")
        expectEqual(e.question, "What is the budget?")
        expectEqual(e.elapsed, 60)
        expectEqual(e.waitSeconds, 0.5)
        expectEqual(e.callSeconds, 3.5)
        expectEqual(e.transcript, "Others: What is the budget?")
        expectEqual(e.notesShown, ["a.md", "z.md"])
        expectEqual(e.answers, ["$400K"])
        expectEqual(e.facts.first?.note, "a.md")
        expectEqual(e.contextFolder, "A")
        expectEqual(e.sources, ["folder"])
        expectEqual(e.output, #"{"answers":["$400K"]}"#)
        expect(e.error == nil, "no error")

        let failed = SuggestionJournal.line(
            SuggestionRun(trigger: .manual, firedAt: Date(timeIntervalSince1970: 1_000), startedAt: Date(timeIntervalSince1970: 1_000),
                          finishedAt: Date(timeIntervalSince1970: 1_030), request: SuggestionRequest(system: "", input: "", allowedNotes: []),
                          output: nil, suggestion: nil, error: "claude took too long"),
            SuggestionJournal.Context(contextFolder: "", contextPrompt: "", model: "sonnet", recordingFolder: nil, recordingStartedAt: nil))
        let f = try! JSONDecoder.journal.decode(SuggestionJournal.Entry.self, from: Data(failed.utf8))
        expectEqual(f.trigger, "manual")
        expect(f.question == nil && f.elapsed == nil && f.recordingFolder == nil, "no question, no recording")
        expectEqual(f.error, "claude took too long")
        expectEqual(f.answers, [])

        // One file per local day, appended.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let day = Date(timeIntervalSince1970: 1_000)
        SuggestionJournal.append(line, dir: dir, date: day)
        SuggestionJournal.append(failed, dir: dir, date: day)
        let file = dir.appendingPathComponent(SuggestionJournal.fileName(for: day))
        expect(file.lastPathComponent.hasSuffix(".jsonl"), "jsonl file")
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        expectEqual(text.split(separator: "\n").count, 2, "both entries appended")
    }
}

private func req2(_ s: String) -> @Sendable () async -> SuggestionRequest {
    { SuggestionRequest(system: "", input: s, allowedNotes: []) }
}

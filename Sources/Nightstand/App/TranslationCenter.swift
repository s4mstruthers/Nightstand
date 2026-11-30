import Foundation

/// A book's translation as it stands, saved after every passage so it can be picked up again after a stop or
/// a quit, in the Translations folder of the library.
struct TranslationJob: Codable, Sendable {
    var bookID: UUID
    var languageCode: String
    var options: TranslationOptions
    var brief: TranslationBrief?
    /// True once the reader has approved the brief and the translation has begun.
    var approved = false
    /// First translations, and the editor's changes to them, by segment.
    var drafts: [String: String] = [:]
    var edits: [String: String] = [:]
    /// Segments translated and edited.
    var done: Set<String> = []
    /// Segments Claude declined, left in the original language.
    var declined: Set<String> = []
    var usage = TokenUsage()
    /// Tokens for each character of the book, as the model counts them, measured when the job starts.
    var density: Double?
    /// The translated book, once it is in the library.
    var result: UUID?

    var language: TranslationLanguage { TranslationLanguage.named(languageCode) ?? .turkish }
    var model: ClaudeModel { options.model }
    var cost: Double { usage.dollars }

    var translations: [String: String] { drafts.merging(edits) { _, edit in edit } }
}

/// Runs one translation at a time, in the background, while the rest of the app carries on.
@MainActor @Observable
final class TranslationCenter {
    enum Phase: Equatable {
        case idle
        case reading
        case preparingBrief
        /// Waiting for the reader to check the brief.
        case reviewingBrief
        case translating
        case building
        case finished(UUID)
        case stopped
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// The job in progress. Its brief is edited directly while it is being reviewed.
    var job: TranslationJob?
    private(set) var bookTitle = ""
    private(set) var passages = 0
    private(set) var passagesDone = 0
    private(set) var characters = 0

    private var source: TranslationSource?
    private var work: Task<Void, Never>?
    private let store: LibraryStore
    private let activity: ActivityCenter
    /// Where the API key comes from: the keychain, except in tests.
    var apiKey: () -> String? = { APIKeyStore.load() }

    init(store: LibraryStore, activity: ActivityCenter) {
        self.store = store
        self.activity = activity
    }

    var isWorking: Bool { [.reading, .preparingBrief, .translating, .building].contains(phase) }
    var progress: Double { passages == 0 ? 0 : Double(passagesDone) / Double(passages) }

    // MARK: Saved jobs

    private var folder: URL { store.root.appending(path: "Translations") }

    private func url(for bookID: UUID, _ code: String) -> URL {
        folder.appending(path: "\(bookID.uuidString)-\(code).json")
    }

    func saved(for bookID: UUID, language code: String) -> TranslationJob? {
        guard let data = try? Data(contentsOf: url(for: bookID, code)) else { return nil }
        return try? JSONDecoder().decode(TranslationJob.self, from: data)
    }

    func discardSaved(for bookID: UUID, language code: String) {
        try? FileManager.default.removeItem(at: url(for: bookID, code))
    }

    private func save() {
        guard let job else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try? encoder.encode(job).write(to: url(for: job.bookID, job.languageCode), options: .atomic)
    }

    // MARK: Running

    /// Starts on a book, or picks up its saved translation into the same language.
    /// Once the translation has begun, the options that shape it stay as they were; whether the original is
    /// kept beside it only affects the finished book, so that can still change.
    func begin(book: Book, language: TranslationLanguage, options: TranslationOptions) {
        guard !isWorking else { return }
        guard let key = apiKey() else {
            phase = .failed(ClaudeClient.Failure.noKey.localizedDescription)
            return
        }
        var job = saved(for: book.id, language: language.code)
            ?? TranslationJob(bookID: book.id, languageCode: language.code, options: options)
        if job.approved {
            job.options.sideBySide = options.sideBySide
        } else {
            job.options = options
        }
        job.result = nil
        self.job = job
        bookTitle = book.title
        passages = 0
        passagesDone = 0
        save()

        let file = store.fileURL(for: book)
        work = Task {
            do {
                phase = .reading
                var source = try await Task.detached { try TranslationSource.load(file) }.value
                guard !source.segments.isEmpty else { throw ClaudeClient.Failure.server("This book has no text to translate.") }
                // How much of the book goes with each passage depends on its length in tokens, which
                // Anthropic counts for free. Without an answer, a guess on the high side.
                let model = self.job?.options.model ?? .opus
                if self.job?.density == nil {
                    let sample = source.sample
                    let counted = try? await ClaudeClient(key: key, model: model).countTokens(in: sample)
                    try Task.checkCancellation()
                    self.job?.density = counted.map { Double($0) / Double(max(1, (sample as NSString).length)) }
                        ?? TranslationSource.guessDensity(of: sample)
                    save()
                }
                source.fit(to: model, density: self.job?.density ?? 0.3)
                self.source = source
                characters = source.characters
                let translator = translator(for: book, key: key)
                if self.job?.brief == nil {
                    phase = .preparingBrief
                    activity.set("Preparing to translate “\(book.title)”…", detail: "Claude is reading the book")
                    let (brief, usage) = try await translator.prepareBrief()
                    if var job = self.job {
                        job.brief = brief
                        job.usage = job.usage + usage
                        self.job = job
                    }
                    save()
                    activity.clear()
                }
                if self.job?.approved == false, self.job?.options.checkBrief == false {
                    self.job?.approved = true
                    save()
                }
                if self.job?.approved == true {
                    try await translate(book: book, key: key)
                } else {
                    phase = .reviewingBrief
                }
            } catch {
                finish(with: error)
            }
        }
    }

    /// The reader has checked the brief: translate the book to it.
    func approve(book: Book) {
        guard phase == .reviewingBrief, let key = apiKey() else { return }
        job?.approved = true
        save()
        work = Task {
            do {
                try await translate(book: book, key: key)
            } catch {
                finish(with: error)
            }
        }
    }

    /// Stops after the passages under way are abandoned. What's done is kept, to carry on from later.
    func stop() {
        work?.cancel()
    }

    /// Forgets the finished, stopped or failed translation shown, so another can start.
    func dismiss() {
        guard !isWorking else { return }
        phase = .idle
        job = nil
        source = nil
    }

    private func translator(for book: Book, key: String) -> BookTranslator {
        let options = job?.options ?? TranslationOptions()
        return BookTranslator(client: ClaudeClient(key: key, model: options.model), source: source!, book: book,
                              language: job?.language ?? .turkish, effort: options.effort,
                              instructions: options.instructions)
    }

    private func finish(with error: Error) {
        save()
        activity.clear()
        if error is CancellationError || (error as? URLError)?.code == .cancelled {
            phase = .stopped
        } else {
            phase = .failed(error.localizedDescription)
        }
    }

    private struct Outcome: Sendable {
        var drafts: BookTranslator.Result
        var edits: BookTranslator.Result
        var ids: [String]
    }

    private func translate(book: Book, key: String) async throws {
        guard let source, let brief = job?.brief else { return }
        phase = .translating
        let chunks = source.chunks()
        let finished = (job?.done ?? []).union(job?.declined ?? [])
        let pending = chunks.filter { !$0.allSatisfy { finished.contains($0.id) } }
        passages = chunks.count
        passagesDone = chunks.count - pending.count
        showProgress()

        let translator = translator(for: book, key: key)
        let edit = job?.options.edit ?? true
        // Passages given the same stretch of the book share a cache, so they are taken together.
        var groups: [[[TranslationSegment]]] = []
        for chunk in pending {
            if let last = groups.last?.last, source.stretchIndex(of: last.first) == source.stretchIndex(of: chunk.first) {
                groups[groups.count - 1].append(chunk)
            } else {
                groups.append([chunk])
            }
        }
        for together in groups {
            // A request can only read what an earlier one has finished putting in the cache, so the first
            // request for each stretch goes alone; requests started together would each pay to write it.
            var rest = together[...]
            while let chunk = rest.first {
                let missing = chunk.filter { job?.drafts[$0.id] == nil && job?.declined.contains($0.id) != true }
                if !missing.isEmpty {
                    keep(try await translator.translate(missing, brief: brief, anchor: chunk.first))
                    break
                }
                rest.removeFirst()
                let outcome = try await Self.run(chunk, translator: translator, brief: brief, drafts: job?.drafts ?? [:],
                                                 declined: job?.declined ?? [], edit: edit)
                record(outcome)
                if outcome.edits.usage != TokenUsage() { break }
            }
            let drafts = job?.drafts ?? [:]
            let declined = job?.declined ?? []
            try await withThrowingTaskGroup(of: Outcome.self) { group in
                var queue = rest.makeIterator()
                func add(_ chunk: [TranslationSegment]) {
                    group.addTask { try await Self.run(chunk, translator: translator, brief: brief,
                                                       drafts: drafts, declined: declined, edit: edit) }
                }
                for _ in 0..<3 { if let next = queue.next() { add(next) } }
                while let outcome = try await group.next() {
                    record(outcome)
                    if let next = queue.next() { add(next) }
                }
            }
        }

        phase = .building
        activity.set("Making the translated book…", detail: book.title)
        guard let job else { return }
        let title = brief.title.trimmingCharacters(in: .whitespaces).isEmpty ? book.title : brief.title
        let sourceFile = store.fileURL(for: book)
        let folder = FileManager.default.temporaryDirectory.appending(path: "nightstand-translation-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appending(path: "\(BookBuilder.sanitize(title)).epub")
        let translations = source.resolved(job.translations)
        let language = job.language
        let sideBySide = job.options.sideBySide
        try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try BookTranslator.build(source: sourceFile, translations: translations, title: title,
                                     language: language, sideBySide: sideBySide, to: output)
        }.value
        let added = try await store.addTranslation(output, of: book, title: title, language: language)
        self.job?.result = added.id
        save()
        phase = .finished(added.id)
        let left = job.declined.count
        activity.flash("Translated “\(book.title)” into \(language.name)",
                       detail: String(format: "Cost about $%.2f", job.cost)
                           + (left > 0 ? " · \(left) passage\(left == 1 ? "" : "s") left in the original" : ""))
    }

    /// Translates one passage, then (unless the reader turned editing off) edits it.
    private nonisolated static func run(_ chunk: [TranslationSegment], translator: BookTranslator,
                                        brief: TranslationBrief, drafts saved: [String: String],
                                        declined: Set<String>, edit: Bool) async throws -> Outcome {
        let missing = chunk.filter { saved[$0.id] == nil && !declined.contains($0.id) }
        var first = BookTranslator.Result()
        if !missing.isEmpty { first = try await translator.translate(missing, brief: brief, anchor: chunk.first) }
        let drafts = saved.merging(first.translations) { _, new in new }
        let edits = edit ? try await translator.review(chunk, drafts: drafts, brief: brief, anchor: chunk.first)
            : BookTranslator.Result()
        return Outcome(drafts: first, edits: edits, ids: chunk.map(\.id))
    }

    /// Keeps a passage's first translation, before it has been edited.
    private func keep(_ drafts: BookTranslator.Result) {
        guard var job else { return }
        job.drafts.merge(drafts.translations) { _, new in new }
        job.declined.formUnion(drafts.declined)
        job.usage = job.usage + drafts.usage
        self.job = job
        save()
        showProgress()
    }

    private func record(_ outcome: Outcome) {
        guard var job else { return }
        job.drafts.merge(outcome.drafts.translations) { _, new in new }
        job.edits.merge(outcome.edits.translations) { _, new in new }
        job.declined.formUnion(outcome.drafts.declined)
        let declined = job.declined
        job.done.formUnion(outcome.ids.filter { !declined.contains($0) })
        job.usage = job.usage + outcome.drafts.usage + outcome.edits.usage
        self.job = job
        passagesDone += 1
        save()
        showProgress()
    }

    private func showProgress() {
        activity.set("Translating “\(bookTitle)”…",
                     detail: "Passage \(min(passagesDone + 1, passages)) of \(passages) · "
                         + String(format: "$%.2f so far", job?.cost ?? 0),
                     progress: progress)
    }
}

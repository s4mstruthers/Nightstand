import SwiftUI

/// Translating a book: choose the language, check the brief Claude drafts, then follow the progress.
struct TranslateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let bookID: UUID

    @AppStorage("translationLanguage") private var languageCode = TranslationLanguage.turkish.code
    @AppStorage("translationModel") private var modelID = ClaudeModel.opus.rawValue
    @AppStorage("translationSideBySide") private var sideBySide = false
    @State private var source: TranslationSource?
    @State private var unreadable = false
    @State private var hasKey = APIKeyStore.hasKey
    /// Bumped to re-read the saved translation after it is discarded.
    @State private var refresh = 0

    private var center: TranslationCenter { app.translations }
    private var book: Book? { app.store.book(bookID) }
    private var language: TranslationLanguage { TranslationLanguage.named(languageCode) ?? .turkish }
    private var model: ClaudeModel { ClaudeModel(rawValue: modelID) ?? .opus }
    /// True when the translation in the center is this book's.
    private var isThisBook: Bool { center.job?.bookID == bookID && center.phase != .idle }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Translate “\(book?.title ?? "")”")
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .lineLimit(2)
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack { buttons }
                .padding(14)
        }
        .frame(width: 620, height: 660)
        .task(id: bookID) {
            guard let book else { return }
            let file = app.store.fileURL(for: book)
            if let loaded = try? await Task.detached(operation: { try TranslationSource.load(file) }).value {
                source = loaded
            } else {
                unreadable = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            // Coming back from Settings with a key just added.
            hasKey = APIKeyStore.hasKey
        }
    }

    private var subtitle: String {
        if isThisBook, let job = center.job {
            return "Into \(job.language.name) with \(job.model.label). Your original stays as it is; the translation is added as a new book."
        }
        return "Claude reads the whole book, agrees names, terms and style with you, then translates and edits it passage by passage."
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if center.isWorking, !isThisBook {
            message("Another book is being translated",
                    "“\(center.bookTitle)” is being translated. One book is translated at a time; try this one when it's finished.",
                    symbol: "hourglass")
        } else if isThisBook {
            switch center.phase {
            case .reading, .preparingBrief:
                VStack(spacing: 14) {
                    ProgressView()
                    Text(center.phase == .reading ? "Reading the book…" : "Claude is reading the whole book…")
                        .font(.headline)
                    Text("It is drafting the title, the names and terms, the style, and how the characters address each other, for you to check before anything is translated. This takes a minute or two.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }
            case .reviewingBrief:
                if let job = center.job, job.brief != nil {
                    BriefEditor(brief: Binding {
                        center.job?.brief ?? job.brief!
                    } set: { center.job?.brief = $0 }, language: job.language)
                }
            case .translating, .building:
                progress
            case .finished(let id):
                VStack(spacing: 12) {
                    message("The translation is in your library",
                            "Find “\(app.store.book(id)?.title ?? "")” beside the original. "
                                + String(format: "It cost about $%.2f.", center.job?.cost ?? 0)
                                + declinedNote,
                            symbol: "checkmark.circle")
                }
            case .stopped:
                message("Translation stopped",
                        "\(Int((center.progress * 100).rounded()))% is done and kept. Continue whenever you like; "
                            + "it carries on from where it stopped.",
                        symbol: "pause.circle")
            case .failed(let problem):
                message("The translation stopped", problem + " What was done is kept.",
                        symbol: "exclamationmark.triangle")
            case .idle:
                setup
            }
        } else {
            setup
        }
    }

    private var declinedNote: String {
        let count = center.job?.declined.count ?? 0
        guard count > 0 else { return "" }
        return " Claude declined \(count) passage\(count == 1 ? "" : "s"), which \(count == 1 ? "is" : "are") left in the original."
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: center.progress)
            HStack {
                Text(center.phase == .building ? "Making the translated book…"
                     : "Passage \(min(center.passagesDone + 1, center.passages)) of \(center.passages)")
                Spacer()
                Text(String(format: "$%.2f so far", center.job?.cost ?? 0))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text("Each passage is translated, then edited against the original. You can close this window: the translation carries on, and progress shows at the bottom of the window. If you stop or quit, it carries on from the same place next time.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(30)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// A translation of this book into the chosen language that was started and not finished.
    private var saved: TranslationJob? {
        _ = refresh
        return center.saved(for: bookID, language: languageCode).flatMap { $0.result == nil ? $0 : nil }
    }

    private var setup: some View {
        Form {
            Section {
                Picker("Translate into", selection: $languageCode) {
                    ForEach(TranslationLanguage.all) { Text($0.name).tag($0.code) }
                }
                Picker("Quality", selection: $modelID) {
                    Text("Excellent: Claude Opus 5.5").tag(ClaudeModel.opus.rawValue)
                    Text("Best: Claude Fable 5.2, about twice the cost").tag(ClaudeModel.fable.rawValue)
                }
                .disabled(saved?.approved == true)
                Toggle("Keep the original after each paragraph", isOn: $sideBySide)
            } footer: {
                caption("Keeping the original puts each paragraph in the original language, in smaller grey type, after its translation: handy for learning the language.")
            }

            Section("Cost") {
                if let source {
                    let range = TranslationSource.estimate(characters: source.characters, model: saved?.model ?? model)
                    LabeledContent("Length", value: "About \((source.characters / 6).formatted()) words")
                    LabeledContent("Estimated cost") {
                        Text(String(format: "$%.0f to $%.0f", max(1, range.lowerBound), max(1, range.upperBound)))
                            .monospacedDigit()
                    }
                } else if unreadable {
                    Text("This book's text couldn't be read.")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Estimated cost") { ProgressView().controlSize(.small) }
                }
            }

            if let saved, let source {
                Section {
                    let done = Double(saved.done.count + saved.declined.count) / Double(max(1, source.segments.count))
                    Text("A translation into \(language.name) was started before: \(Int((done * 100).rounded()))% done, "
                         + String(format: "$%.2f spent. ", saved.cost)
                         + "It carries on from there\(saved.approved ? ", with the same quality setting" : "").")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Start Over Instead", role: .destructive) {
                        center.discardSaved(for: bookID, language: languageCode)
                        refresh += 1
                    }
                }
            }

            if !hasKey {
                Section {
                    Label("Add your Anthropic API key in Settings first.", systemImage: "key")
                    SettingsLink { Text("Open Settings…") }
                }
            }

            Section {
                caption("The book's text is sent to Anthropic to be translated. Your original isn't changed: the translation is added to your library as a new book, which you can send to your e-reader like any other.")
            }
        }
        .formStyle(.grouped)
    }

    private func message(_ title: String, _ text: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tint)
            Text(title).font(.headline)
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
        }
        .padding(30)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        switch isThisBook ? center.phase : .idle {
        case .reading, .preparingBrief:
            Button("Stop") { center.stop() }
            Spacer()
            Button("Close") { dismiss() }
        case .reviewingBrief:
            Button("Not Now") {
                // The brief is saved; next time starts from checking it.
                center.dismiss()
                dismiss()
            }
            Spacer()
            if let book {
                Button("Translate Book") { center.approve(book: book) }
                    .keyboardShortcut(.defaultAction)
            }
        case .translating, .building:
            Button("Stop") { center.stop() }
                .disabled(center.phase == .building)
            Spacer()
            Button("Close") { dismiss() }
                .keyboardShortcut(.defaultAction)
        case .finished(let id):
            Spacer()
            Button("Close") {
                center.dismiss()
                dismiss()
            }
            Button("Show Translation") {
                center.dismiss()
                dismiss()
                if let translated = app.store.book(id) { app.showInLibrary(translated) }
            }
            .keyboardShortcut(.defaultAction)
        case .stopped, .failed:
            Spacer()
            Button("Close") {
                center.dismiss()
                dismiss()
            }
            Button("Continue") { start() }
                .keyboardShortcut(.defaultAction)
        case .idle:
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(saved == nil ? "Prepare Translation" : "Continue") { start() }
                .keyboardShortcut(.defaultAction)
                .disabled(!hasKey || source == nil || (center.isWorking && !isThisBook))
        }
    }

    private func start() {
        guard let book else { return }
        let job = center.job?.bookID == bookID ? center.job : nil
        center.begin(book: book, language: job?.language ?? language, model: job?.model ?? model,
                     sideBySide: job?.sideBySide ?? sideBySide)
    }
}

/// The names, terms, style and forms of address the whole translation keeps to.
struct BriefEditor: View {
    @Binding var brief: TranslationBrief
    let language: TranslationLanguage

    var body: some View {
        Form {
            Section {
                Text("Check what Claude has drafted: every passage of the translation keeps to it. Change anything you like.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Title in \(language.name)") {
                TextField("Title", text: $brief.title, prompt: Text("Title"))
                    .labelsHidden()
            }
            Section("Style") {
                TextEditor(text: $brief.style)
                    .font(.body)
                    .frame(minHeight: 120)
            }
            Section {
                ForEach($brief.terms) { $term in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Original", text: $term.original, prompt: Text("Original"))
                                .labelsHidden()
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField(language.name, text: $term.translation, prompt: Text(language.name))
                                .labelsHidden()
                            remove { brief.terms.removeAll { $0.id == term.id } }
                        }
                        TextField("Note", text: $term.note, prompt: Text("Note"))
                            .labelsHidden()
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Add Name or Term", systemImage: "plus") {
                    brief.terms.append(.init(original: "", translation: "", note: ""))
                }
            } header: {
                Text("Names and Terms")
            }
            Section {
                ForEach($brief.address) { $entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            TextField("Between", text: $entry.between, prompt: Text("Between whom"))
                                .labelsHidden()
                            TextField("Form", text: $entry.form, prompt: Text("Form used"))
                                .labelsHidden()
                            remove { brief.address.removeAll { $0.id == entry.id } }
                        }
                        TextField("Note", text: $entry.note, prompt: Text("Note"))
                            .labelsHidden()
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Add Pair of Characters", systemImage: "plus") {
                    brief.address.append(.init(between: "", form: "", note: ""))
                }
            } header: {
                Text("How Characters Address Each Other")
            } footer: {
                Text("For languages with a familiar and a formal “you”, such as sen and siz in Turkish.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func remove(_ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .help("Remove")
    }
}

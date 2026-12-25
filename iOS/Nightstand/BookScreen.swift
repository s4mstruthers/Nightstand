import PhotosUI
import SwiftUI

/// Everything about one book: open it, rate it, write about it, and change its details.
struct BookScreen: View {
    @Environment(MobileModel.self) private var model
    let id: UUID

    var body: some View {
        if let book = model.store.book(id) {
            BookDetails(book: book)
        } else {
            ContentUnavailableView("This Book Is No Longer in Your Library", systemImage: "book.closed")
        }
    }
}

private struct BookDetails: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    let book: Book

    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var choosingCover = false
    @State private var pickedCover: PhotosPickerItem?
    @State private var summaryExpanded = false
    @State private var shareable: URL?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                personal
                thoughts
                about
            }
            .padding(18)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button(book.isFavourite ? "Remove from Favourites" : "Add to Favourites",
                   systemImage: book.isFavourite ? "heart.fill" : "heart") {
                model.store.modify([book.id]) { $0.favourite = $0.isFavourite ? nil : true }
            }
            .tint(book.isFavourite ? .pink : nil)
            Menu("More", systemImage: "ellipsis.circle") {
                Button("Edit Details", systemImage: "pencil") { editing = true }
                Button("Change Cover", systemImage: "photo") { choosingCover = true }
                if book.customCover, book.format.isEPUBBased {
                    Button("Restore Original Cover", systemImage: "arrow.uturn.backward") {
                        model.store.restoreCover(for: book.id)
                    }
                }
                Button("Fill In Missing Details", systemImage: "globe") { model.fillInDetails(for: book.id) }
                    .disabled(model.lookingUp.contains(book.id))
                Divider()
                Button("Delete Book", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
        .sheet(isPresented: $editing) { EditBookSheet(book: book) }
        .photosPicker(isPresented: $choosingCover, selection: $pickedCover, matching: .images)
        .onChange(of: pickedCover) { _, item in
            guard let item else { return }
            pickedCover = nil
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { model.store.setCover(data, for: book.id) }
            }
        }
        .confirmationDialog("Delete “\(book.title)”?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Book", role: .destructive) {
                dismiss()
                model.store.delete([book.id])
            }
        } message: {
            Text("Its file, ratings and notes are deleted from this device. This can't be undone.")
        }
        .task(id: [book.title, book.authorText, book.fileName, "\(book.hasFile)"]) {
            let file = model.store.fileURL(for: book), book = book
            shareable = book.hasFile ? await Task.detached { MobileModel.shareableCopy(of: book, at: file) }.value : nil
        }
    }

    // MARK: Header

    private var header: some View {
        // The cover sits beside the title where there's room, and above it on an iPhone.
        let wide = sizeClass == .regular
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 26)) : AnyLayout(VStackLayout(spacing: 18))
        return layout {
            CoverView(book: book, maxPixel: 900, cornerRadius: 7)
                .frame(width: wide ? 190 : 170)
                .shadow(color: .black.opacity(0.28), radius: 14, y: 8)
            VStack(alignment: wide ? .leading : .center, spacing: 8) {
                Text(book.title).font(.system(.title, design: .serif, weight: .semibold))
                Text(book.authorText).font(.title3).foregroundStyle(.secondary)
                if let series = book.series, !series.isEmpty {
                    Button(book.seriesText) { model.show(.series(series)) }
                }
                StarRating(rating: Binding { book.rating } set: { stars in
                    model.store.modify([book.id]) { $0.rating = stars }
                }, size: 28)
                .padding(.vertical, 4)
                if let goodreads = book.goodreadsText {
                    Link(destination: GoodreadsLookup.link(id: book.goodreadsID, title: book.title, authors: book.authors)) {
                        Label("Goodreads \(goodreads)", systemImage: "person.3.fill").font(.footnote)
                    }
                    .foregroundStyle(.secondary)
                }
                openButtons.padding(.top, 6)
            }
            .multilineTextAlignment(wide ? .leading : .center)
            .frame(maxWidth: .infinity, alignment: wide ? .leading : .center)
        }
    }

    @ViewBuilder
    private var openButtons: some View {
        if book.hasFile {
            HStack(spacing: 10) {
                if MobileModel.canRead(book) {
                    Button(book.reader?.place == nil ? "Read" : "Continue Reading", systemImage: "book") { model.read(book) }
                        .buttonStyle(.borderedProminent)
                }
                if let shareable {
                    ShareLink(item: shareable) {
                        // Named in full only when it's the one way to open the book.
                        if MobileModel.canRead(book) { Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) } else {
                            Label("Open in Another App", systemImage: "square.and.arrow.up")
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
        } else {
            Text("You've read this without a file. Add its file and it joins this book.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Reading

    private var personal: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Status", selection: Binding { book.status } set: { status in
                withAnimation(.snappy) { model.store.setStatus(status, for: [book.id]) }
            }) {
                ForEach(ReadingStatus.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if book.status == .finished {
                DatePicker("Finished", selection: Binding { book.dateFinished ?? Date() } set: { date in
                    model.store.modify([book.id]) { $0.dateFinished = date }
                }, in: ...Date(), displayedComponents: .date)
            } else if let progress = book.progress {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: min(1, max(0, progress)))
                    Text(["\(Int(progress * 100))% read", book.readingTimeText].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var thoughts: some View {
        section("Your Thoughts") {
            VStack(spacing: 8) {
                ThoughtField(label: "What I liked", symbol: "hand.thumbsup", text: optional(\.liked))
                ThoughtField(label: "What I didn't", symbol: "hand.thumbsdown", text: optional(\.disliked))
                ThoughtField(label: "Notes, quotes, who recommended it…", symbol: "note.text",
                             text: Binding { book.notes } set: { text in
                                 model.store.modify([book.id]) { $0.notes = text }
                             })
            }
        }
    }

    private func optional(_ field: WritableKeyPath<Book, String?>) -> Binding<String> {
        Binding { book[keyPath: field] ?? "" } set: { text in
            model.store.modify([book.id]) { $0[keyPath: field] = text.isEmpty ? nil : text }
        }
    }

    // MARK: About

    @ViewBuilder
    private var about: some View {
        if let summary = book.summary, !summary.isEmpty {
            section("Description") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(summary).foregroundStyle(.secondary).lineLimit(summaryExpanded ? nil : 6)
                    if summary.count > 280 {
                        Button(summaryExpanded ? "Less" : "More") { withAnimation(.snappy) { summaryExpanded.toggle() } }
                    }
                }
            }
        }
        if let highlights = book.highlights, !highlights.isEmpty {
            section("Highlights") {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(highlights) { highlight in
                        VStack(alignment: .leading, spacing: 4) {
                            if let text = highlight.text {
                                Text(text).font(.system(.body, design: .serif)).italic()
                                    .padding(.leading, 12)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(highlight.highlightColor.swatch).frame(width: 3)
                                    }
                                if highlight.isFromReader, MobileModel.canRead(book) {
                                    Button("Show in Book") { model.read(book, at: highlight) }
                                        .font(.footnote)
                                        .padding(.leading, 12)
                                }
                            }
                            if let note = highlight.note {
                                Label(note, systemImage: "text.bubble").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
        if !book.tags.isEmpty {
            section("Tags") {
                FlowLayout(spacing: 8) {
                    ForEach(book.tags, id: \.self) { tag in
                        Button { model.show(.tag(tag)) } label: { Chip(text: tag) }.buttonStyle(.plain)
                    }
                }
            }
        }
        section("Details") {
            VStack(spacing: 8) {
                detail("Format", book.hasFile ? "\(book.format.label), \(ByteCountFormatter.string(fromByteCount: book.fileSize, countStyle: .file))"
                       : "No file")
                detail("Added", book.dateAdded.formatted(date: .abbreviated, time: .omitted))
                detail("Publisher", book.publisher)
                detail("Published", book.published)
                detail("Language", book.language)
                detail("ISBN", book.isbn)
            }
            .font(.callout)
        }
    }

    @ViewBuilder
    private func detail(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(label) { Text(value).textSelection(.enabled) }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeading(title)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A labelled field that grows with what's written in it.
private struct ThoughtField: View {
    let label: String
    let symbol: String
    @Binding var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(text.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                .frame(width: 20)
                .accessibilityHidden(true)
            TextField(label, text: $text, axis: .vertical).lineLimit(1...20)
        }
        .card(padding: 12)
    }
}

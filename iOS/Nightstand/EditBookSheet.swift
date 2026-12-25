import SwiftUI

/// Changes a book's details.
struct EditBookSheet: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// The book as it was when the sheet opened.
    private let original: Book
    @State private var draft: Book
    @State private var authors: String
    @State private var tags: String
    @State private var seriesIndex: String

    init(book: Book) {
        original = book
        _draft = State(initialValue: book)
        _authors = State(initialValue: book.authors.joined(separator: ", "))
        _tags = State(initialValue: book.tags.joined(separator: ", "))
        _seriesIndex = State(initialValue: book.seriesIndex.map(Book.formatIndex) ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field("Title", $draft.title)
                    field("Authors", $authors, prompt: "Separate with commas")
                }
                Section {
                    field("Series", optional(\.series))
                    field("Number", $seriesIndex, prompt: "Place in the series").keyboardType(.decimalPad)
                    field("Tags", $tags, prompt: "Separate with commas")
                }
                Section {
                    field("Publisher", optional(\.publisher))
                    field("Published", optional(\.published), prompt: "YYYY-MM-DD")
                    field("Language", optional(\.language))
                    field("ISBN", optional(\.isbn))
                }
                Section("Description") {
                    TextField("Description", text: optional(\.summary), axis: .vertical).lineLimit(4...16)
                }
            }
            .navigationTitle("Edit Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, prompt: String? = nil) -> some View {
        LabeledContent(label) {
            TextField(label, text: text, prompt: prompt.map { Text($0) }, axis: .vertical)
                .multilineTextAlignment(.trailing)
        }
    }

    private func optional(_ field: WritableKeyPath<Book, String?>) -> Binding<String> {
        Binding { draft[keyPath: field] ?? "" } set: { value in
            draft[keyPath: field] = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
        }
    }

    private func save() {
        func list(_ text: String) -> [String] {
            text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        var edited = draft
        edited.title = edited.title.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.authors = list(authors)
        edited.tags = list(tags)
        edited.series = edited.series?.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.seriesIndex = Double(seriesIndex.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        // Only what was changed here goes onto the book as it is now, so anything found online or changed
        // elsewhere while the sheet was open is kept.
        model.store.modify([original.id]) { book in
            func apply<Value: Equatable>(_ field: WritableKeyPath<Book, Value>) {
                if edited[keyPath: field] != original[keyPath: field] { book[keyPath: field] = edited[keyPath: field] }
            }
            apply(\.title)
            apply(\.authors)
            apply(\.tags)
            apply(\.series)
            apply(\.seriesIndex)
            apply(\.publisher)
            apply(\.published)
            apply(\.language)
            apply(\.isbn)
            apply(\.summary)
        }
        dismiss()
    }
}

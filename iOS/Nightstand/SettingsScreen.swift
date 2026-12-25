import SwiftUI

/// Bringing books and ratings in, and what's stored where.
struct SettingsScreen: View {
    @Environment(MobileModel.self) private var model

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }

    var body: some View {
        let books = model.store.books
        Form {
            Section {
                Button("Library or Folder…", systemImage: "folder") { model.importing = .folder }
                Button("Ratings from Goodreads…", systemImage: "star") { model.importing = .goodreads }
            } header: {
                Text("Import")
            } footer: {
                Text("Choose a Nightstand library, a Calibre library, or any folder of books. For your Mac's library, put a copy of its “Nightstand Library” folder in iCloud Drive first. Books are copied, so changes made here don't go back to the Mac.")
            }
            Section {
                LabeledContent("Books", value: books.count.formatted())
                LabeledContent("Size", value: ByteCountFormatter.string(
                    fromByteCount: books.reduce(0) { $0 + ($1.hasFile ? $1.fileSize : 0) }, countStyle: .file))
            } header: {
                Text("Library")
            } footer: {
                Text("Your books are in the Files app, in this device's Nightstand folder, and are included in its backups. Deleting Nightstand deletes them.")
            }
            Section("About") {
                LabeledContent("Version", value: version)
                Link("Nightstand on GitHub", destination: URL(string: "https://github.com/s4mstruthers/Nightstand")!)
            }
        }
        .navigationTitle("Settings")
    }
}

import SwiftUI

/// Your wishlist, popular books, and a search for any book.
struct DiscoverScreen: View {
    @Environment(MobileModel.self) private var model
    @State private var query = ""
    /// The words the results are for; empty when showing the wishlist and charts.
    @State private var searched = ""
    @State private var results: [MetadataLookup.Candidate] = []
    @State private var searching = false
    @State private var unreachable = false
    @State private var chart = PopularBooks.charts[0]
    @State private var popular: [MetadataLookup.Candidate]?

    var body: some View {
        List {
            if searching {
                HStack { Spacer(); ProgressView("Searching…"); Spacer() }.listRowSeparator(.hidden)
            } else if !searched.isEmpty {
                searchResults
            } else {
                saved
                charts
            }
        }
        .listStyle(.plain)
        .navigationTitle("Discover")
        .searchable(text: $query, prompt: "Find a book online")
        .onSubmit(of: .search) { search() }
        .onChange(of: query) { if query.isEmpty { searched = "" } }
        .task(id: chart) {
            popular = nil
            let found = await PopularBooks.load(chart) ?? []
            if !Task.isCancelled { popular = found }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        if results.isEmpty {
            if unreachable {
                ContentUnavailableView("Couldn't Reach the Catalogues", systemImage: "wifi.slash",
                                       description: Text("Check your internet connection and try again."))
            } else {
                ContentUnavailableView.search(text: searched)
            }
        } else {
            Section {
                ForEach(results) { CandidateRow(candidate: $0) }
            } footer: {
                Text("From Goodreads, Apple Books and Open Library. Only the words you typed are sent.")
            }
        }
    }

    @ViewBuilder
    private var saved: some View {
        if !model.suggestions.isEmpty {
            Section("Suggested by Your Assistant") {
                ForEach(model.suggestions) { WishRow(wish: $0) }
            }
        }
        Section("Your Wishlist") {
            if model.wishlist.isEmpty {
                Text("Books you want to read go here. Search for one, or save one from the lists below.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.wishlist) { WishRow(wish: $0) }
        }
    }

    private var charts: some View {
        Section {
            if let popular {
                if popular.isEmpty {
                    Text("This list couldn't be loaded. Check your internet connection.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(popular) { CandidateRow(candidate: $0) }
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        } header: {
            HStack {
                Text("Popular Now")
                Spacer()
                Picker("List", selection: $chart) {
                    ForEach(PopularBooks.charts) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                .textCase(nil)
            }
        }
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !searching else { return }
        searching = true
        Task {
            let found = await MetadataLookup.browse(text)
            results = found.candidates
            unreachable = found.candidates.isEmpty && found.unavailable.count >= 2
            searched = text
            searching = false
        }
    }
}

/// A book found online, with a button to put it on the wishlist.
private struct CandidateRow: View {
    @Environment(MobileModel.self) private var model
    let candidate: MetadataLookup.Candidate
    @State private var expanded = false

    private var byline: String {
        var parts: [String] = []
        if !candidate.authors.isEmpty { parts.append(candidate.authors.joined(separator: ", ")) }
        if let series = candidate.series {
            if let index = candidate.seriesIndex {
                parts.append("\(series) #\(Book.formatIndex(index))")
            } else {
                parts.append(series)
            }
        }
        if let published = candidate.published { parts.append(String(published.prefix(4))) }
        if let rating = candidate.rating { parts.append(String(format: "Goodreads %.2f", rating)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        OnlineRow(cover: candidate.coverURL, title: candidate.title, authors: candidate.authors, byline: byline,
                  text: candidate.summary, expanded: $expanded) {
            if let owned = model.ownedBook(title: candidate.title, authors: candidate.authors) {
                Button("In Your Library", systemImage: "checkmark.circle.fill") { model.showInLibrary(owned) }
                    .tint(.green)
            } else if model.isWished(title: candidate.title) {
                Image(systemName: "bookmark.fill").foregroundStyle(.tint).accessibilityLabel("On your wishlist")
            } else {
                Button("Add to Wishlist", systemImage: "bookmark") { model.wish(for: candidate) }
            }
        }
    }
}

/// A book on the wishlist, or suggested for it.
private struct WishRow: View {
    @Environment(MobileModel.self) private var model
    let wish: Recommendation
    @State private var expanded = false

    var body: some View {
        OnlineRow(cover: wish.coverURL, title: wish.title, authors: wish.authors, byline: wish.authorText,
                  text: wish.reason.isEmpty ? wish.summary : wish.reason, expanded: $expanded) {
            if wish.state == .new {
                Button("Add to Wishlist", systemImage: "bookmark") { model.set(.saved, for: wish.id) }
            }
        }
        .swipeActions {
            Button(wish.state == .new ? "Not for Me" : "Remove", systemImage: "trash", role: .destructive) {
                model.set(.dismissed, for: wish.id)
            }
        }
        .contextMenu {
            Link(destination: GoodreadsLookup.link(id: wish.goodreadsID, title: wish.title, authors: wish.authors)) {
                Label("Open on Goodreads", systemImage: "arrow.up.right.square")
            }
            Button("Remove", systemImage: "trash", role: .destructive) { model.set(.dismissed, for: wish.id) }
        }
    }
}

/// The layout both kinds of row share.
private struct OnlineRow<Action: View>: View {
    let cover: URL?
    let title: String
    let authors: [String]
    let byline: String
    let text: String?
    @Binding var expanded: Bool
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            AsyncImage(url: cover) { phase in
                if let image = phase.image {
                    Color.clear.overlay { image.resizable().scaledToFill() }
                } else {
                    PlaceholderCover(book: placeholder)
                }
            }
            .frame(width: 56, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(.headline, design: .serif)).lineLimit(3)
                if !byline.isEmpty { Text(byline).font(.footnote).foregroundStyle(.secondary) }
                if let text, !text.isEmpty {
                    Text(text).font(.footnote).lineLimit(expanded ? nil : 3)
                        .onTapGesture { withAnimation(.snappy) { expanded.toggle() } }
                }
            }
            Spacer(minLength: 0)
            action.labelStyle(.iconOnly).buttonStyle(.borderless).font(.title3)
        }
        .padding(.vertical, 4)
    }

    private var placeholder: Book {
        var book = Book(title: title, format: .epub)
        book.authors = authors
        return book
    }
}

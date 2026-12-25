import SwiftUI

/// The books, as a grid of covers.
struct LibraryScreen: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var model = model
        let books = model.visibleBooks
        Group {
            if model.store.books.isEmpty {
                EmptyLibrary()
            } else if books.isEmpty {
                if model.search.isEmpty {
                    ContentUnavailableView("No Books Here", systemImage: "book.closed",
                                           description: Text("Nothing in your library is in “\(model.filterTitle)” yet."))
                } else {
                    ContentUnavailableView.search(text: model.search)
                }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .compact ? 100 : 136), spacing: 16,
                                                 alignment: .top)], spacing: 20) {
                        ForEach(books) { BookCell(book: $0) }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }
            }
        }
        .navigationTitle(model.filterTitle)
        .searchable(text: $model.search, prompt: "Title, author, series or tag")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { LibraryMenu() }
            ToolbarItem(placement: .topBarTrailing) { AddMenu() }
        }
    }
}

/// Which books to show and in what order. On iPad the sidebar has the filters too.
private struct LibraryMenu: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Menu {
            Picker("Show", selection: $model.filter) {
                Label("All Books", systemImage: "books.vertical").tag(LibraryFilter.all)
                ForEach(ReadingStatus.allCases) {
                    Label($0.label, systemImage: $0.symbol).tag(LibraryFilter.status($0))
                }
                Label("Favourites", systemImage: "heart").tag(LibraryFilter.favourites)
                ForEach(model.store.companion.shelves) {
                    Label($0.name, systemImage: "square.stack").tag(LibraryFilter.shelf($0.id))
                }
            }
            let series = SeriesList.entries(in: model.store.books, order: .name)
            if !series.isEmpty {
                Menu("Series", systemImage: "text.book.closed") {
                    Picker("Series", selection: $model.filter) {
                        ForEach(series) { Text($0.name).tag(LibraryFilter.series($0.name)) }
                    }
                }
            }
            Menu("Sort By", systemImage: "arrow.up.arrow.down") {
                Picker("Sort By", selection: $model.sort) {
                    ForEach(BookSort.allCases) { Text($0.label).tag($0) }
                }
            }
        } label: {
            Label("Filter and Sort", systemImage: model.filter == .all ? "line.3.horizontal.decrease.circle"
                  : "line.3.horizontal.decrease.circle.fill")
        }
    }
}

/// A cover with its title, opening the book's details.
struct BookCell: View {
    let book: Book

    var body: some View {
        NavigationLink(value: book.id) {
            VStack(alignment: .leading, spacing: 6) {
                CoverView(book: book, maxPixel: 420)
                    .overlay(alignment: .bottom) {
                        if book.status == .reading, let progress = book.progress { CoverProgressBar(progress: progress) }
                    }
                    .overlay(alignment: .topTrailing) {
                        if book.status == .finished {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .green)
                                .padding(5)
                                .accessibilityLabel("Finished")
                        }
                    }
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 3)
                Text(book.title).font(.caption.weight(.medium)).lineLimit(2)
                Text(book.authorText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .contextMenu { BookActions(book: book) }
    }
}

/// Quick actions for a book, on a long press.
struct BookActions: View {
    @Environment(MobileModel.self) private var model
    let book: Book

    var body: some View {
        if MobileModel.canRead(book) {
            Button("Read", systemImage: "book") { model.read(book) }
        }
        Picker("Status", selection: Binding { book.status } set: { model.store.setStatus($0, for: [book.id]) }) {
            ForEach(ReadingStatus.allCases) { Label($0.label, systemImage: $0.symbol).tag($0) }
        }
        Button(book.isFavourite ? "Remove from Favourites" : "Add to Favourites",
               systemImage: book.isFavourite ? "heart.slash" : "heart") {
            model.store.modify([book.id]) { $0.favourite = $0.isFavourite ? nil : true }
        }
        if let series = book.series, !series.isEmpty {
            Button("Show Series", systemImage: "text.book.closed") { model.show(.series(series)) }
        }
    }
}

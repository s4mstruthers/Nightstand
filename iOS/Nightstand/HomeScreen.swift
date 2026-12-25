import SwiftUI

/// What you're reading, how the year is going, and what to read next.
struct HomeScreen: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        let books = model.store.books
        Group {
            if books.isEmpty {
                EmptyLibrary()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 30) { content(books) }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .frame(maxWidth: Design.pageWidth, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .navigationTitle("Home")
        .toolbar { AddMenu() }
    }

    @ViewBuilder
    private func content(_ books: [Book]) -> some View {
        let reading = books.filter { $0.status == .reading }
            .sorted { ($0.lastRead ?? $0.dateStarted ?? .distantPast) > ($1.lastRead ?? $1.dateStarted ?? .distantPast) }
        let next = Insights.nextInSeries(books)
        let unrated = books.filter { model.store.companion.needs(.unrated, $0) }
            .sorted { ($0.dateFinished ?? .distantPast) > ($1.dateFinished ?? .distantPast) }

        if !reading.isEmpty {
            section("Continue Reading") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 290), spacing: 12)], spacing: 12) {
                    ForEach(reading.prefix(6)) { ReadingRow(book: $0) }
                }
            }
        }

        section("Your Reading") { ReadingStats(stats: Insights.stats(books)) }

        if !unrated.isEmpty {
            section("How Was It?") {
                VStack(spacing: 10) {
                    ForEach(unrated.prefix(3)) { RateRow(book: $0) }
                }
            }
        }
        if !next.isEmpty { section("Next in Your Series") { shelf(next) } }
        section("Recently Added") { shelf(Array(books.sorted { $0.dateAdded > $1.dateAdded }.prefix(12))) }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading(title)
            content()
        }
    }

    private func shelf(_ books: [Book]) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(books) { BookCell(book: $0).frame(width: 108) }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.never)
        .scrollClipDisabled()
    }
}

/// Two by two where four side by side would be cramped.
private struct ReadingStats: View {
    let stats: Insights.Stats

    var body: some View {
        let time = stats.secondsRead >= 3600 ? "\(stats.secondsRead / 3600) h" : "\(stats.secondsRead / 60) min"
        let first = [("\(stats.finishedThisYear)", "finished this year"), (time, "spent reading")]
        let second = [(stats.averageRating.map { String(format: "%.1f", $0) } ?? "–", "average rating"),
                      ("\(stats.toRead)", "to read")]
        ViewThatFits(in: .horizontal) {
            StatStrip(stats: (first + second).map { (value: $0.0, label: $0.1) }).frame(minWidth: 560)
            VStack(spacing: 10) {
                StatStrip(stats: first.map { (value: $0.0, label: $0.1) })
                StatStrip(stats: second.map { (value: $0.0, label: $0.1) })
            }
        }
    }
}

/// A book in progress: cover, title and how far along. Tapping it carries on reading.
private struct ReadingRow: View {
    @Environment(MobileModel.self) private var model
    let book: Book

    var body: some View {
        let progress = book.progress ?? 0
        Button {
            if MobileModel.canRead(book) { model.read(book) } else { model.path.append(book.id) }
        } label: {
            HStack(spacing: 14) {
                CoverView(book: book, maxPixel: 300, cornerRadius: 4)
                    .frame(width: 58)
                    .shadow(color: .black.opacity(0.2), radius: 5, y: 3)
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title).font(.system(.headline, design: .serif)).lineLimit(2)
                    Text(book.authorText).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    if let last = book.lastRead {
                        Text("Last read \(last.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if progress > 0 {
                    ZStack {
                        ProgressRing(progress: progress)
                        Text("\(Int(progress * 100))%").font(.system(.caption2, design: .rounded, weight: .semibold))
                    }
                    .frame(width: 44, height: 44)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .card(padding: 14)
        .contextMenu {
            Button("Show Details", systemImage: "info.circle") { model.path.append(book.id) }
            BookActions(book: book)
        }
    }
}

/// A finished book waiting for a rating, rated right here.
private struct RateRow: View {
    @Environment(MobileModel.self) private var model
    let book: Book

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: book.id) {
                HStack(spacing: 12) {
                    CoverView(book: book, maxPixel: 160, cornerRadius: 3).frame(width: 36)
                    Text(book.title).font(.callout.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            StarRating(rating: Binding { book.rating } set: { stars in
                withAnimation(.snappy) { model.store.modify([book.id]) { $0.rating = stars } }
            }, size: 22)
        }
        .card(padding: 12)
    }
}

/// The first thing a new reader sees.
struct EmptyLibrary: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("Your Library Is Empty", systemImage: "books.vertical")
        } description: {
            Text("Add EPUB, PDF and other e-books from Files. To bring over your Mac's library, put its “Nightstand Library” folder in iCloud Drive and choose it here.")
        } actions: {
            Button("Add Books…") { model.importing = .books }.buttonStyle(.borderedProminent)
            Button("Bring Over a Library…") { model.importing = .folder }
        }
    }
}

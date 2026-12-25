import PDFKit
import SwiftUI
import WebKit

/// The window a book is read in: opens the book, or says why it can't.
struct ReaderWindow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    let bookID: UUID?
    @State private var model: ReaderModel?
    @State private var failure: String?

    var body: some View {
        Group {
            if let model {
                ReaderView(model: model)
            } else if let failure {
                ContentUnavailableView {
                    Label("Can't Open This Book Here", systemImage: "book.closed")
                } description: {
                    Text(failure)
                } actions: {
                    if let book = bookID.flatMap(app.store.book), book.hasFile {
                        Button("Open in Another App") { app.openOutside(book) }
                    }
                }
            } else {
                ProgressView("Opening…").controlSize(.large)
            }
        }
        .frame(minWidth: 520, idealWidth: 940, maxWidth: .infinity, minHeight: 420, idealHeight: 860, maxHeight: .infinity)
        .navigationTitle(bookID.flatMap(app.store.book)?.title ?? "Reader")
        .task(id: bookID) { await open() }
        .onDisappear {
            model?.close()
            if let bookID { app.openReaders[bookID] = nil }
        }
        .onChange(of: bookID.flatMap { app.readerJumps[$0] }) { followJump() }
    }

    private func open() async {
        guard model == nil else { return }
        guard let bookID, let book = app.store.book(bookID), book.hasFile else {
            failure = "This book isn't in your library any more, or has no file."
            return
        }
        let url = app.store.fileURL(for: book)
        do {
            let opened = try await Task.detached(priority: .userInitiated) { try ReaderFile.open(book, at: url) }.value
            guard !Task.isCancelled else { return }
            let new: ReaderModel
            switch opened {
            case .publication(let publication):
                let web = WebReaderModel(book: book, publication: publication, store: app.store,
                                         settings: ReaderPreferences.shared.settings, systemDark: colorScheme == .dark)
                web.openOutside = { NSWorkspace.shared.open($0) }
                new = web
            case .pdf(let url):
                new = try PDFReaderModel(book: book, url: url, store: app.store)
            }
            app.openReaders[bookID] = new
            model = new
            followJump()
        } catch {
            failure = error.localizedDescription
        }
    }

    /// Goes to a highlight chosen somewhere else in the app.
    private func followJump() {
        guard let bookID, let model, let highlight = app.readerJumps[bookID] else { return }
        app.readerJumps[bookID] = nil
        model.jump(to: highlight)
    }
}

/// An open book: its pages with the controls around them.
struct ReaderView: View {
    @Environment(\.colorScheme) private var systemScheme
    let model: ReaderModel
    @State private var preferences = ReaderPreferences.shared
    @AppStorage("readerSidebar") private var showSidebar = false
    @State private var tab = ReaderSidebar.Tab.contents
    @State private var showAppearance = false
    /// Where the slider is being dragged to, before the reader lets go.
    @State private var dragging: Double?
    /// What the system itself is set to, which the window's own theme would otherwise hide.
    @State private var systemDark = NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua

    private var colors: ReaderSettings.Colors { preferences.settings.theme.colors(systemDark: systemDark) }

    var body: some View {
        HStack(spacing: 0) {
            if showSidebar {
                ReaderSidebar(model: model, tab: $tab)
                    .frame(width: 280)
                    .background(.background.secondary)
                    .transition(.move(edge: .leading))
                Divider()
            }
            VStack(spacing: 0) {
                pages
                bottomBar
            }
        }
        .background(Color(nsColor: NSColor(hex: colors.background)))
        .preferredColorScheme(preferences.settings.theme == .automatic ? nil : (colors.isDark ? .dark : .light))
        .navigationSubtitle(model.chapterTitle ?? "")
        .toolbar { toolbar }
        .background { shortcuts }
        .onAppear { applySettings() }
        .onChange(of: preferences.settings) { applySettings() }
        .onChange(of: systemScheme) { _, scheme in
            if preferences.settings.theme == .automatic { systemDark = scheme == .dark }
            applySettings()
        }
        .onChange(of: systemDark) { applySettings() }
    }

    private func applySettings() {
        (model as? WebReaderModel)?.apply(preferences.settings, systemDark: systemDark)
        (model as? PDFReaderModel)?.apply(preferences.settings, systemDark: systemDark)
    }

    // MARK: Pages

    private var pages: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if let web = model as? WebReaderModel {
                    HostedView(view: web.webView)
                } else if let pdf = model as? PDFReaderModel {
                    HostedView(view: pdf.view)
                }
                if let selection = model.selection {
                    HighlightBar(model: model, mode: .selection(selection.text))
                        .modifier(Beside(rect: selection.rect, within: proxy.size))
                } else if let tapped = model.tapped, model.highlight(tapped.id) != nil {
                    HighlightBar(model: model, mode: .existing(tapped.id, editing: tapped.editing))
                        .id(tapped.id)
                        .modifier(Beside(rect: tapped.rect, within: proxy.size))
                }
            }
        }
        .overlay(alignment: .bottom) { notices.padding(.bottom, 14) }
        .overlay {
            if let problem = model.problem {
                ContentUnavailableView("Something Went Wrong", systemImage: "exclamationmark.triangle", description: Text(problem))
                    .background(.background)
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if model.reachedEnd, let book = model.book {
            Notice {
                if book.status == .finished {
                    Text("Finished").fontWeight(.medium)
                    StarRating(rating: Binding { model.book?.rating ?? 0 } set: { stars in
                        model.store.modify([model.bookID]) { $0.rating = stars }
                    }, size: 17)
                } else {
                    Text("You've reached the end.")
                    Button("Mark as Finished") { withAnimation(.snappy) { model.finish() } }
                        .buttonStyle(.borderedProminent)
                }
            } dismiss: { model.reachedEnd = false }
        } else if let elsewhere = model.elsewhere {
            Notice {
                Text("Your e-reader is at \(Int(elsewhere * 100))%.")
                Button("Go There") {
                    model.jump(to: model.place(at: elsewhere))
                    model.elsewhere = nil
                }
                .buttonStyle(.borderedProminent)
            } dismiss: { model.elsewhere = nil }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button("Previous Page", systemImage: "chevron.left") { model.turn(-1) }
                .help("Previous page")
            Text(model.pageText)
                .lineLimit(1)
                .frame(minWidth: 150, alignment: .leading)
            Slider(value: Binding { dragging ?? model.progress } set: { dragging = $0 }, in: 0...1) { editing in
                if !editing, let to = dragging {
                    model.jump(to: model.place(at: to))
                    dragging = nil
                }
            }
            .controlSize(.mini)
            .help("Drag to move through the book")
            .accessibilityLabel("Place in the book")
            Text("\(Int(((dragging ?? model.progress) * 100).rounded(.down)))%")
                .frame(width: 38, alignment: .trailing)
            Button("Next Page", systemImage: "chevron.right") { model.turn(1) }
                .help("Next page")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.caption.monospacedDigit())
        .foregroundStyle(Color(nsColor: NSColor(hex: colors.foreground)).opacity(0.65))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Contents", systemImage: "sidebar.leading") {
                withAnimation(.snappy(duration: 0.22)) { showSidebar.toggle() }
            }
            .help("Show or hide contents, bookmarks, highlights and search")
            if model.canGoBack {
                Button("Back", systemImage: "arrow.uturn.backward") { model.goBack() }
                    .help("Go back to where you were (⌘[)")
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Search", systemImage: "magnifyingglass") { openSearch() }
                .help("Search in this book (⌘F)")
            Button("Appearance", systemImage: "textformat.size") { showAppearance.toggle() }
                .help("Theme, text size, font and layout")
                .popover(isPresented: $showAppearance, arrowEdge: .bottom) {
                    AppearancePopover(model: model, preferences: preferences)
                }
            Button(model.bookmarkHere == nil ? "Add Bookmark" : "Remove Bookmark",
                   systemImage: model.bookmarkHere == nil ? "bookmark" : "bookmark.fill") { model.toggleBookmark() }
                .help(model.bookmarkHere == nil ? "Bookmark this page (⌘D)" : "Remove this page's bookmark (⌘D)")
        }
    }

    private func openSearch() {
        tab = .search
        withAnimation(.snappy(duration: 0.22)) { showSidebar = true }
    }

    /// Keyboard shortcuts, on buttons of their own so they work whether or not the toolbar has room for its.
    private var shortcuts: some View {
        Group {
            Button("Search") { openSearch() }.keyboardShortcut("f")
            Button("Bookmark") { model.toggleBookmark() }.keyboardShortcut("d")
            Button("Back") { model.goBack() }.keyboardShortcut("[").disabled(!model.canGoBack)
            Button("Highlight") { model.highlightSelection(.yellow) }
                .keyboardShortcut("h", modifiers: [.command, .shift]).disabled(model.selection == nil)
            Button("Larger") { resize(1) }.keyboardShortcut("+")
            Button("Larger") { resize(1) }.keyboardShortcut("=")
            Button("Smaller") { resize(-1) }.keyboardShortcut("-")
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func resize(_ steps: Int) {
        if let pdf = model as? PDFReaderModel { pdf.zoom(by: steps > 0 ? 1.15 : 1 / 1.15) } else { preferences.changeSize(by: steps) }
    }
}

/// Puts an AppKit view that the model owns on screen.
private struct HostedView: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Places something just above a rectangle, or below it when there is no room, and always inside the window.
private struct Beside: ViewModifier {
    let rect: CGRect
    let within: CGSize
    @State private var size = CGSize(width: 260, height: 44)

    func body(content: Content) -> some View {
        let above = rect.minY - size.height - 8
        let below = min(rect.maxY + 8, within.height - size.height - 8)
        content
            .fixedSize()
            .background {
                GeometryReader { proxy in
                    Color.clear.onAppear { size = proxy.size }.onChange(of: proxy.size) { size = $1 }
                }
            }
            .offset(x: min(max(8, rect.midX - size.width / 2), max(8, within.width - size.width - 8)),
                    y: above > 8 ? above : max(8, below))
    }
}

/// A short message with something to do about it, over the bottom of the page.
private struct Notice<Content: View>: View {
    @ViewBuilder var content: Content
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            content
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator.opacity(0.5)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

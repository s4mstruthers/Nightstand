import SwiftUI

/// Tabs on iPhone, and a sidebar on iPad (or tabs, when the window is narrow).
struct RootView: View {
    @Environment(MobileModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        @Bindable var model = model
        Group {
            if sizeClass == .compact { PhoneTabs() } else { PadSplit() }
        }
        .overlay(alignment: .bottom) { ActivityToast().padding(.bottom, sizeClass == .compact ? 60 : 20) }
        .fullScreenCover(item: $model.reading) { ReaderScreen(open: $0) }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return !urls.isEmpty
        }
        .fileImporter(isPresented: Binding { model.importing != nil } set: { if !$0 { model.importing = nil } },
                      allowedContentTypes: model.importing?.types ?? [.epub],
                      allowsMultipleSelection: model.importing == .books) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
        .confirmationDialog("Add the books you don't have files for?",
                            isPresented: Binding { model.goodreadsPlan != nil } set: { if !$0 { model.goodreadsPlan = nil } },
                            titleVisibility: .visible, presenting: model.goodreadsPlan) { plan in
            Button("Add \(plan.missingRead.count + plan.missingToRead.count) Books") {
                model.store.importGoodreads(plan, addMissing: true)
            }
            Button("Only Update the Ones I Have") { model.store.importGoodreads(plan, addMissing: false) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text("\(plan.missingRead.count) you've read or are reading would be added without a file, and \(plan.missingToRead.count) to-read would go on your wishlist.")
        }
        .alert("Your library couldn't be read", isPresented: .constant(model.store.indexUnreadable)) {
            Button("Start an Empty Library", role: .destructive) { model.store.startEmptyLibrary() }
        } message: {
            Text("A copy of the damaged file has been kept in the Nightstand Library folder in Files. To try to repair it, close Nightstand without choosing.")
        }
    }
}

private struct PhoneTabs: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        // Leaving a tab closes the books opened on it, as they belong to the page they were opened from.
        TabView(selection: Binding { model.page } set: { page in
            if page != model.page { model.path = [] }
            model.page = page
        }) {
            PageStack(page: .home) { HomeScreen() }
                .tabItem { Label("Home", systemImage: "house") }.tag(AppPage.home)
            PageStack(page: .library) { LibraryScreen() }
                .tabItem { Label("Library", systemImage: "books.vertical") }.tag(AppPage.library)
            PageStack(page: .discover) { DiscoverScreen() }
                .tabItem { Label("Discover", systemImage: "sparkle.magnifyingglass") }.tag(AppPage.discover)
            PageStack(page: .settings) { SettingsScreen() }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(AppPage.settings)
        }
    }
}

/// A page that books can be opened on top of. Only the page in front follows the model's path.
private struct PageStack<Content: View>: View {
    @Environment(MobileModel.self) private var model
    let page: AppPage
    @ViewBuilder var content: Content

    var body: some View {
        NavigationStack(path: Binding { model.page == page ? model.path : [] } set: { path in
            if model.page == page { model.path = path }
        }) {
            content.navigationDestination(for: UUID.self) { BookScreen(id: $0) }
        }
    }
}

private struct PadSplit: View {
    /// A row in the sidebar.
    private enum Place: Hashable {
        case page(AppPage)
        case books(LibraryFilter)
    }

    @Environment(MobileModel.self) private var model

    private var place: Binding<Place?> {
        Binding {
            model.page == .library ? .books(model.filter) : .page(model.page)
        } set: { place in
            switch place {
            case .page(let page):
                model.path = []
                model.page = page
            case .books(let filter): model.show(filter)
            case nil: break
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: place) {
                Section {
                    Label("Home", systemImage: "house").tag(Place.page(.home))
                    Label("Discover", systemImage: "sparkle.magnifyingglass").tag(Place.page(.discover))
                    Label("Settings", systemImage: "gearshape").tag(Place.page(.settings))
                }
                Section("Library") {
                    row("All Books", "books.vertical", .all, count: model.store.books.count)
                    ForEach(ReadingStatus.allCases) { status in
                        row(status.label, status.symbol, .status(status),
                            count: model.store.books.count { $0.status == status })
                    }
                    row("Favourites", "heart", .favourites, count: model.store.books.count(where: \.isFavourite))
                }
                if !model.store.companion.shelves.isEmpty {
                    Section("Shelves") {
                        ForEach(model.store.companion.shelves) { shelf in
                            row(shelf.name, "square.stack", .shelf(shelf.id),
                                count: model.store.books.count(where: shelf.matches))
                        }
                    }
                }
                let series = SeriesList.entries(in: model.store.books, order: .name)
                if !series.isEmpty {
                    Section("Series") {
                        ForEach(series) { row($0.name, "text.book.closed", .series($0.name), count: $0.count) }
                    }
                }
            }
            .navigationTitle("Nightstand")
        } detail: {
            PageStack(page: model.page) {
                switch model.page {
                case .home: HomeScreen()
                case .library: LibraryScreen()
                case .discover: DiscoverScreen()
                case .settings: SettingsScreen()
                }
            }
        }
    }

    private func row(_ title: String, _ symbol: String, _ filter: LibraryFilter, count: Int) -> some View {
        Label(title, systemImage: symbol).badge(count).tag(Place.books(filter))
    }
}

/// Progress and short messages, floating over the bottom of the page.
private struct ActivityToast: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        Group {
            if let activity = model.activity.current {
                VStack(alignment: .leading, spacing: 4) {
                    Text(activity.title).font(.callout.weight(.medium))
                    if let detail = activity.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    if let progress = activity.progress { ProgressView(value: progress).padding(.top, 2) }
                }
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: activity.progress == nil, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.snappy, value: model.activity.current)
        .allowsHitTesting(false)
    }
}

/// The "+" menu.
struct AddMenu: View {
    @Environment(MobileModel.self) private var model

    var body: some View {
        Menu("Add", systemImage: "plus") {
            Button("Books…", systemImage: "book") { model.importing = .books }
            Button("Library or Folder…", systemImage: "folder") { model.importing = .folder }
        }
    }
}

import SwiftUI

extension HighlightColor {
    var swatch: Color { Color(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255) }
}

/// The bar beside selected words, or beside a highlight that was clicked.
struct HighlightBar: View {
    enum Mode: Equatable {
        case selection(String)
        case existing(String, editing: Bool)
    }

    let model: ReaderModel
    let mode: Mode
    @State private var editingNote = false
    @State private var note = ""
    @FocusState private var noteFocused: Bool

    private var highlight: Highlight? {
        if case .existing(let id, _) = mode { model.highlight(id) } else { nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(HighlightColor.allCases) { color in
                    Button {
                        if let highlight { model.setColor(color, of: highlight.id) } else { model.highlightSelection(color) }
                    } label: {
                        Circle().fill(color.swatch)
                            .frame(width: 20, height: 20)
                            .overlay { Circle().strokeBorder(.primary.opacity(highlight?.highlightColor == color ? 0.8 : 0.15),
                                                             lineWidth: highlight?.highlightColor == color ? 2 : 1) }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(highlight == nil ? "Highlight in \(color.label.lowercased())" : color.label)
                    .accessibilityLabel(color.label)
                }
                Divider().frame(height: 18)
                Button("Note", systemImage: highlight?.note == nil ? "square.and.pencil" : "text.bubble.fill") {
                    if highlight == nil { model.highlightSelection(.yellow, addingNote: true) } else { startNote() }
                }
                .help("Write a note")
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    model.selection = nil
                    model.tapped = nil
                }
                .help("Copy")
                if let highlight {
                    Button("Delete", systemImage: "trash") { model.removeHighlight(highlight.id) }
                        .help("Delete this highlight")
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)

            if editingNote, let highlight {
                TextField("Your note", text: $note, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(2...8)
                    .focused($noteFocused)
                    .frame(width: 260)
                HStack {
                    Spacer()
                    Button("Done") {
                        model.setNote(note, of: highlight.id)
                        model.tapped = nil
                        model.focus()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                }
                .controlSize(.small)
            } else if let note = highlight?.note {
                Text(note)
                    .font(.callout)
                    .frame(maxWidth: 260, alignment: .leading)
                    .onTapGesture { startNote() }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.separator.opacity(0.6)))
        .shadow(color: .black.opacity(0.22), radius: 12, y: 5)
        .onAppear { if case .existing(_, editing: true) = mode { startNote() } }
        // However the bar is closed, what was written is kept.
        .onDisappear { if editingNote, case .existing(let id, _) = mode, model.highlight(id) != nil { model.setNote(note, of: id) } }
    }

    private var text: String {
        if case .selection(let text) = mode { text } else { highlight?.text ?? "" }
    }

    private func startNote() {
        note = highlight?.note ?? ""
        editingNote = true
        noteFocused = true
    }
}

/// Theme, text and layout. Text choices don't apply to a PDF, whose pages are fixed, so it gets zoom instead.
struct AppearancePopover: View {
    let model: ReaderModel
    @Bindable var preferences: ReaderPreferences

    private var isPDF: Bool { model is PDFReaderModel }
    /// Whether the text can be laid out again: not in a comic or a book with fixed pages.
    private var hasText: Bool {
        (model as? WebReaderModel).map { !$0.publication.isComic && !$0.publication.fixedLayout } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ForEach(ReaderSettings.Theme.allCases) { theme in themeButton(theme) }
            }
            if hasText {
                HStack {
                    Button { preferences.changeSize(by: -1) } label: {
                        Text("A").font(.system(size: 13, design: .serif)).frame(maxWidth: .infinity)
                    }
                    .help("Smaller text (⌘−)")
                    .accessibilityLabel("Smaller text")
                    Text("\(preferences.settings.textSize)%").monospacedDigit().frame(width: 52)
                    Button { preferences.changeSize(by: 1) } label: {
                        Text("A").font(.system(size: 20, design: .serif)).frame(maxWidth: .infinity)
                    }
                    .help("Larger text (⌘+)")
                    .accessibilityLabel("Larger text")
                }
                .controlSize(.large)
            } else if let pdf = model as? PDFReaderModel {
                HStack {
                    Button("Zoom Out", systemImage: "minus.magnifyingglass") { pdf.zoom(by: 1 / 1.15) }
                    Button("Fit") { pdf.zoomToFit() }.frame(maxWidth: .infinity)
                    Button("Zoom In", systemImage: "plus.magnifyingglass") { pdf.zoom(by: 1.15) }
                }
                .labelStyle(.iconOnly)
            }
            Form {
                if hasText { textOptions }
                if (model as? WebReaderModel)?.publication.fixedLayout != true {
                    Picker("Layout", selection: $preferences.settings.paged) {
                        Text("Pages").tag(true)
                        Text("Scroll").tag(false)
                    }
                    .pickerStyle(.segmented)
                }
                if isPDF || hasText && preferences.settings.paged {
                    Picker("Side by Side", selection: $preferences.settings.columns) {
                        ForEach(ReaderSettings.Columns.allCases) { Text($0.label).tag($0) }
                    }
                }
                if hasText {
                    Toggle("Animate page turns", isOn: $preferences.settings.animate)
                }
            }
            .formStyle(.columns)
        }
        .padding(18)
        .frame(width: 330)
    }

    @ViewBuilder
    private var textOptions: some View {
        Picker("Font", selection: $preferences.settings.font) {
            Text("Book's Own").tag(String?.none)
            Divider()
            ForEach(ReaderFont.builtIn) { Text($0.name).tag(String?.some($0.name)) }
            let mine = ((model as? WebReaderModel)?.fonts ?? []).filter { !$0.faces.isEmpty }
            if !mine.isEmpty {
                Section("My Fonts") {
                    ForEach(mine) { Text($0.name).tag(String?.some($0.name)) }
                }
            }
        }
        Picker("Line Spacing", selection: $preferences.settings.spacing) {
            ForEach(ReaderSettings.Spacing.allCases) { Text($0.label).tag($0) }
        }
        Picker("Margins", selection: $preferences.settings.margins) {
            ForEach(ReaderSettings.Margins.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        Picker("Alignment", selection: $preferences.settings.alignment) {
            ForEach(ReaderSettings.Alignment.allCases) { Text($0.label).tag($0) }
        }
        Toggle("Hyphenate", isOn: $preferences.settings.hyphenate)
    }

    private func themeButton(_ theme: ReaderSettings.Theme) -> some View {
        let selected = preferences.settings.theme == theme
        let light = theme.colors(systemDark: false), dark = theme.colors(systemDark: true)
        return Button {
            preferences.settings.theme = theme
        } label: {
            VStack(spacing: 5) {
                Text("Aa")
                    .font(.system(size: 17, design: .serif))
                    .foregroundStyle(theme == .automatic ? AnyShapeStyle(Color.gray) : AnyShapeStyle(Color(nsColor: NSColor(hex: light.foreground))))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background {
                        // Matching the system shows both halves it switches between.
                        HStack(spacing: 0) {
                            Color(nsColor: NSColor(hex: light.background))
                            Color(nsColor: NSColor(hex: dark.background))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.15), lineWidth: selected ? 2.5 : 1)
                    }
                Text(theme == .automatic ? "Auto" : theme.label)
                    .font(.caption)
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(theme.label)
        .accessibilityLabel(theme.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Everything to find your way by: the table of contents, bookmarks, highlights with their notes, and search.
struct ReaderSidebar: View {
    enum Tab: String, CaseIterable, Identifiable {
        case contents = "Contents", bookmarks = "Bookmarks", highlights = "Highlights", search = "Search"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .contents: "list.bullet"
            case .bookmarks: "bookmark"
            case .highlights: "highlighter"
            case .search: "magnifyingglass"
            }
        }
    }

    let model: ReaderModel
    @Binding var tab: Tab
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $tab) {
                ForEach(Tab.allCases) { tab in
                    Image(systemName: tab.symbol).help(tab.rawValue).accessibilityLabel(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)
            switch tab {
            case .contents: contents
            case .bookmarks: bookmarks
            case .highlights: highlights
            case .search: search
            }
        }
    }

    private func empty(_ title: String, _ symbol: String, _ text: String) -> some View {
        ContentUnavailableView(title, systemImage: symbol, description: Text(text)).frame(maxHeight: .infinity)
    }

    // MARK: Contents

    @ViewBuilder
    private var contents: some View {
        if model.contents.isEmpty {
            empty("No Contents", "list.bullet", "This book has no table of contents.")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(model.contents) { item in
                            let current = item.id == model.currentContents
                            row { model.jump(to: item.place) } label: {
                                Text(item.title)
                                    .fontWeight(current ? .semibold : .regular)
                                    .foregroundStyle(current ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                    .multilineTextAlignment(.leading)
                                    .padding(.leading, CGFloat(min(item.depth, 4)) * 14)
                            }
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                }
                .onAppear { if let current = model.currentContents { proxy.scrollTo(current, anchor: .center) } }
            }
        }
    }

    // MARK: Bookmarks

    @ViewBuilder
    private var bookmarks: some View {
        if model.bookmarks.isEmpty {
            empty("No Bookmarks", "bookmark", "Press ⌘D to bookmark the page you're on.")
        } else {
            list {
                ForEach(model.bookmarks) { bookmark in
                    row { model.jump(to: bookmark) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(bookmark.title.isEmpty ? "Bookmark" : bookmark.title).fontWeight(.medium).lineLimit(1)
                                Spacer()
                                Text("\(Int(bookmark.progress * 100))%").font(.caption).foregroundStyle(.secondary)
                            }
                            if !bookmark.excerpt.isEmpty {
                                Text(bookmark.excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                    .contextMenu { Button("Delete Bookmark", systemImage: "trash", role: .destructive) { model.remove(bookmark) } }
                }
            }
        }
    }

    // MARK: Highlights

    @ViewBuilder
    private var highlights: some View {
        let highlights = model.highlights
        if highlights.isEmpty {
            empty("No Highlights", "highlighter", "Select words on the page to highlight them or write a note.")
        } else {
            list {
                ForEach(highlights) { highlight in
                    row { model.jump(to: highlight) } label: {
                        HStack(alignment: .top, spacing: 9) {
                            Capsule().fill(highlight.highlightColor.swatch).frame(width: 3)
                            VStack(alignment: .leading, spacing: 4) {
                                if let title = highlight.chapter.flatMap(model.title(ofChapter:)) {
                                    Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Text(highlight.text ?? "").font(.system(.callout, design: .serif)).lineLimit(5)
                                if let note = highlight.note {
                                    Label(note, systemImage: "text.bubble").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .contextMenu {
                        Button("Copy", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(highlight.text ?? "", forType: .string)
                        }
                        Button("Delete Highlight", systemImage: "trash", role: .destructive) { model.removeHighlight(highlight.id) }
                    }
                }
            }
        }
    }

    // MARK: Search

    private var search: some View {
        VStack(spacing: 0) {
            TextField("Search in this book", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .onSubmit { if let first = model.hits.first { model.jump(to: first) } }
            if model.isSearching {
                ProgressView().controlSize(.small).frame(maxHeight: .infinity)
            } else if query.trimmingCharacters(in: .whitespaces).count < 2 {
                Spacer()
            } else if model.hits.isEmpty {
                empty("No Results", "magnifyingglass", "“\(query)” isn't in this book.")
            } else {
                Text(model.hits.count >= 500 ? "The first 500 results" : "\(model.hits.count) result\(model.hits.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                list {
                    ForEach(model.hits) { hit in
                        row { model.jump(to: hit) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                if let title = model.title(ofChapter: hit.chapter) {
                                    Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                (Text(hit.before) + Text(hit.text).bold().foregroundStyle(.tint) + Text(hit.after))
                                    .font(.callout)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { searchFocused = true }
        .onChange(of: query) { model.search(query) }
    }

    // MARK: Pieces

    private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4, content: rows)
                .padding(.horizontal, 8)
                .padding(.bottom, 12)
        }
    }

    private func row(_ action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .rowHover()
    }
}

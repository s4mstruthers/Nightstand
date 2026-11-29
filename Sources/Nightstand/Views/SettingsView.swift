import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            FormattingSettings()
                .tabItem { Label("Formatting", systemImage: "textformat.size") }
            DeviceSettings()
                .tabItem { Label("Devices", systemImage: "ipad.landscape") }
            LibrarySettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AssistantSettings()
                .tabItem { Label("AI Assistants", systemImage: "sparkles") }
            TranslationSettings()
                .tabItem { Label("Translation", systemImage: "character.book.closed") }
        }
        .frame(width: 520)
    }
}

struct FormattingSettings: View {
    @Environment(AppModel.self) private var app
    /// The options being edited: the usual settings, or one book's own.
    var options: Binding<FormatOptions>?
    /// False for one book's formatting, where the KEPUB setting stays a library-wide choice.
    var showsConversion = true

    var body: some View {
        @Bindable var settings = app.settings
        let binding = options ?? $settings.format
        FormattingForm(format: binding, showsConversion: showsConversion)
    }
}

private struct FormattingForm: View {
    @Binding var format: FormatOptions
    var showsConversion: Bool

    var body: some View {
        Form {
            if showsConversion {
                Section {
                    Toggle("Convert EPUB to KEPUB for Kobo", isOn: $format.convertToKepub)
                } footer: {
                    caption("KEPUB gives Kobo readers faster page turns, reading statistics and better typography controls. Other e-readers get standard EPUB.")
                }
            }

            Section {
                Toggle("Restyle books when sending or exporting", isOn: $format.applyFormatting)
            } footer: {
                caption("Applies to EPUB and KEPUB. Your library copy is never changed, so you can adjust these and send again.")
            }

            if format.applyFormatting {
                Section("Text") {
                    Picker("Base font size", selection: $format.fontSizeMode) {
                        ForEach(FormatOptions.FontSizeMode.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if format.fontSizeMode == .relative {
                        LabeledContent {
                            HStack {
                                Slider(value: $format.fontScale, in: 70...160, step: 5)
                                Text("\(Int(format.fontScale))%").monospacedDigit().frame(width: 52, alignment: .trailing)
                            }
                        } label: {
                            Text("Size")
                            Text("Of the size chosen on the e-reader, which still works as usual.")
                        }
                    } else {
                        LabeledContent {
                            HStack {
                                Slider(value: $format.fontSizePoints, in: 8...24, step: 0.5)
                                Stepper("", value: $format.fontSizePoints, in: 8...24, step: 0.5)
                                    .labelsHidden()
                                Text("\(FormatOptions.points(format.fontSizePoints)) pt").monospacedDigit()
                                    .frame(width: 52, alignment: .trailing)
                            }
                        } label: {
                            Text("Size")
                            Text("The same size in every book, like Calibre's base font size. Some e-readers then limit what their own font size setting can do.")
                        }
                    }
                    Toggle("Ignore fixed font sizes set by the publisher", isOn: $format.normalizeFontSizes)
                    Toggle(isOn: $format.useReaderFont) {
                        Text("Use the e-reader's font")
                        Text("Drops fonts chosen by the publisher, so the font you pick on the device applies everywhere.")
                    }
                    Toggle("Set line spacing", isOn: $format.overrideLineHeight)
                    if format.overrideLineHeight {
                        LabeledContent("Line spacing") {
                            HStack {
                                Slider(value: $format.lineHeight, in: 1...2, step: 0.05)
                                Text(String(format: "%.2f", format.lineHeight)).monospacedDigit()
                                    .frame(width: 44, alignment: .trailing)
                            }
                        }
                    }
                }
                Section("Layout") {
                    Picker("Alignment", selection: $format.alignment) {
                        ForEach(FormatOptions.Alignment.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Paragraphs", selection: $format.paragraphStyle) {
                        ForEach(FormatOptions.ParagraphStyle.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Page margins", selection: $format.margins) {
                        ForEach(FormatOptions.Margins.allCases) { Text($0.label).tag($0) }
                    }
                    if format.margins == .custom {
                        LabeledContent {
                            HStack {
                                Slider(value: $format.marginSize, in: 0...5, step: 0.25)
                                Text(String(format: "%.2g em", format.marginSize)).monospacedDigit()
                                    .frame(width: 52, alignment: .trailing)
                            }
                        } label: {
                            Text("Margin")
                            Text("At each side of the text. 1 em is about the width of a letter M.")
                        }
                    }
                    Toggle("Hyphenate", isOn: $format.hyphenate)
                }
                Section("Preview") {
                    FormatPreview(format: format)
                }
                Section {
                    TextEditor(text: $format.extraCSS)
                        .font(.system(.callout, design: .monospaced))
                        .frame(height: 70)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text("Extra CSS")
                } footer: {
                    caption("For anything the options above don't cover. Added to every chapter after the rules above, for example: h2 { text-align: center; }")
                }
            }

            Section {
                Toggle(isOn: $format.smartenPunctuation) {
                    Text("Tidy punctuation")
                    Text("Curly quotes, proper dashes and ellipses instead of typewriter ones (\"…\" -- ...).")
                }
                Toggle(isOn: $format.removeBlankParagraphs) {
                    Text("Remove empty paragraphs")
                    Text("Takes out blank lines some books use for spacing, which leave big gaps on an e-reader.")
                }
                Toggle(isOn: $format.fixContents) {
                    Text("Fix a missing table of contents")
                    Text("When a book has no contents, or only one entry, builds one from its chapter headings.")
                }
                Toggle(isOn: $format.shrinkImages) {
                    Text("Shrink books")
                    Text("Scales big pictures down to e-reader size, and drops the publisher's fonts when the e-reader's font is used. Books take less space and open faster.")
                }
            } header: {
                Text("Tidy and Shrink")
            } footer: {
                caption("Like Calibre's Polish Books. Applied to the copy that's sent or exported, so your library copy stays as it is.")
            }
        }
        .formStyle(.grouped)
        .animation(.snappy, value: format.applyFormatting)
        .animation(.snappy, value: format.overrideLineHeight)
        .animation(.snappy, value: format.fontSizeMode)
        .animation(.snappy, value: format.margins)
    }
}

private func caption(_ text: String) -> some View {
    Text(text)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
}

/// An approximation of how the options change a page.
private struct FormatPreview: View {
    let format: FormatOptions

    private let paragraphs = [
        "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.",
        "However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds of the surrounding families.",
    ]

    var body: some View {
        // The preview's 13 points stand for the e-reader's usual 12.
        let size = format.fontSizeMode == .fixed ? format.fontSizePoints * 13 / 12 : 13 * format.fontScale / 100
        let spacing = format.overrideLineHeight ? (format.lineHeight - 1.2) * size : 2
        VStack(alignment: .leading, spacing: format.paragraphStyle == .indented ? 0 : size * 0.7) {
            ForEach(paragraphs, id: \.self) { paragraph in
                Text((format.paragraphStyle == .indented ? "     " : "") + paragraph)
                    .font(.system(size: size, design: .serif))
                    .lineSpacing(max(0, spacing))
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(format.margins == .none ? 4 : format.margins == .custom ? 4 + format.marginSize * 6 : 14)
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        .animation(.snappy, value: format)
    }
}

private struct DeviceSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let manager = app.devices

        Form {
            Section {
                if manager.devices.isEmpty {
                    Text("No e-reader connected").foregroundStyle(.secondary)
                }
                ForEach(manager.devices) { device in
                    LabeledContent {
                        if device.kind == .generic {
                            Button("Forget") { manager.forget(device) }
                        } else {
                            Text("Detected automatically").foregroundStyle(.secondary)
                        }
                    } label: {
                        Text(device.name)
                        Text(device.kind.label)
                    }
                }
            } header: {
                Text("Connected")
            } footer: {
                caption("Kobo and Kindle readers are recognised when you plug them in. Kindles from 2024 onwards no longer appear as a drive on a Mac, so they can't be used over USB.")
            }

            Section {
                Picker("Folders on the e-reader", selection: Binding { FolderLayout.current } set: { FolderLayout.current = $0 }) {
                    ForEach(FolderLayout.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                caption("How books are filed when Nightstand sends them. To move books already on a Kobo, use Tidy Up on its page.")
            }

            Section {
                @Bindable var app = app
                Toggle("Sync reading from Kobo when connected", isOn: $app.syncKoboAutomatically)
            } footer: {
                caption("Reads how far you are through each book, how long you've spent reading, finished books and highlights from your Kobo. Nightstand only reads the Kobo's records; it never changes them.")
            }

            if !manager.candidates.isEmpty {
                Section {
                    ForEach(manager.candidates, id: \.self) { volume in
                        LabeledContent(volume.lastPathComponent) {
                            Button("Use as E-reader") { manager.adopt(volume) }
                        }
                    }
                } header: {
                    Text("Other Drives")
                } footer: {
                    caption("For PocketBook, Tolino, Nook and other readers that show up as a normal drive. Books are copied into a Books folder.")
                }
            }

            Section {
                LabeledContent("Calibre converter") {
                    Text(CalibreConverter.executable == nil ? "Not installed" : "Available")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                caption("Nightstand converts EPUB to KEPUB itself. For other conversions, such as EPUB to AZW3 for a Kindle, it uses Calibre's converter if Calibre is installed.")
            }
        }
        .formStyle(.grouped)
        .onAppear { manager.refresh() }
    }
}

private struct LibrarySettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var updater = app.updater

        Form {
            Section {
                Toggle("Check for updates automatically", isOn: $updater.automatic)
                LabeledContent("Version \(updater.currentVersion)") {
                    Button("Check Now") { Task { await updater.check(userInitiated: true) } }
                        .disabled(updater.isBusy)
                }
            } header: {
                Text("Updates")
            } footer: {
                caption("Nightstand looks for a new version on GitHub once a day and asks before installing it.")
            }
            Section {
                LabeledContent("Location") {
                    Text(app.store.root.path(percentEncoded: false))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .textSelection(.enabled)
                }
                LabeledContent("Books") { Text("\(app.store.books.count)").foregroundStyle(.secondary) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([app.store.root]) }
            } footer: {
                caption("Each book has its own folder holding the original file and its cover. Ratings, notes and details live in library.json, so backing up this one folder backs up everything.")
            }
            Section {
                Button("Import from Calibre…") { app.importCalibre() }
            } footer: {
                caption("Copies your books, covers, series, tags and ratings. Your Calibre library is not changed.")
            }
            Section {
                Button("Import Ratings from Goodreads…") { app.importGoodreads() }
            } footer: {
                caption("Matches your Goodreads export to books already in your library and fills in ratings, read status, dates read, reviews and shelves. Nothing you have already set in Nightstand is overwritten.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AssistantSettings: View {
    @State private var copied: String?
    @State private var desktop = AssistantConnector.Status.notConnected
    @State private var code = AssistantConnector.Status.notConnected
    @State private var working: String?
    @State private var problem: String?
    @State private var showManual = false

    private var executable: String { AssistantConnector.executable }

    private var configuration: String {
        """
        {
          "mcpServers": {
            "nightstand": {
              "command": "\(executable)",
              "args": ["--mcp"]
            }
          }
        }
        """
    }

    private var claudeCodeCommand: String { "claude mcp add nightstand -- \"\(executable)\" --mcp" }

    var body: some View {
        Form {
            Section {
                Text("Nightstand includes an MCP server, so an AI assistant such as Claude can look through your library to recommend what to read next, and tidy titles, authors, series and tags for you.")
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                caption("The assistant can read your books' details, ratings and notes, and edit details. It cannot delete books or open the book files. Before the first edit each day, your library index is copied to the Backups folder in your library.")
            }

            Section {
                assistant("Claude Desktop", status: desktop, connectedNote: "Quit and reopen Claude to finish.") { connect in
                    try AssistantConnector.setDesktop(connected: connect)
                }
                assistant("Claude Code", status: code, connectedNote: "Available in new sessions.") { connect in
                    try AssistantConnector.setCode(connected: connect)
                }
            } header: {
                Text("Connect")
            } footer: {
                if let problem { caption(problem) }
            }

            Section {
                DisclosureGroup("Set up another assistant by hand", isExpanded: $showManual) {
                    snippet("MCP configuration", text: configuration,
                            footer: "Add this to the assistant's MCP configuration.")
                    snippet("Claude Code command", text: claudeCodeCommand, footer: "Run this once in a terminal.")
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .animation(.snappy, value: desktop)
        .animation(.snappy, value: code)
    }

    private func refresh() {
        desktop = AssistantConnector.desktopStatus()
        code = AssistantConnector.codeStatus()
    }

    private func assistant(_ name: String, status: AssistantConnector.Status, connectedNote: String,
                           change: @escaping @Sendable (Bool) throws -> Void) -> some View {
        LabeledContent {
            if working == name {
                ProgressView().controlSize(.small)
            } else {
                switch status {
                case .notInstalled: EmptyView()
                case .notConnected: Button("Connect") { apply(name, true, change) }
                case .connectedElsewhere: Button("Reconnect") { apply(name, true, change) }
                case .connected: Button("Disconnect") { apply(name, false, change) }
                }
            }
        } label: {
            Text(name)
            switch status {
            case .notInstalled: Text("Not installed on this Mac")
            case .notConnected: Text("Not connected")
            case .connectedElsewhere: Text("Connected to a copy of Nightstand that has moved")
            case .connected: Label("Connected. \(connectedNote)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            }
        }
        .disabled(working != nil)
    }

    private func apply(_ name: String, _ connect: Bool, _ change: @escaping @Sendable (Bool) throws -> Void) {
        working = name
        problem = nil
        Task {
            do {
                try await Task.detached { try change(connect) }.value
            } catch {
                problem = "\(name): \(error.localizedDescription)"
            }
            working = nil
            refresh()
        }
    }

    private func snippet(_ title: String, text: String, footer: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium))
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button(copied == title ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = title
                }
                Text(footer).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// The Anthropic API key used to translate books.
struct TranslationSettings: View {
    @State private var key = ""
    @State private var saved = APIKeyStore.hasKey
    @State private var checking = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                Text("Nightstand translates books with Claude, Anthropic's AI, through your own Anthropic API account. You pay Anthropic for what each translation uses: Nightstand shows an estimate before you start and the cost as it goes.")
                    .fixedSize(horizontal: false, vertical: true)
            } footer: {
                caption("Create a key in the Claude Console at platform.claude.com. It is kept in your Mac's keychain, and only sent to Anthropic.")
            }

            Section {
                if saved {
                    LabeledContent("Anthropic API key") {
                        Label("Saved", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                SecureField(saved ? "Replace with a new key" : "API key", text: $key, prompt: Text("sk-ant-…"))
                HStack {
                    if saved {
                        Button("Remove Key", role: .destructive) {
                            APIKeyStore.save("")
                            saved = false
                            problem = nil
                        }
                    }
                    Spacer()
                    if checking { ProgressView().controlSize(.small) }
                    Button("Save Key") { saveKey() }
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                }
            } header: {
                Text("API Key")
            } footer: {
                if let problem { caption(problem) }
            }
        }
        .formStyle(.grouped)
    }

    private func saveKey() {
        let candidate = key.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        problem = nil
        Task {
            do {
                try await ClaudeClient(key: candidate, model: .opus).check()
                saved = APIKeyStore.save(candidate)
                key = ""
                if !saved { problem = "The key couldn't be saved in the keychain." }
            } catch {
                problem = error.localizedDescription
            }
            checking = false
        }
    }
}

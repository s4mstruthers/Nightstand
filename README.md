<p align="center"><img src="Resources/AppIcon.png" width="128" alt="Nightstand icon"></p>

# Nightstand

A modern, native app for your e-book library, for Mac, iPhone and iPad. Organise your books, keep ratings and notes on what you
read, and send books to your e-reader — without the clutter.

- **Library** — cover grid or list, search, sort, and browse by series, author, tag or reading status.
- **Read your books** — double-click a book to read it. Turn pages or scroll, choose the theme, font (including
  My Fonts), text size, spacing and margins, search, bookmark, highlight in five colours and write notes. Your
  place is kept, and progress, reading time and highlights show up in the library and Journal.
- **Your reading life** — star ratings, reading status, finish dates and free-form notes for every book.
- **Edit details and covers** — title, authors, series, tags and more; drop an image on a book to change its cover.
- **Send to your e-reader** — plug in a Kobo or Kindle and send books in one click. Other readers that mount
  as a drive (PocketBook, Tolino, Nook…) can be added in Settings.
- **Built-in KEPUB conversion** — EPUBs are converted to Kobo's KEPUB format on the way to a Kobo, with your
  metadata, series and cover written in.
- **Formatting** — optionally restyle books as they are sent: base font size, line spacing, alignment,
  paragraph style, margins and hyphenation.
- **Import from Calibre** — brings over your books, covers, series, tags and ratings. Calibre is left untouched.
- **Clean up details** — fixes "Wong, Tao" style author names, pulls series out of titles like
  "Rebel Star (System Apocalypse Book 8)" and settles on one spelling per author and series. You review
  every change first.
- **Look up details online** — search Open Library and Google Books for a book and choose which details and
  cover to take. Runs only when you ask.
- **Translate books** — translate an EPUB into Turkish or 28 other languages with Claude, using your own Anthropic
  API key. Claude reads the whole book and drafts the title, names, terms, style and how characters address each
  other (sen or siz, tu or vous) for you to check, then translates and edits it passage by passage. Choose Claude
  Opus, Sonnet or Haiku (each shows its estimated cost), how long Claude thinks, whether each passage gets an
  editing pass, and add your own instructions for the translator. Formatting and the table of contents are kept,
  and the translation is added as a new book. You see the cost as it goes, and a stopped translation carries on
  where it left off.
- **Import from Goodreads** — fills in ratings, read status, dates read, reviews and shelves for books you
  already have, from your Goodreads library export.

Supported formats: EPUB, KEPUB, PDF, MOBI, AZW3, AZW, FB2, CBZ, CBR, DjVu and TXT.

## Install

Download the latest `.dmg` from [Releases](../../releases), open it and drag Nightstand to Applications.
Requires macOS 14 or later.

Release builds are not notarised by Apple yet, so the first time you open the app macOS will block it:
open **System Settings → Privacy & Security** and click **Open Anyway**.

After that, Nightstand keeps itself up to date: it looks for a new release on GitHub once a day, shows you what
changed, and installs it when you click **Install and Relaunch**. You can also choose **Nightstand → Check for
Updates…**, or turn the daily check off in Settings → General. Updates are downloaded only from this
repository's releases and are checked for the right app, version and an intact signature before they replace
the installed copy.

## iPhone and iPad

The `iOS` folder holds Nightstand for iPhone and iPad (iOS 17 or later): your library, the reader, reading
status, ratings and notes, the wishlist and online search. It uses the Mac app's own library and reader code,
with an interface made for touch. Sending books to an e-reader, formatting and translation stay on the Mac.

In the reader, swipe or tap the edges to turn the page, and tap the middle to show or hide the controls. Press
and hold to select words, then choose a colour to highlight them. It opens EPUB, Kobo EPUB, FB2, TXT, CBZ and
PDF; other formats have to be converted on the Mac first.

To send a build to TestFlight, with an Apple Developer Program membership and Xcode 26 or later:

1. Open `iOS/Nightstand.xcodeproj`, select the Nightstand target, then **Signing & Capabilities**, and choose
   your team.
2. Choose **Any iOS Device** at the top of the window, then **Product → Archive**.
3. In the window that opens, choose **Distribute App → TestFlight Internal Only → Distribute**. The first time,
   Xcode offers to create the app in App Store Connect.
4. In [App Store Connect](https://appstoreconnect.apple.com), under the app's **TestFlight** tab, add yourself to
   an internal testing group. Then install the TestFlight app on the iPhone or iPad and get Nightstand there.

To try it without TestFlight, connect the device, choose it at the top of the window and press Run.

To bring over your Mac's library, copy the `Nightstand Library` folder into iCloud Drive, then choose it in the
app under **Settings → Library or Folder…**. Books are copied, with their covers, ratings, notes and highlights.
Do it again later to pick up new books. Changes made on the iPhone or iPad don't go back to the Mac.

Files in `iOS/Nightstand` join the app by themselves. A file in `Sources/Nightstand` that the iOS app should use
has to be added to the Shared group in the Xcode project.

## How it works

Your library is a plain folder, `~/Nightstand Library`. Each book has its own folder holding the original
file and its cover, and `library.json` holds your details, ratings and notes. Back up that folder and you
have backed up everything.

Nightstand never modifies the files in your library. When you send or export a book it builds a fresh copy
with your metadata, cover and formatting applied, so you can change your mind and send again.

### Devices and conversion

| Reader | Detected | What gets sent |
| --- | --- | --- |
| Kobo | Automatically | EPUB → KEPUB (optional); PDF, MOBI, CBZ, TXT as they are |
| Kindle (models that mount as a drive) | Automatically | MOBI, AZW3, PDF, TXT as they are |
| PocketBook, Tolino, Nook, others | Add in Settings → Devices | EPUB and most other formats as they are |

Nightstand converts EPUB to KEPUB itself. For other conversions (for example EPUB to AZW3 for a Kindle) it
uses Calibre's `ebook-convert` if Calibre is installed; otherwise those books are skipped with a message.
Kindles released from 2024 onwards connect over MTP and do not appear as a drive on a Mac, so they cannot be
used over USB.

### Reading in Nightstand

| Format | How it opens |
| --- | --- |
| EPUB, KEPUB, FB2, TXT, CBZ, PDF | Directly |
| CBR | Unpacked with the `tar` that comes with macOS |
| MOBI, AZW, AZW3 | Converted once with Calibre, if it is installed |
| DjVu | In another app |

Books protected by a shop (DRM) can't be opened. PDF pages keep their own colours and fonts. Scripts inside books
never run, and a book's pages can't load anything from the internet.

| Key | |
| --- | --- |
| → ← Space | Turn the page |
| ⌘F | Search in the book |
| ⌘D | Bookmark the page |
| ⇧⌘H | Highlight the selection |
| ⌘+ ⌘− | Text size |
| ⌘[ | Back to where you were |

## AI assistants (MCP)

Nightstand includes a [Model Context Protocol](https://modelcontextprotocol.io) server, so an AI assistant can
look through your library to recommend what to read next, or organise it for you ("put all the Tao Wong books
in their series", "tag everything I've finished this year").

In **Settings → AI Assistants**, click **Connect** next to Claude Desktop or Claude Code and Nightstand sets
itself up there (quit and reopen Claude Desktop afterwards). **Disconnect** removes it again.

For other assistants, or to set it up by hand, add this to the MCP configuration:

```json
{
  "mcpServers": {
    "nightstand": {
      "command": "/Applications/Nightstand.app/Contents/MacOS/Nightstand",
      "args": ["--mcp"]
    }
  }
}
```

Or for Claude Code:

```bash
claude mcp add nightstand -- /Applications/Nightstand.app/Contents/MacOS/Nightstand --mcp
```

| Tool | What it does |
| --- | --- |
| `library_summary` | Counts by status and rating, every series, top authors and tags |
| `list_books` | Browse or filter books by text, status, series, author, tag or rating |
| `get_books` | Full details for chosen books, including your notes |
| `update_books` | Edit titles, authors, series, tags, ratings, status and notes |

The server cannot delete books or read the book files. Before the first edit each day it copies
`library.json` into the library's `Backups` folder, and the app shows changes within a couple of seconds.

## Build from source

Requires Xcode 16 or later.

```bash
scripts/build-app.sh                    # dist/Nightstand.app for this Mac
scripts/build-app.sh --universal --dmg  # universal app and dist/Nightstand-<version>.dmg
swift test                              # unit tests
```

You can also open `Package.swift` in Xcode and run the `Nightstand` scheme. Set `NIGHTSTAND_LIBRARY` to use
a different library folder while developing.

## License

MIT — see [LICENSE](LICENSE).

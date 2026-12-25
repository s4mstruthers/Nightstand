#!/usr/bin/env python3
"""Makes a small library of invented books, for trying the app and taking screenshots.

    python3 scripts/make-sample-library.py /tmp/sample-library
    NIGHTSTAND_LIBRARY=/tmp/sample-library swift run        # or set it in the Xcode scheme

Only the Python standard library is needed. The books have no covers, so the app draws its own.
"""
import datetime
import json
import sys
import uuid
import zipfile
from pathlib import Path

# title, author, series, number in series, status, rating, progress
BOOKS = [
    ("The Lantern Keeper", "Mara Ellison", "Tidewater", 1, "finished", 5, None),
    ("The Drowned Bell", "Mara Ellison", "Tidewater", 2, "reading", 0, 0.62),
    ("A Harbour of Glass", "Mara Ellison", "Tidewater", 3, "unread", 0, None),
    ("Small Machines", "Idris Okafor", None, None, "reading", 0, 0.18),
    ("Letters from the Orchard", "Wren Halloran", None, None, "finished", 0, None),
    ("The Cartographer's Winter", "Joss Venn", "Northern Maps", 1, "finished", 4, None),
    ("The Long Meridian", "Joss Venn", "Northern Maps", 2, "unread", 0, None),
    ("Bread and Thunder", "Lucía Prado", None, None, "unread", 0, None),
    ("How Rivers Remember", "Tomas Birk", None, None, "abandoned", 2, None),
    ("The Quiet Engine", "Idris Okafor", None, None, "finished", 5, None),
]


# Those in progress are EPUBs with chapters, for trying the reader; the rest are plain text.
PARAGRAPHS = [
    "The tide keeps its own accounts. Every morning Isolde walked the length of the sea wall and read what the "
    "night had written there: a line of weed, a glove, the pale curve of a broken cup.",
    "“You could leave it,” said her brother, who had left most things. “Let someone else count the bells.”",
    "But the bells had to be counted. There were eleven that anyone could see, green with age in their brick "
    "towers, and a twelfth that rang only at the lowest water, from somewhere out beyond the harbour mouth.",
    "She wrote the number in the book, as her mother had, and as the keepers before her mother had, in the same "
    "narrow column. Then she blew on the ink and waited for the wind to change.",
]


def make_epub(path: Path, title: str, author: str) -> None:
    """Writes a small EPUB 3 with six chapters and a table of contents."""
    chapters = [(f"c{n}.xhtml", f"Chapter {n}") for n in range(1, 7)]
    page = ('<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml" '
            'xmlns:epub="http://www.idpf.org/2007/ops"><head><title>{0}</title></head><body>{1}</body></html>')
    links = "".join(f'<li><a href="{name}">{heading}</a></li>' for name, heading in chapters)
    items = "".join(f'<item id="{name[:-6]}" href="{name}" media-type="application/xhtml+xml"/>' for name, _ in chapters)
    spine = "".join(f'<itemref idref="{name[:-6]}"/>' for name, _ in chapters)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as book:
        book.writestr("mimetype", "application/epub+zip", zipfile.ZIP_STORED)
        book.writestr("META-INF/container.xml", '<?xml version="1.0"?><container version="1.0" '
                      'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile '
                      'full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>')
        book.writestr("content.opf", '<?xml version="1.0" encoding="utf-8"?><package version="3.0" unique-identifier="id" '
                      'xmlns="http://www.idpf.org/2007/opf"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
                      f'<dc:identifier id="id">{title}</dc:identifier><dc:title>{title}</dc:title><dc:language>en</dc:language>'
                      f'<dc:creator>{author}</dc:creator></metadata><manifest>{items}<item id="nav" href="nav.xhtml" '
                      f'properties="nav" media-type="application/xhtml+xml"/></manifest><spine>{spine}</spine></package>')
        book.writestr("nav.xhtml", page.format("Contents", f'<nav epub:type="toc"><ol>{links}</ol></nav>'))
        for name, heading in chapters:
            text = "".join(f"<p>{paragraph}</p>" for paragraph in PARAGRAPHS * 5)
            book.writestr(name, page.format(heading, f"<h1>{heading}</h1>{text}"))


def main(root: Path) -> None:
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    books = []
    for number, (title, author, series, index, status, rating, progress) in enumerate(BOOKS):
        # The same id every time, so running this again replaces the library instead of adding to it.
        identifier = str(uuid.uuid5(uuid.NAMESPACE_URL, title)).upper()
        text = f"{title}\n\nby {author}\n\nThis is a made-up book for testing Nightstand.\n".encode()
        folder = root / "Books" / identifier
        folder.mkdir(parents=True, exist_ok=True)
        kind = "epub" if progress is not None else "txt"
        file = folder / f"book.{kind}"
        if kind == "epub":
            make_epub(file, title, author)
        else:
            file.write_bytes(text)

        def stamp(days: int) -> str:
            return (now - datetime.timedelta(days=days)).isoformat().replace("+00:00", "Z")

        # Every property that isn't optional in Book.swift has to be here.
        book = {
            "id": identifier, "title": title, "authors": [author], "tags": ["Fiction", "Sample"],
            "rating": rating, "status": status, "notes": "", "dateAdded": stamp(number * 3 + 1),
            "format": kind, "fileSize": file.stat().st_size, "hasCover": False, "customCover": False, "coverVersion": 0,
            "summary": f"An invented description of “{title}”, long enough to show how a paragraph sits on the page. "
                       "It runs to a second sentence, and then to a third, as most descriptions do.",
        }
        if series:
            book |= {"series": series, "seriesIndex": index}
        if progress is not None:
            book |= {"progress": progress, "lastRead": stamp(number), "readingSeconds": 9000, "dateStarted": stamp(20),
                     "highlights": [{"id": "1", "text": "The tide keeps its own accounts.", "note": "Lovely line"}]}
        if status == "finished":
            book["dateFinished"] = stamp(number + 2)
        books.append(book)
    (root / "library.json").write_text(json.dumps({"version": 1, "books": books}, ensure_ascii=False, indent=2))
    print(f"Wrote {len(books)} books to {root}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(Path(sys.argv[1]))

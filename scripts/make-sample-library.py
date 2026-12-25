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


def main(root: Path) -> None:
    now = datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0)
    books = []
    for number, (title, author, series, index, status, rating, progress) in enumerate(BOOKS):
        # The same id every time, so running this again replaces the library instead of adding to it.
        identifier = str(uuid.uuid5(uuid.NAMESPACE_URL, title)).upper()
        text = f"{title}\n\nby {author}\n\nThis is a made-up book for testing Nightstand.\n".encode()
        folder = root / "Books" / identifier
        folder.mkdir(parents=True, exist_ok=True)
        (folder / "book.txt").write_bytes(text)

        def stamp(days: int) -> str:
            return (now - datetime.timedelta(days=days)).isoformat().replace("+00:00", "Z")

        # Every property that isn't optional in Book.swift has to be here.
        book = {
            "id": identifier, "title": title, "authors": [author], "tags": ["Fiction", "Sample"],
            "rating": rating, "status": status, "notes": "", "dateAdded": stamp(number * 3 + 1),
            "format": "txt", "fileSize": len(text), "hasCover": False, "customCover": False, "coverVersion": 0,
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

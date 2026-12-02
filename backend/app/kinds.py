"""Kinds: what a note *is* — a Book, a Restaurant, a Place to Visit, a Paper…

The one facet notes have besides their folder (spec.md, "Kinds"). A note lives in
one folder but can be of a kind, so "all books" or "all restaurants" are one click
away whatever folder they're in. Kinds are a small, named set (not free-form tags):
a note has at most ``MAX_KINDS``, each a short name; case doesn't make two kinds
("book" and "Book" are one).

Stored in ``document_kinds`` (a table, so no schema version bump: block_store
§9). Its triggers bump the change log, so a kind change refreshes the note's ETag
and its Markdown mirror (``kind:`` in front matter).
"""

from __future__ import annotations

import sqlite3
from collections import Counter
from pathlib import Path

from .block_store import (
    all_document_kinds,
    connection_scope,
    document_kinds,
    initialize,
    update_document_metadata,
    utc_now,
    write_document_kinds,
)

MAX_KINDS = 8
MAX_LENGTH = 40

# Offered first when choosing a kind (the app's menu); any other name works too.
COMMON = (
    "Article", "Book", "Paper", "Video", "Podcast", "Film & TV", "Music", "Tool", "Course",
    "Restaurant", "Place to Visit", "Event", "Product", "Recipe", "Person", "Company",
)


def normalize(kinds: object) -> list[str]:
    """Clean names, first spelling wins among case variants, at most MAX_KINDS.

    A string is one kind; anything that isn't a string or a list of strings is
    no kinds (front matter written by other tools can hold anything).
    """

    if isinstance(kinds, str):
        kinds = [kinds]
    if not isinstance(kinds, (list, tuple)):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for value in kinds:
        if not isinstance(value, str):
            continue
        name = " ".join(value.split()).strip(" #,;")[:MAX_LENGTH].strip()
        if name and name.casefold() not in seen:
            seen.add(name.casefold())
            out.append(name)
        if len(out) == MAX_KINDS:
            break
    return out


read = document_kinds  # a note's kinds, in order
read_all = all_document_kinds  # every note's kinds, one query
write = write_document_kinds  # replace a note's (normalized) kinds


def set_kinds(
    connection: sqlite3.Connection, document_id: str, kinds: object, *, touch: bool = True
) -> bool:
    """Set a note's kinds from a person's edit (``touch`` stamps it as edited now)."""

    changed = write(connection, document_id, normalize(kinds))
    if changed and touch:
        connection.execute("UPDATE documents SET updated_at = ? WHERE id = ?", (utc_now(), document_id))
    return changed


def assign(path: Path, document_id: str, kinds: object) -> None:
    """Give a note just created (an import) its kinds, without stamping it as edited."""

    initialize(path)
    with connection_scope(path, immediate=True) as connection:
        set_kinds(connection, document_id, kinds, touch=False)


def update(path: Path, document_id: str, kinds: object) -> tuple[dict, tuple]:
    """Set a note's kinds; its metadata payload and validator (KeyError if missing)."""

    return update_document_metadata(path, document_id, kinds=normalize(kinds))


def counts(path: Path) -> list[dict[str, object]]:
    """Every kind in use by live notes, most used first: ``{"kind", "count"}``.

    Case variants are one kind, shown in its most used spelling.
    """

    initialize(path)
    with connection_scope(path) as connection:
        rows = connection.execute(
            """SELECT kind FROM document_kinds
                 JOIN documents ON documents.id = document_kinds.document_id
                WHERE documents.deleted_at IS NULL"""
        ).fetchall()
    spellings: dict[str, Counter] = {}
    for row in rows:
        spellings.setdefault(row["kind"].casefold(), Counter())[row["kind"]] += 1
    listed = [
        {"kind": min(c, key=lambda k: (-c[k], k)), "count": sum(c.values())} for c in spellings.values()
    ]
    return sorted(listed, key=lambda item: (-int(item["count"]), str(item["kind"]).casefold()))

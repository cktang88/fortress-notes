"""Links into notes that leave: "Remove Links & Move to Trash", restore, purge.

A link (a ``docLink`` to a note, a ``blockRef`` to one of its blocks) is an
inline node that carries only its target's id; its label is the target's
current title or text. Taking links out turns each node into the text it
showed, so the sentence reads the same and only the link goes.

* **Remove Links & Move to Trash** (``trash(..., remove_links=True)``): every
  other note's links into the note become text, in the same transaction as the
  trash, each changed note through the normal block-edit path (a new revision,
  its mirror and search follow the change log). What was changed is kept in
  ``trash_unlinks``, so restoring the note (Undo) puts the links back: in each
  block still exactly as the removal left it (a block edited since keeps its
  edit, as text).
* **Move to Trash** alone leaves the links: they read as links to a trashed
  note (``resolved_links`` marks them) until the note is restored.
* **Delete Forever / Empty Trash**: a link to a note that no longer exists has
  nothing to show or open, so links into purged notes become their text too,
  in every note that is left (the same rule as Remove Links; nothing to undo).
"""

from __future__ import annotations

import json
import sqlite3
from typing import Any, Iterable

from . import block_store
from .models import BlockOperation

SCHEMA = """
CREATE TABLE IF NOT EXISTS trash_unlinks (
    trashed_document_id TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    block_id TEXT NOT NULL,
    document_id TEXT NOT NULL,
    before_json TEXT NOT NULL,
    after_json TEXT NOT NULL,
    PRIMARY KEY (trashed_document_id, block_id)
);
"""
block_store.extend_schema(SCHEMA)


def _targets(connection: sqlite3.Connection, document_ids: set[str]) -> tuple[dict[str, str], dict[str, str]]:
    """Labels of the notes and of their blocks: ``(note id → title, block id → label)``."""

    notes: dict[str, str] = {}
    blocks: dict[str, str] = {}
    for document_id in document_ids:
        row = connection.execute("SELECT title FROM documents WHERE id = ?", (document_id,)).fetchone()
        if row is not None:
            notes[document_id] = str(row["title"])
        for block in connection.execute("SELECT id, text FROM blocks WHERE document_id = ?", (document_id,)):
            blocks[block["id"]] = block_store.block_label(str(block["text"]))
    return notes, blocks


def _linking_blocks(connection: sqlite3.Connection, document_ids: set[str], live_only: bool) -> list[sqlite3.Row]:
    """Blocks of other notes with a link into ``document_ids``."""

    marks = ",".join("?" for _ in document_ids)
    ids = sorted(document_ids)
    live = "AND source_doc.deleted_at IS NULL" if live_only else ""
    return connection.execute(
        f"""SELECT DISTINCT source.id, source.document_id, source.content_json
              FROM blocks AS source
              JOIN documents AS source_doc ON source_doc.id = source.document_id
             WHERE source.document_id NOT IN ({marks}) {live}
               AND (source.id IN (SELECT source_block_id FROM document_refs
                                   WHERE target_document_id IN ({marks}))
                    OR source.id IN (SELECT refs.source_block_id FROM block_refs AS refs
                                       JOIN blocks AS target ON target.id = refs.target_block_id
                                      WHERE target.document_id IN ({marks})))
             ORDER BY source.document_id, source.id""",
        ids + ids + ids,
    ).fetchall()


def unlinked(content: list[dict[str, Any]], notes: dict[str, str], blocks: dict[str, str]) -> list[dict[str, Any]]:
    """``content`` with links to these notes and blocks turned into their labels."""

    out: list[dict[str, Any]] = []
    for node in content:
        kind = node.get("type")
        if kind == "docLink" and node.get("id") in notes:
            out.append(block_store.schema.text_node(notes[node["id"]]))
        elif kind == "blockRef" and node.get("id") in blocks:
            out.append(block_store.schema.text_node(blocks[node["id"]]))
        else:
            out.append(node)
    return out


def _edit(connection: sqlite3.Connection, changes: dict[str, list[tuple[str, list]]], now: str) -> None:
    """One new revision per note: ``changes`` is note id → [(block id, new content)]."""

    for document_id, edits in changes.items():
        revision = connection.execute(
            "SELECT revision FROM documents WHERE id = ?", (document_id,)
        ).fetchone()["revision"]
        operations = [
            BlockOperation(operation="update", block_id=block_id, content=content) for block_id, content in edits
        ]
        block_store.apply_operations(connection, document_id, operations, revision + 1, now)


def remove_links(
    connection: sqlite3.Connection, document_ids: Iterable[str], *, live_only: bool = True,
    remember_for: str | None = None,
) -> list[str]:
    """Turn other notes' links into ``document_ids`` into text; the notes changed.

    ``remember_for`` (a note being trashed) keeps each change in
    ``trash_unlinks`` so restoring that note puts the links back.
    """

    targets = set(document_ids)
    if not targets:
        return []
    notes, blocks = _targets(connection, targets)
    changes: dict[str, list[tuple[str, list]]] = {}
    originals: dict[str, str] = {}
    for row in _linking_blocks(connection, targets, live_only):
        before = json.loads(row["content_json"] or "[]")
        after = block_store.schema.merge_inline(unlinked(before, notes, blocks))
        if after == before:
            continue
        originals[row["id"]] = row["content_json"]
        changes.setdefault(row["document_id"], []).append((row["id"], after))
    _edit(connection, changes, block_store.utc_now())
    if remember_for is not None:
        for document_id, edits in changes.items():
            for block_id, _ in edits:
                connection.execute(
                    """INSERT OR REPLACE INTO trash_unlinks
                           (trashed_document_id, block_id, document_id, before_json, after_json)
                       SELECT ?, id, document_id, ?, content_json FROM blocks WHERE id = ?""",
                    (remember_for, originals[block_id], block_id),
                )
    return sorted(changes)


def restore_links(connection: sqlite3.Connection, document_id: str) -> list[str]:
    """Put back the links removed when ``document_id`` was trashed; the notes changed.

    Only in blocks still exactly as the removal left them (in notes not trashed).
    """

    rows = connection.execute(
        """SELECT unlinks.block_id, unlinks.document_id, unlinks.before_json
             FROM trash_unlinks AS unlinks
             JOIN blocks ON blocks.id = unlinks.block_id AND blocks.content_json = unlinks.after_json
             JOIN documents ON documents.id = unlinks.document_id AND documents.deleted_at IS NULL
            WHERE unlinks.trashed_document_id = ?
            ORDER BY unlinks.document_id, unlinks.block_id""",
        (document_id,),
    ).fetchall()
    changes: dict[str, list[tuple[str, list]]] = {}
    for row in rows:
        changes.setdefault(row["document_id"], []).append((row["block_id"], json.loads(row["before_json"])))
    _edit(connection, changes, block_store.utc_now())
    forget(connection, [document_id])
    return sorted(changes)


def forget(connection: sqlite3.Connection, document_ids: Iterable[str]) -> None:
    """Drop what was remembered for these notes (restored or purged)."""

    connection.executemany(
        "DELETE FROM trash_unlinks WHERE trashed_document_id = ?", [(i,) for i in document_ids]
    )

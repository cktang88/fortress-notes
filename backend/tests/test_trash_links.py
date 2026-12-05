"""Links into a trashed note (app/links.py): kept, removed with the trash, restored, purged."""

from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient
from support import make_settings, mirror_file, use_settings

from app import block_store


class TrashLinksTests(unittest.TestCase):
    def setUp(self) -> None:
        from app import main

        self._directory = tempfile.TemporaryDirectory()
        self.addCleanup(self._directory.cleanup)
        self.notes = Path(self._directory.name)
        self.settings = make_settings(self.notes)
        patcher = use_settings(self.settings)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.client = TestClient(main.app)
        self.client.__enter__()
        self.addCleanup(self.client.__exit__, None, None, None)

        self.target = self.note("Battlefield 6", "Squads and destruction")
        self.target_block = self.target["children"][0]["id"]
        # A note link, a block reference, and a note with two links in one block.
        self.doc_link = self.linking("Games", [
            {"type": "text", "text": "Playing "}, {"type": "docLink", "id": self.target["id"]},
            {"type": "text", "text": " is fun", "marks": {"bold": True}},
        ])
        self.block_ref = self.linking("Quotes", [
            {"type": "text", "text": "See "}, {"type": "blockRef", "id": self.target_block},
        ])
        self.both = self.linking("Videos", [
            {"type": "docLink", "id": self.target["id"]}, {"type": "text", "text": " and "},
            {"type": "blockRef", "id": self.target_block},
        ])
        self.unrelated = self.linking("Other", [{"type": "text", "text": "Nothing here"}])

    # -- helpers

    def note(self, title: str, body: str) -> dict:
        response = self.client.post("/api/block-documents", json={"title": title, "body": body})
        self.assertEqual(response.status_code, 201, response.text)
        return response.json()

    def linking(self, title: str, content: list) -> dict:
        created = self.note(title, "placeholder")
        block = created["children"][0]["id"]
        edited = self.client.post(
            f"/api/block-documents/{created['id']}/transactions?response=document",
            json={"base_revision": created["revision"],
                  "operations": [{"operation": "update", "block_id": block, "content": content}]},
        )
        self.assertEqual(edited.status_code, 200, edited.text)
        return edited.json()

    def get(self, note: dict) -> dict:
        response = self.client.get(f"/api/block-documents/{note['id']}")
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def content(self, note: dict) -> list:
        return self.get(note)["children"][0]["content"]

    def refs(self) -> set[tuple[str, str]]:
        with block_store.connection_scope(self.settings.block_db_path) as connection:
            rows = connection.execute(
                "SELECT source_block_id, target_document_id FROM document_refs"
                " UNION ALL SELECT source_block_id, target_block_id FROM block_refs"
            ).fetchall()
        return {(row[0], row[1]) for row in rows}

    def trash(self, note: dict, remove_links: bool):
        suffix = "?remove_links=true" if remove_links else ""
        return self.client.delete(f"/api/block-documents/{note['id']}{suffix}")

    # -- tests

    def test_backlinks_say_what_each_link_reads_as(self) -> None:
        links = self.client.get(f"/api/block-documents/{self.target['id']}/backlinks").json()
        by_source = {(item["source_document_id"], item["target_block_id"]): item for item in links}
        self.assertEqual(len(by_source), 4)
        games = by_source[(self.doc_link["id"], None)]
        self.assertEqual(games["label"], "Battlefield 6")
        self.assertEqual(games["source_text"], "Playing Battlefield 6 is fun")
        self.assertEqual(by_source[(self.block_ref["id"], self.target_block)]["label"], "Squads and destruction")

    def test_move_to_trash_keeps_links_marked_as_trashed(self) -> None:
        before = self.content(self.doc_link)
        self.assertEqual(self.trash(self.target, remove_links=False).status_code, 204)
        self.assertEqual(self.content(self.doc_link), before)
        resolved = self.get(self.doc_link)["resolved_links"]
        self.assertEqual(resolved["documents"][self.target["id"]], {"title": "Battlefield 6", "trashed": True})
        blocks = self.get(self.block_ref)["resolved_links"]["blocks"]
        self.assertTrue(blocks[self.target_block]["trashed"])

        self.assertEqual(self.client.post(f"/api/trash/{self.target['id']}/restore").status_code, 200)
        self.assertEqual(self.content(self.doc_link), before)
        self.assertEqual(self.get(self.doc_link)["resolved_links"]["documents"][self.target["id"]],
                         {"title": "Battlefield 6"})

    def test_remove_links_turns_each_kind_of_link_into_its_text(self) -> None:
        revisions = {note["id"]: self.get(note)["revision"] for note in (self.doc_link, self.block_ref, self.both)}
        unrelated = self.get(self.unrelated)
        refs_before = self.refs()

        response = self.trash(self.target, remove_links=True)
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(set(response.json()["changed"]), set(revisions))

        self.assertEqual(self.content(self.doc_link), [
            {"type": "text", "text": "Playing Battlefield 6"},
            {"type": "text", "text": " is fun", "marks": {"bold": True}},
        ])
        self.assertEqual(self.content(self.block_ref), [{"type": "text", "text": "See Squads and destruction"}])
        self.assertEqual(self.content(self.both),
                         [{"type": "text", "text": "Battlefield 6 and Squads and destruction"}])
        # One new revision per changed note, the visible text unchanged; others untouched.
        for note in (self.doc_link, self.block_ref, self.both):
            self.assertEqual(self.get(note)["revision"], revisions[note["id"]] + 1)
        self.assertEqual(self.get(self.doc_link)["children"][0]["text"], "Playing Battlefield 6 is fun")
        self.assertEqual(self.get(self.unrelated)["revision"], unrelated["revision"])
        # The link rows went (no backlinks), and search still finds the words.
        self.assertFalse(any(target in (self.target["id"], self.target_block) for _, target in self.refs()))
        found = block_store.search_blocks(self.settings.block_db_path, "Squads")
        self.assertEqual({item["document_id"] for item in found}, {self.block_ref["id"], self.both["id"]})
        # The Markdown mirror follows: plain text, no wikilink.
        from app import documents

        documents.flush_mirrors()
        mirror = mirror_file(self.notes, self.doc_link["id"]).read_text(encoding="utf-8")
        self.assertIn("Playing Battlefield 6", mirror)
        self.assertNotIn("[[", mirror)

        # Restoring (Undo) puts every link back, as one more revision each.
        restored = self.client.post(f"/api/trash/{self.target['id']}/restore")
        self.assertEqual(restored.status_code, 200)
        self.assertEqual(self.content(self.doc_link)[1], {"type": "docLink", "id": self.target["id"]})
        self.assertEqual(self.content(self.block_ref)[1], {"type": "blockRef", "id": self.target_block})
        self.assertEqual(self.refs(), refs_before)
        for note in (self.doc_link, self.block_ref, self.both):
            self.assertEqual(self.get(note)["revision"], revisions[note["id"]] + 2)
        backlinks = self.client.get(f"/api/block-documents/{self.target['id']}/backlinks").json()
        self.assertEqual(len(backlinks), 4)
        documents.flush_mirrors()
        self.assertIn("[[", mirror_file(self.notes, self.doc_link["id"]).read_text(encoding="utf-8"))

    def test_a_block_edited_since_keeps_its_edit_when_restored(self) -> None:
        self.trash(self.target, remove_links=True)
        games = self.get(self.doc_link)
        block = games["children"][0]["id"]
        edit = self.client.post(
            f"/api/block-documents/{games['id']}/transactions",
            json={"base_revision": games["revision"], "operations": [
                {"operation": "update", "block_id": block,
                 "content": [{"type": "text", "text": "Rewritten by hand"}]}]},
        )
        self.assertEqual(edit.status_code, 200)
        self.client.post(f"/api/trash/{self.target['id']}/restore")
        self.assertEqual(self.content(self.doc_link), [{"type": "text", "text": "Rewritten by hand"}])
        self.assertEqual(self.content(self.block_ref)[1], {"type": "blockRef", "id": self.target_block})

    def test_trashed_linking_notes_are_left_alone_by_remove_links(self) -> None:
        self.trash(self.block_ref, remove_links=False)
        response = self.trash(self.target, remove_links=True)
        self.assertNotIn(self.block_ref["id"], response.json()["changed"])

    def test_delete_forever_turns_remaining_links_into_text(self) -> None:
        self.trash(self.block_ref, remove_links=False)  # a linking note in the Trash too
        self.trash(self.target, remove_links=False)
        self.assertEqual(self.client.delete(f"/api/trash/{self.target['id']}").status_code, 204)
        self.assertEqual(self.content(self.doc_link)[0], {"type": "text", "text": "Playing Battlefield 6"})
        self.assertEqual(self.content(self.both), [{"type": "text", "text": "Battlefield 6 and Squads and destruction"}])
        self.client.post(f"/api/trash/{self.block_ref['id']}/restore")
        self.assertEqual(self.content(self.block_ref), [{"type": "text", "text": "See Squads and destruction"}])
        with block_store.connection_scope(self.settings.block_db_path) as connection:
            self.assertEqual(connection.execute("SELECT COUNT(*) FROM trash_unlinks").fetchone()[0], 0)

    def test_empty_trash_after_remove_links_forgets_what_it_remembered(self) -> None:
        self.trash(self.target, remove_links=True)
        with block_store.connection_scope(self.settings.block_db_path) as connection:
            self.assertGreater(connection.execute("SELECT COUNT(*) FROM trash_unlinks").fetchone()[0], 0)
        self.assertEqual(self.client.delete("/api/trash").json(), {"deleted": 1})
        with block_store.connection_scope(self.settings.block_db_path) as connection:
            self.assertEqual(connection.execute("SELECT COUNT(*) FROM trash_unlinks").fetchone()[0], 0)
        self.assertEqual(self.content(self.doc_link)[0], {"type": "text", "text": "Playing Battlefield 6"})

    def test_remove_links_of_a_missing_note_is_404(self) -> None:
        self.assertEqual(self.client.delete("/api/block-documents/nope?remove_links=true").status_code, 404)


if __name__ == "__main__":
    unittest.main()

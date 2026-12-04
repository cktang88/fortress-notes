"""Kinds: what a note is (app/kinds.py) — API, navigation, search, mirror, imports."""

from __future__ import annotations

import copy
import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient
from support import make_settings, mirror_file, use_settings
from test_onenote_import import P1, P2, _Base

from app import block_store, kinds, onenote_import


class KindsApiTests(unittest.TestCase):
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

    def note(self, title: str, body: str) -> dict:
        response = self.client.post("/api/block-documents", json={"title": title, "body": body})
        self.assertEqual(response.status_code, 201)
        return response.json()

    def set_kinds(self, document_id: str, values) -> dict:
        response = self.client.patch(f"/api/block-documents/{document_id}", json={"kinds": values})
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def test_set_normalize_show_and_count(self) -> None:
        book = self.note("Superintelligence", "Bostrom on AI control and the future")
        place = self.note("Sagrada Família", "Gaudí's basilica in Barcelona")
        self.assertEqual(self.client.get(f"/api/block-documents/{book['id']}").json()["kinds"], [])
        before = self.client.get(f"/api/block-documents/{book['id']}").headers["etag"]

        meta = self.set_kinds(book["id"], ["  Book ", "book", "Gift   Idea", ""] + [f"K{i}" for i in range(20)])
        self.assertEqual(meta["kinds"][:2], ["Book", "Gift Idea"])  # trimmed, case-deduplicated
        self.assertEqual(len(meta["kinds"]), kinds.MAX_KINDS)
        wrong = self.client.patch(f"/api/block-documents/{book['id']}", json={"kinds": ["Book", 7]})
        self.assertEqual(wrong.status_code, 422)  # names are strings
        self.set_kinds(book["id"], ["Book"])
        self.set_kinds(place["id"], ["Place to Visit", "BOOK"])

        payload = self.client.get(f"/api/block-documents/{book['id']}")
        self.assertEqual(payload.json()["kinds"], ["Book"])
        self.assertNotEqual(payload.headers["etag"], before)  # a kind change is a change

        nav = self.client.get("/api/navigation").json()
        by_id = {item["id"]: item for item in nav["items"]}
        self.assertEqual(by_id[book["id"]]["kinds"], ["Book"])
        self.assertEqual(by_id[place["id"]]["kinds"], ["Place to Visit", "BOOK"])

        listed = self.client.get("/api/kinds").json()
        self.assertEqual(listed["kinds"][0]["count"], 2)  # "Book" and "BOOK" are one kind
        self.assertIn(listed["kinds"][0]["kind"], {"Book", "BOOK"})
        self.assertIn("Restaurant", listed["common"])

        # The trash doesn't count.
        self.assertEqual(self.client.delete(f"/api/block-documents/{place['id']}").status_code, 204)
        self.assertEqual(self.client.get("/api/kinds").json()["kinds"], [{"kind": "Book", "count": 1}])

        # Clearing; unknown fields are still refused.
        self.assertEqual(self.set_kinds(book["id"], [])["kinds"], [])
        bad = self.client.patch(f"/api/block-documents/{book['id']}", json={"tags": ["x"]})
        self.assertEqual(bad.status_code, 422)

    def test_unchanged_kinds_dont_stamp_the_note(self) -> None:
        note = self.note("Noma", "New Nordic in Copenhagen")
        self.set_kinds(note["id"], ["Restaurant"])
        edited = self.client.get(f"/api/block-documents/{note['id']}").json()["updated_at"]
        self.set_kinds(note["id"], ["Restaurant"])  # the same kinds again: nothing to change
        self.assertEqual(self.client.get(f"/api/block-documents/{note['id']}").json()["updated_at"], edited)
        # A title change still works alongside.
        both = self.client.patch(f"/api/block-documents/{note['id']}", json={"title": "Noma", "kinds": ["Restaurant", "Place to Visit"]})
        self.assertEqual(both.json()["kinds"], ["Restaurant", "Place to Visit"])

    def test_search_by_kind(self) -> None:
        book = self.note("Gödel, Escher, Bach", "Strange loops and formal systems")
        film = self.note("Arrival", "A film about language and loops in time")
        self.set_kinds(book["id"], ["Book"])
        self.set_kinds(film["id"], ["Film & TV"])

        only = self.client.get("/api/unified-search", params={"q": "kind:book"}).json()
        self.assertEqual([r["document_id"] for r in only], [book["id"]])
        self.assertEqual(only[0]["matched"], ["kind"])

        loops = self.client.get("/api/unified-search", params={"q": "loops"}).json()
        self.assertEqual({r["document_id"] for r in loops}, {book["id"], film["id"]})
        filtered = self.client.get("/api/unified-search", params={"q": 'loops kind:"film & tv"'}).json()
        self.assertEqual({r["document_id"] for r in filtered}, {film["id"]})
        self.assertEqual(self.client.get("/api/unified-search", params={"q": "kind:recipe"}).json(), [])

    def test_mirror_front_matter_and_markdown_import(self) -> None:
        from app import documents

        note = self.note("Kyoto", "Temples and gardens")
        self.set_kinds(note["id"], ["Place to Visit"])
        documents.flush_mirrors()
        text = mirror_file(self.notes, note["id"]).read_text(encoding="utf-8")
        self.assertIn("kind:\n- Place to Visit\n", text)

        upload = self.client.post(
            "/api/markdown-import/files",
            files=[("files", ("Arrival.md", b"---\nkind: [Film & TV, film & tv]\n---\nVilleneuve\n", "text/markdown")),
                   ("files", ("GEB.md", b"---\nkinds: Book\n---\nHofstadter\n", "text/markdown")),
                   ("files", ("Plain.md", b"---\nkind: {nested: 1}\n---\nNo kind\n", "text/markdown"))],
        )
        self.assertEqual(upload.status_code, 200, upload.text)
        ids = {item["name"]: item["id"] for item in upload.json()["imported"]}
        doc = lambda name: self.client.get(f"/api/block-documents/{ids[name]}").json()
        self.assertEqual(doc("Arrival.md")["kinds"], ["Film & TV"])
        self.assertEqual(doc("GEB.md")["kinds"], ["Book"])
        self.assertEqual(doc("Plain.md")["kinds"], [])


class KindsManifestImportTests(_Base):
    """A manifest page's ``kinds`` (e.g. from twitter-bookmarks) become the note's kinds."""

    def kinds_of(self, guid: str) -> list[str]:
        return self.tree(guid)["kinds"]

    def with_kinds(self, values: dict[str, list[str]]) -> dict:
        manifest = copy.deepcopy(self.manifest)
        for section in manifest["notebooks"][0]["children"]:
            for entry in [section, *section.get("children", [])]:
                for page in entry.get("pages", []):
                    if page["id"] in values:
                        page["kinds"] = values[page["id"]]
        return manifest

    def set_here(self, guid: str, values: list[str]) -> None:
        block_store.update_document_metadata(self.db, self.doc_id(guid), kinds=kinds.normalize(values))

    def test_import_refresh_and_your_edits_win(self) -> None:
        self.run_import(self.with_kinds({P1: ["Book"], P2: ["Restaurant", "Place to Visit"]}))
        self.assertEqual(self.kinds_of(P1), ["Book"])
        self.assertEqual(self.kinds_of(P2), ["Restaurant", "Place to Visit"])

        # Same export again: nothing changes.
        again = self.run_import(self.with_kinds({P1: ["Book"], P2: ["Restaurant", "Place to Visit"]}))
        self.assertEqual(again["notebooks"][0]["pages_updated"], 0)

        # The source changes P1's kinds: the note follows (and counts as updated).
        changed = self.run_import(self.with_kinds({P1: ["Book", "Gift Idea"], P2: ["Restaurant", "Place to Visit"]}))
        self.assertEqual(self.kinds_of(P1), ["Book", "Gift Idea"])
        self.assertEqual(changed["notebooks"][0]["pages_updated"], 1)

        # Kinds changed here stay, whatever later imports say.
        self.set_here(P2, ["Restaurant"])
        self.run_import(self.with_kinds({P1: ["Book", "Gift Idea"], P2: ["Event"]}))
        self.assertEqual(self.kinds_of(P2), ["Restaurant"])

        # A manifest without kinds leaves them alone.
        self.run_import(self.manifest)
        self.assertEqual(self.kinds_of(P1), ["Book", "Gift Idea"])

    def test_manifest_kinds_are_cleaned(self) -> None:
        self.run_import(self.with_kinds({P1: [" book ", "Book", 3, "x" * 100]}))
        self.assertEqual(self.kinds_of(P1), ["book", "x" * kinds.MAX_LENGTH])
        self.assertTrue(onenote_import.SUPPORTED_FORMAT_VERSION == 1)  # an optional field: no version bump


if __name__ == "__main__":
    unittest.main()


class PackageImportTests(_Base):
    """A package another app wrote in the manifest format is not "from OneNote"."""

    def test_package_from_another_app_is_labelled_with_it(self) -> None:
        from app import documents

        manifest = copy.deepcopy(self.manifest)
        manifest["generator"] = {"name": "twitter-bookmarks", "version": "1.0.0"}
        self.run_import(manifest)
        with block_store.connection_scope(self.db) as connection:
            kinds_of_source = {r[0] for r in connection.execute("SELECT DISTINCT source_kind FROM documents")}
            row = connection.execute(
                "SELECT id FROM documents WHERE source_external_id = ?", (P1,)
            ).fetchone()
        self.assertEqual(kinds_of_source, {"package_import"})
        info = documents.document_info(self.db, row["id"])
        self.assertEqual((info["source"], info["source_app"]), ("package_import", "twitter-bookmarks"))
        # Importing it again refreshes the same notes (same keys), nothing duplicated.
        again = self.run_import(manifest)
        self.assertEqual(again["notebooks"][0]["pages_created"], 0)

    def test_onenote_stays_onenote(self) -> None:
        from app import documents

        self.run_import()
        info = documents.document_info(self.db, self.doc_id(P1))
        self.assertEqual((info["source"], info["source_app"]), ("onenote_import", None))

import json
import unittest
from tempfile import TemporaryDirectory
from pathlib import Path

from amstats.identity import decisions as d


def uid(n):
    return f"00000000-0000-4000-8000-{n:012d}"


def member(name, **changes):
    evidence = dict(normalization_version="1", title_key="test", artist_key="credit",
                    album_key=None, duration_ms=20000, explicit_flag=False,
                    version_label=None, isrc=None)
    return d.Member(d.Anchor("track", "library", name), evidence | changes)


def create(store, n, names="ab", kind="group", **kwargs):
    return d.create_decision(store, operation_id=uid(n), decision_id=uid(n), kind=kind,
                             scope="recording", members=list(map(member, names)),
                             base_revision=store.revision, **kwargs)[0]


class Decisions(unittest.TestCase):
    def setUp(self):
        self.empty = d.new_store(uid(1))

    def test_library_binding(self):
        with self.assertRaises(d.LibraryMismatch):
            d.replay(self.empty, d.AnchorIndex())
        with self.assertRaises(d.LibraryMismatch):
            d.replay(self.empty, d.AnchorIndex(), library_id=uid(2))

    def test_duplicate_and_retry(self):
        store = create(self.empty, 2)
        with self.assertRaises(d.OperationConflict):
            d.create_decision(store, operation_id=uid(3), decision_id=uid(2), kind="group",
                              scope="recording", members=list(map(member,"ab")), base_revision=1)
        self.assertEqual(create(store, 2), store)
        with self.assertRaises(d.OperationConflict):
            create(store, 2, "ac")
        self.assertEqual(d.parse_store(store.to_document()), store)

    def test_epoch(self):
        store = create(self.empty, 2)
        doc = store.to_document()
        self.assertEqual(doc["events"][0]["revision"], 1)
        with self.assertRaises(d.StaleRevision):
            d.parse_store(doc, expected_store_id=d.new_store(uid(1)).store_id, expected_revision=1)
        with self.assertRaises(d.StaleRevision):
            d.parse_store(doc, expected_store_id=store.store_id, expected_revision=0)

    def test_anchors(self):
        self.assertEqual(d.select_anchor("track", {"library":"a","apple_music":"b"},
                                        confirmed=True).namespace, "apple_music")
        self.assertIsNone(d.select_anchor("track", {"import_track":"a"}))
        self.assertIsNone(d.select_anchor("track", {"apple_music":"b"}))
        self.assertIsNone(d.select_anchor("track", {"daily_unknown":"1"}))
        self.assertEqual(d.select_anchor("track", {"daily_unknown":"1"},
                                        daily_only=True).external_id, "1")

    def test_tolerance(self):
        m = member("a")
        for delta in (-1001,-1000,1,1000,1001):
            idx = d.AnchorIndex([(m.anchor, 1, m.expected | {"duration_ms":20000+delta})])
            self.assertEqual(idx.resolve_member(m).status == "ok", abs(delta)<=1000)
        for change in (dict(explicit_flag=True), dict(normalization_version="2"),
                       dict(version_label="live"), dict(title_key=None)):
            idx = d.AnchorIndex([(m.anchor, 1, m.expected | change)])
            self.assertNotEqual(idx.resolve_member(m).status, "ok")

    def test_contract_document(self):
        text = (Path(__file__).resolve().parents[2]/"docs/phase6-decision-contract.md").read_text()
        example = text.split("### Schema (`schema_version = 1`)")[1].split("```json")[1].split("```")[0]
        doc = json.loads(example)
        self.assertEqual(d.parse_store(doc).to_document(), doc)

    def test_reordered_replay_transitive_block_and_undo(self):
        idx = d.AnchorIndex((member(k).anchor, v, member(k).expected)
                            for k, v in zip("abc", (3, 2, 1)))
        store = create(create(create(self.empty, 2), 3, "bc"), 4, "ac", "separate")
        result = d.replay(store, idx, library_id=uid(1))
        self.assertEqual([r.status for r in result.outcomes],
                         ["blocked_by_separate", "blocked_by_separate", "applied"])
        self.assertEqual(result.effective_groups[3], (3,))
        store, _ = d.revoke_decision(store, operation_id=uid(5), decision_id=uid(4),
                                     base_revision=3)
        restored = d.parse_store(store.to_document())
        self.assertEqual(d.replay(restored, idx, library_id=uid(1)).effective_groups[1], (1,2,3))

    def test_split_and_missing_member(self):
        idx = d.AnchorIndex()
        store = create(self.empty, 2, "abc", "split", partition=((0,1),(2,)))
        machine = dict.fromkeys("abc", 1)
        for k in "ab":
            idx.add(member(k).anchor, k, member(k).expected)
        def run():
            return d.replay(store, idx, library_id=uid(1), machine_groups=machine)
        self.assertEqual(run().outcomes[0].status, "deferred")
        self.assertEqual(run().effective_groups["a"], ("a","b","c"))
        idx.add(member("c").anchor, "c", member("c").expected)
        self.assertEqual(run().effective_groups["a"], ("a","b"))
        self.assertEqual(run().effective_groups["c"], ("c",))

    def test_playlist_position_and_evidence_enrichment(self):
        def anchor(n):
            return d.select_anchor("playlist_item", {"playlist_container":"p"},
                                   position=n, item_ref="i")
        data = dict(normalization_version="1", title_key="test", artist_key="test", item_ref="i")
        idx = d.AnchorIndex([(anchor(2), 1, data)])
        self.assertEqual(idx.resolve_member(d.Member(anchor(1), data)).status, "deferred")
        self.assertEqual(d.Anchor.from_document(anchor(1).to_document()), anchor(1))
        m = member("a", duration_ms=None, explicit_flag=None)
        idx.add(m.anchor, 2, member("a").expected)
        self.assertEqual(idx.resolve_member(m).status, "ok")

    def test_read_only_pinned_load(self):
        store = create(self.empty, 2)
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / "decisions.json"
            original = json.dumps(store.to_document())
            path.write_text(original)
            pins = dict(expected_store_id=store.store_id, expected_revision=store.revision)
            self.assertEqual(d.load_store(path, library_id=uid(1), **pins), store)
            with self.assertRaises(d.LibraryMismatch):
                d.load_store(path, library_id=uid(4), **pins)
            self.assertEqual(path.read_text(), original)
            replacement = create(d.new_store(uid(1)), 2)
            path.write_text(json.dumps(replacement.to_document()))
            with self.assertRaises(d.StaleRevision):
                d.load_store(path, library_id=uid(1), **pins)

    def test_invalid_history(self):
        store = create(create(self.empty, 2), 3, "bc")
        for change in ({"revision": 9}, {"event_id": uid(2)}, {"unknown": 1}):
            doc = store.to_document()
            doc["events"][1].update(change)
            with self.assertRaises(d.DecisionContractError):
                d.parse_store(doc)
        with self.assertRaises(d.StaleRevision):
            d.revoke_decision(store, operation_id=uid(4), decision_id=uid(2), base_revision=1)

    def test_machine_conflict_quarantines_whole_group(self):
        idx = d.AnchorIndex((member(k).anchor, k, member(k).expected) for k in "abc")
        store = create(self.empty, 2, "ac", "separate")
        result = d.replay(store, idx, library_id=uid(1), machine_groups=dict.fromkeys("abc", 1))
        self.assertEqual(result.effective_groups, {k: (k,) for k in "abc"})
        self.assertEqual(result.store_id, store.store_id)

    def test_move_track_out_of_separated_or_split_machine_group(self):
        idx = d.AnchorIndex((member(k).anchor, k, member(k).expected) for k in "abcd")
        # Repro A: separate(a, b) + group(b, c) on machine {a, b}
        store_a = create(create(self.empty, 2, "ab", "separate"), 3, "bc", "group")
        res_a = d.replay(store_a, idx, library_id=uid(1), machine_groups={"a": 1, "b": 1})
        self.assertEqual(res_a.outcomes[1].status, "applied")
        self.assertEqual(res_a.effective_groups["a"], ("a",))
        self.assertEqual(res_a.effective_groups["b"], ("b", "c"))
        # Repro B: split([a, b] | [c]) + group(c, d) on machine {a, b, c}
        store_b = create(create(self.empty, 2, "abc", "split", partition=((0, 1), (2,))), 3, "cd", "group")
        res_b = d.replay(store_b, idx, library_id=uid(1), machine_groups=dict.fromkeys("abc", 1))
        self.assertEqual(res_b.outcomes[1].status, "applied")
        self.assertEqual(res_b.effective_groups["a"], ("a", "b"))
        self.assertEqual(res_b.effective_groups["c"], ("c", "d"))

    def test_conflicting_splits_report_conflict_status(self):
        idx = d.AnchorIndex((member(k).anchor, k, member(k).expected) for k in "abc")
        s1 = create(self.empty, 2, "abc", "split", partition=((0, 1), (2,)))
        s2 = create(s1, 3, "abc", "split", partition=((0,), (1, 2)))
        res = d.replay(s2, idx, library_id=uid(1), machine_groups=dict.fromkeys("abc", 1))
        self.assertEqual([(o.kind, o.status, o.reason) for o in res.outcomes], [
            ("split", "conflict", "conflicting_splits"),
            ("split", "conflict", "conflicting_splits"),
        ])
        self.assertEqual(res.effective_groups, {k: (k,) for k in "abc"})

    def test_anchor_strips_whitespace(self):
        a = d.Anchor("playlist_item", "playlist_container", " p1 ", 1, " 999 ")
        self.assertEqual(a.external_id, "p1")
        self.assertEqual(a.item_ref, "999")
        selected = d.select_anchor("playlist_item", {"playlist_container": " p2 "},
                                   position=2, item_ref=" 888 ")
        self.assertEqual(selected.external_id, "p2")
        self.assertEqual(selected.item_ref, "888")

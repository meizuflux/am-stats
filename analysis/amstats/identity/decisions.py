"""Pure Phase 6 validation and replay. Only the application writes decision files."""
from __future__ import annotations

import json
import uuid
from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timezone
from itertools import combinations
from typing import Any, Iterable, Mapping

from amstats.identity.recording_identity import DURATION_TOLERANCE_MS, normalize_isrc
from amstats.ingestion.library import normalize_text

NAMESPACES = {
    "track": ("apple_music", "purchased", "library", "daily_unknown"),
    "album": ("catalog_album", "library_album"),
    "artist": ("catalog_artist", "library_artist"),
    "playlist_item": ("playlist_container", "playlist_imported"),
}
FIELDS = {
    "track": {"title_key", "artist_key", "album_key", "duration_ms", "version_label",
              "explicit_flag", "isrc"},
    "album": {"album_key"},
    "artist": {"name_key"},
    "playlist_item": {"title_key", "artist_key", "item_ref"},
}


class DecisionContractError(ValueError):
    pass


class StaleRevision(DecisionContractError):
    pass


class OperationConflict(DecisionContractError):
    pass


class LibraryMismatch(DecisionContractError):
    pass


def require(condition, message):
    if not condition:
        raise DecisionContractError(message)


def check_id(value):
    require(isinstance(value, str), "Expected UUID")
    try:
        parsed = uuid.UUID(value)
    except ValueError:
        raise DecisionContractError("Invalid UUID") from None
    require(str(parsed) == value and parsed.version == 4, "Expected canonical UUIDv4")
    return value


def text(value):
    require(isinstance(value, str) and value.strip(), "Expected nonempty text")
    return value.strip()


@dataclass(frozen=True)
class Anchor:
    entity: str
    namespace: str
    external_id: str
    position: int | None = None
    item_ref: str | None = None

    def __post_init__(self):
        require(self.namespace in NAMESPACES.get(self.entity, ()), "Invalid namespace")
        object.__setattr__(self, "external_id", text(self.external_id))
        if self.entity == "playlist_item":
            require(type(self.position) is int and self.position > 0, "Invalid position")
            object.__setattr__(self, "item_ref", text(self.item_ref))
        else:
            require(self.position is None and self.item_ref is None, "Unexpected position")

    def to_document(self):
        if self.entity == "playlist_item":
            return dict(entity=self.entity, playlist_namespace=self.namespace,
                        playlist_ref=self.external_id, position=self.position, item_ref=self.item_ref)
        return dict(entity=self.entity, namespace=self.namespace, external_id=self.external_id)

    @classmethod
    def from_document(cls, doc):
        if doc["entity"] == "playlist_item":
            anchor = cls(doc["entity"], doc["playlist_namespace"], doc["playlist_ref"],
                         doc["position"], doc["item_ref"])
        else:
            anchor = cls(doc["entity"], doc["namespace"], doc["external_id"])
        require(doc == anchor.to_document(), "Unexpected anchor fields")
        return anchor


def select_anchor(entity, identifiers, *, confirmed=False, daily_only=False,
                  position=None, item_ref=None):
    """confirmed denotes verified library placement; daily_only requires conflict-free credit."""
    for namespace in NAMESPACES.get(entity, ()):
        if entity == "track":
            if namespace == "daily_unknown":
                if daily_only is not True or confirmed:
                    continue
            elif confirmed is not True:
                continue
        if entity == "playlist_item" and (not item_ref or type(position) is not int or position < 1):
            return None
        raw = identifiers.get(namespace)
        if raw is None:
            continue
        values = raw if isinstance(raw, (list, tuple, set)) else [raw]
        ids = {v.strip() for v in values if isinstance(v, str) and v.strip()}
        if len(ids) == 1:
            return Anchor(entity, namespace, ids.pop(), position, item_ref)
    return None


def evidence(anchor, values):
    required = FIELDS[anchor.entity] | {"normalization_version"}
    optional = set()
    if anchor.namespace == "daily_unknown":
        optional.add("track_reference")
    if anchor.entity == "album":
        optional.add("release_year")
    require(isinstance(values, Mapping) and required <= set(values) <= required | optional,
            "Invalid evidence fields")
    result = dict(values)
    if anchor.namespace == "daily_unknown":
        require(result["album_key"] is None, "Daily-only anchor cannot assert an album")
    text(result["normalization_version"])
    if anchor.entity == "playlist_item":
        require(result["item_ref"] == anchor.item_ref, "Item mismatch")
    for key, value in values.items():
        if value is None:
            continue
        if key in ("duration_ms", "release_year"):
            require(type(value) is int and value >= 0, "Invalid number")
        elif key == "explicit_flag":
            require(type(value) is bool, "Invalid explicit flag")
        elif key == "isrc":
            result[key] = normalize_isrc(text(value))
            require(result[key], "Invalid ISRC")
        elif key.endswith("_key") or key == "version_label":
            result[key] = normalize_text(text(value))
        else:
            text(value)
    return result


@dataclass(frozen=True)
class Member:
    anchor: Anchor
    expected: dict

    def __post_init__(self):
        object.__setattr__(self, "expected", evidence(self.anchor, self.expected))

    def to_document(self):
        return dict(anchor=self.anchor.to_document(), expected_evidence=dict(self.expected))

    @classmethod
    def from_document(cls, doc):
        require(set(doc) == {"anchor", "expected_evidence"}, "Invalid member")
        return cls(Anchor.from_document(doc["anchor"]), doc["expected_evidence"])


@dataclass(frozen=True)
class MemberResolution:
    status: str
    target: Any = None
    reason: str | None = None


class AnchorIndex:
    def __init__(self, entries=()):
        self.entries = defaultdict(list)
        for entry in entries:
            self.add(*entry)

    def add(self, anchor, target, current):
        require(target is not None, "Missing target")
        pair = target, evidence(anchor, current)
        if pair not in self.entries[anchor]:
            self.entries[anchor].append(pair)

    def resolve_member(self, member):
        matches = self.entries.get(member.anchor, ())
        if not matches and member.anchor.entity == "playlist_item":
            a = member.anchor
            if any((x.namespace, x.external_id, x.item_ref) == (a.namespace, a.external_id, a.item_ref)
                   for x in self.entries):
                return MemberResolution("deferred", reason="position_shifted")
        if len(matches) != 1:
            return MemberResolution("deferred", reason="ambiguous" if matches else "missing")
        target, current = matches[0]
        for key, old in member.expected.items():
            new = current.get(key)
            if old == new:
                continue
            if old is None and key in {"duration_ms", "explicit_flag", "isrc"}:
                continue
            if key == "duration_ms" and new is not None and abs(new-old) <= DURATION_TOLERANCE_MS:
                continue
            return MemberResolution("deferred", reason=key)
        return MemberResolution("ok", target)


def now():
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")


@dataclass(frozen=True)
class CorrectionStore:
    library_id: str
    store_id: str
    revision: int
    updated_at: str
    history: tuple[str, ...]

    def to_document(self):
        return dict(schema_version=1, library_id=self.library_id, store_id=self.store_id,
                    revision=self.revision, updated_at=self.updated_at,
                    events=[json.loads(row) for row in self.history])


def new_store(library_id):
    return CorrectionStore(check_id(library_id), str(uuid.uuid4()), 0, now(), ())


def validate_event(event, active):
    op = event["op"]
    fields = {"op", "revision", "event_id", "created_at"}
    if op == "retract":
        require(set(event) == fields | {"target_event_id"}, "Invalid retraction")
        target = event["target_event_id"]
        require(target in active, "Inactive target")
        active.remove(target)
        return
    if op == "split":
        fields.update(("keep", "eject"))
        if "detach_each" in event:
            fields.add("detach_each")
            require(type(event["detach_each"]) is bool, "Invalid detach flag")
        require(all(isinstance(event[k], list) and event[k] for k in ("keep", "eject")),
                "Invalid split")
        rows = event["keep"] + event["eject"]
    else:
        require(op in ("group", "separate", "skip"), "Unknown event")
        fields.add("members")
        rows = event["members"]
    require(set(event) == fields and isinstance(rows, list) and len(rows) >= 2, "Invalid event")
    require(op != "separate" or len(rows) == 2, "Expected pair")
    anchors = {Member.from_document(row).anchor for row in rows}
    require(len(anchors) == len(rows) and all(a.entity == "track" for a in anchors),
            "Expected distinct track anchors")
    active.add(event["event_id"])


def parse_store(doc, *, expected_store_id=None, expected_revision=None):
    try:
        require(set(doc) == {"schema_version", "library_id", "store_id", "revision",
                             "updated_at", "events"}, "Invalid store fields")
        require(type(doc["schema_version"]) is int and doc["schema_version"] == 1, "Wrong schema")
        library = check_id(doc["library_id"])
        epoch = check_id(doc["store_id"])
        rev = doc["revision"]
        require(isinstance(doc["events"], list) and type(rev) is int and rev == len(doc["events"]),
                "Invalid revision")
        if expected_store_id is not None or expected_revision is not None:
            if epoch != expected_store_id or type(expected_revision) is not int or rev != expected_revision:
                raise StaleRevision("decision_revision_mismatch")
        seen, active, history = set(), set(), []
        for i, event in enumerate(doc["events"], 1):
            eid = check_id(event["event_id"])
            if eid in seen:
                raise OperationConflict("Duplicate event ID")
            seen.add(eid)
            require(type(event["revision"]) is int and event["revision"] == i, "Revision gap")
            validate_event(event, active)
            history.append(json.dumps(event, sort_keys=True))
        for stamp in [doc["updated_at"], *(e["created_at"] for e in doc["events"])]:
            require(datetime.fromisoformat(text(stamp)).tzinfo is not None, "Expected timestamp")
        return CorrectionStore(library, epoch, rev, doc["updated_at"], tuple(history))
    except DecisionContractError:
        raise
    except (TypeError, ValueError, KeyError, AttributeError):
        raise DecisionContractError("Invalid decision document") from None


def load_store(path, *, library_id, expected_store_id, expected_revision):
    require(expected_store_id is not None and expected_revision is not None, "Missing revision pin")
    store = parse_store(json.loads(path.read_text(encoding="utf-8")),
                        expected_store_id=expected_store_id, expected_revision=expected_revision)
    if store.library_id != library_id:
        raise LibraryMismatch("Wrong library")
    return store


def append_event(store, payload, base_revision):
    """In-memory model only. Intent identity and retry identity are the same UUID."""
    doc = store.to_document()
    for row in doc["events"]:
        if row["event_id"] == payload["event_id"]:
            prior = {k: v for k, v in row.items() if k not in ("revision", "created_at")}
            if json.dumps(payload, sort_keys=True) != json.dumps(prior, sort_keys=True):
                raise OperationConflict("Event ID reused")
            return store, row["revision"]
    if type(base_revision) is not int or base_revision != store.revision:
        raise StaleRevision("decision_revision_mismatch")
    doc["revision"] += 1
    doc["updated_at"] = now()
    doc["events"].append(dict(payload, revision=doc["revision"], created_at=doc["updated_at"]))
    return parse_store(doc), doc["revision"]


def create_decision(store, *, operation_id, decision_id, kind, scope, members, base_revision,
                    partition=None):
    if operation_id != decision_id:
        raise OperationConflict("The contract uses one event ID")
    require(scope == "recording", "Unsupported scope")
    rows = [member.to_document() for member in members]
    payload = dict(event_id=operation_id, op=kind)
    if kind == "split":
        require(partition and len(partition) >= 2 and
                sorted(i for side in partition for i in side) == list(range(len(rows))) and
                (len(partition) == 2 or all(len(side) == 1 for side in partition[1:])),
                "Invalid partition")
        payload.update(keep=[rows[i] for i in partition[0]],
                       eject=[rows[i] for side in partition[1:] for i in side],
                       detach_each=len(partition) > 2)
    else:
        require(partition is None, "Unexpected partition")
        payload["members"] = rows
    return append_event(store, payload, base_revision)


def revoke_decision(store, *, operation_id, decision_id, base_revision):
    return append_event(store, dict(event_id=operation_id, op="retract",
                                    target_event_id=decision_id), base_revision)


@dataclass(frozen=True)
class DecisionOutcome:
    decision_id: str
    kind: str
    status: str
    reason: str | None = None
    targets: tuple[Any, ...] = ()


@dataclass(frozen=True)
class ReplayResult:
    library_id: str
    store_id: str
    revision: int
    outcomes: tuple[DecisionOutcome, ...]
    effective_groups: dict[Any, tuple[Any, ...]]


class _UnionFind:
    def __init__(self, nodes: Iterable[Any]) -> None:
        self.parent = {node: node for node in nodes}

    def find(self, node: Any) -> Any:
        parent = self.parent.setdefault(node, node)
        while parent != self.parent[parent]:
            self.parent[parent] = self.parent[self.parent[parent]]
            parent = self.parent[parent]
        return parent

    def union(self, left: Any, right: Any) -> None:
        a, b = self.find(left), self.find(right)
        if a != b:
            if str(a) <= str(b):
                self.parent[b] = a
            else:
                self.parent[a] = b


def _sort_targets(targets: Iterable[Any]) -> tuple[Any, ...]:
    return tuple(sorted(targets, key=lambda item: str(item)))


def replay(store, index, *, library_id=None, machine_groups=None):
    """Resolve complete events, then apply cannot-links before manual grouping."""
    if not library_id or library_id != store.library_id:
        raise LibraryMismatch("Explicit matching library required")
    events = store.to_document()["events"]
    revoked = {e["target_event_id"] for e in events if e["op"] == "retract"}
    machine = defaultdict(set)
    nodes = set(machine_groups or {})
    for node, group in (machine_groups or {}).items():
        if group is not None:
            machine[group].add(node)
    outcomes, groups, splits = {}, {}, defaultdict(list)
    separate = []
    for event in events:
        eid, op = event["event_id"], event["op"]
        if op == "retract" or eid in revoked:
            outcomes[eid] = DecisionOutcome(eid, op, "applied" if op == "retract" else "retracted")
            continue
        rows = event["keep"] + event["eject"] if op == "split" else event["members"]
        resolved = [index.resolve_member(Member.from_document(row)) for row in rows]
        reason = next((r.reason for r in resolved if r.status != "ok"), None)
        targets = tuple(r.target for r in resolved)
        if reason or len(set(targets)) != len(targets):
            outcomes[eid] = DecisionOutcome(eid, op, "deferred", reason or "duplicate_target")
            continue
        if op == "split":
            key = (machine_groups or {}).get(targets[0])
            if key is None or machine[key] != set(targets):
                outcomes[eid] = DecisionOutcome(eid, op, "deferred", "group_changed")
                continue
            boundary = len(event["keep"])
            parts = [targets[:boundary], targets[boundary:]]
            if event.get("detach_each"):
                parts = [parts[0]] + [(t,) for t in parts[1]]
            splits[key].append((eid, parts))
            for left, right in combinations(parts, 2):
                separate.extend((x, y) for x in left for y in right)
        elif op == "separate":
            separate.append(targets)
        elif op == "group":
            groups[eid] = targets
        nodes.update(targets)
        outcomes[eid] = DecisionOutcome(eid, op, "skipped" if op == "skip" else "applied",
                                        targets=_sort_targets(targets))

    def components(parts):
        union = _UnionFind(nodes)
        for part in parts:
            first, *others = part
            for other in others:
                union.union(first, other)
        return union

    # Resolve surviving machine components after applying separate/split
    # quarantines before testing manual group proposals for conflicts.
    surviving_machine = []
    for key, members in machine.items():
        if not any(a in members and b in members for a, b in separate):
            surviving_machine.append(members)
        elif len(splits[key]) == 1:
            split_eid, parts = splits[key][0]
            if not any(a in part and b in part for part in parts for a, b in separate):
                surviving_machine.extend(parts)
            else:
                outcomes[split_eid] = DecisionOutcome(
                    split_eid, "split", "conflict", "conflicting_separate",
                    targets=outcomes[split_eid].targets,
                )
        elif len(splits[key]) > 1:
            for split_eid, _ in splits[key]:
                outcomes[split_eid] = DecisionOutcome(
                    split_eid, "split", "conflict", "conflicting_splits",
                    targets=outcomes[split_eid].targets,
                )
        # Otherwise quarantine the whole ambiguous component as standalone tracks.

    # Drop all touching group proposals together, independent of event order.
    for baseline in ([], surviving_machine):
        union = components([*baseline, *groups.values()])
        conflicts = {union.find(a) for a, b in separate if union.find(a) == union.find(b)}
        for eid, targets in list(groups.items()):
            if union.find(targets[0]) in conflicts:
                outcomes[eid] = DecisionOutcome(eid, "group", "blocked_by_separate")
                del groups[eid]

    union = components([*surviving_machine, *groups.values()])
    grouped = defaultdict(list)
    for target in nodes:
        grouped[union.find(target)].append(target)
    effective = {}
    for members in grouped.values():
        ordered = _sort_targets(members)
        for target in members:
            effective[target] = ordered
    return ReplayResult(library_id, store.store_id, store.revision, tuple(outcomes.values()), effective)

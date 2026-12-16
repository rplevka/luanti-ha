import sqlite3
from dataclasses import dataclass


@dataclass(frozen=True)
class WorldRecord:
    uuid: str
    name: str
    display_name: str | None
    mod_version: str
    blocked: bool
    first_seen: int
    last_seen: int


@dataclass(frozen=True)
class ControlRecord:
    world_uuid: str
    control_id: str
    kind: str
    label: str
    state_topic: str | None


def _world_from_row(row: sqlite3.Row) -> WorldRecord:
    return WorldRecord(
        uuid=row["uuid"],
        name=row["name"],
        display_name=row["display_name"],
        mod_version=row["mod_version"],
        blocked=bool(row["blocked"]),
        first_seen=row["first_seen"],
        last_seen=row["last_seen"],
    )


def _control_from_row(row: sqlite3.Row) -> ControlRecord:
    return ControlRecord(
        world_uuid=row["world_uuid"],
        control_id=row["control_id"],
        kind=row["kind"],
        label=row["label"],
        state_topic=row["state_topic"],
    )


def get_world(conn: sqlite3.Connection, uuid: str) -> WorldRecord | None:
    row = conn.execute("SELECT * FROM worlds WHERE uuid = ?", (uuid,)).fetchone()
    return _world_from_row(row) if row is not None else None


def upsert_world(
    conn: sqlite3.Connection, uuid: str, name: str, mod_version: str, now: int
) -> WorldRecord:
    conn.execute(
        """
        INSERT INTO worlds (uuid, name, display_name, mod_version, blocked, first_seen, last_seen)
        VALUES (?, ?, NULL, ?, 0, ?, ?)
        ON CONFLICT(uuid) DO UPDATE SET
            name = excluded.name,
            mod_version = excluded.mod_version,
            last_seen = excluded.last_seen
        """,
        (uuid, name, mod_version, now, now),
    )
    world = get_world(conn, uuid)
    assert world is not None
    return world


def rename_world(
    conn: sqlite3.Connection, uuid: str, display_name: str | None
) -> WorldRecord | None:
    cursor = conn.execute(
        "UPDATE worlds SET display_name = ? WHERE uuid = ?", (display_name, uuid)
    )
    if cursor.rowcount == 0:
        return None
    return get_world(conn, uuid)


def set_blocked(conn: sqlite3.Connection, uuid: str, blocked: bool) -> bool:
    cursor = conn.execute(
        "UPDATE worlds SET blocked = ? WHERE uuid = ?", (1 if blocked else 0, uuid)
    )
    return cursor.rowcount > 0


def list_worlds(conn: sqlite3.Connection) -> list[WorldRecord]:
    rows = conn.execute(
        "SELECT * FROM worlds ORDER BY first_seen, uuid"
    ).fetchall()
    return [_world_from_row(row) for row in rows]


def list_controls(conn: sqlite3.Connection, uuid: str) -> list[ControlRecord]:
    rows = conn.execute(
        "SELECT * FROM controls WHERE world_uuid = ? ORDER BY control_id", (uuid,)
    ).fetchall()
    return [_control_from_row(row) for row in rows]


def upsert_control(
    conn: sqlite3.Connection,
    world_uuid: str,
    control_id: str,
    kind: str,
    label: str,
    state_topic: str | None,
) -> None:
    conn.execute(
        """
        INSERT INTO controls (world_uuid, control_id, kind, label, state_topic)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT(world_uuid, control_id) DO UPDATE SET
            kind = excluded.kind,
            label = excluded.label,
            state_topic = excluded.state_topic
        """,
        (world_uuid, control_id, kind, label, state_topic),
    )


def delete_control(
    conn: sqlite3.Connection, world_uuid: str, control_id: str
) -> None:
    conn.execute(
        "DELETE FROM controls WHERE world_uuid = ? AND control_id = ?",
        (world_uuid, control_id),
    )


def list_discovery(conn: sqlite3.Connection, uuid: str) -> dict[str, str]:
    rows = conn.execute(
        "SELECT topic, payload FROM discovery_topics WHERE world_uuid = ?", (uuid,)
    ).fetchall()
    return {row["topic"]: row["payload"] for row in rows}


def set_discovery(
    conn: sqlite3.Connection, world_uuid: str, topic: str, payload: str
) -> None:
    conn.execute(
        """
        INSERT INTO discovery_topics (world_uuid, topic, payload)
        VALUES (?, ?, ?)
        ON CONFLICT(world_uuid, topic) DO UPDATE SET payload = excluded.payload
        """,
        (world_uuid, topic, payload),
    )


def delete_discovery(
    conn: sqlite3.Connection, world_uuid: str, topic: str
) -> None:
    conn.execute(
        "DELETE FROM discovery_topics WHERE world_uuid = ? AND topic = ?",
        (world_uuid, topic),
    )


def clear_world_contents(conn: sqlite3.Connection, uuid: str) -> None:
    conn.execute("DELETE FROM controls WHERE world_uuid = ?", (uuid,))
    conn.execute("DELETE FROM discovery_topics WHERE world_uuid = ?", (uuid,))


def add_pending_clear(conn: sqlite3.Connection, topic: str) -> None:
    conn.execute("INSERT OR IGNORE INTO pending_clears (topic) VALUES (?)", (topic,))


def remove_pending_clear(conn: sqlite3.Connection, topic: str) -> None:
    conn.execute("DELETE FROM pending_clears WHERE topic = ?", (topic,))


def list_pending_clears(conn: sqlite3.Connection) -> list[str]:
    rows = conn.execute("SELECT topic FROM pending_clears ORDER BY topic").fetchall()
    return [row["topic"] for row in rows]

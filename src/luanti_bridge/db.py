import sqlite3
import threading
from collections.abc import Iterator
from contextlib import contextmanager


_SCHEMA = """
CREATE TABLE IF NOT EXISTS worlds (
    uuid TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    display_name TEXT,
    mod_version TEXT NOT NULL,
    blocked INTEGER NOT NULL DEFAULT 0,
    first_seen INTEGER NOT NULL,
    last_seen INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS controls (
    world_uuid TEXT NOT NULL REFERENCES worlds(uuid) ON DELETE CASCADE,
    control_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    label TEXT NOT NULL,
    state_topic TEXT,
    PRIMARY KEY (world_uuid, control_id)
);
CREATE TABLE IF NOT EXISTS discovery_topics (
    world_uuid TEXT NOT NULL REFERENCES worlds(uuid) ON DELETE CASCADE,
    topic TEXT NOT NULL,
    payload TEXT NOT NULL,
    PRIMARY KEY (world_uuid, topic)
);
CREATE TABLE IF NOT EXISTS pending_clears (
    topic TEXT PRIMARY KEY
);
"""


class Database:
    def __init__(self, path: str):
        self._path = path
        self._lock = threading.RLock()
        self._conn: sqlite3.Connection | None = None
        self._tx_depth = 0

    def _connection(self) -> sqlite3.Connection:
        if self._conn is None:
            conn = sqlite3.connect(
                self._path, check_same_thread=False, isolation_level=None
            )
            conn.row_factory = sqlite3.Row
            conn.execute("PRAGMA foreign_keys = ON")
            if self._path != ":memory:":
                conn.execute("PRAGMA journal_mode = WAL")
                conn.execute("PRAGMA synchronous = NORMAL")
            self._conn = conn
        return self._conn

    def initialize(self) -> None:
        with self._lock:
            self._connection().executescript(_SCHEMA)

    @contextmanager
    def read(self) -> Iterator[sqlite3.Connection]:
        with self._lock:
            yield self._connection()

    @contextmanager
    def transaction(self) -> Iterator[sqlite3.Connection]:
        with self._lock:
            conn = self._connection()
            outermost = self._tx_depth == 0
            if outermost:
                conn.execute("BEGIN IMMEDIATE")
            self._tx_depth += 1
            try:
                yield conn
            except BaseException:
                self._tx_depth -= 1
                if outermost:
                    conn.execute("ROLLBACK")
                raise
            else:
                self._tx_depth -= 1
                if outermost:
                    conn.execute("COMMIT")

    def close(self) -> None:
        with self._lock:
            if self._conn is not None:
                self._conn.close()
                self._conn = None
            self._tx_depth = 0

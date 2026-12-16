# Luanti MQTT Bridge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a standalone FastAPI bridge and Luanti mod that publish world telemetry and control bridge-owned blocks through MQTT discovery in Home Assistant, with honest availability and retained-topic cleanup.

**Architecture:** The Luanti mod POSTs world and control state to the bridge on a fixed timer and receives queued commands in each response. The bridge keeps runtime state in memory, persists worlds, controls, discovery payloads, and pending clears in SQLite, and publishes MQTT discovery, retained state, availability, and bridge status from one MQTT client. Home Assistant uses only its MQTT integration.

**Tech Stack:** Python 3.12, FastAPI, Pydantic 2, paho-mqtt 2, sqlite3, pytest, lupa; Luanti server mod in Lua; Home Assistant MQTT discovery.

**Spec:** `docs/superpowers/specs/2026-12-16-luanti-mqtt-bridge-design.md`

## Global Constraints

- Work in `/workspace/luanti-bridge`. Do not modify `/workspace/luanti-timebox`.
- Runtime floor: Python 3.12+, Luanti 5.8.0+ (tested on 5.18.x), Home Assistant 2024.1+ with MQTT integration. Mesecons is optional and detected at runtime.
- Environment variables and defaults: `BRIDGE_TOKEN` required; `ADMIN_TOKEN` required; `MQTT_HOST=localhost`; `MQTT_PORT=1883`; `MQTT_USERNAME=""`; `MQTT_PASSWORD=""`; `MQTT_TLS=false`; `MQTT_CA_FILE` unset; `DISCOVERY_PREFIX=homeassistant`; `BASE_TOPIC=luanti-bridge`; `WORLD_TIMEOUT_SECONDS=15`; `COMMAND_TTL_SECONDS=10`; `DB_PATH=/data/bridge.db`.
- Limits: 64 players per sync; 128 controls per world total (bridge blocks plus virtual switches); labels 1 to 80 characters; `time_of_day` in `[0, 1)`; sync interval 1 to 10 seconds, default 2; retry backoff starts at 2 s, doubles, caps at 60 s.
- Control ID grammar: `b_(m?\d+)_(m?\d+)_(m?\d+)` for blocks and `s_[a-z0-9_]{1,40}` for virtual switches; maximum 64 characters.
- MQTT defaults: base topic `luanti-bridge`, discovery prefix `homeassistant`. World state, control state, availability, bridge status, and discovery configs are retained. Command topics are not retained, and retained incoming command messages are ignored.
- Availability on every entity: list containing bridge `<base>/status` and world `<base>/worlds/<uuid>/availability`, `availability_mode: "all"`, payloads `online` and `offline`.
- Commands: `ON`/`OFF` for lever, switch, lamp; `OPEN`/`CLOSE` for blinds; `PRESS` for button. No optimistic state. No commands queued for offline worlds.
- Auth: constant-time bearer comparison. Mod token and admin token are separate. Only `GET /healthz` is unauthenticated.
- Persisted docs, code comments, and commit messages are professional prose. No secrets are logged.
- Tests must pass without a real broker, Luanti binary, or Home Assistant instance. Use `pytest` and Lua tests through `lupa`.

## Review Focus

The following input classes and failure modes are most likely to break real deployments; each has an owning test below.

1. A command targets a block in an unloaded chunk or against a replaced node: mod must not acknowledge, service retries until TTL, and reported state stays unchanged (Task 12).
2. A Lua virtual switch getter errors or returns non-boolean, or its setter returns explicit `false` or raises: sync must still succeed, last known state is reported, failed commands are not acknowledged (Task 11).
3. A world restarts, crosses the watchdog timeout, or gets a new session ID while commands are queued: stale commands must not fire after restart (Tasks 6, 7, 11).
4. The broker reconnects or the bridge restarts with retained data lost, including worlds that never sync again: stored discovery and current state must be republished and availability reset (Task 7).
5. A block is dug, a control changes kind or label, or a world is blocked while still syncing: old discovery and state topics must be cleared, buttons have no state topic, and blocked sync returns `410 world_blocked` without recreating entities (Tasks 6, 7, 12).
6. Auth or payload boundary violations: wrong or missing token, blocked world, duplicate control IDs over 128 controls, 64+ players, bad UUIDs, button with state, non-boolean state, bad IDs (Tasks 3, 7, 9).
7. A world UUID is reset for cloning: local UUID changes and syncs immediately, while the old UUID and its device remain untouched in the bridge (Tasks 10, 11).

---

### Task 1: Repository Scaffold and Configuration

**Files:**
- Create: `.gitignore`, `pyproject.toml`, `src/luanti_bridge/__init__.py`, `src/luanti_bridge/config.py`, `tests/test_config.py`

**Interfaces:**
- Consumes: none.
- Produces: `Settings` frozen dataclass with fields `db_path`, `bridge_token`, `admin_token`, `mqtt_host`, `mqtt_port`, `mqtt_username`, `mqtt_password`, `mqtt_tls`, `mqtt_ca_file`, `discovery_prefix`, `base_topic`, `world_timeout_seconds`, `command_ttl_seconds`. Classmethod `Settings.from_env(env: Mapping[str, str] | None = None) -> Settings`. Helper `normalize_topic_path(field_name: str, value: str, default: str) -> str`.

- [ ] **Step 1: Initialize the project and write the failing config tests**

Run: `cd /workspace/luanti-bridge && git init` if `.git` is absent.

Create `pyproject.toml`:

```toml
[build-system]
requires = ["setuptools>=69"]
build-backend = "setuptools.build_meta"

[project]
name = "luanti-bridge"
version = "0.1.0"
description = "Bridge Luanti worlds to Home Assistant over MQTT"
requires-python = ">=3.12"
dependencies = [
    "fastapi>=0.115,<1",
    "uvicorn[standard]>=0.30,<1",
    "paho-mqtt>=2.0",
    "pydantic>=2,<3",
]

[project.optional-dependencies]
dev = ["pytest>=8", "httpx>=0.27", "lupa>=2"]

[tool.setuptools.packages.find]
where = ["src"]

[tool.setuptools.package-data]
luanti_bridge = ["static/*"]

[tool.pytest.ini_options]
testpaths = ["tests"]
```

Create `.gitignore` with `__pycache__/`, `*.pyc`, `.venv/`, `.pytest_cache/`, `data/`, `*.egg-info/`, `dist/`, `build/`, `.env`.

Write `tests/test_config.py` with these tests:

```python
import pytest
from luanti_bridge.config import Settings, normalize_topic_path


def test_defaults_and_exact_env_fields():
    s = Settings.from_env({"BRIDGE_TOKEN": "bridge", "ADMIN_TOKEN": "admin"})
    assert s == Settings(
        db_path="/data/bridge.db",
        bridge_token="bridge",
        admin_token="admin",
        mqtt_host="localhost",
        mqtt_port=1883,
        mqtt_username="",
        mqtt_password="",
        mqtt_tls=False,
        mqtt_ca_file=None,
        discovery_prefix="homeassistant",
        base_topic="luanti-bridge",
        world_timeout_seconds=15,
        command_ttl_seconds=10,
    )


def test_overrides_tls_and_nested_topics():
    s = Settings.from_env({
        "BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "DB_PATH": "/tmp/x.db",
        "MQTT_HOST": "broker", "MQTT_PORT": "1884", "MQTT_USERNAME": "u",
        "MQTT_PASSWORD": "p", "MQTT_TLS": "true", "MQTT_CA_FILE": "/ca.pem",
        "DISCOVERY_PREFIX": "/ha/discovery/", "BASE_TOPIC": " luanti/bridge ",
        "WORLD_TIMEOUT_SECONDS": "20", "COMMAND_TTL_SECONDS": "7",
    })
    assert s.mqtt_host == "broker" and s.mqtt_port == 1884 and s.mqtt_tls is True
    assert s.mqtt_ca_file == "/ca.pem"
    assert s.discovery_prefix == "ha/discovery" and s.base_topic == "luanti/bridge"
    assert s.world_timeout_seconds == 20 and s.command_ttl_seconds == 7


@pytest.mark.parametrize("env,message", [
    ({"ADMIN_TOKEN": "a"}, "BRIDGE_TOKEN"),
    ({"BRIDGE_TOKEN": "b"}, "ADMIN_TOKEN"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "MQTT_PORT": "0"}, "MQTT_PORT"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "MQTT_PORT": "70000"}, "MQTT_PORT"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "MQTT_TLS": "maybe"}, "MQTT_TLS"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "BASE_TOPIC": "bad topic!"}, "BASE_TOPIC"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "DISCOVERY_PREFIX": "///"}, "DISCOVERY_PREFIX"),
    ({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a", "WORLD_TIMEOUT_SECONDS": "0"}, "WORLD_TIMEOUT_SECONDS"),
])


def test_invalid_settings_raise(env, message):
    with pytest.raises(ValueError, match=message):
        Settings.from_env(env)


def test_normalize_topic_path():
    assert normalize_topic_path("BASE_TOPIC", "/luanti/bridge/", "x") == "luanti/bridge"
    assert normalize_topic_path("BASE_TOPIC", "", "luanti-bridge") == "luanti-bridge"
    with pytest.raises(ValueError, match="BASE_TOPIC"):
        normalize_topic_path("BASE_TOPIC", "a//b", "x")
```

- [ ] **Step 2: Run the tests and verify failure**

Run: `cd /workspace/luanti-bridge && python -m pip install -e '.[dev]' && pytest tests/test_config.py -v`
Expected: FAIL with `ModuleNotFoundError: No module named 'luanti_bridge'`.

- [ ] **Step 3: Implement `src/luanti_bridge/config.py` and package init**

Rules:
- `Settings.from_env` reads only the exact variable names in Global Constraints. Empty optional values use defaults; empty `MQTT_CA_FILE` becomes `None`.
- Required tokens are not stripped: empty string raises `ValueError("BRIDGE_TOKEN is required")` or `ValueError("ADMIN_TOKEN is required")`.
- Integers: `MQTT_PORT` 1 to 65535; `WORLD_TIMEOUT_SECONDS` and `COMMAND_TTL_SECONDS` positive. Invalid values raise `ValueError("<NAME> ...")`.
- `MQTT_TLS`: case-insensitive `1,true,yes,on` -> True; `0,false,no,off` or unset -> False; anything else raises `ValueError("MQTT_TLS must be a boolean")`.
- `normalize_topic_path`: strip surrounding whitespace and `/`; default if empty; split on `/`; reject empty segments (so `a//b` fails), segments longer than 64, or segments not matching `^[A-Za-z0-9_-]+$`; raise `ValueError` naming the env field. Return joined path.

Create `src/luanti_bridge/__init__.py` with `__version__ = "0.1.0"`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_config.py -v`
Expected: all tests pass.

- [ ] **Step 5: Commit**

```bash
git add pyproject.toml .gitignore src/luanti_bridge/__init__.py src/luanti_bridge/config.py tests/test_config.py
git commit -m "feat: scaffold bridge project and configuration"
```

---

### Task 2: SQLite Database and Registry

**Files:**
- Create: `src/luanti_bridge/errors.py`, `src/luanti_bridge/db.py`, `src/luanti_bridge/registry.py`, `tests/test_db.py`, `tests/test_registry.py`
- Test: `tests/test_db.py`, `tests/test_registry.py`

**Interfaces:**
- Consumes: none.
- Produces:
  - `errors.ApiError(status_code: int, code: str, **extra)` with attributes `status_code`, `code`, `extra`.
  - `db.Database(path: str)` with `initialize()`, `read()` context manager, `transaction()` context manager, `close()`. SQLite foreign keys ON; WAL for non-memory paths; `":memory:"` supported.
  - `registry.WorldRecord(uuid, name, display_name, mod_version, blocked, first_seen, last_seen)` frozen dataclass.
  - `registry.ControlRecord(world_uuid, control_id, kind, label, state_topic: str | None)` frozen dataclass.
  - `registry.get_world(conn, uuid) -> WorldRecord | None`
  - `registry.upsert_world(conn, uuid, name, mod_version, now) -> WorldRecord`
  - `registry.rename_world(conn, uuid, display_name) -> WorldRecord | None`
  - `registry.set_blocked(conn, uuid, blocked: bool) -> bool`
  - `registry.list_worlds(conn) -> list[WorldRecord]`
  - `registry.list_controls(conn, uuid) -> list[ControlRecord]` sorted by `control_id`
  - `registry.upsert_control(conn, world_uuid, control_id, kind, label, state_topic) -> None`
  - `registry.delete_control(conn, world_uuid, control_id) -> None`
  - `registry.list_discovery(conn, uuid) -> dict[str, str]` mapping config topic to payload
  - `registry.set_discovery(conn, world_uuid, topic, payload) -> None`
  - `registry.delete_discovery(conn, world_uuid, topic) -> None`
  - `registry.clear_world_contents(conn, uuid) -> None` deletes controls and discovery rows for the world but keeps the world row
  - `registry.add_pending_clear(conn, topic) -> None`, `registry.remove_pending_clear(conn, topic) -> None`, `registry.list_pending_clears(conn) -> list[str]`

- [ ] **Step 1: Write failing database and registry tests**

`tests/test_db.py`:
```python
from luanti_bridge.db import Database


def test_initialize_is_idempotent_and_cascades():
    db = Database(":memory:")
    db.initialize()
    db.initialize()
    with db.transaction() as conn:
        conn.execute("INSERT INTO worlds VALUES ('w1','World',NULL,'0.1.0',0,1,1)")
        conn.execute("INSERT INTO controls VALUES ('w1','b_1_2_3','lever','Lever','st')")
        conn.execute("INSERT INTO discovery_topics VALUES ('w1','t/x','{}')")
        conn.execute("DELETE FROM worlds WHERE uuid='w1'")
        assert conn.execute("SELECT COUNT(*) FROM controls").fetchone()[0] == 0
        assert conn.execute("SELECT COUNT(*) FROM discovery_topics").fetchone()[0] == 0
    db.close()
```

`tests/test_registry.py`:
```python
import pytest
from luanti_bridge.db import Database
from luanti_bridge import registry as r


@pytest.fixture
def db():
    d = Database(":memory:")
    d.initialize()
    yield d
    d.close()


def test_world_upsert_preserves_first_seen_and_display_name(db):
    with db.transaction() as conn:
        w = r.upsert_world(conn, "w1", "World One", "0.1.0", 100)
        r.rename_world(conn, "w1", "My World")
        w2 = r.upsert_world(conn, "w1", "Renamed Folder", "0.2.0", 200)
    assert (w.first_seen, w.last_seen) == (100, 100)
    assert (w2.name, w2.display_name, w2.mod_version, w2.last_seen) == (
        "Renamed Folder", "My World", "0.2.0", 200
    )
    assert w2.first_seen == 100 and w2.blocked is False


def test_block_contents_and_pending_clears(db):
    with db.transaction() as conn:
        r.upsert_world(conn, "w1", "W", "1", 10)
        r.upsert_control(conn, "w1", "b_1_2_3", "lamp", "Lamp", "state/t")
        r.set_discovery(conn, "w1", "disc/t", '{"a":1}')
        r.set_discovery(conn, "w1", "disc/t", '{"a":2}')
        assert r.list_discovery(conn, "w1") == {"disc/t": '{"a":2}'}
        r.delete_discovery(conn, "w1", "disc/t")
        assert r.list_discovery(conn, "w1") == {}
        r.add_pending_clear(conn, "x"); r.add_pending_clear(conn, "y"); r.add_pending_clear(conn, "x")
        assert r.list_pending_clears(conn) == ["x", "y"]
        r.remove_pending_clear(conn, "x")
        assert r.list_pending_clears(conn) == ["y"]
        assert r.set_blocked(conn, "w1", True) is True
        assert r.get_world(conn, "w1").blocked is True
        r.clear_world_contents(conn, "w1")
        assert r.list_controls(conn, "w1") == []
        assert r.get_world(conn, "w1") is not None


def test_missing_world_operations(db):
    with db.transaction() as conn:
        assert r.get_world(conn, "nope") is None
        assert r.rename_world(conn, "nope", "X") is None
        assert r.set_blocked(conn, "nope", True) is False
        assert r.list_worlds(conn) == []
```

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_db.py tests/test_registry.py -v`
Expected: FAIL with import errors for `luanti_bridge.db`.

- [ ] **Step 3: Implement errors, database, and registry**

`db.py` schema exactly:
```sql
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
```
Use an `RLock` around connections; `transaction()` begins immediate and rolls back on exceptions; row factory `sqlite3.Row`.

`registry.py` converts `blocked` to bool and returns frozen dataclasses. `upsert_world` inserts with `display_name=NULL`, `blocked=0`, `first_seen=now`, `last_seen=now`, or updates `name`, `mod_version`, `last_seen` preserving first_seen/display_name/blocked. `set_blocked` returns whether a row was updated. `list_pending_clears` returns sorted topics. `clear_world_contents` deletes controls and discovery for the world.

`ApiError.__init__(status_code, code, **extra)` stores attributes; `super().__init__(code)`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_db.py tests/test_registry.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/errors.py src/luanti_bridge/db.py src/luanti_bridge/registry.py tests/test_db.py tests/test_registry.py
git commit -m "feat: add sqlite registry and database schema"
```

---

### Task 3: Sync Payload Models

**Files:**
- Create: `src/luanti_bridge/models.py`, `tests/test_models.py`
- Test: `tests/test_models.py`

**Interfaces:**
- Consumes: none.
- Produces:
  - `MAX_PLAYERS = 64`, `MAX_CONTROLS = 128`, `MAX_LABEL = 80`, `CONTROL_KINDS = {"lever", "lamp", "blinds", "button", "switch"}`
  - `CONTROL_ID_RE = re.compile(r"^(?:b_(?:m?\d+)_(?:m?\d+)_(?:m?\d+)|s_[a-z0-9_]{1,40})$")`
  - `PlayerState(name: str, hp: float)`
  - `ControlPayload(id: str, kind: Literal[...], label: str, state: bool | None = None)`
  - `SyncRequest(name, session_id: UUID, mod_version, time_of_day, players: list[PlayerState], controls: list[ControlPayload], acks: list[UUID] = [])`
  - `CommandOut(id: str, control: str, action: Literal["on", "off", "open", "close", "press"])`
  - `SyncResponse(commands: list[CommandOut])`
  - `WorldRename(display_name: str)`
  - All models use `ConfigDict(extra="forbid")`.

- [ ] **Step 1: Write failing model tests**

```python
import uuid
import pytest
from pydantic import ValidationError
from luanti_bridge.models import SyncRequest, WorldRename


def payload(**overrides):
    data = {
        "name": "My World", "session_id": str(uuid.uuid4()), "mod_version": "0.1.0",
        "time_of_day": 0.425, "players": [{"name": "kuba", "hp": 20}],
        "controls": [
            {"id": "b_m10_64_m3", "kind": "lever", "label": "Lever (-10, 64, -3)", "state": True},
            {"id": "b_8_64_2", "kind": "lamp", "label": "Lamp (8, 64, 2)", "state": False},
            {"id": "b_12_64_5", "kind": "blinds", "label": "Blinds", "state": True},
            {"id": "b_9_64_5", "kind": "button", "label": "Button"},
            {"id": "s_porch", "kind": "switch", "label": "Porch", "state": True},
        ],
        "acks": [str(uuid.uuid4())],
    }
    data.update(overrides)
    return data


def test_valid_payload_accepts_all_kinds_and_negative_ids():
    req = SyncRequest.model_validate(payload())
    assert len(req.controls) == 5
    assert req.controls[3].state is None


@pytest.mark.parametrize("change", [
    {"time_of_day": 1.0}, {"time_of_day": -0.1}, {"name": "   "},
    {"extra": 1}, {"acks": ["not-a-uuid"]},
    {"players": [{"name": "p", "hp": 1}] * 65},
    {"controls": [{"id": "s_a", "kind": "switch", "label": "A", "state": True}] * 129},
])
def test_invalid_request_rejected(change):
    with pytest.raises(ValidationError):
        SyncRequest.model_validate(payload(**change))


@pytest.mark.parametrize("control", [
    {"id": "b_10_64", "kind": "lever", "label": "L", "state": True},
    {"id": "b_10_64_x", "kind": "lever", "label": "L", "state": True},
    {"id": "s_Upper", "kind": "switch", "label": "L", "state": True},
    {"id": "s_ok", "kind": "lever", "label": " ", "state": True},
    {"id": "s_ok", "kind": "lever", "label": "L"},
    {"id": "s_ok", "kind": "button", "label": "B", "state": False},
    {"id": "s_ok", "kind": "other", "label": "L", "state": True},
])
def test_invalid_controls_rejected(control):
    with pytest.raises(ValidationError):
        SyncRequest.model_validate(payload(controls=[control]))


def test_duplicate_control_ids_rejected():
    c = {"id": "s_porch", "kind": "switch", "label": "Porch", "state": True}
    with pytest.raises(ValidationError):
        SyncRequest.model_validate(payload(controls=[c, c]))


def test_label_bounds():
    assert WorldRename(display_name="  Home  ").display_name == "Home"
    with pytest.raises(ValidationError):
        WorldRename(display_name=" ")
    with pytest.raises(ValidationError):
        WorldRename(display_name="x" * 81)
```

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_models.py -v`
Expected: FAIL, module `luanti_bridge.models` missing.

- [ ] **Step 3: Implement `src/luanti_bridge/models.py`**

Rules:
- Strip and require non-empty `name` (max 64), `mod_version` (1 to 32), `PlayerState.name` (1 to 64), `ControlPayload.label` and `WorldRename.display_name` (1 to 80 after strip).
- `PlayerState.hp` is numeric; reject booleans (`bool` is not accepted as number) and NaN/inf.
- `ControlPayload.id` matches `CONTROL_ID_RE` and is at most 64 chars. `kind` is a literal of `CONTROL_KINDS`. `state` required bool for all kinds except `button`, whose `state` must be None (omitted or null).
- `SyncRequest` validates unique control IDs and unique player names? Do not require unique player names; Luanti names are unique anyway. Enforce lengths 64/128 and UUID fields. `time_of_day` `ge=0, lt=1`.
- `CommandOut.action` is one of `on`, `off`, `open`, `close`, `press`.
- Use a model validator on `SyncRequest` for duplicate control IDs and a model validator on `ControlPayload` for button/state rules.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_models.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/models.py tests/test_models.py
git commit -m "feat: validate sync payload models"
```

---

### Task 4: Command Queue and Payload Actions

**Files:**
- Create: `src/luanti_bridge/commands.py`, `tests/test_commands.py`

**Interfaces:**
- Consumes: none.
- Produces:
  - `ACTIONS_BY_KIND: dict[str, dict[str, str]]` with `lever/switch/lamp: {"ON":"on","OFF":"off"}`, `blinds: {"OPEN":"open","CLOSE":"close"}`, `button: {"PRESS":"press"}`.
  - `parse_control_payload(kind: str, payload: str) -> str | None`
  - `PendingCommand(id: str, control_id: str, action: str, expires_at: int)` frozen dataclass.
  - `CommandQueue()` with `enqueue(world_uuid, control_id, action, now, ttl) -> PendingCommand`, `ack(world_uuid, command_ids)`, `pending(world_uuid, now) -> list[PendingCommand]`, `drop_world(world_uuid)`, `drop_control(world_uuid, control_id)`, `expire(now)`.

- [ ] **Step 1: Write failing command queue tests**

```python
import pytest
from luanti_bridge.commands import ACTIONS_BY_KIND, CommandQueue, parse_control_payload


def test_payload_mapping():
    assert parse_control_payload("lever", "ON") == "on"
    assert parse_control_payload("lamp", "OFF") == "off"
    assert parse_control_payload("blinds", "OPEN") == "open"
    assert parse_control_payload("blinds", "CLOSE") == "close"
    assert parse_control_payload("button", "PRESS") == "press"
    assert parse_control_payload("lever", "PRESS") is None
    assert parse_control_payload("unknown", "ON") is None
    assert set(ACTIONS_BY_KIND["blinds"].values()) == {"open", "close"}


def test_ack_expiry_drop_and_ttl_boundary():
    q = CommandQueue()
    c1 = q.enqueue("w1", "b_1_2_3", "on", now=100, ttl=10)
    c2 = q.enqueue("w1", "s_porch", "off", now=100, ttl=10)
    assert q.pending("w1", now=109) == [c1, c2]
    assert q.pending("w1", now=110) == []
    c3 = q.enqueue("w1", "s_porch", "off", now=200, ttl=10)
    q.ack("w1", [c3.id])
    assert q.pending("w1", now=201) == []
    c4 = q.enqueue("w1", "s_porch", "off", now=300, ttl=10)
    q.drop_control("w1", "s_porch")
    assert q.pending("w1", now=301) == []
    c5 = q.enqueue("w2", "s_a", "on", now=400, ttl=10)
    q.drop_world("w1")
    assert q.pending("w2", now=401) == [c5]
    assert c4.id != c5.id
```

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_commands.py -v`
Expected: FAIL, module `luanti_bridge.commands` missing.

- [ ] **Step 3: Implement `src/luanti_bridge/commands.py`**

- IDs are lowercase string UUID4 values (`str(uuid.uuid4())`).
- Expiry is exclusive: command is valid while `now < expires_at`.
- `ack` ignores unknown IDs; `pending` removes expired commands before returning; preserve enqueue order.
- `drop_control`/`drop_world` remove all matching commands; `drop_world` also removes empty world buckets.
- Use an internal lock so the queue is safe from MQTT callback threads.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_commands.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/commands.py tests/test_commands.py
git commit -m "feat: add control command queue"
```

---

### Task 5: Topics, State Normalization, and Discovery Payloads

**Files:**
- Create: `src/luanti_bridge/discovery.py`, `tests/test_discovery.py`
- Test: `tests/test_discovery.py`

**Interfaces:**
- Consumes: `Settings` (Task 1), `SyncRequest`/`PlayerState` (Task 3), `WorldRecord`/`ControlRecord` (Task 2).
- Produces:
  - Topic functions: `status_topic(settings)`, `world_state_topic(settings, uuid)`, `world_availability_topic(settings, uuid)`, `control_state_topic(settings, uuid, control_id)`, `control_set_topic(settings, uuid, control_id)`, `discovery_topic(settings, component, uuid, object_id)`.
  - `normalize_world_state(payload: SyncRequest, now: int) -> dict`
  - `world_state_json(payload: SyncRequest, now: int) -> str`
  - `control_state_value(kind: str, state: bool | None) -> str | None` returning `None` for button, `open`/`closed` for blinds, `ON`/`OFF` otherwise.
  - `fixed_discovery_messages(settings, world: WorldRecord) -> dict[str, str]`
  - `control_discovery_messages(settings, world: WorldRecord, controls: list[ControlRecord]) -> dict[str, str]`
  - `all_discovery_messages(settings, world: WorldRecord, controls: list[ControlRecord]) -> dict[str, str]`
  - All discovery payloads are `json.dumps(config, separators=(",", ":"), sort_keys=True)`.

- [ ] **Step 1: Write failing discovery tests**

Key assertions to encode in `tests/test_discovery.py`:

```python
import json
from luanti_bridge.config import Settings
from luanti_bridge.discovery import (
    control_discovery_messages, control_set_topic, control_state_topic,
    control_state_value, discovery_topic, fixed_discovery_messages,
    normalize_world_state, status_topic, world_availability_topic,
    world_state_json, world_state_topic,
)
from luanti_bridge.models import SyncRequest
from luanti_bridge.registry import ControlRecord, WorldRecord


def test_topics_and_state_payload():
    s = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    assert status_topic(s) == "luanti-bridge/status"
    assert world_state_topic(s, "u1") == "luanti-bridge/worlds/u1/state"
    assert world_availability_topic(s, "u1") == "luanti-bridge/worlds/u1/availability"
    assert control_state_topic(s, "u1", "b_1_2_3") == "luanti-bridge/worlds/u1/controls/b_1_2_3/state"
    assert control_set_topic(s, "u1", "b_1_2_3") == "luanti-bridge/worlds/u1/controls/b_1_2_3/set"
    assert discovery_topic(s, "sensor", "u1", "time_of_day") == (
        "homeassistant/sensor/luanti_world_u1/time_of_day/config"
    )
    assert control_state_value("blinds", True) == "open"
    assert control_state_value("blinds", False) == "closed"
    assert control_state_value("button", None) is None
    assert control_state_value("lamp", True) == "ON"
    assert control_state_value("switch", False) == "OFF"


def test_normalize_world_state_clock_and_empty_players():
    s = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    req = SyncRequest.model_validate({
        "name": "W", "session_id": "12345678-1234-4234-8234-123456789abc",
        "mod_version": "0.1.0", "time_of_day": 0.425,
        "players": [{"name": "a", "hp": 12}, {"name": "b", "hp": 20}],
        "controls": [],
    })
    state = normalize_world_state(req, 999)
    assert state["time_of_day"] == 612 and state["clock"] == "10:12"
    assert state["time_of_day_fraction"] == 0.425
    assert state["players_online"] == 2 and state["playing"] is True
    assert state["lowest_health"] == 12 and state["updated_at"] == 999
    empty = normalize_world_state(req.model_copy(update={"players": []}), 1000)
    assert empty["players_online"] == 0 and empty["playing"] is False
    assert empty["lowest_health"] is None
    wrap = normalize_world_state(req.model_copy(update={"time_of_day": 0.9999}), 1001)
    assert wrap["time_of_day"] == 0 and wrap["clock"] == "00:00"
    assert json.loads(world_state_json(req, 999))["clock"] == "10:12"


def test_fixed_discovery_exact_fields():
    s = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    w = WorldRecord("u1", "Folder", "Family World", "0.1.0", False, 1, 2)
    msgs = fixed_discovery_messages(s, w)
    assert set(msgs) == {
        "homeassistant/sensor/luanti_world_u1/time_of_day/config",
        "homeassistant/sensor/luanti_world_u1/players_online/config",
        "homeassistant/binary_sensor/luanti_world_u1/playing/config",
        "homeassistant/sensor/luanti_world_u1/lowest_health/config",
    }
    time = json.loads(msgs["homeassistant/sensor/luanti_world_u1/time_of_day/config"])
    assert time["name"] == "Time of day"
    assert time["state_topic"] == "luanti-bridge/worlds/u1/state"
    assert time["value_template"] == "{{ value_json.time_of_day }}"
    assert time["unit_of_measurement"] == "min"
    assert time["icon"] == "mdi:clock-outline"
    assert time["unique_id"] == "luanti_world_u1_time_of_day"
    assert time["has_entity_name"] is True
    assert time["device"] == {
        "identifiers": ["luanti_world_u1"], "name": "Family World",
        "manufacturer": "Luanti", "model": "Luanti world", "sw_version": "0.1.0",
    }
    assert time["availability"] == [
        {"topic": "luanti-bridge/status", "payload_available": "online", "payload_not_available": "offline"},
        {"topic": "luanti-bridge/worlds/u1/availability", "payload_available": "online", "payload_not_available": "offline"},
    ]
    assert time["availability_mode"] == "all"
    assert "json_attributes_topic" in time and "clock" in time["json_attributes_template"]
    players = json.loads(msgs["homeassistant/sensor/luanti_world_u1/players_online/config"])
    assert players["value_template"] == "{{ value_json.players_online }}"
    assert "players" in players["json_attributes_template"]
    playing = json.loads(msgs["homeassistant/binary_sensor/luanti_world_u1/playing/config"])
    assert playing["value_template"] == "{{ 'ON' if value_json.playing else 'OFF' }}"
    health = json.loads(msgs["homeassistant/sensor/luanti_world_u1/lowest_health/config"])
    assert health["value_template"] == "{{ value_json.lowest_health if value_json.lowest_health is not none else 'unknown' }}"
    assert health["icon"] == "mdi:heart-outline"


def test_control_discovery_all_kinds_and_no_button_state_topic():
    s = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    w = WorldRecord("u1", "W", None, "0.1.0", False, 1, 2)
    controls = [
        ControlRecord("u1", "b_1_2_3", "lever", "Lever (1, 2, 3)", control_state_topic(s, "u1", "b_1_2_3")),
        ControlRecord("u1", "b_4_5_6", "lamp", "Lamp", control_state_topic(s, "u1", "b_4_5_6")),
        ControlRecord("u1", "b_7_8_9", "blinds", "Blinds", control_state_topic(s, "u1", "b_7_8_9")),
        ControlRecord("u1", "b_9_8_7", "button", "Button", None),
        ControlRecord("u1", "s_porch", "switch", "Porch", control_state_topic(s, "u1", "s_porch")),
    ]
    msgs = control_discovery_messages(s, w, controls)
    topics = {m: json.loads(p) for m, p in msgs.items()}
    lev = topics["homeassistant/switch/luanti_world_u1/b_1_2_3/config"]
    assert lev["command_topic"] == "luanti-bridge/worlds/u1/controls/b_1_2_3/set"
    assert lev["payload_on"] == "ON" and lev["payload_off"] == "OFF"
    assert lev["optimistic"] is False
    lamp = topics["homeassistant/light/luanti_world_u1/b_4_5_6/config"]
    assert lamp["state_topic"].endswith("/b_4_5_6/state") and lamp["payload_on"] == "ON"
    blinds = topics["homeassistant/cover/luanti_world_u1/b_7_8_9/config"]
    assert blinds["device_class"] == "shutter"
    assert blinds["payload_open"] == "OPEN" and blinds["payload_close"] == "CLOSE"
    assert blinds["state_open"] == "open" and blinds["state_closed"] == "closed"
    button = topics["homeassistant/button/luanti_world_u1/b_9_8_7/config"]
    assert button["payload_press"] == "PRESS" and "state_topic" not in button
    sw = topics["homeassistant/switch/luanti_world_u1/s_porch/config"]
    assert sw["state_topic"].endswith("/s_porch/state")
    assert all(cfg["unique_id"].startswith("luanti_world_u1_") for cfg in topics.values())
```

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_discovery.py -v`
Expected: FAIL, module missing.

- [ ] **Step 3: Implement `src/luanti_bridge/discovery.py`**

- Device name is `world.display_name or world.name`.
- Fixed attributes templates:
  - time: `{{ {'clock': value_json.clock, 'time_of_day_fraction': value_json.time_of_day_fraction} | tojson }}`
  - players: `{{ {'players': value_json.players} | tojson }}`
  - `json_attributes_topic` points to the world state topic for both.
- Components per control kind: `lever`/`switch` -> `switch`; `lamp` -> `light`; `blinds` -> `cover`; `button` -> `button`.
- Common fields for fixed and control discovery: `unique_id`, `has_entity_name: True`, `device`, `availability` list (bridge status first, world availability second), `availability_mode: "all"`.
- Switch config fields: `name`, `state_topic`, `command_topic`, `payload_on: "ON"`, `payload_off: "OFF"`, `state_on: "ON"`, `state_off: "OFF"`, `optimistic: False`.
- Light config fields: `name`, `state_topic`, `command_topic`, `payload_on: "ON"`, `payload_off: "OFF"`, `optimistic: False`.
- Cover config: `name`, `state_topic`, `command_topic`, `device_class: "shutter"`, `payload_open: "OPEN"`, `payload_close: "CLOSE"`, `state_open: "open"`, `state_closed: "closed"`, `optimistic: False`.
- Button config: `name`, `command_topic`, `payload_press: "PRESS"`; never include `state_topic`.
- Control discovery object ID is the `control_id`; component selects discovery topic.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_discovery.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/discovery.py tests/test_discovery.py
git commit -m "feat: build normalized state and mqtt discovery payloads"
```

---

### Task 6: Bridge Service Sync and Control Reconciliation

**Files:**
- Create: `src/luanti_bridge/service.py`, `tests/fakes.py`, `tests/test_service_sync.py`
- Test: `tests/test_service_sync.py`

**Interfaces:**
- Consumes: `Settings`, `Database`, `registry`, `models`, `commands`, `discovery`, `ApiError`.
- Produces:
  - `Publisher` Protocol: `publish(topic: str, payload: str, retain: bool = False) -> bool` (returns False when unavailable).
  - `BridgeService(settings, db, publisher=None, clock: Callable[[], int] = ...)`; constructor initializes registry runtime from DB; `set_publisher(publisher | None)`.
  - `sync_world(world_uuid: str, payload: SyncRequest, now: int) -> SyncResponse` raising `ApiError(410, "world_blocked")` for blocked worlds.
  - `on_mqtt_control_command(world_uuid: str, control_id: str, payload: str, retain: bool = False, now: int | None = None) -> None`.
  - `tests/fakes.py`: `RecordingPublisher` with `.messages: list[tuple[str, str, bool]]`, `.connected: bool`, `publish` returning False while disconnected; `publisher_map()` helper returning last payload/retain per topic.

- [ ] **Step 1: Write failing service sync tests**

`tests/fakes.py`:
```python
class RecordingPublisher:
    def __init__(self):
        self.messages = []
        self.connected = True

    def publish(self, topic, payload="", retain=False):
        if not self.connected:
            return False
        self.messages.append((topic, payload, retain))
        return True

    def last(self):
        out = {}
        for topic, payload, retain in self.messages:
            out[topic] = (payload, retain)
        return out

    def clear(self):
        self.messages.clear()
```

`tests/test_service_sync.py` must cover:
```python
def test_first_sync_publishes_world_state_fixed_discovery_and_online(service, db, publisher, sample_request): ...
# asserts world state JSON retained True; four fixed discovery topics retained True;
# availability "online" retained True; DB has world, controls, discovery rows;
# response.commands == []

def test_sync_state_every_time_but_availability_only_on_transition(...): ...
# second sync same online: state topic published again; availability appears only once;
# updated_at in JSON equals second now

def test_control_add_label_state_kind_change_and_remove_cleanup(...): ...
# add lever+lamp+button: discovery configs published; switch state topics "ON"/"OFF" retained;
# button discovery has no state topic; label change republishes only that control config;
# unchanged state does not republish control state topic; changed state does;
# kind change lever->lamp clears old switch discovery topic and old state topic with empty retained,
# publishes light discovery and new state; removed control clears config+state+control row and
# drops queued commands for it; discovery rows updated in DB

def test_command_validation_queue_ack_and_session_change(...): ...
# queued ON for existing online lever: retained command ignored; invalid payload/kind ignored;
# unknown control/offline world dropped; pending returns action "on"; repeat sync returns same
# command id until acked; ack in later sync removes it; expiry at TTL removes it;
# session_id change drops pending commands

def test_blocked_world_sync_raises_410_without_publishing(...): ...
# mark world blocked directly via registry.set_blocked; clear publisher; sync raises
# ApiError with status_code 410, code "world_blocked"; no messages published
```

Use fixtures:
- `sample_request()` returns valid `SyncRequest` for world UUID `"11111111-1111-4111-8111-111111111111"` with one lever, one lamp, one blinds, one button, one virtual switch, one player, `time_of_day=0.425`.
- `service` uses `Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})`, `Database(":memory:")` initialized, `RecordingPublisher`, fixed clock.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_service_sync.py -v`
Expected: FAIL, module `luanti_bridge.service` missing.

- [ ] **Step 3: Implement `src/luanti_bridge/service.py` sync flow**

Required behavior:
- Guard all runtime/queue/registry mutations with one `threading.RLock`; MQTT thread and FastAPI threads call the same service methods without awaits.
- World runtime (internal dataclass is your choice) tracks `session_id`, `online`, `last_seen`, latest world state JSON, latest control state payloads, and current control metadata. Load all non-blocked worlds from SQLite on construction; mark them offline.
- `_publish(topic, payload, retain)` calls publisher if present; return False when no publisher or publish returns False. For Task 6, clearing a topic publishes `("", retain=True)` through the same path; Task 7 adds pending-clear queuing on failure.
- `sync_world` sequence under lock:
  1. Read world row; if it exists and is blocked, raise `ApiError(410, "world_blocked")` without publishing.
  2. Upsert world with `payload.name`, `payload.mod_version`, `now`.
  3. Get or create runtime; if existing `session_id` is not None and differs from `str(payload.session_id)`, call `queue.drop_world(uuid)`; set `session_id`.
  4. Ack `payload.acks` via queue.
  5. Reconcile controls against `payload.controls`:
     - Old controls missing from payload or whose kind changed: publish empty retained payload to old `state_topic` when old kind is not button; remove old DB control; drop pending commands for that control.
     - New controls and kind changes: build new discovery via `control_discovery_messages`; runtime control state map updated.
     - Same kind label changes: update DB label; discovery reconciliation publishes changed config.
     - Publish retained state topic for stateful new/changed controls and whenever reported state differs from last published; for button publish no state. `control_state_value` decides payload.
     - Buttons have `state_topic=None` in DB.
  6. Reconcile discovery: desired map = `all_discovery_messages(settings, world_row, current_controls)`; stored map from DB; publish desired for new/changed topics (`retain=True`), publish empty retained for stored topics not desired; update/delete DB discovery rows. Compare exact payload strings.
  7. Publish normalized world state JSON retained every sync; store latest JSON in runtime.
  8. If runtime was offline, mark online and publish world availability `"online"` retained; otherwise leave. Set runtime.last_seen = now.
  9. Return `SyncResponse` with queue.pending(uuid, now) mapped to `CommandOut(id, control=control_id, action=action)`.
- `on_mqtt_control_command`: ignore if retain True or publisher disconnected? Service still processes; MQTT manager handles connected. Ignore unknown/offline world (runtime missing or `online` False), unknown control, unknown kind/action via `parse_control_payload`; otherwise `queue.enqueue(world_uuid, control_id, action, now or clock(), settings.command_ttl_seconds)`.
- Ensure discovery clearing happens before/after DB updates consistently; tests inspect last retained value per topic, so an empty clear followed by new config for same topic should end at new config only if kind/object same (e.g., lever->lamp changes component so topics differ).

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_service_sync.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/service.py tests/fakes.py tests/test_service_sync.py
git commit -m "feat: reconcile world state and controls in bridge service"
```

---

### Task 7: Service Lifecycle, Admin Views, Watchdog, Reconnect, and Cleanup

**Files:**
- Modify: `src/luanti_bridge/service.py`
- Create: `tests/test_service_lifecycle.py`
- Test: `tests/test_service_lifecycle.py`

**Interfaces:**
- Consumes: Task 6 service and `tests/fakes.py`.
- Produces on `BridgeService`:
  - `WorldView` frozen dataclass: `uuid`, `name`, `display_name: str | None`, `mod_version`, `blocked: bool`, `online: bool`, `last_seen: int`, `controls: list[ControlRecord]`.
  - `get_world_view(uuid) -> WorldView | None`, `list_world_views() -> list[WorldView]`.
  - `rename_world(uuid, display_name: str) -> WorldView | None` (strip; reject empty or >80 chars with `ValueError`).
  - `block_world(uuid) -> bool` (False if missing; idempotent True if blocked).
  - `unblock_world(uuid) -> WorldView | None`.
  - `expire_worlds(now: int) -> None`.
  - `on_mqtt_connect(now: int | None = None) -> None`.
  - `shutdown(now: int | None = None) -> None`.
- Pending-clear behavior: any retained clear (`payload == ""` and `retain=True`) that returns False from publisher is stored in `pending_clears`; `on_mqtt_connect` flushes them first and removes each successfully cleared topic.

- [ ] **Step 1: Write failing lifecycle tests**

Cover:
```python
def test_block_world_clears_all_retained_and_blocks_resurrection(...):
    # sync world with controls + queued command; call block_world
    # assert empty retained messages for: world state, world availability,
    # every control state topic, every discovery config topic
    # assert DB world blocked, controls and discovery rows empty, pending commands dropped
    # sync_world raises ApiError(410, "world_blocked") and publishes nothing
    # list_world_views shows blocked True, online False, controls []
    # unblock_world -> next sync recreates discovery and online/state

def test_rename_world_republishes_discovery_without_changing_state(...):
    # rename to "Family World"; new device.name in all fixed and control configs;
    # unique IDs and state topics unchanged; rename missing -> None

def test_watchdog_timeout_offline_drops_commands_then_resync_online(...):
    # sync at t=100; queue command; expire_worlds(115) -> still online (100+15 not > 15? define boundary)
    # expire_worlds(116) -> availability offline retained; command dropped; state retained
    # next sync -> availability online again; command not delivered

def test_connect_resets_online_flags_republishes_stored_discovery_state_then_bridge_online(...):
    # sync world (online); publisher.clear()
    # on_mqtt_connect() -> world availability offline; stored fixed/control discovery configs;
    # latest world state and control states; last message is status online
    # internal online flag false: next sync publishes availability online again

def test_restart_service_republishes_stopped_world_discovery_from_sqlite(...):
    # service1 syncs world+control; stop; service2 on same DB with publisher
    # on_mqtt_connect() -> discovery configs republished from SQLite, availability offline;
    # no world state or control state (not synced in this process); status online

def test_pending_clears_survive_disconnected_publisher_and_flush_first_on_connect(...):
    # publisher.connected=False; block_world; assert pending_clears rows contain all cleared topics
    # publisher.connected=True; on_mqtt_connect(); assert first messages are empty retained for
    # those topics, pending_clears empty, then world offline/discovery/state/status

def test_shutdown_publishes_offline_and_discards_pending_commands(...):
    # online world; shutdown(now) -> availability offline for online world, status offline,
    # pending commands dropped; blocked/offline worlds not sent availability again
```

Boundary for timeout: spec says `now - last_seen > WORLD_TIMEOUT_SECONDS`; so at exact 15 s not offline, at 16 offline. Test both.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_service_lifecycle.py -v`
Expected: FAIL with missing methods (`AttributeError`).

- [ ] **Step 3: Implement lifecycle methods in `service.py`**

- `block_world`: under lock, load world; if missing return False. Clear with empty retained: world state topic, availability topic, all control state topics from DB, all stored discovery topics. For each failed clear add pending clear. Then in one transaction `set_blocked(True)` and `clear_world_contents`; `queue.drop_world`; remove runtime. Return True.
- `unblock_world`: under lock set blocked False; return view or None. Do not recreate discovery until next sync. Remove no rows.
- `rename_world`: validate stripped display name; update DB row; if row exists, update runtime world label; compute world with new display name; desirable discovery messages now use new device name; reconcile against stored discovery rows, publishing changed payloads retained and updating DB. Do not touch control state topics or world state. Return view.
- `list_world_views`/`get_world_view`: use DB rows and runtime online flag; controls from DB; blocked worlds have no controls. Sort worlds by UUID.
- `expire_worlds`: first `queue.expire(now)`. For each runtime with `online and now - last_seen > settings.world_timeout_seconds`: set online False; publish availability `"offline"` retained; `queue.drop_world(uuid)`.
- `on_mqtt_connect`:
  1. flush pending clears: for each topic in DB, publish `("", retain=True)`; if True remove row. (If publisher still disconnected, leave rows and continue? In connect callback publisher is connected; if test fake returns False, leave rows.)
  2. For every non-blocked DB world: ensure runtime exists with online False; publish availability `"offline"` retained (regardless of prior in-memory online state; reset false).
  3. Republish every stored discovery payload from DB retained.
  4. For runtimes with latest world state JSON publish it retained; for each runtime control state value with last published state publish control state topic retained.
  5. Publish bridge status `"online"` retained last.
- `shutdown`: under lock for each runtime currently online publish availability `"offline"` retained; publish bridge status `"offline"` retained; clear all pending commands; set online false. Do not clear retained discovery/state.
- Pending clear helper used by Task 6 control removal/kind change as well: update `_clear_topic` so if publish returns False, insert pending clear. Do not record pending for world state/availability normal updates; only explicit clears. Pending clear success removes row if after failed earlier? In Task 7 helper: if publish succeeds, attempt remove_pending_clear for that topic too (clears old tombstone) — useful when a later clear succeeds. Tests cover.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_service_lifecycle.py tests/test_service_sync.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/service.py tests/test_service_lifecycle.py
git commit -m "feat: add service lifecycle, watchdog, reconnect and cleanup"
```

---

### Task 8: MQTT Manager

**Files:**
- Create: `src/luanti_bridge/mqtt.py`, `tests/test_mqtt.py`
- Test: `tests/test_mqtt.py`

**Interfaces:**
- Consumes: `Settings`, `BridgeService`.
- Produces:
  - `parse_control_set_topic(topic: str, base_topic: str) -> tuple[str, str] | None` accepting exactly `<base>/worlds/<world_uuid>/controls/<control_id>/set`; returns `(world_uuid, control_id)` or None.
  - `MqttManager(settings, service, client_factory=None)`: methods `start()`, `stop()`, `publish(topic, payload="", retain=False) -> bool`. Implements service publisher interface.
  - Uses paho `CallbackAPIVersion.VERSION2` with MQTTv311 protocol; client ID `luanti-bridge-<12 hex>`; `client_factory(client_id)` optional for tests.

- [ ] **Step 1: Write failing MQTT manager tests with a fake paho client**

Fake client records `username_pw_set`, `tls_set`, `will_set`, `reconnect_delay_set`, `connect_async`, `loop_start`, `loop_stop`, `disconnect`, `subscribe`, `publish` (returns object with `rc=0`), and stores `on_connect`, `on_disconnect`, `on_message` callbacks. Tests:
```python
def test_parse_control_set_topic():
    assert parse_control_set_topic("luanti-bridge/worlds/u1/controls/b_1_2_3/set", "luanti-bridge") == ("u1", "b_1_2_3")
    assert parse_control_set_topic("luanti-bridge/worlds/u1/controls/s_porch/set", "luanti-bridge") == ("u1", "s_porch")
    assert parse_control_set_topic("luanti-bridge/worlds/u1/controls/s_porch/state", "luanti-bridge") is None
    assert parse_control_set_topic("other/worlds/u1/controls/s_a/set", "luanti-bridge") is None
    assert parse_control_set_topic("luanti-bridge/worlds//controls/s_a/set", "luanti-bridge") is None


def test_start_connects_with_lwt_and_connect_subscribes_then_calls_service(fake_client, spy_service):
    # start() configures username/password if set, TLS if enabled, LWT:
    #   will_set("luanti-bridge/status", "offline", qos=1, retain=True)
    # connect_async(host, port, keepalive=60), loop_start
    # invoke fake_client.on_connect(client, None, None, 0, None)
    # assert subscribe("luanti-bridge/worlds/+/controls/+/set", qos=1) happened BEFORE
    # spy_service.on_mqtt_connect(); publish returns False before connect, True after


def test_on_message_forwards_retain_and_ignores_malformed(fake_client, spy_service):
    # payload bytes "ON" with retain False -> service.on_mqtt_control_command(world, control, "ON", False)
    # retain True forwarded as True (service itself ignores retained)
    # malformed topic or UTF-8 replacement payload is handled without raising and not forwarded


def test_publish_returns_false_without_connection_and_true_on_rc_success(...):
    # publish before start/connect -> False and client.publish not called
    # after connect -> client.publish(topic, payload, qos=1, retain=retain); rc=0 -> True;
    # rc=1 -> False; stop disconnects, stops loop, connected False
```

Use a real `BridgeService` with `RecordingPublisher`? For manager tests pass a small spy object implementing `on_mqtt_connect`, `on_mqtt_control_command`, `publish`; MqttManager only needs those callbacks. Plan: service param typed duck-typed; `start` calls `service.set_publisher(self)`? Decide: constructor `MqttManager(settings, service, client_factory=None)` and `start()` calls `service.set_publisher(self)`? In app wiring, create service then manager then `service.set_publisher(mqtt)`. To avoid missing wiring, MqttManager constructor calls `service.set_publisher(self)` immediately; then tests spy must have set_publisher; or app sets. Let's define MqttManager does NOT set publisher; `create_app` sets `service.set_publisher(mqtt)`. Task 8 tests use spy with `on_mqtt_connect`, `on_mqtt_control_command` only. Good. `on_connect` calls `service.on_mqtt_connect()` after setting `_connected`; service then uses manager.publish via wiring.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_mqtt.py -v`
Expected: FAIL, module missing.

- [ ] **Step 3: Implement `src/luanti_bridge/mqtt.py`**

- `start` is idempotent; stores `_client`; sets callbacks; configures credentials (`username_pw_set` only when username non-empty), TLS (`tls_set(ca_certs=settings.mqtt_ca_file)` if set), LWT, `reconnect_delay_set(1, 30)`, `connect_async`, `loop_start`.
- On connect callback (paho v2 signature `(client, userdata, flags, reason_code, properties)`): treat reason_code failure (int(reason_code) != 0 or reason_code.is_failure) as not connected and log; success sets `_connected = True`, `subscribe(topic, qos=1)`, then `service.on_mqtt_connect()`. If subscribe or callback raises, log and keep client.
- `_on_disconnect` sets `_connected = False`.
- `publish`: if no client or not connected, log debug and return False. Call `client.publish(topic, payload, qos=1, retain=retain)`; return `result.rc == mqtt.MQTT_ERR_SUCCESS`; catch exceptions log and return False.
- `_on_message`: decode payload UTF-8 with replacement; parse topic using `base_topic`; call `service.on_mqtt_control_command(world, control, text, bool(message.retain))` inside try/except logging errors.
- `stop`: safe if not started; `disconnect()`, `loop_stop()`, set connected False, `_client = None`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_mqtt.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/mqtt.py tests/test_mqtt.py
git commit -m "feat: add paho mqtt manager with lwt and command subscription"
```

---

### Task 9: FastAPI App, Auth, Sync and Admin Routes, Admin Page

**Files:**
- Create: `src/luanti_bridge/clock.py`, `src/luanti_bridge/auth.py`, `src/luanti_bridge/routes/__init__.py`, `src/luanti_bridge/routes/sync.py`, `src/luanti_bridge/routes/admin.py`, `src/luanti_bridge/app.py`, `src/luanti_bridge/main.py`, `src/luanti_bridge/static/admin.html`, `tests/test_api.py`
- Test: `tests/test_api.py`

**Interfaces:**
- Consumes: `Settings`, `Database`, `BridgeService`, `MqttManager`, models, `ApiError`.
- Produces:
  - `clock.utc_now() -> int`
  - `auth.require_bridge(request, authorization=Header(None)) -> None`; `auth.require_admin(request, authorization=Header(None)) -> None`; both parse `Authorization: Bearer <token>` using `secrets.compare_digest`, raise `ApiError(401, "invalid_token")`.
  - `create_app(settings: Settings | None = None, db: Database | None = None, clock=utc_now, start_watchdog: bool = True, start_mqtt: bool = True, mqtt_manager=None) -> FastAPI`; app state exposes `.service` (`BridgeService`), `.db`, `.settings`, `.mqtt` (manager or None). If `start_mqtt` and `mqtt_manager` is None, create `MqttManager(settings, service)`; if manager provided or created, call `service.set_publisher(manager)`.
  - Routes:
    - `GET /healthz` -> 200 `{"status": "ok"}`.
    - `GET /admin` -> `admin.html`; `GET /` -> 307 redirect to `/admin`.
    - `POST /v1/worlds/{world_uuid}/sync` (bridge auth, UUID path param, `SyncRequest`) -> 200 `SyncResponse` JSON.
    - `GET /admin/worlds` (admin auth) -> list of world JSON objects.
    - `PATCH /admin/worlds/{world_uuid}` (admin auth, `WorldRename`) -> 200 world JSON; 404 `{"error": "not_found"}` if missing.
    - `DELETE /admin/worlds/{world_uuid}` (admin auth) -> 204 empty, 404 `{"error": "not_found"}` if missing.
    - `POST /admin/worlds/{world_uuid}/unblock` (admin auth) -> 200 world JSON, 404 if missing.
  - World JSON shape: `{"uuid": str, "name": str, "display_name": str | None, "mod_version": str, "blocked": bool, "online": bool, "last_seen": int, "controls": [{"id": str, "kind": str, "label": str}]}`.
  - Exception handlers: `ApiError` -> status with `{"error": code, **extra}`; `RequestValidationError` -> 422 `{"error": "validation_error"}`.

- [ ] **Step 1: Write failing API tests**

Use fixture:
```python
@pytest.fixture
def client():
    settings = Settings.from_env({"BRIDGE_TOKEN": "bridge", "ADMIN_TOKEN": "admin"})
    db = Database(":memory:"); db.initialize()
    clock = FakeClock(1000)
    app = create_app(settings=settings, db=db, clock=clock, start_watchdog=False, start_mqtt=False)
    publisher = RecordingPublisher()
    app.state.service.set_publisher(publisher)
    with TestClient(app) as c:
        c.publisher = publisher
        c.clock = clock
        yield c
```
Tests:
- `test_healthz_and_admin_page`: `/healthz` 200 exact JSON; `/admin` 200 HTML includes `sessionStorage`, `luantibridge_admin_token`, `/admin/worlds`, `/unblock`, and `DELETE`; `/` redirects to `/admin`.
- `test_auth_separation_and_wrong_tokens`: sync without token 401 `{"error":"invalid_token"}`; sync with admin token 401; admin endpoint with bridge token 401; malformed header; valid bridge sync returns 200.
- `test_sync_validation_errors`: invalid UUID path -> 422? FastAPI path validation is RequestValidationError -> 422 `{"error":"validation_error"}`; invalid body extra field, time 1.0, duplicate control id -> 422 same; blocked world -> 410 `{"error":"world_blocked"}`; valid minimal body -> 200 `{"commands":[]}` and publishes retained state/discovery.
- `test_admin_world_lifecycle`: after sync, `GET /admin/worlds` shape exact; `PATCH` rename returns updated and republished discovery; missing -> 404; `DELETE` -> 204, list blocked true online false controls [], sync -> 410; `POST unblock` -> 200 blocked false; next sync -> 200 and online true; delete missing 404; unblock missing 404.
- `test_commands_returned_and_acked_over_http`: unit covered; optional smoke with MQTT manager fake? Not needed; service tests cover.
- `test_admin_html_escapes`? Static file uses JS textContent; test source includes `textContent`, `sessionStorage.setItem`, token key `luantibridge_admin_token`.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_api.py -v`
Expected: FAIL, missing app module.

- [ ] **Step 3: Implement clock, auth, routes, app, main, admin page**

- `create_app` initializes DB if passed without calling initialize? Caller Task 9 fixture initializes; actual `create_app` when `db is None` creates Database(settings.db_path) and initializes it; if `db` passed, still call `initialize()` (idempotent). Create `BridgeService(settings, db, publisher=None, clock=clock)`. Wire MQTT manager as above. Lifespan:
  - on enter: if `start_watchdog`, start asyncio task loop `while True: await asyncio.sleep(1); try service.expire_worlds(clock()) except log`; if `start_mqtt`, `mqtt.start()`.
  - on exit: cancel watchdog task and suppress CancelledError; `service.shutdown(clock())`; if `start_mqtt` and mqtt: `mqtt.stop()`.
- FastAPI routes use `request.app.state.clock` for now; sync route `world_uuid: UUID`; convert `str(world_uuid)` lowercase canonical; Pydantic returns response; use `response_model=SyncResponse`.
- Admin JSON serializer helper `_world_json(view)` exact shape; controls sorted.
- `PATCH` missing returns 404; service `rename_world` returns None.
- `DELETE` calls service.block_world; if False 404 else Response(status_code=204).
- `UNBLOCK` calls service.unblock_world; None -> 404.
- `admin.html`: self-contained HTML/CSS/JS. Token input type password, load button; token stored in sessionStorage key `luantibridge_admin_token`; fetch with `Authorization: Bearer`; render two sections (active/blocked) with rename/block/unblock buttons; build DOM nodes and set `textContent` (no innerHTML with API data); clear token button. Keep under ~200 lines.
- `main.py`: `app = create_app()`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_api.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add src/luanti_bridge/clock.py src/luanti_bridge/auth.py src/luanti_bridge/routes src/luanti_bridge/app.py src/luanti_bridge/main.py src/luanti_bridge/static/admin.html tests/test_api.py
git commit -m "feat: add fastapi app, auth, sync and admin routes"
```

---

### Task 10: Luanti Mod Storage, UUID, and HTTP Client

**Files:**
- Create: `mod/luantibridge/mod.conf`, `mod/luantibridge/store.lua`, `mod/luantibridge/api.lua`, `tests/mod/stub_core.lua`, `tests/mod/test_store.lua`, `tests/mod/test_api.lua`, `tests/test_mod_lua.py`
- Test: `tests/test_mod_lua.py`

**Interfaces:**
- Consumes: Luanti `core` with `get_mod_storage`, `serialize`, `deserialize`, `sha256`, `get_us_time`, `write_json`, `parse_json`, `request_http_api`.
- Produces:
  - `store.lua`: `Store.new(core) -> store` with `store:get_uuid() -> string`, `store:reset_uuid() -> old, new`, `store:get_blocks() -> table`, `store:set_block(control_id, kind, state)`, `store:set_block_state(control_id, state)`, `store:remove_block(control_id)`. Also `Store.make_uuid(core) -> string`.
  - `api.lua`: `Api.new(core, http, base_url, token) -> api`; `api:sync(world_uuid, payload, callback)`; callback `(data, err)` where `err` is nil, `"timeout"`, `"network"`, `"invalid_response"`, `"world_blocked"`, or service error code / `"http_<code>"`.
  - `tests/test_mod_lua.py`: runs each `tests/mod/test_*.lua` via `lupa` and compiles every `.lua` file under `mod/luantibridge`.

- [ ] **Step 1: Write failing Lua store and API tests plus Python runner**

`tests/test_mod_lua.py` pattern:
```python
import os
from pathlib import Path
import lupa

ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = ["test_store.lua", "test_api.lua"]  # extend in later tasks


def _run(script):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    previous = os.getcwd()
    os.chdir(ROOT)
    try:
        lua.execute('package.path = "' + str(ROOT / "?.lua") + ';" .. package.path')
        lua.execute(f'dofile("{ROOT / script}")')
    finally:
        os.chdir(previous)


def test_lua_tests():
    for name in LUA_TESTS:
        _run(f"tests/mod/{name}")


def test_mod_lua_sources_compile():
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    for path in sorted((ROOT / "mod/luantibridge").glob("*.lua")):
        lua.execute(f'assert(loadfile("{path}"))')
```

`tests/mod/stub_core.lua` provides a `M.new()` core with: `dir`, in-memory mod storage table (`get_mod_storage()` returning object with `get_string`/`set_string`), deterministic `sha256` derived from its input (e.g., sha256-like hex from repeated pattern plus hash of string; tests only need hex and change when input changes), `serialize`/`deserialize` using load/string formatting (copy timeboxd pattern), `get_us_time`, `write_json` (returns data table for test; API tests can override), `parse_json` (returns data, nil), `request_http_api`, and `log` capture. Keep mutable capture tables so tests can inspect.

`tests/mod/test_store.lua` asserts:
- UUID format matches `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`.
- `get_uuid()` same across two `Store.new(core)` instances sharing storage; different when storage empty.
- `reset_uuid()` returns two different valid UUIDs, persists new one, old != new.
- Block registry persists across new Store instances: set block `b_1_2_m3` kind `lever` state true, `set_block_state` false, another block, remove; `get_blocks()` returns independent copy (mutating returned table doesn't affect store).
- Corrupt serialized blocks storage falls back to empty table without error.

`tests/mod/test_api.lua` with fake `http.fetch`:
- sync("u1", payload, cb) creates POST to `http://svc/v1/worlds/u1/sync`, Authorization `Bearer tok`, Content-Type JSON, timeout 5, `data` requested; `core.write_json(payload)` or table.
- successful JSON response `{commands={}}` -> callback(data, nil) with parsed table.
- empty response body 204 -> callback({}, nil).
- non-2xx with JSON `{"error":"world_blocked"}` on 410 -> callback(data, "world_blocked").
- non-2xx no JSON code 500 -> callback(nil, "http_500").
- 422 with `{"error":"validation_error"}` -> callback(data, "validation_error").
- `res.succeeded=false, res.timeout=true` -> timeout; succeeded false otherwise -> "network"; success code but malformed JSON `res.data="not json"` with core.parse_json returning nil, "err" -> "invalid_response".
- Base URL trailing slash trimmed: "http://svc/" path yields "http://svc/v1/worlds/u1/sync".

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_mod_lua.py -v`
Expected: FAIL (missing mod files or Lua assertions).

- [ ] **Step 3: Implement mod.conf, store.lua, api.lua, stub**

`mod.conf`:
```ini
name = luantibridge
description = Bridge Luanti world state to Home Assistant over MQTT
optional_depends = mesecons
```
`store.lua`:
- storage keys `"uuid"` and `"blocks"`.
- UUID generation: hash `tostring(core.get_us_time()) .. tostring(os.time()) .. tostring(math.random())` with `core.sha256`, take first 32 lowercase hex chars; fallback if non-hex? Ensure format; set version nibble 4 and variant nibble 8-b. Format `8-4-4-4-12`.
- `get_blocks` returns decoded table or `{}`; `deserialize` wrapped in pcall, require table else `{}`. Store each block as `{kind=kind, state=state}`. `set_block` creates/updates; `set_block_state` updates state if exists; remove deletes.
- Deep-ish copy: return new tables for registry so caller can't mutate internal? Store reads storage each call or caches? Simpler read/deserialize each call; tests require get_blocks copy; implement fresh table.
`api.lua`:
- Trim trailing slashes from base_url in `Api.new` (`base_url:gsub("/+$", "")`).
- `http.fetch` request fields as timeboxd api. Note Luanti `core.request_http_api` returns a table with fetch; tests fake.
- Response parsing use `core.parse_json(res.data, nil, true)`; treat empty body as `{}`.
- If body parse fails on non-2xx with no data, error `http_<code>`; if malformed success -> invalid_response.
- 410 with body.error == "world_blocked" returns error string `"world_blocked"` (body.error already).
- HTTP 204 empty data -> callback({}, nil).
- Use `pcall`? no.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_mod_lua.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add mod/luantibridge/mod.conf mod/luantibridge/store.lua mod/luantibridge/api.lua tests/mod/stub_core.lua tests/mod/test_store.lua tests/mod/test_api.lua tests/test_mod_lua.py
git commit -m "feat: add luanti mod storage, uuid and http client"
```

---

### Task 11: Mod Control Registry, Sync Loop, Init, and Reset Command

**Files:**
- Create: `mod/luantibridge/controls.lua`, `mod/luantibridge/sync.lua`, `mod/luantibridge/init.lua`, `tests/mod/test_controls.lua`, `tests/mod/test_sync.lua`, `tests/mod/test_init.lua`
- Modify: `tests/test_mod_lua.py` (add test files to `LUA_TESTS`)
- Test: `tests/mod/test_controls.lua`, `tests/mod/test_sync.lua`, `tests/mod/test_init.lua`

**Interfaces:**
- Consumes: `Store`, `Api` from Task 10.
- Produces:
  - `controls.lua`: `Controls.new(core) -> controls` with:
    - `controls:count() -> integer`
    - `controls:register_switch(id, def) -> ok:boolean, err:string?` (def keys `label` optional, `get` function, `set` function)
    - `controls:unregister_switch(id)`
    - `controls:register_block(id, kind, label, apply) -> ok, err` (kind in lever/lamp/blinds/button; apply function `(action) -> boolean`)
    - `controls:unregister_block(id)`
    - `controls:set_block_state(id, state: boolean)`
    - `controls:snapshot() -> list[table]` entries `{id, kind, label, state?}`
    - `controls:apply_action(id, action) -> boolean`
    - Error codes: `"invalid_id"`, `"duplicate"`, `"invalid_callbacks"`, `"invalid_label"`, `"invalid_kind"`, `"limit_reached"`, `"not_found"`.
  - `sync.lua`: `Sync.new(core, api, controls, options) -> sync` where options = `{world_uuid, session_id, world_name, mod_version, interval}`; methods `sync:start()`, `sync:stop()`, `sync:set_world_uuid(uuid)`, `sync:build_payload() -> table`, `sync:run_once()` (sends one request if not in flight; exposed for tests).
  - `init.lua`: reads settings `luantibridge.url`, `luantibridge.token`, `luantibridge.interval`; loads Store/Controls/Api/Sync; registers chat command `luantibridge_reset_uuid` with `privs = {server = true}`; starts sync only when URL, token, HTTP API available.

- [ ] **Step 1: Write failing Lua tests**

`test_controls.lua`:
```lua
-- stub core with log capture
local Controls = dofile("mod/luantibridge/controls.lua")
local c = Controls.new(core)
assert(c:count() == 0)
local ok, err = c:register_switch("porch", {label="Porch", get=function() return true end, set=function(v) end})
assert(ok and err == nil)
assert(c:count() == 1)
assert(select(2, c:register_switch("Porch", {})) == "invalid_id")
assert(select(2, c:register_switch("porch", {})) == "duplicate")
assert(select(2, c:register_switch("ok", {get=function() return true end})) == "invalid_callbacks")
assert(select(2, c:register_switch("ok", {label=5, get=function() end, set=function() end})) == "invalid_label")
-- snapshot entry: id "s_porch", kind "switch", label "Porch", state true
-- getter returns error/non-boolean: last valid state reported; if never valid, omitted; log throttled
-- setter returns false or errors: apply_action false; nil/true success; unknown/mismatched action false
-- block registration max total 128, labels, snapshot omits state for button, register errors
-- snapshot sorted by id
```
Exact assertions:
- `snapshot()` on two switches `"b"` and `"a"` returns IDs order `"s_a"`, `"s_b"`.
- Label defaults to raw switch id when omitted; label longer than 80 or non-string returns `"invalid_label"`? Pydantic would reject >80 and server 422; mod can reject `#label > 80` -> invalid_label. Define.
- For getter fallback: switch registered with get returns `"bad"` first and never boolean -> snapshot omits; then get returns false -> entry state false; then get errors -> entry still false; then get returns true -> entry true. Capture log count = 1 for repeated invalid calls (throttled). Need stub getter sequence via closure.
- Setter test: register `porch` with set returning false -> apply true? false; set returns nil -> true; set errors -> false; action on/off mapping. After apply, getter state updated in stub to verify idempotence expectation.
- Limit: register 127 switches ids `s_`? API id raw up to 40; use `sw123`; then one block registration reaches 128; next register returns limit_reached. Avoid loops too big fine.

`test_sync.lua`:
- Stub core with `after`, `get_timeofday`, `get_connected_players`, settings, log; stub api with manual callbacks; stub controls snapshot/apply.
- Payload assertions: keys name, session_id, mod_version, time_of_day, players list with names/hp, controls snapshot, `acks` absent when none. World name from options not core.
- `start()` schedules first tick after interval; tick triggers one api.sync; while in flight no second request scheduled; complete success schedules next after interval; network failure schedules 2 then 4 then 8... capped 60; success resets to interval.
- Response commands:
  - command `{id="c1", control="s_porch", action="on"}` where controls.apply_action returns true -> next `build_payload().acks` contains `"c1"`.
  - After a successful sync, acks sent are cleared; if a command response repeats applied id "c1" later (lost response scenario), apply_action is not called again and id is re-added to acks.
  - Failed apply (returns false) not added to acks; next response includes command again; eventually succeeding acks once.
  - 410 error `"world_blocked"`: logs one message for repeated blocked responses, does not call apply_action, schedules backoff; success resets blocked log state.
  - `set_world_uuid("new")` affects next request path/payload UUID.
- `run_once()` maybe call directly; ensure timer single flight.

`test_init.lua`:
- Load `init.lua` with stub core settings: missing url logs error and does not schedule HTTP; controls/store still initialized? At minimum logs message containing `luantibridge.url` and returns; if http API nil logs error.
- Chat command registration captured with `privs.server == true`; invoking function calls store:reset_uuid (stub), updates sync world uuid, sends chat message; old and new UUID strings appear.
- When settings valid, `core.after` scheduled (via Sync:start).

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_mod_lua.py -v`
Expected: FAIL for missing files/assertions.

- [ ] **Step 3: Implement `controls.lua`, `sync.lua`, `init.lua`**

`controls.lua`:
- Internal records keyed by full control id (`s_<raw>` or block id). Total count <= 128. Register block checks `kind`.
- Custom switch snapshot:
  - call `get` in `pcall`; if `ok and type(value) == "boolean"`: set last_state=value, clear warned flag, include `{id, kind="switch", label, state=value}`.
  - else if last_state ~= nil: log warning only once per failure streak (when `warned ~= true`), include `{id, kind="switch", label, state=last_state}`.
  - else: log warning once, omit entry.
- Block snapshot entries: kind/label/id; include `state` only when kind ~= "button" (boolean stored; default false).
- `apply_action`: kind-action map: switch/lever/lamp on/off -> bool; blinds open/close -> bool (open=true); button press only. Mismatch/unknown -> false. For switch: `pcall(rec.set, bool)`; success = ok and result ~= false. For blocks: `pcall(rec.apply, action)`; success = ok and result ~= false. Return bool.
- Registration label validation: nil/"" defaults (switch raw id; block label required non-empty? blocks pass generated label); non-string or >80 chars -> invalid_label. Switch raw id pattern check with Lua pattern/manual, length 1..40. Block IDs validated by blocks module; controls accepts `b_...` or `s_...`? register_block id starts `b_`; validate string nonempty and not duplicate; perhaps trust blocks. Tests only valid ids.
- `unregister_*` removes; not found no error.

`sync.lua`:
- Internal state: in_flight bool, stopped bool, pending_job, acks array, seen map + seen_order, blocked_logged bool, failures=0, world_uuid.
- `next_delay(success)`: success -> interval; failure count++ -> `math.min(60, 2 ^ failures)` (failures=0 before first failure yields 1? Define failure #1 -> 2: increment failures then delay = min(60, 2 ^ (failures+1))? Let's define array: failure 1 => 2, 2=>4, 3=>8, 4=>16, 5=>32, 6=>60 (2^6=64 capped 60). `failures` increment then `math.min(60, 2 ^ math.min(failures + 1, 6))` yields fail1=4 wrong. Simpler `backoff` starts 2; on failure schedule current backoff then double cap 60; on success reset backoff=2. First fail uses 2, second 4, etc. Tests expect [2,4,8,...]. Good.
- `start()`: if stopped false schedule after interval; job callback sets job nil and calls `run_once()`.
- `run_once()`: if in_flight or stopped return; build payload; in_flight=true; call `api.sync(world_uuid, payload, callback)`; API could call callback synchronously in tests; handle. In callback: in_flight=false; if stopped return; if err == nil: failures/backoff reset; process_commands(data.commands); clear acks list **before** process commands (since sent acks were consumed by service); schedule next after interval. Wait build payload copied acks; if callback success, clear acks list then process commands adds new ones. If err == "world_blocked": log once; schedule next after backoff (advance backoff); do not clear acks; don't process commands. If other err: schedule next after backoff; leave acks and seen. What if success data has no commands table? treat empty. Validate commands entries fields strings; malformed skip? log? skip.
- `process_commands(commands)`: for each command table id/control/action strings: if seen[id]: add id to acks if not already; else `ok = controls:apply_action(control, action)` (call direct; controls wraps pcall? apply_action itself uses pcall; wrap in pcall anyway); if ok: seen[id]=true, push order, prune oldest when >128 (remove from seen); add to acks if not present. If false: do nothing (retry).
- `build_payload`: players built via pcall: `core.get_connected_players()` returns iterable table; for each player: `pcall(player.get_name, player?)` — Luanti ObjectRef methods called colon `player:get_name()`; so use `pcall(function() return player:get_name() end)` and `get_hp`; include `{name=name,hp=hp}` if name string and hp number; skip invalid/NaN/inf. Controls snapshot via `controls:snapshot()`. `time_of_day = core.get_timeofday()`; ensure number else 0. Include `acks = {table.unpack(acks)}` only when nonempty (copy).
- `set_world_uuid(uuid)` updates field; acks/seen remain (same world clone? maybe okay; on reset UUID, new world should not send old acks? clear? Not required; plan could clear acks/seen? Keep simple, set uuid; commands/acks from old world could be sent to new; UUID reset for clone while running weird. Design doesn't specify. Don't test.)
- `stop()` sets stopped true, cancels scheduled job if method exists. `start` schedules first after interval.

`init.lua`:
- modname, modpath, DIR_DELIM fallback `/`; load `store.lua`, `controls.lua`, `api.lua`, `sync.lua` via dofile(modpath..sep..file).
- `setting(name, default)` uses `core.settings:get(name)`; empty/nil -> default.
- Create `store = Store.new(core)`, `controls = Controls.new(core)`.
- Placeholder comment `-- blocks are loaded here in a later task` before checking HTTP; Task 12 inserts blocks there so blocks work even when HTTP config missing.
- HTTP config: `local http = core.request_http_api()`; base_url/token trimmed? token not trim; `service_url = setting("luantibridge.url", "")`; `token = setting("luantibridge.token", "")`; `interval = tonumber(setting("luantibridge.interval","2")) or 2; clamp 1..10`.
- If url/token empty: `core.log("error", "[luantibridge] luantibridge.url and luantibridge.token are required.")`; return (blocks already loaded). If `not http`: log error containing `secure.http_mods`; return.
- Create `api = Api.new(core, http, url, token)`; `world_name = core.get_worldpath():match("([^/\\]+)$") or "world"`; `sync = Sync.new(core, api, controls, {world_uuid=store:get_uuid(), session_id=Store.make_uuid(core), world_name=world_name, mod_version="0.1.0", interval=interval})`; `sync:start()`.
- Chat command registered regardless of HTTP config? Yes reset command useful; register after sync maybe sync variable upvalue nil; function:
```
core.register_chatcommand("luantibridge_reset_uuid", {
  params = "", description = "Assign a new bridge UUID to this world",
  privs = {server = true},
  func = function(name, param)
    local old, new = store:reset_uuid()
    if sync then sync:set_world_uuid(new) end
    local message = "[luantibridge] UUID reset: " .. old .. " -> " .. new
    if core.chat_send_player then core.chat_send_player(name, message) end
    return true, message
  end,
})
```
- Need local sync declared before chat command. Log `core.log("action",...)` maybe.
- If no http, blocks still loaded later; reset works.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_mod_lua.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add mod/luantibridge/controls.lua mod/luantibridge/sync.lua mod/luantibridge/init.lua tests/mod/test_controls.lua tests/mod/test_sync.lua tests/mod/test_init.lua tests/test_mod_lua.py
git commit -m "feat: add mod control registry, sync loop and reset command"
```

---

### Task 12: Bridge-Owned Block Nodes, Textures, and In-Game Actions

**Files:**
- Create: `mod/luantibridge/blocks.lua`, `mod/luantibridge/textures/{lever_off,lever_on,lamp_off,lamp_on,blinds_closed,blinds_open,button_off,button_on}.png`, `scripts/make_textures.py`, `tests/mod/test_blocks.lua`, `tests/test_assets.py`
- Modify: `mod/luantibridge/init.lua`, `tests/test_mod_lua.py`
- Test: `tests/mod/test_blocks.lua`, `tests/test_assets.py`

**Interfaces:**
- Consumes: `controls` registry (Task 11), `store` (Task 10).
- Produces:
  - `blocks.lua`: `Blocks.new(core, controls, store, modpath, mesecons_adapter)` (5th arg may be nil; Mesecons task 13 passes adapter) returning blocks object. Exposed helpers `blocks.block_id(pos) -> string`, `blocks:apply_action(control_id, action) -> boolean`, `blocks:set_state(pos, state) -> boolean`. Internal node callbacks use these.
  - `init.lua` loads blocks after controls and before HTTP checks: `local Blocks = dofile(...); local blocks = Blocks.new(core, controls, store, modpath, nil)`.
  - Node names exactly: `luantibridge:lever_off`, `luantibridge:lever_on`, `luantibridge:lamp_off`, `luantibridge:lamp_on`, `luantibridge:blinds_closed`, `luantibridge:blinds_open`, `luantibridge:button_off`, `luantibridge:button_on`.

- [ ] **Step 1: Write failing asset and block tests**

`tests/test_assets.py`:
```python
from pathlib import Path
import struct

ROOT = Path(__file__).resolve().parents[1]
NAMES = ["lever_off", "lever_on", "lamp_off", "lamp_on", "blinds_closed", "blinds_open", "button_off", "button_on"]


def test_texture_files_are_distinct_16x16_pngs():
    blobs = []
    for name in NAMES:
        path = ROOT / "mod/luantibridge/textures" / f"{name}.png"
        data = path.read_bytes()
        assert data[:8] == b"\x89PNG\r\n\x1a\n"
        width, height = struct.unpack(">II", data[16:24])
        assert (width, height) == (16, 16)
        blobs.append(data)
    assert len(set(blobs)) == 8
```

`tests/mod/test_blocks.lua`:
- Stub core node registry: `register_node(name, def)` captures; `get_node_or_nil(pos)`, `set_node`, `swap_node`, `get_node`, `remove_node`, `get_item_group`? need only used. `after` captures jobs; `register_lbm` captures callback; `get_modpath`; `log`; `chat_send_player`; `get_worldpath`; mod storage. Load `store.lua`, `controls.lua`, `blocks.lua`; create blocks.
- Assert 8 node names registered; resting nodes (lever_off, lamp_off, blinds_closed, button_off) not marked `not_in_creative_inventory`; other four marked in groups (`groups.not_in_creative_inventory == 1`); `drop` from each state points to resting node; textures references contain exact texture filenames (node def `tiles` includes `"lever_off.png"` etc.); lamp_on `light_source == 14`, lamp_off not 14; blinds_open `light_propagates == true`, blinds_closed not true (or false). All defs have after_place_node, after_dig_node, on_rightclick, on_place.
- `block_id` encoding: `{x=-10,y=64,z=-3}` -> `"b_m10_64_m3"`; `{x=8,y=64,z=2}` -> `"b_8_64_2"`.
- Place lever at `{x=10,y=64,z=3}`: simulate node placed (`luantibridge:lever_off`), call `after_place_node(pos, placer, itemstack, pointed_thing)`; assert controls snapshot contains entry id `b_10_64_3`, kind `"lever"`, label `"Lever (10, 64, 3)"`, state false; store registry persisted.
- Right-click lever: call `on_rightclick(pos, node, clicker, itemstack, pointed_thing)`; node swaps to `lever_on` preserving `param2`; controls state true; store state true; returns itemstack; second click back.
- Lamp right-click on/off; blinds right-click toggles between closed (false) and open (true); button: right-click from button_off swaps to button_on and schedules `core.after(1, fn)`; second click while on does nothing; run scheduled fn after node still button_on -> swaps back off; if button dug/swapped before timer, callback does not overwrite non-button node.
- Apply action validation:
  - `controls:apply_action("b_10_64_3", "on")` on lever_off -> true and node lever_on/state true; repeat `"on"` -> true, no extra node change needed, state true; `"off"` -> false state; `"open"` -> false; unknown id -> false.
  - lamp `"on"/"off"`, blinds `"open"/"close"`, button `"press"`; wrong actions false.
  - Unloaded/missing node (`get_node_or_nil` returns nil) -> false, state unchanged; node replaced by `"other:block"` -> false.
- Placement limit: fill controls with 128 dummy blocks/switches; call `on_place` on lever node def with stub placer/pointed thing; assert returned itemstack is same and core `item_place` not called; under limit calls `core.item_place` (stub returns a stack).
- Dig: after_place then `after_dig_node`; control removed from controls/snapshot and store.
- Reload: new Controls/Blocks same store registers stored blocks into controls even before nodes load; LBM action on lever_on repairs state true and missing entry; LBM on button_on swaps to button_off; LBM registration `run_at_every_load == true` and nodenames lists all 8.
- Button snapshot entry has no `state` field.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_assets.py tests/test_mod_lua.py -v`
Expected: FAIL missing textures/blocks.

- [ ] **Step 3: Generate textures and implement `blocks.lua` and init wiring**

Textures: write `scripts/make_textures.py` using only stdlib (`struct`, `zlib`) to emit 8 distinct 16x16 PNGs. Use simple per-block palettes/patterns (lever: gray base with green/red indicator; lamp: dark/light warm glass; blinds: horizontal slats light/dark; button: round button; on/off states visibly different). Run `python scripts/make_textures.py` and commit PNGs.

`blocks.lua`:
- Node definitions exact names/properties described above. Use `core.register_node(name, def)`. `on_place(itemstack, placer, pointed_thing)`: if `controls:count() >= 128` then `core.log("warning", "[luantibridge] control limit reached")`; return itemstack unchanged; else return `core.item_place(itemstack, placer, pointed_thing)`. Note stub core has `item_place`.
- State helpers: map node/state for each kind; `set_state(pos, state)`: get node; determine new node name; call `core.swap_node(pos, {name=newname, param2=node.param2})`; update `controls:set_block_state(id, normalized_state)` and `store:set_block_state(id, normalized_state)`; for lever/lamp normalized state = bool; blinds bool true=open=false closed; button not passed to set_state except pulse functions? Define separate pulse.
- Registration on place: id = block_id(pos), kind from node name, label kind label (`Lever`, `Lamp`, `Blinds`, `Button`) + `" (<x>, <y>, <z>)"`; `controls:register_block(id, kind, label, function(action) return blocks:apply_action(id, action) end)`; if fails due limit after placement, swap back? `on_place` prevents; if duplicate maybe unregister? Then store record with state (false for resting). Ensure `after_place_node` registers state and store.
- `after_dig_node(pos)`: id; controls:unregister_block(id); store:remove_block(id).
- Apply action:
  - decode id -> coordinates; verify pattern; `node = core.get_node_or_nil(pos)`; nil -> false.
  - Determine kind/state from current node name (must start with `luantibridge:` and belong to stored kind? If node is non-bridge -> false).
  - Stateful action map:
    - lever/lamp: on -> true, off -> false
    - blinds: open -> true, close -> false
  - If action unsupported for kind -> false; desired == current -> update registry state and return true (idempotent, no swap required); else `set_state(pos, desired)` return true.
  - Button: action must `"press"`; if node is `button_off`: swap to `button_on`, ensure controls/store block record exists (register if needed with state false), `core.after(1, function() local n=core.get_node_or_nil(pos); if n and n.name=="luantibridge:button_on" then core.swap_node(pos,{name="luantibridge:button_off", param2=n.param2}); end end)`; return true. If node is `button_on`: return true (already pulsing; no extra timer). If unknown/non-button -> false.
- Right-click:
  - For stateful read current state; `set_state(pos, not current)`; return itemstack.
  - Button: if button_off call pulse via apply action `"press"`; if on return itemstack.
- LBM:
  - register_lbm `{name="luantibridge:refresh", nodenames={all 8}, run_at_every_load=true, action=function(pos,node) ... end}`.
  - On action: derive kind/state; if kind button and node.name == button_on: swap node to button_off (reset stuck pulse on load) before register; ensure block record exists via controls:register_block (ignore duplicate); `controls:set_block_state(id, state)` for stateful; `store:set_block(id, kind, state)`; for button store state false.
  - During `Blocks.new`, iterate `store:get_blocks()` sorted by id; register each against controls with apply closure/state; stored entries valid only for known kinds; skip invalid. Needs decode positions not required for controls state; apply uses id decode.
- `block_id` helper exported; parsing coordinates helper local.
- Modify `init.lua` to load blocks before HTTP config check, passing nil Mesecons adapter.
- Add `test_blocks.lua` to `LUA_TESTS`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_assets.py tests/test_mod_lua.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add mod/luantibridge/blocks.lua mod/luantibridge/textures mod/luantibridge/init.lua scripts/make_textures.py tests/mod/test_blocks.lua tests/test_assets.py tests/test_mod_lua.py
git commit -m "feat: add bridge-owned interactive blocks and textures"
```

---

### Task 13: Optional Mesecons Hooks

**Files:**
- Create: `mod/luantibridge/mesecons.lua`, `tests/mod/test_mesecons.lua`
- Modify: `mod/luantibridge/init.lua`, `mod/luantibridge/blocks.lua`, `tests/test_mod_lua.py`
- Test: `tests/mod/test_mesecons.lua`

**Interfaces:**
- Consumes: Luanti `core.get_modpath("mesecons")`, global `mesecon` API; `blocks` module.
- Produces:
  - `mesecons.lua`: `Mesecons.detect(core) -> adapter | nil`. Adapter has methods `receptor_on(pos, node)`, `receptor_off(pos, node)`, `receptor_fields(state)` (`"on"`/`"off"`), `effector_fields(action_on, action_off)`.
  - `Blocks.new(core, controls, store, modpath, mesecons_adapter)` uses adapter when non-nil.
  - `init.lua` loads `mesecons.lua`, calls `Mesecons.detect(core)`, passes result to `Blocks.new`.

- [ ] **Step 1: Write failing Mesecons tests**

Test stub sets `_G.mesecon = {state={on="on",off="off"}, rules={buttonlike_get=function(node) return {{x=1,y=0,z=0}} end}, receptor_on=function(pos, rules) ..., receptor_off=...}` and core `get_modpath("mesecons")` returns `"/mods/mesecons"`; capture calls.

Assertions:
- `detect` returns nil when `get_modpath("mesecons")` is nil, when global `mesecon` missing, or when required functions/fields are missing (e.g., no `receptor_on`, no `rules.buttonlike_get`, no `state.on`).
- With stub present, blocks created with adapter register node defs:
  - lever_off/on and button_off/on have a `mesecons` field (`mesecons = {receptor = {...}}`) with `state` matching `m.state.on`/`m.state.off` and `rules` function returning buttonlike rules.
  - lamp_off/on and blinds_closed/open have a `mesecons` field (`mesecons = {effector = {...}}`) with `rules` function and `action_on`/`action_off` functions.
- Lever right-click/apply calls `receptor_on(pos, rules)` after switching on, `receptor_off(pos, rules)` after switching off.
- Button right-click/press calls `receptor_on`, and after the 1 s timer swaps off and calls `receptor_off`.
- Effector `action_on(pos, node)` on lamp switches lamp to on and updates controls/store state; `action_off` switches off. Same for blinds open/closed. These changes appear in `controls:snapshot()`.
- Without mesecons detection, node defs have no `mesecons` field and blocks still work (basic cases from Task 12).

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_mod_lua.py -v`
Expected: FAIL missing `mesecons.lua`/fields.

- [ ] **Step 3: Implement Mesecons adapter and wire blocks/init**

`mesecons.lua`:
- Detect requires `core.get_modpath("mesecons")` truthy, `type(rawget(_G,"mesecon")) == "table"`, functions `receptor_on`, `receptor_off`, `rules.buttonlike_get`, and `state.on`, `state.off` non-nil. Use `pcall` cautiously? Detection pure checks enough.
- Adapter `receptor_on(pos, node)` calls `m.receptor_on(pos, m.rules.buttonlike_get(node))`; `receptor_off` similarly. `receptor_fields(state)` returns `{receptor = {state = m.state[state], rules = function(node) return m.rules.buttonlike_get(node) end}}` (note `state` string "on"/"off").
- `effector_fields(action_on, action_off)` returns `{effector = {rules = function(node) return m.rules.buttonlike_get(node) end, action_on = action_on, action_off = action_off}}`.
- Blocks:
  - Add `mesecons` field to each node definition when adapter present using these helpers. Receptor fields state "on"/"off" matching node state. Effector fields callbacks call `set_state(pos, true/false)` (for blinds true open; for lamp true on), which updates controls/store state. Beware effector callback receives `(pos, node)`; `set_state` re-reads node.
  - When lever/button node changes state via right-click, command, or pulse, call adapter receptor_on/off with current node (or old? Use new node). For `set_state`, after swapping get `new_node` and call receptor if kind lever; for button pulse helpers call receptor on swap on and after swap off. Button LBM reset to off should call receptor_off? When chunk loads button_on reset; call receptor_off after swapping? Should avoid triggering world at load? Spec not detailed; plan: call receptor_off only when transitioning pulse off via timer/rightclick, not LBM reset? Better call if adapter present to keep circuit consistent; test may not expect. Define: LBM reset off calls receptor_off after swap. Test covers button normal pulse.
  - Effector callbacks must not recursively call receptor (lamp/blinds are not receptors). Good.
- `init.lua`: load `mesecons.lua`, `local mesecons = Mesecons.detect(core)`, pass to `Blocks.new(..., mesecons)`.
- Add `test_mesecons.lua` to `LUA_TESTS`.

- [ ] **Step 4: Run tests and verify pass**

Run: `pytest tests/test_mod_lua.py -v`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add mod/luantibridge/mesecons.lua mod/luantibridge/blocks.lua mod/luantibridge/init.lua tests/mod/test_mesecons.lua tests/test_mod_lua.py
git commit -m "feat: add optional mesecons hooks for bridge blocks"
```

---

### Task 14: Packaging, Installer, Environment Example, and README

**Files:**
- Create: `Dockerfile`, `.dockerignore`, `docker-compose.yml`, `.env.example`, `scripts/install_mod.sh`, `README.md`, `tests/test_install_script.py`, `tests/test_packaging.py`
- Test: `tests/test_install_script.py`, `tests/test_packaging.py`

**Interfaces:**
- Consumes: all previous deliverables.
- Produces: runnable container image, compose example, mod installer, operator documentation.

- [ ] **Step 1: Write failing packaging and installer tests**

`tests/test_install_script.py`:
```python
import subprocess


def test_install_script_copies_mod_and_prints_config(tmp_path):
    game = tmp_path / "game"; game.mkdir()
    result = subprocess.run(["bash", "scripts/install_mod.sh", str(game)], check=True, capture_output=True, text=True)
    target = game / "mods" / "luantibridge"
    assert (target / "mod.conf").exists()
    assert (target / "init.lua").exists()
    assert (target / "blocks.lua").exists()
    assert (target / "textures" / "lamp_on.png").exists()
    assert "secure.http_mods" in result.stdout
    assert "luantibridge.url" in result.stdout
    assert "luantibridge.token" in result.stdout
    assert "load_mod_luantibridge = true" in result.stdout


def test_install_script_requires_argument():
    result = subprocess.run(["bash", "scripts/install_mod.sh"], capture_output=True, text=True)
    assert result.returncode == 2
    assert "usage" in result.stderr.lower()
```

`tests/test_packaging.py`:
- `Dockerfile` contains `FROM python:3.12-slim`, copies `src`, runs `pip install --no-cache-dir .`, exposes `8080`, and CMD starts `uvicorn luanti_bridge.main:app` on `0.0.0.0:8080`; `pyproject.toml` source package data includes `static/*`.
- `docker-compose.yml` defines service using `build: .`, volume `./data:/data`, `env_file` or environment mapping including `BRIDGE_TOKEN`, `ADMIN_TOKEN`, `DB_PATH=/data/bridge.db`, and a port mapping for `8080`; does not contain real secrets.
- `.env.example` lists every environment variable from Global Constraints and no real secrets (dummy tokens clearly labelled `change-me`).
- `README.md` contains sections/strings: "Requirements", "MQTT broker", "Bridge service", "Install the mod", "Blocks", `/giveme luantibridge:lever_off`, `luantibridge:lamp_off`, `luantibridge:blinds_closed`, `luantibridge:button_off`, "Virtual switches", `register_switch`, "Mesecons", "Home Assistant", "Backup", "Security", and compatibility targets `Luanti 5.8`, `Home Assistant 2024.1`, `Python 3.12`. Also includes manual smoke steps from spec acceptance (place blocks, toggle, dig cleanup, restart, block/unblock). Test uses substring checks.

- [ ] **Step 2: Run tests and verify failure**

Run: `pytest tests/test_install_script.py tests/test_packaging.py -v`
Expected: FAIL missing files.

- [ ] **Step 3: Add packaging, installer, env example, README**

- `Dockerfile` as above; `EXPOSE 8080`; `ENV DB_PATH=/data/bridge.db PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1`; copy `pyproject.toml README.md` and `src`; install; CMD uvicorn `luanti_bridge.main:app --host 0.0.0.0 --port 8080`.
- `.dockerignore`: `.git`, `.venv`, `__pycache__`, `tests`, `mod`, `docs`, `data`, `*.egg-info`, `.pytest_cache`.
- `docker-compose.yml`: service `luanti-bridge`, `build: .`, `restart: unless-stopped`, `ports: ["8080:8080"]`, `volumes: ["./data:/data"]`, `env_file: .env`, environment `DB_PATH: /data/bridge.db`; comment that production should terminate TLS at a reverse proxy and point mod `luantibridge.url` at HTTPS URL. Include commented example of exposing through reverse proxy? Plain comments enough.
- `.env.example`: all vars with safe example values and placeholders `change-me`.
- `scripts/install_mod.sh`: same style as timeboxd script; requires one game-dir arg; copies `mod/luantibridge` to `<game>/mods/luantibridge` (remove target first); prints minetest.conf lines:
```ini
secure.http_mods = luantibridge
luantibridge.url = https://bridge.example.lan
luantibridge.token = <BRIDGE_TOKEN>
luantibridge.interval = 2
# Existing worlds: world.mt
load_mod_luantibridge = true
```
- `README.md`: full operator guide covering:
  - Overview of bridge + mod + broker + HA.
  - Requirements and compatibility.
  - Broker: existing broker or HA Mosquitto add-on; create MQTT user; set env; TLS options.
  - Bridge service: copy `.env.example` to `.env`, set tokens, compose up, data volume backup with `sqlite3 data/bridge.db ".backup ..."`, reverse proxy TLS note; admin URL `/admin` with admin token.
  - Install mod: script + manual config; enable per world via `world.mt` or world config screen; note `secure.http_mods` must include all HTTP mods in use.
  - Blocks: all four types, right-click works offline, `/giveme` node names, no recipes v1, no existing block adapters, Mesecons optional hooks, lamp/blinds effector behavior.
  - Virtual switches Lua example and failure contract.
  - Home Assistant: MQTT integration, entities per world, availability, themes? no; rename world in admin; block/unblock world.
  - MQTT topics table.
  - Security notes.
  - Manual acceptance checklist matching spec steps 1-13.
  - Deferred/future note.
- Run `python scripts/make_textures.py` if textures not generated? Already Task 12.

- [ ] **Step 4: Run full test suite and packaging checks**

Run: `pytest -v`
Expected: all tests pass.
Run: `python -m compileall -q src`
Expected: exit 0.
If Docker is available: `docker build -t luanti-bridge:test .` and `docker run --rm --entrypoint python luanti-bridge:test -c "import luanti_bridge; print('ok')"`; expected success. If Docker is not installed, report that it was skipped rather than claiming a build passed.

- [ ] **Step 5: Commit**

```bash
git add Dockerfile .dockerignore docker-compose.yml .env.example scripts/install_mod.sh README.md tests/test_install_script.py tests/test_packaging.py
git commit -m "feat: add packaging, mod installer and operator documentation"
```

---

## Self-Review Notes

- Spec coverage: configuration (Task 1), persistence/cleanup (Tasks 2, 7), validation/limits (Task 3), commands (Tasks 4, 6, 11, 12), topics/discovery/state (Task 5), sync and reconciliation (Task 6), lifecycle/reconnect/watchdog/blocked worlds/pending clears (Task 7), MQTT transport and LWT (Task 8), HTTP API/auth/admin page (Task 9), mod storage/API/reset (Task 10), virtual controls/sync loop (Task 11), bridge-owned blocks/textures (Task 12), Mesecons (Task 13), packaging/docs (Task 14).
- Review Focus input classes have named tests in Tasks 3, 6, 7, 11, 12.
- Interfaces are named consistently across tasks: `Publisher.publish(...) -> bool`, `control_id`, `state_topic`, `WorldView`, `WorldRecord`, `ControlRecord`, `SyncRequest`, `SyncResponse`, `CommandOut`, and the Lua `controls:apply_action(id, action) -> boolean` / `snapshot()` contracts.
- Deferred items from the spec (existing-block adapters, recipes, brightness/color/position, per-player entities, broker UI, ContentDB/GHCR publishing) are intentionally not implemented.

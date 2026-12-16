import threading
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from typing import Protocol

from luanti_bridge.commands import CommandQueue, parse_control_payload
from luanti_bridge.config import Settings
from luanti_bridge.db import Database
from luanti_bridge.discovery import (
    all_discovery_messages,
    control_state_topic,
    control_state_value,
    world_availability_topic,
    world_state_json,
    world_state_topic,
)
from luanti_bridge.errors import ApiError
from luanti_bridge.models import CommandOut, SyncRequest, SyncResponse
from luanti_bridge.registry import (
    ControlRecord,
    WorldRecord,
    delete_control,
    delete_discovery,
    get_world,
    list_controls,
    list_discovery,
    list_worlds,
    set_discovery,
    upsert_control,
    upsert_world,
)


class Publisher(Protocol):
    def publish(self, topic: str, payload: str, retain: bool = False) -> bool: ...


@dataclass
class WorldRuntime:
    session_id: str | None = None
    online: bool = False
    last_seen: int = 0
    world_state_json: str | None = None
    control_states: dict[str, str] = field(default_factory=dict)
    controls: dict[str, ControlRecord] = field(default_factory=dict)


class BridgeService:
    def __init__(
        self,
        settings: Settings,
        db: Database,
        publisher: Publisher | None = None,
        clock: Callable[[], int] | None = None,
    ) -> None:
        self._settings = settings
        self._db = db
        self._publisher = publisher
        self._clock = clock if clock is not None else lambda: int(time.time())
        self._lock = threading.RLock()
        self._queue = CommandQueue()
        self._runtimes: dict[str, WorldRuntime] = {}
        self._load_runtimes()

    def _load_runtimes(self) -> None:
        with self._db.read() as conn:
            worlds = [world for world in list_worlds(conn) if not world.blocked]
            for world in worlds:
                controls = list_controls(conn, world.uuid)
                self._runtimes[world.uuid] = WorldRuntime(
                    online=False,
                    last_seen=world.last_seen,
                    controls={control.control_id: control for control in controls},
                )

    def set_publisher(self, publisher: Publisher | None) -> None:
        with self._lock:
            self._publisher = publisher

    def _publish(self, topic: str, payload: str, retain: bool) -> bool:
        if self._publisher is None:
            return False
        return bool(self._publisher.publish(topic, payload, retain=retain))

    def _clear_topic(self, topic: str) -> bool:
        return self._publish(topic, "", retain=True)

    def sync_world(self, world_uuid: str, payload: SyncRequest, now: int) -> SyncResponse:
        with self._lock:
            with self._db.read() as conn:
                existing = get_world(conn, world_uuid)
            if existing is not None and existing.blocked:
                raise ApiError(410, "world_blocked")

            with self._db.transaction() as conn:
                world_row = upsert_world(
                    conn,
                    world_uuid,
                    payload.name,
                    payload.mod_version,
                    now,
                )

            runtime = self._runtimes.get(world_uuid)
            if runtime is None:
                runtime = WorldRuntime()
                self._runtimes[world_uuid] = runtime

            session_id = str(payload.session_id)
            if runtime.session_id is not None and runtime.session_id != session_id:
                self._queue.drop_world(world_uuid)
            runtime.session_id = session_id

            self._queue.ack(world_uuid, [str(ack) for ack in payload.acks])

            self._reconcile_controls(world_uuid, payload, runtime)
            self._reconcile_discovery(world_uuid, world_row)

            state_json = world_state_json(payload, now)
            self._publish(world_state_topic(self._settings, world_uuid), state_json, True)
            runtime.world_state_json = state_json

            if not runtime.online:
                runtime.online = True
                self._publish(
                    world_availability_topic(self._settings, world_uuid),
                    "online",
                    True,
                )
            runtime.last_seen = now

            commands = [
                CommandOut(id=command.id, control=command.control_id, action=command.action)
                for command in self._queue.pending(world_uuid, now)
            ]
            return SyncResponse(commands=commands)

    def _reconcile_controls(
        self, world_uuid: str, payload: SyncRequest, runtime: WorldRuntime
    ) -> None:
        with self._db.read() as conn:
            old_controls = {
                control.control_id: control
                for control in list_controls(conn, world_uuid)
            }
        desired_by_id = {control.id: control for control in payload.controls}

        for old_id, old in old_controls.items():
            desired = desired_by_id.get(old_id)
            if desired is not None and desired.kind == old.kind:
                continue
            if old.kind != "button":
                state_topic = old.state_topic or control_state_topic(
                    self._settings, world_uuid, old_id
                )
                self._clear_topic(state_topic)
            with self._db.transaction() as conn:
                delete_control(conn, world_uuid, old_id)
            self._queue.drop_control(world_uuid, old_id)
            runtime.control_states.pop(old_id, None)
            runtime.controls.pop(old_id, None)

        for control in payload.controls:
            state_topic = (
                None
                if control.kind == "button"
                else control_state_topic(self._settings, world_uuid, control.id)
            )
            with self._db.transaction() as conn:
                upsert_control(
                    conn,
                    world_uuid,
                    control.id,
                    control.kind,
                    control.label,
                    state_topic,
                )
            runtime.controls[control.id] = ControlRecord(
                world_uuid=world_uuid,
                control_id=control.id,
                kind=control.kind,
                label=control.label,
                state_topic=state_topic,
            )
            if control.kind == "button":
                runtime.control_states.pop(control.id, None)
                continue
            value = control_state_value(control.kind, control.state)
            if runtime.control_states.get(control.id) != value:
                self._publish(state_topic, value, True)
                runtime.control_states[control.id] = value

    def _reconcile_discovery(self, world_uuid: str, world_row: WorldRecord) -> None:
        with self._db.read() as conn:
            current_controls = list_controls(conn, world_uuid)
            stored = list_discovery(conn, world_uuid)
        desired = all_discovery_messages(self._settings, world_row, current_controls)

        for topic, payload in desired.items():
            if stored.get(topic) != payload:
                self._publish(topic, payload, True)
                with self._db.transaction() as conn:
                    set_discovery(conn, world_uuid, topic, payload)
        for topic in stored:
            if topic not in desired:
                self._clear_topic(topic)
                with self._db.transaction() as conn:
                    delete_discovery(conn, world_uuid, topic)

    def on_mqtt_control_command(
        self,
        world_uuid: str,
        control_id: str,
        payload: str,
        retain: bool = False,
        now: int | None = None,
    ) -> None:
        with self._lock:
            if retain:
                return
            runtime = self._runtimes.get(world_uuid)
            if runtime is None or not runtime.online:
                return
            control = runtime.controls.get(control_id)
            if control is None:
                return
            action = parse_control_payload(control.kind, payload)
            if action is None:
                return
            self._queue.enqueue(
                world_uuid,
                control_id,
                action,
                now if now is not None else self._clock(),
                self._settings.command_ttl_seconds,
            )

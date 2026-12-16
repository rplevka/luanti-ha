import threading
import uuid
from dataclasses import dataclass


ACTIONS_BY_KIND: dict[str, dict[str, str]] = {
    "lever": {"ON": "on", "OFF": "off"},
    "switch": {"ON": "on", "OFF": "off"},
    "lamp": {"ON": "on", "OFF": "off"},
    "blinds": {"OPEN": "open", "CLOSE": "close"},
    "button": {"PRESS": "press"},
}


def parse_control_payload(kind: str, payload: str) -> str | None:
    return ACTIONS_BY_KIND.get(kind, {}).get(payload)


@dataclass(frozen=True)
class PendingCommand:
    id: str
    control_id: str
    action: str
    expires_at: int


class CommandQueue:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._queues: dict[str, list[PendingCommand]] = {}

    def enqueue(
        self,
        world_uuid: str,
        control_id: str,
        action: str,
        now: int,
        ttl: int,
    ) -> PendingCommand:
        command = PendingCommand(
            id=str(uuid.uuid4()),
            control_id=control_id,
            action=action,
            expires_at=now + ttl,
        )
        with self._lock:
            self._queues.setdefault(world_uuid, []).append(command)
        return command

    def ack(self, world_uuid: str, command_ids) -> None:
        ids = set(command_ids)
        with self._lock:
            queue = self._queues.get(world_uuid)
            if not queue:
                return
            remaining = [command for command in queue if command.id not in ids]
            if remaining:
                self._queues[world_uuid] = remaining
            else:
                del self._queues[world_uuid]

    def pending(self, world_uuid: str, now: int) -> list[PendingCommand]:
        with self._lock:
            queue = self._queues.get(world_uuid)
            if not queue:
                return []
            remaining = [command for command in queue if now < command.expires_at]
            if remaining:
                self._queues[world_uuid] = remaining
            else:
                del self._queues[world_uuid]
            return list(remaining)

    def drop_world(self, world_uuid: str) -> None:
        with self._lock:
            self._queues.pop(world_uuid, None)

    def drop_control(self, world_uuid: str, control_id: str) -> None:
        with self._lock:
            queue = self._queues.get(world_uuid)
            if not queue:
                return
            remaining = [
                command for command in queue if command.control_id != control_id
            ]
            if remaining:
                self._queues[world_uuid] = remaining
            else:
                del self._queues[world_uuid]

    def expire(self, now: int) -> None:
        with self._lock:
            empty_worlds = []
            for world_uuid, queue in self._queues.items():
                remaining = [
                    command for command in queue if now < command.expires_at
                ]
                if remaining:
                    self._queues[world_uuid] = remaining
                else:
                    empty_worlds.append(world_uuid)
            for world_uuid in empty_worlds:
                del self._queues[world_uuid]

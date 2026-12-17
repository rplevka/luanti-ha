import json
import math

from luanti_bridge.config import Settings
from luanti_bridge.models import SyncRequest
from luanti_bridge.registry import ControlRecord, WorldRecord

_NIGHT_LENGTH = 0.415
_DEFAULT_ORBIT_TILT_DEGREES = 0.0


def sun_elevation(time_of_day: float, orbit_tilt_degrees: float = _DEFAULT_ORBIT_TILT_DEGREES) -> float:
    """Return Luanti sun elevation in degrees for a raw time_of_day value.

    Luanti compresses night in getWickedTimeOfDay(): daylight spans
    0.2075..0.7925 of the raw day cycle. With the default
    shadow_sky_body_orbit_tilt (0), the sun reaches 90 degrees at noon.
    """
    half_night = _NIGHT_LENGTH / 2.0
    if half_night < time_of_day < 1.0 - half_night:
        wicked = (time_of_day - half_night) / (1.0 - _NIGHT_LENGTH) * 0.5 + 0.25
    elif time_of_day <= 0.5:
        wicked = time_of_day / half_night * 0.25
    else:
        wicked = 1.0 - (1.0 - time_of_day) / half_night * 0.25
    angle = math.radians(wicked * 360.0 - 90.0)
    vertical = math.sin(angle) * math.cos(math.radians(orbit_tilt_degrees))
    return math.degrees(math.asin(max(-1.0, min(1.0, vertical))))


def status_topic(settings: Settings) -> str:
    return f"{settings.base_topic}/status"


def world_state_topic(settings: Settings, uuid: str) -> str:
    return f"{settings.base_topic}/worlds/{uuid}/state"


def world_availability_topic(settings: Settings, uuid: str) -> str:
    return f"{settings.base_topic}/worlds/{uuid}/availability"


def control_state_topic(settings: Settings, uuid: str, control_id: str) -> str:
    return f"{settings.base_topic}/worlds/{uuid}/controls/{control_id}/state"


def control_set_topic(settings: Settings, uuid: str, control_id: str) -> str:
    return f"{settings.base_topic}/worlds/{uuid}/controls/{control_id}/set"


def discovery_topic(settings: Settings, component: str, uuid: str, object_id: str) -> str:
    return f"{settings.discovery_prefix}/{component}/luanti_world_{uuid}/{object_id}/config"


def _average(values: list[int | None]) -> float | None:
    present = [value for value in values if value is not None]
    if not present:
        return None
    return round(sum(present) / len(present), 1)


def normalize_world_state(payload: SyncRequest, now: int) -> dict:
    minutes = round(payload.time_of_day * 1440) % 1440
    players = [
        {
            "name": player.name,
            "hp": player.hp,
            "natural_light": player.natural_light,
            "light_level": player.light_level,
        }
        for player in payload.players
    ]
    return {
        "time_of_day": minutes,
        "time_of_day_fraction": payload.time_of_day,
        "clock": f"{minutes // 60:02d}:{minutes % 60:02d}",
        "sun_elevation": round(sun_elevation(payload.time_of_day), 1),
        "natural_light": _average([player.natural_light for player in payload.players]),
        "light_level": _average([player.light_level for player in payload.players]),
        "players": players,
        "players_online": len(players),
        "playing": len(players) > 0,
        "lowest_health": min((player["hp"] for player in players), default=None),
        "updated_at": now,
    }


def world_state_json(payload: SyncRequest, now: int) -> str:
    return json.dumps(
        normalize_world_state(payload, now), separators=(",", ":"), sort_keys=True
    )


def control_state_value(kind: str, state: bool | None) -> str | None:
    if kind == "button" or state is None:
        return None
    if kind == "blinds":
        return "open" if state else "closed"
    return "ON" if state else "OFF"


def _dumps(config: dict) -> str:
    return json.dumps(config, separators=(",", ":"), sort_keys=True)


def _device(world: WorldRecord) -> dict:
    return {
        "identifiers": [f"luanti_world_{world.uuid}"],
        "name": world.display_name or world.name,
        "manufacturer": "Luanti",
        "model": "Luanti world",
        "sw_version": world.mod_version,
    }


def _common(settings: Settings, world: WorldRecord, object_id: str) -> dict:
    return {
        "unique_id": f"luanti_world_{world.uuid}_{object_id}",
        "has_entity_name": True,
        "device": _device(world),
        "availability": [
            {
                "topic": status_topic(settings),
                "payload_available": "online",
                "payload_not_available": "offline",
            },
            {
                "topic": world_availability_topic(settings, world.uuid),
                "payload_available": "online",
                "payload_not_available": "offline",
            },
        ],
        "availability_mode": "all",
    }


def fixed_discovery_messages(settings: Settings, world: WorldRecord) -> dict[str, str]:
    state_topic = world_state_topic(settings, world.uuid)
    configs: list[tuple[str, str, dict]] = [
        (
            "sensor",
            "time_of_day",
            {
                "name": "Time of day",
                "state_topic": state_topic,
                "value_template": "{{ value_json.time_of_day }}",
                "unit_of_measurement": "min",
                "icon": "mdi:clock-outline",
                "json_attributes_topic": state_topic,
                "json_attributes_template": (
                    "{{ {'clock': value_json.clock, "
                    "'time_of_day_fraction': value_json.time_of_day_fraction} | tojson }}"
                ),
            },
        ),
        (
            "sensor",
            "sun_elevation",
            {
                "name": "Sun elevation",
                "state_topic": state_topic,
                "value_template": "{{ value_json.sun_elevation }}",
                "unit_of_measurement": "°",
                "state_class": "measurement",
                "icon": "mdi:white-balance-sunny",
            },
        ),
        (
            "sensor",
            "natural_light",
            {
                "name": "Natural light",
                "state_topic": state_topic,
                "value_template": (
                    "{{ value_json.natural_light if value_json.natural_light "
                    "is not none else 'unknown' }}"
                ),
                "state_class": "measurement",
                "icon": "mdi:brightness-6",
            },
        ),
        (
            "sensor",
            "light_level",
            {
                "name": "Light level",
                "state_topic": state_topic,
                "value_template": (
                    "{{ value_json.light_level if value_json.light_level "
                    "is not none else 'unknown' }}"
                ),
                "state_class": "measurement",
                "icon": "mdi:lightbulb-on-outline",
            },
        ),
        (
            "sensor",
            "players_online",
            {
                "name": "Players online",
                "state_topic": state_topic,
                "value_template": "{{ value_json.players_online }}",
                "icon": "mdi:account-group-outline",
                "json_attributes_topic": state_topic,
                "json_attributes_template": "{{ {'players': value_json.players} | tojson }}",
            },
        ),
        (
            "binary_sensor",
            "playing",
            {
                "name": "Playing",
                "state_topic": state_topic,
                "value_template": "{{ 'ON' if value_json.playing else 'OFF' }}",
            },
        ),
        (
            "sensor",
            "lowest_health",
            {
                "name": "Lowest health",
                "state_topic": state_topic,
                "value_template": (
                    "{{ value_json.lowest_health if value_json.lowest_health "
                    "is not none else 'unknown' }}"
                ),
                "icon": "mdi:heart-outline",
            },
        ),
    ]
    messages: dict[str, str] = {}
    for component, object_id, config in configs:
        config.update(_common(settings, world, object_id))
        messages[discovery_topic(settings, component, world.uuid, object_id)] = _dumps(config)
    return messages


_COMPONENT_BY_KIND = {
    "lever": "switch",
    "switch": "switch",
    "lamp": "light",
    "blinds": "cover",
    "button": "button",
}


def control_discovery_messages(
    settings: Settings, world: WorldRecord, controls: list[ControlRecord]
) -> dict[str, str]:
    messages: dict[str, str] = {}
    for control in controls:
        component = _COMPONENT_BY_KIND.get(control.kind)
        if component is None:
            raise ValueError(f"unknown control kind: {control.kind}")
        command_topic = control_set_topic(settings, world.uuid, control.control_id)
        state_topic = control.state_topic or control_state_topic(
            settings, world.uuid, control.control_id
        )
        if control.kind in ("lever", "switch"):
            config = {
                "name": control.label,
                "state_topic": state_topic,
                "command_topic": command_topic,
                "payload_on": "ON",
                "payload_off": "OFF",
                "state_on": "ON",
                "state_off": "OFF",
                "optimistic": False,
            }
        elif control.kind == "lamp":
            config = {
                "name": control.label,
                "state_topic": state_topic,
                "command_topic": command_topic,
                "payload_on": "ON",
                "payload_off": "OFF",
                "optimistic": False,
            }
        elif control.kind == "blinds":
            config = {
                "name": control.label,
                "state_topic": state_topic,
                "command_topic": command_topic,
                "device_class": "shutter",
                "payload_open": "OPEN",
                "payload_close": "CLOSE",
                "state_open": "open",
                "state_closed": "closed",
                "optimistic": False,
            }
        else:  # button
            config = {
                "name": control.label,
                "command_topic": command_topic,
                "payload_press": "PRESS",
            }
        config.update(_common(settings, world, control.control_id))
        messages[
            discovery_topic(settings, component, world.uuid, control.control_id)
        ] = _dumps(config)
    return messages


def all_discovery_messages(
    settings: Settings, world: WorldRecord, controls: list[ControlRecord]
) -> dict[str, str]:
    messages = fixed_discovery_messages(settings, world)
    messages.update(control_discovery_messages(settings, world, controls))
    return messages

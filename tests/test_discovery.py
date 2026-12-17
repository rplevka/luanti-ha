import json
from luanti_bridge.config import Settings
from luanti_bridge.discovery import (
    control_discovery_messages, control_set_topic, control_state_topic,
    control_state_value, discovery_topic, fixed_discovery_messages,
    normalize_world_state, status_topic, sun_elevation, world_availability_topic,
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
    assert state["sun_elevation"] == round(sun_elevation(0.425), 1)
    assert state["natural_light"] is None and state["light_level"] is None
    assert state["players_online"] == 2 and state["playing"] is True
    assert state["lowest_health"] == 12 and state["updated_at"] == 999
    lit_req = SyncRequest.model_validate({
        "name": "W", "session_id": "12345678-1234-4234-8234-123456789abc",
        "mod_version": "0.1.0", "time_of_day": 0.425,
        "players": [
            {"name": "a", "hp": 12, "natural_light": 15, "light_level": 15},
            {"name": "b", "hp": 20, "natural_light": 5, "light_level": 10},
        ],
        "controls": [],
    })
    lit = normalize_world_state(lit_req, 1002)
    assert lit["natural_light"] == 10.0 and lit["light_level"] == 12.5
    assert lit["players"][0]["natural_light"] == 15 and lit["players"][1]["light_level"] == 10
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
        "homeassistant/sensor/luanti_world_u1/sun_elevation/config",
        "homeassistant/sensor/luanti_world_u1/natural_light/config",
        "homeassistant/sensor/luanti_world_u1/light_level/config",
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
    sun = json.loads(msgs["homeassistant/sensor/luanti_world_u1/sun_elevation/config"])
    assert sun["name"] == "Sun elevation"
    assert sun["state_topic"] == "luanti-bridge/worlds/u1/state"
    assert sun["value_template"] == "{{ value_json.sun_elevation }}"
    assert sun["unit_of_measurement"] == "°"
    assert sun["state_class"] == "measurement"
    assert sun["icon"] == "mdi:white-balance-sunny"
    assert sun["unique_id"] == "luanti_world_u1_sun_elevation"
    natural = json.loads(msgs["homeassistant/sensor/luanti_world_u1/natural_light/config"])
    assert natural["name"] == "Natural light"
    assert natural["value_template"] == "{{ value_json.natural_light if value_json.natural_light is not none else 'unknown' }}"
    assert natural["state_class"] == "measurement"
    assert natural["icon"] == "mdi:brightness-6"
    assert natural["unique_id"] == "luanti_world_u1_natural_light"
    node_light = json.loads(msgs["homeassistant/sensor/luanti_world_u1/light_level/config"])
    assert node_light["name"] == "Light level"
    assert node_light["value_template"] == "{{ value_json.light_level if value_json.light_level is not none else 'unknown' }}"
    assert node_light["state_class"] == "measurement"
    assert node_light["icon"] == "mdi:lightbulb-on-outline"
    assert node_light["unique_id"] == "luanti_world_u1_light_level"
    players = json.loads(msgs["homeassistant/sensor/luanti_world_u1/players_online/config"])
    assert players["value_template"] == "{{ value_json.players_online }}"
    assert "players" in players["json_attributes_template"]
    playing = json.loads(msgs["homeassistant/binary_sensor/luanti_world_u1/playing/config"])
    assert playing["value_template"] == "{{ 'ON' if value_json.playing else 'OFF' }}"
    health = json.loads(msgs["homeassistant/sensor/luanti_world_u1/lowest_health/config"])
    assert health["value_template"] == "{{ value_json.lowest_health if value_json.lowest_health is not none else 'unknown' }}"
    assert health["icon"] == "mdi:heart-outline"


def test_sun_elevation_formula():
    assert round(sun_elevation(0.0), 1) == -90.0
    assert round(sun_elevation(0.2075), 1) == 0.0
    assert round(sun_elevation(0.5), 1) == 90.0
    assert round(sun_elevation(0.7925), 1) == 0.0
    assert round(sun_elevation(0.25), 1) == 13.1
    assert round(sun_elevation(0.75), 1) == 13.1
    assert round(sun_elevation(0.5, 30.0), 1) == 60.0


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

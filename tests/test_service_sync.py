import json
from uuid import UUID

import pytest

from luanti_bridge.config import Settings
from luanti_bridge.db import Database
from luanti_bridge.discovery import (
    all_discovery_messages,
    control_discovery_messages,
    control_state_topic,
    discovery_topic,
    status_topic,
    world_availability_topic,
    world_state_json,
    world_state_topic,
)
from luanti_bridge.errors import ApiError
from luanti_bridge.models import ControlPayload, SyncRequest
from luanti_bridge.registry import (
    get_world,
    list_controls,
    list_discovery,
    set_blocked,
)
from luanti_bridge.service import BridgeService
from tests.fakes import RecordingPublisher, publisher_map

WORLD_ID = "11111111-1111-4111-8111-111111111111"
SESSION_ID = "22222222-2222-4222-8222-222222222222"
NEW_SESSION_ID = "33333333-3333-4333-8333-333333333333"
LEVER_ID = "b_1_2_3"
LAMP_ID = "b_4_5_6"
BLINDS_ID = "b_7_8_9"
BUTTON_ID = "b_10_11_12"
SWITCH_ID = "s_fan"


@pytest.fixture
def settings():
    return Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})


@pytest.fixture
def db():
    database = Database(":memory:")
    database.initialize()
    return database


@pytest.fixture
def publisher():
    return RecordingPublisher()


@pytest.fixture
def service(settings, db, publisher):
    return BridgeService(settings, db, publisher, clock=lambda: 100)


@pytest.fixture
def sample_request():
    return SyncRequest.model_validate(
        {
            "name": "Folder World",
            "session_id": SESSION_ID,
            "mod_version": "0.1.0",
            "time_of_day": 0.425,
            "players": [{"name": "Alice", "hp": 20}],
            "controls": [
                {"id": LEVER_ID, "kind": "lever", "label": "Porch lever", "state": True},
                {"id": LAMP_ID, "kind": "lamp", "label": "Hall lamp", "state": False},
                {"id": BLINDS_ID, "kind": "blinds", "label": "Blinds", "state": True},
                {"id": BUTTON_ID, "kind": "button", "label": "Door button"},
                {"id": SWITCH_ID, "kind": "switch", "label": "Fan switch", "state": False},
            ],
        }
    )


def _controls_request(sample_request, controls, **updates):
    return sample_request.model_copy(update={"controls": controls, **updates})


def _fixed_discovery_topics(settings):
    return {
        discovery_topic(settings, "sensor", WORLD_ID, "time_of_day"),
        discovery_topic(settings, "sensor", WORLD_ID, "sun_elevation"),
        discovery_topic(settings, "sensor", WORLD_ID, "natural_light"),
        discovery_topic(settings, "sensor", WORLD_ID, "light_level"),
        discovery_topic(settings, "sensor", WORLD_ID, "players_online"),
        discovery_topic(settings, "binary_sensor", WORLD_ID, "playing"),
        discovery_topic(settings, "sensor", WORLD_ID, "lowest_health"),
    }


def test_first_sync_publishes_world_state_fixed_discovery_and_online(
    service, db, publisher, settings, sample_request
):
    response = service.sync_world(WORLD_ID, sample_request, now=100)

    assert response.commands == []

    messages = publisher_map(publisher)
    state_topic = world_state_topic(settings, WORLD_ID)
    assert messages[state_topic] == (world_state_json(sample_request, 100), True)
    assert json.loads(messages[state_topic][0])["updated_at"] == 100

    for topic in _fixed_discovery_topics(settings):
        assert messages[topic][1] is True
        assert json.loads(messages[topic][0])["device"]["name"] == "Folder World"

    assert publisher.last()[world_availability_topic(settings, WORLD_ID)] == (
        "online",
        True,
    )

    with db.read() as conn:
        world = get_world(conn, WORLD_ID)
        assert world is not None
        assert world.name == "Folder World"
        assert world.mod_version == "0.1.0"
        assert world.last_seen == 100
        assert not world.blocked
        controls = {control.control_id: control for control in list_controls(conn, WORLD_ID)}
        assert set(controls) == {LEVER_ID, LAMP_ID, BLINDS_ID, BUTTON_ID, SWITCH_ID}
        assert controls[BUTTON_ID].state_topic is None
        assert controls[LEVER_ID].state_topic == control_state_topic(settings, WORLD_ID, LEVER_ID)
        stored = list_discovery(conn, WORLD_ID)
        assert len(stored) == 7 + 5
        for component, object_id in [
            ("switch", LEVER_ID),
            ("light", LAMP_ID),
            ("cover", BLINDS_ID),
            ("button", BUTTON_ID),
            ("switch", SWITCH_ID),
        ]:
            assert discovery_topic(settings, component, WORLD_ID, object_id) in stored


def test_sync_state_every_time_but_availability_only_on_transition(
    service, publisher, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    state_topic = world_state_topic(settings, WORLD_ID)
    assert [m for m in publisher.messages if m[0] == state_topic].__len__() == 1
    publisher.clear()

    service.sync_world(WORLD_ID, sample_request, now=200)

    state_messages = [m for m in publisher.messages if m[0] == state_topic]
    assert len(state_messages) == 1
    assert state_messages[0][2] is True
    assert json.loads(state_messages[0][1])["updated_at"] == 200
    availability_topic = world_availability_topic(settings, WORLD_ID)
    assert [m for m in publisher.messages if m[0] == availability_topic] == []


def test_control_add_label_state_kind_change_and_remove_cleanup(
    service, db, publisher, settings, sample_request
):
    lever = ControlPayload(id=LEVER_ID, kind="lever", label="Porch lever", state=True)
    lamp = ControlPayload(id=LAMP_ID, kind="lamp", label="Hall lamp", state=False)
    button = ControlPayload(id=BUTTON_ID, kind="button", label="Door button")
    first = _controls_request(sample_request, [lever, lamp, button])
    service.sync_world(WORLD_ID, first, now=100)

    messages = publisher_map(publisher)
    lever_switch_topic = discovery_topic(settings, "switch", WORLD_ID, LEVER_ID)
    lamp_light_topic = discovery_topic(settings, "light", WORLD_ID, LAMP_ID)
    button_topic = discovery_topic(settings, "button", WORLD_ID, BUTTON_ID)
    assert messages[lever_switch_topic][1] is True
    assert messages[lamp_light_topic][1] is True
    assert messages[button_topic][1] is True
    assert json.loads(messages[button_topic][0]).get("state_topic") is None
    lever_state = control_state_topic(settings, WORLD_ID, LEVER_ID)
    lamp_state = control_state_topic(settings, WORLD_ID, LAMP_ID)
    button_state = control_state_topic(settings, WORLD_ID, BUTTON_ID)
    assert messages[lever_state] == ("ON", True)
    assert messages[lamp_state] == ("OFF", True)
    assert button_state not in messages

    # Label change republishes only that control config, not its unchanged state.
    publisher.clear()
    relabelled = lever.model_copy(update={"label": "New lever label"})
    second = _controls_request(sample_request, [relabelled, lamp, button])
    service.sync_world(WORLD_ID, second, now=110)
    changed = {topic for topic, _, _ in publisher.messages}
    assert changed - {world_state_topic(settings, WORLD_ID)} == {lever_switch_topic}
    assert json.loads(publisher.last()[lever_switch_topic][0])["name"] == "New lever label"
    assert publisher_map(publisher)[lever_switch_topic][1] is True
    with db.read() as conn:
        assert {
            c.control_id: c.label for c in list_controls(conn, WORLD_ID)
        }[LEVER_ID] == "New lever label"

    # Unchanged state does not republish, changed state does.
    publisher.clear()
    third = _controls_request(sample_request, [relabelled, lamp, button])
    service.sync_world(WORLD_ID, third, now=120)
    assert lever_state not in {topic for topic, _, _ in publisher.messages}
    publisher.clear()
    lamp_on = lamp.model_copy(update={"state": True})
    fourth = _controls_request(sample_request, [relabelled, lamp_on, button])
    service.sync_world(WORLD_ID, fourth, now=130)
    assert publisher_map(publisher)[lamp_state] == ("ON", True)
    assert lever_state not in {topic for topic, _, _ in publisher.messages}

    # Kind change lever -> lamp clears old switch discovery, clears old state, publishes light + new state.
    publisher.clear()
    lever_as_lamp = ControlPayload(
        id=LEVER_ID, kind="lamp", label="Porch lever", state=False
    )
    fifth = _controls_request(sample_request, [lever_as_lamp, lamp_on, button])
    service.sync_world(WORLD_ID, fifth, now=140)
    assert publisher_map(publisher)[lever_switch_topic] == ("", True)
    assert (lever_state, "", True) in publisher.messages
    assert publisher_map(publisher)[lever_state] == ("OFF", True)
    lever_light_topic = discovery_topic(settings, "light", WORLD_ID, LEVER_ID)
    assert publisher_map(publisher)[lever_light_topic][1] is True
    assert publisher_map(publisher)[lever_light_topic][0] != ""
    with db.read() as conn:
        controls = {c.control_id: c for c in list_controls(conn, WORLD_ID)}
        assert controls[LEVER_ID].kind == "lamp"
        stored = list_discovery(conn, WORLD_ID)
        assert lever_switch_topic not in stored
        assert lever_light_topic in stored

    # Removing a control clears config + state, drops row and queued commands.
    service.on_mqtt_control_command(WORLD_ID, LAMP_ID, "OFF", now=150)
    publisher.clear()
    sixth = _controls_request(sample_request, [lever_as_lamp, button])
    response = service.sync_world(WORLD_ID, sixth, now=160)
    assert response.commands == []
    assert publisher_map(publisher)[lamp_light_topic] == ("", True)
    assert publisher_map(publisher)[lamp_state] == ("", True)
    with db.read() as conn:
        controls = {c.control_id: c for c in list_controls(conn, WORLD_ID)}
        assert LAMP_ID not in controls
        stored = list_discovery(conn, WORLD_ID)
        assert lamp_light_topic not in stored
        world = get_world(conn, WORLD_ID)
        assert stored == all_discovery_messages(settings, world, list(controls.values()))
        assert set(stored) == set(
            control_discovery_messages(settings, world, list(controls.values()))
        ) | _fixed_discovery_topics(settings)


def test_command_validation_queue_ack_and_session_change(
    service, settings, db, publisher, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)

    # Retained command is ignored.
    service.on_mqtt_control_command(
        WORLD_ID, LEVER_ID, "ON", retain=True, now=101
    )
    assert service.sync_world(WORLD_ID, sample_request, now=101).commands == []

    # Invalid payload for kind, invalid action for button kind, unknown control, unknown world.
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "PRESS", now=102)
    service.on_mqtt_control_command(WORLD_ID, BUTTON_ID, "ON", now=102)
    service.on_mqtt_control_command(WORLD_ID, "b_99_99_99", "ON", now=102)
    service.on_mqtt_control_command(
        "99999999-9999-4999-8999-999999999999", LEVER_ID, "ON", now=102
    )
    assert service.sync_world(WORLD_ID, sample_request, now=102).commands == []

    # Queued ON for existing online lever; repeat sync returns same id until acked.
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "ON", now=110)
    first = service.sync_world(WORLD_ID, sample_request, now=111)
    assert len(first.commands) == 1
    assert first.commands[0].control == LEVER_ID
    assert first.commands[0].action == "on"
    command_id = first.commands[0].id
    repeat = service.sync_world(WORLD_ID, sample_request, now=112)
    assert [c.id for c in repeat.commands] == [command_id]

    ack_request = sample_request.model_copy(
        update={"acks": [UUID(command_id)]}
    )
    acked = service.sync_world(WORLD_ID, ack_request, now=113)
    assert acked.commands == []

    # Expiry at TTL removes pending command.
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "OFF", now=200)
    before_ttl = service.sync_world(WORLD_ID, sample_request, now=209)
    assert len(before_ttl.commands) == 1
    at_ttl = service.sync_world(WORLD_ID, sample_request, now=210)
    assert at_ttl.commands == []

    # Session id change drops pending commands.
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "ON", now=300)
    changed_session = sample_request.model_copy(
        update={"session_id": NEW_SESSION_ID}
    )
    dropped = service.sync_world(WORLD_ID, changed_session, now=301)
    assert dropped.commands == []

    # World loaded offline from SQLite drops commands.
    service2 = BridgeService(settings, db, publisher, clock=lambda: 400)
    service2.on_mqtt_control_command(WORLD_ID, LEVER_ID, "ON", now=400)
    synced2 = service2.sync_world(WORLD_ID, changed_session, now=401)
    assert synced2.commands == []


def test_blocked_world_sync_raises_410_without_publishing(
    service, db, publisher, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    with db.transaction() as conn:
        assert set_blocked(conn, WORLD_ID, True)
    publisher.clear()

    with pytest.raises(ApiError) as excinfo:
        service.sync_world(WORLD_ID, sample_request, now=200)

    assert excinfo.value.status_code == 410
    assert excinfo.value.code == "world_blocked"
    assert publisher.messages == []

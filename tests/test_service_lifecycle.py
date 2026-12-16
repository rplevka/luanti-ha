import json
from dataclasses import FrozenInstanceError

import pytest

from luanti_bridge.config import Settings
from luanti_bridge.db import Database
from luanti_bridge.discovery import (
    all_discovery_messages,
    control_state_topic,
    control_state_value,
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
    list_pending_clears,
)
from luanti_bridge.service import BridgeService
from tests.fakes import RecordingPublisher, publisher_map

WORLD_ID = "11111111-1111-4111-8111-111111111111"
OFFLINE_WORLD_ID = "44444444-4444-4444-8444-444444444444"
BLOCKED_WORLD_ID = "55555555-5555-4555-8555-555555555555"
SECOND_WORLD_ID = "77777777-7777-4777-8777-777777777777"
MISSING_WORLD_ID = "99999999-9999-4999-8999-999999999999"
SESSION_ID = "22222222-2222-4222-8222-222222222222"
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


def _request_with_controls(sample_request, controls):
    return sample_request.model_copy(update={"controls": controls})


def _stored_discovery(db, world_uuid):
    with db.read() as conn:
        return list_discovery(conn, world_uuid)


def _stored_controls(db, world_uuid):
    with db.read() as conn:
        return list_controls(conn, world_uuid)


def _state_topics(settings, controls, world_uuid):
    return {
        control.state_topic
        or control_state_topic(settings, world_uuid, control.control_id)
        for control in controls
        if control.kind != "button"
    }


def test_block_world_clears_all_retained_and_blocks_resurrection(
    service, db, publisher, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    stored = set(_stored_discovery(db, WORLD_ID))
    controls = _stored_controls(db, WORLD_ID)
    world_state = world_state_topic(settings, WORLD_ID)
    availability = world_availability_topic(settings, WORLD_ID)
    control_states = _state_topics(settings, controls, WORLD_ID)
    clearable = {world_state, availability} | control_states | stored
    assert len(stored) == 5 + 5

    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "OFF", now=101)

    assert service.block_world(WORLD_ID) is True
    messages = publisher_map(publisher)
    for topic in clearable:
        assert messages[topic] == ("", True)

    with db.read() as conn:
        world = get_world(conn, WORLD_ID)
        assert world is not None
        assert world.blocked is True
        assert list_controls(conn, WORLD_ID) == []
        assert list_discovery(conn, WORLD_ID) == {}

    assert service.block_world(WORLD_ID) is True
    assert service.block_world(MISSING_WORLD_ID) is False

    publisher.clear()
    with pytest.raises(ApiError) as excinfo:
        service.sync_world(WORLD_ID, sample_request, now=102)
    assert excinfo.value.status_code == 410
    assert excinfo.value.code == "world_blocked"
    assert publisher.messages == []

    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.blocked is True
    assert view.online is False
    assert view.controls == []
    assert service.list_world_views() == [view]

    publisher.clear()
    unblocked = service.unblock_world(WORLD_ID)
    assert unblocked is not None
    assert unblocked.blocked is False
    assert unblocked.online is False
    assert unblocked.controls == []

    response = service.sync_world(WORLD_ID, sample_request, now=103)
    assert response.commands == []
    messages = publisher_map(publisher)
    for topic in stored:
        assert messages[topic][1] is True
        assert messages[topic][0] != ""
    assert messages[world_state] == (world_state_json(sample_request, 103), True)
    assert messages[availability] == ("online", True)
    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.blocked is False
    assert view.online is True
    assert {control.control_id for control in view.controls} == {
        LEVER_ID,
        LAMP_ID,
        BLINDS_ID,
        BUTTON_ID,
        SWITCH_ID,
    }


def test_rename_world_republishes_discovery_without_changing_state(
    service, db, publisher, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    old_stored = _stored_discovery(db, WORLD_ID)
    old_controls = _stored_controls(db, WORLD_ID)
    publisher.clear()

    view = service.rename_world(WORLD_ID, "  Family World  ")
    assert view is not None
    assert view.name == "Folder World"
    assert view.display_name == "Family World"

    messages = publisher.messages
    assert {topic for topic, _, _ in messages} == set(old_stored)
    for topic, payload, retain in messages:
        assert retain is True
        old_payload = json.loads(old_stored[topic])
        new_payload = json.loads(payload)
        assert new_payload["device"]["name"] == "Family World"
        assert new_payload["unique_id"] == old_payload["unique_id"]
        assert new_payload.get("state_topic") == old_payload.get("state_topic")

    touched = {topic for topic, _, _ in messages}
    assert world_state_topic(settings, WORLD_ID) not in touched
    assert world_availability_topic(settings, WORLD_ID) not in touched
    for control in old_controls:
        if control.kind != "button":
            assert (
                control_state_topic(settings, WORLD_ID, control.control_id)
                not in touched
            )

    with db.read() as conn:
        world = get_world(conn, WORLD_ID)
        assert world is not None
        assert world.display_name == "Family World"
        assert list_controls(conn, WORLD_ID) == old_controls
        expected = all_discovery_messages(
            settings, world, list_controls(conn, WORLD_ID)
        )
        assert list_discovery(conn, WORLD_ID) == expected
        assert set(expected) == set(old_stored)

    assert service.rename_world(MISSING_WORLD_ID, "Nope") is None
    with pytest.raises(ValueError):
        service.rename_world(WORLD_ID, "   ")
    with pytest.raises(ValueError):
        service.rename_world(WORLD_ID, "x" * 81)
    boundary = service.rename_world(WORLD_ID, "x" * 80)
    assert boundary is not None
    assert boundary.display_name == "x" * 80


def test_watchdog_timeout_offline_drops_commands_then_resync_online(
    service, publisher, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "OFF", now=110)
    availability = world_availability_topic(settings, WORLD_ID)
    publisher.clear()

    service.expire_worlds(115)
    assert publisher.messages == []
    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.online is True

    service.expire_worlds(116)
    assert publisher_map(publisher) == {availability: ("offline", True)}
    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.online is False
    assert world_state_topic(settings, WORLD_ID) not in publisher_map(publisher)

    publisher.clear()
    response = service.sync_world(WORLD_ID, sample_request, now=117)
    assert response.commands == []
    messages = publisher_map(publisher)
    assert messages[availability] == ("online", True)
    assert messages[world_state_topic(settings, WORLD_ID)][1] is True

    publisher.clear()
    service.expire_worlds(200)
    assert publisher_map(publisher) == {availability: ("offline", True)}
    publisher.clear()
    service.expire_worlds(201)
    assert publisher.messages == []


def test_connect_resets_online_flags_republishes_stored_discovery_state_then_bridge_online(
    service, db, publisher, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    stored = _stored_discovery(db, WORLD_ID)
    world_state = world_state_topic(settings, WORLD_ID)
    availability = world_availability_topic(settings, WORLD_ID)
    expected_state = world_state_json(sample_request, 100)
    expected_control_states = {}
    for control in sample_request.controls:
        value = control_state_value(control.kind, control.state)
        if control.kind != "button":
            assert value is not None
            expected_control_states[
                control_state_topic(settings, WORLD_ID, control.id)
            ] = value
    publisher.clear()

    service.on_mqtt_connect()

    messages = publisher.messages
    last_map = publisher_map(publisher)
    assert messages[-1] == (status_topic(settings), "online", True)
    assert last_map[availability] == ("offline", True)
    for topic, payload in stored.items():
        assert last_map[topic] == (payload, True)
    assert last_map[world_state] == (expected_state, True)
    for topic, value in expected_control_states.items():
        assert last_map[topic] == (value, True)
    assert control_state_topic(settings, WORLD_ID, BUTTON_ID) not in last_map

    availability_index = next(
        index
        for index, message in enumerate(messages)
        if message == (availability, "offline", True)
    )
    discovery_indices = [
        index for index, message in enumerate(messages) if message[0] in stored
    ]
    state_index = next(
        index
        for index, message in enumerate(messages)
        if message[0] == world_state
    )
    control_state_indices = [
        index
        for index, message in enumerate(messages)
        if message[0] in expected_control_states
    ]
    assert availability_index < min(discovery_indices)
    assert max(discovery_indices) < state_index
    assert state_index < min(control_state_indices)
    assert max(control_state_indices) < len(messages) - 1

    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.online is False

    publisher.clear()
    service.sync_world(WORLD_ID, sample_request, now=130)
    assert publisher.last()[availability] == ("online", True)


def test_restart_service_republishes_stopped_world_discovery_from_sqlite(
    service, db, settings, sample_request
):
    service.sync_world(WORLD_ID, sample_request, now=100)
    service.shutdown(now=105)
    stored = _stored_discovery(db, WORLD_ID)
    controls = _stored_controls(db, WORLD_ID)
    assert len(stored) == 5 + 5

    publisher2 = RecordingPublisher()
    service2 = BridgeService(settings, db, publisher2, clock=lambda: 200)
    service2.on_mqtt_connect()

    messages = publisher2.messages
    last_map = publisher2.last()
    assert messages[-1] == (status_topic(settings), "online", True)
    assert last_map[world_availability_topic(settings, WORLD_ID)] == (
        "offline",
        True,
    )
    for topic, payload in stored.items():
        assert last_map[topic] == (payload, True)
    assert world_state_topic(settings, WORLD_ID) not in last_map
    for control in controls:
        if control.kind != "button":
            topic = control.state_topic or control_state_topic(
                settings, WORLD_ID, control.control_id
            )
            assert topic not in last_map
    view = service2.get_world_view(WORLD_ID)
    assert view is not None
    assert view.online is False
    assert len(view.controls) == 5


def test_pending_clears_survive_disconnected_publisher_and_flush_first_on_connect(
    service, db, publisher, settings, sample_request
):
    blocked_request = sample_request.model_copy(update={"name": "Doomed World"})
    active_request = sample_request.model_copy(update={"name": "Active World"})
    service.sync_world(BLOCKED_WORLD_ID, blocked_request, now=100)
    service.sync_world(WORLD_ID, active_request, now=100)
    expected_cleared = {
        topic
        for topic, _, _ in publisher.messages
        if BLOCKED_WORLD_ID in topic
    }
    assert world_state_topic(settings, BLOCKED_WORLD_ID) in expected_cleared
    assert world_availability_topic(settings, BLOCKED_WORLD_ID) in expected_cleared
    assert len(expected_cleared) == 2 + 5 + 5 + 4

    message_count = len(publisher.messages)
    publisher.connected = False
    assert service.block_world(BLOCKED_WORLD_ID) is True
    assert len(publisher.messages) == message_count
    with db.read() as conn:
        pending = list_pending_clears(conn)
    assert set(pending) == expected_cleared
    assert len(pending) == len(expected_cleared)

    active_stored = _stored_discovery(db, WORLD_ID)
    active_controls = _stored_controls(db, WORLD_ID)
    expected_active_control_states = {}
    for control in active_controls:
        if control.kind != "button":
            schema_control = next(
                item
                for item in active_request.controls
                if item.id == control.control_id
            )
            value = control_state_value(control.kind, schema_control.state)
            assert value is not None
            expected_active_control_states[
                control.state_topic
                or control_state_topic(settings, WORLD_ID, control.control_id)
            ] = value

    publisher.connected = True
    publisher.clear()
    service.on_mqtt_connect()

    messages = publisher.messages
    assert messages[: len(pending)] == [
        (topic, "", True) for topic in pending
    ]
    with db.read() as conn:
        assert list_pending_clears(conn) == []

    remaining = messages[len(pending) :]
    remaining_map = publisher_map(remaining)
    assert remaining[0] == (
        world_availability_topic(settings, WORLD_ID),
        "offline",
        True,
    )
    assert remaining[-1] == (status_topic(settings), "online", True)
    assert remaining_map[world_state_topic(settings, WORLD_ID)] == (
        world_state_json(active_request, 100),
        True,
    )
    for topic, payload in active_stored.items():
        assert remaining_map[topic] == (payload, True)
    for topic, value in expected_active_control_states.items():
        assert remaining_map[topic] == (value, True)
    assert all(BLOCKED_WORLD_ID not in topic for topic, _, _ in remaining)


def test_shutdown_publishes_offline_and_discards_pending_commands(
    service, publisher, settings, sample_request
):
    offline_request = sample_request.model_copy(update={"name": "Offline World"})
    blocked_request = sample_request.model_copy(update={"name": "Blocked World"})
    service.sync_world(OFFLINE_WORLD_ID, offline_request, now=100)
    service.sync_world(BLOCKED_WORLD_ID, blocked_request, now=100)
    service.expire_worlds(200)
    assert service.block_world(BLOCKED_WORLD_ID) is True
    service.sync_world(WORLD_ID, sample_request, now=200)
    service.on_mqtt_control_command(WORLD_ID, LEVER_ID, "OFF", now=201)
    publisher.clear()

    service.shutdown(now=202)

    availability = world_availability_topic(settings, WORLD_ID)
    assert publisher.messages == [
        (availability, "offline", True),
        (status_topic(settings), "offline", True),
    ]
    touched = {topic for topic, _, _ in publisher.messages}
    assert world_availability_topic(settings, OFFLINE_WORLD_ID) not in touched
    assert world_availability_topic(settings, BLOCKED_WORLD_ID) not in touched
    assert world_state_topic(settings, WORLD_ID) not in touched
    view = service.get_world_view(WORLD_ID)
    assert view is not None
    assert view.online is False

    publisher.clear()
    service.on_mqtt_connect()
    response = service.sync_world(WORLD_ID, sample_request, now=203)
    assert response.commands == []


def test_reconnect_republishes_latest_state_after_sync_publish_failures(
    service, db, publisher, settings, sample_request
):
    updated_controls = [
        sample_request.controls[0].model_copy(update={"state": False}),
        sample_request.controls[1].model_copy(update={"state": True}),
        sample_request.controls[2].model_copy(update={"state": False}),
        sample_request.controls[3],
        sample_request.controls[4].model_copy(update={"state": True}),
    ]
    updated = sample_request.model_copy(
        update={
            "name": "Renamed In World",
            "time_of_day": 0.5,
            "controls": updated_controls,
        }
    )

    publisher.connected = False
    service.sync_world(WORLD_ID, sample_request, now=100)
    service.sync_world(WORLD_ID, updated, now=110)
    assert publisher.messages == []
    stored = _stored_discovery(db, WORLD_ID)

    publisher.connected = True
    service.on_mqtt_connect()

    last_map = publisher.last()
    assert publisher.messages[-1] == (status_topic(settings), "online", True)
    assert last_map[world_availability_topic(settings, WORLD_ID)] == (
        "offline",
        True,
    )
    assert last_map[world_state_topic(settings, WORLD_ID)] == (
        world_state_json(updated, 110),
        True,
    )
    assert last_map[control_state_topic(settings, WORLD_ID, LEVER_ID)] == (
        "OFF",
        True,
    )
    assert last_map[control_state_topic(settings, WORLD_ID, LAMP_ID)] == (
        "ON",
        True,
    )
    assert last_map[control_state_topic(settings, WORLD_ID, BLINDS_ID)] == (
        "closed",
        True,
    )
    assert last_map[control_state_topic(settings, WORLD_ID, SWITCH_ID)] == (
        "ON",
        True,
    )
    for topic, payload in stored.items():
        assert last_map[topic] == (payload, True)
        assert json.loads(payload)["device"]["name"] == "Renamed In World"


def test_successful_clear_removes_stale_pending_clear_row(
    service, db, publisher, settings, sample_request
):
    lever = sample_request.controls[0]
    lever_request = _request_with_controls(sample_request, [lever])
    empty_request = _request_with_controls(sample_request, [])
    service.sync_world(WORLD_ID, lever_request, now=100)
    lever_state = control_state_topic(settings, WORLD_ID, LEVER_ID)
    lever_discovery = discovery_topic(settings, "switch", WORLD_ID, LEVER_ID)

    publisher.connected = False
    service.sync_world(WORLD_ID, empty_request, now=101)
    with db.read() as conn:
        assert set(list_pending_clears(conn)) == {lever_state, lever_discovery}

    publisher.connected = True
    service.sync_world(WORLD_ID, lever_request, now=102)
    service.sync_world(WORLD_ID, empty_request, now=103)
    with db.read() as conn:
        assert list_pending_clears(conn) == []


def test_world_views_fields_ordering_and_missing_operations(
    service, publisher, settings, sample_request
):
    assert service.get_world_view(WORLD_ID) is None
    assert service.list_world_views() == []
    assert service.block_world(WORLD_ID) is False
    assert service.unblock_world(WORLD_ID) is None

    service.sync_world(WORLD_ID, sample_request, now=100)
    second = sample_request.model_copy(update={"name": "Second World"})
    service.sync_world(SECOND_WORLD_ID, second, now=100)

    views = service.list_world_views()
    assert [view.uuid for view in views] == sorted([WORLD_ID, SECOND_WORLD_ID])
    view = service.get_world_view(WORLD_ID)
    assert view is not None
    from luanti_bridge.service import WorldView

    assert isinstance(view, WorldView)
    assert view.name == "Folder World"
    assert view.display_name is None
    assert view.mod_version == "0.1.0"
    assert view.blocked is False
    assert view.online is True
    assert view.last_seen == 100
    controls = {control.control_id: control for control in view.controls}
    assert set(controls) == {LEVER_ID, LAMP_ID, BLINDS_ID, BUTTON_ID, SWITCH_ID}
    assert controls[BUTTON_ID].state_topic is None
    assert controls[LEVER_ID].state_topic == control_state_topic(
        settings, WORLD_ID, LEVER_ID
    )
    with pytest.raises(FrozenInstanceError):
        view.online = False


def test_failed_control_state_publish_is_retried_without_state_change(
    service, publisher, settings, sample_request
):
    publisher.connected = False
    service.sync_world(WORLD_ID, sample_request, now=100)
    assert publisher.messages == []

    publisher.connected = True
    publisher.clear()
    service.sync_world(WORLD_ID, sample_request, now=110)
    messages = publisher_map(publisher)
    expected = {
        control_state_topic(settings, WORLD_ID, LEVER_ID): "ON",
        control_state_topic(settings, WORLD_ID, LAMP_ID): "OFF",
        control_state_topic(settings, WORLD_ID, BLINDS_ID): "open",
        control_state_topic(settings, WORLD_ID, SWITCH_ID): "OFF",
    }
    for topic, value in expected.items():
        assert messages[topic] == (value, True), f"state retry missing for {topic}"

    publisher.clear()
    service.sync_world(WORLD_ID, sample_request, now=120)
    touched = {topic for topic, _, _ in publisher.messages}
    for topic in expected:
        assert topic not in touched, f"unchanged published state republished: {topic}"


def test_successful_live_republish_removes_pending_clear_tombstone(
    service, db, publisher, settings, sample_request
):
    lever = sample_request.controls[0]
    lever_request = _request_with_controls(sample_request, [lever])
    empty_request = _request_with_controls(sample_request, [])
    service.sync_world(WORLD_ID, lever_request, now=100)
    lever_state = control_state_topic(settings, WORLD_ID, LEVER_ID)
    lever_discovery = discovery_topic(settings, "switch", WORLD_ID, LEVER_ID)

    publisher.connected = False
    service.sync_world(WORLD_ID, empty_request, now=101)
    with db.read() as conn:
        assert set(list_pending_clears(conn)) == {lever_state, lever_discovery}

    publisher.connected = True
    publisher.clear()
    service.sync_world(WORLD_ID, lever_request, now=102)
    with db.read() as conn:
        assert list_pending_clears(conn) == []
    live = publisher_map(publisher)
    assert live[lever_state] == ("ON", True)
    assert live[lever_discovery][0] != ""

    publisher.clear()
    service.on_mqtt_connect()
    assert not [
        message
        for message in publisher.messages
        if message[0] in {lever_state, lever_discovery} and message[1] == ""
    ], "reconnect must not clear live republished topics"

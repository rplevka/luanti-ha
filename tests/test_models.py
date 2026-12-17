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


def test_null_and_missing_lists_are_empty():
    data = payload()
    del data["players"]
    data["controls"] = None
    req = SyncRequest.model_validate(data)
    assert req.players == [] and req.controls == []

    req2 = SyncRequest.model_validate(payload(players=None, controls=None))
    assert req2.players == [] and req2.controls == []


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


@pytest.mark.parametrize("change", [
    {"players": [{"name": "p", "hp": 20, "natural_light": 16}]},
    {"players": [{"name": "p", "hp": 20, "natural_light": -1}]},
    {"players": [{"name": "p", "hp": 20, "light_level": 1.5}]},
    {"players": [{"name": "p", "hp": 20, "light_level": "5"}]},
    {"players": [{"name": "p", "hp": 20, "natural_light": True}]},
    {"players": [{"name": "p", "hp": "20"}]},
    {"players": [{"name": "p", "hp": True}]},
    {"time_of_day": "0.5"},
    {"time_of_day": True},
    {"time_of_day": False},
])
def test_non_numeric_values_rejected(change):
    with pytest.raises(ValidationError):
        SyncRequest.model_validate(payload(**change))


@pytest.mark.parametrize("state", [1, 0, "true", "false"])
def test_non_bool_state_rejected(state):
    control = {"id": "s_ok", "kind": "lever", "label": "L", "state": state}
    with pytest.raises(ValidationError):
        SyncRequest.model_validate(payload(controls=[control]))

import json
import uuid

import pytest
from fastapi.testclient import TestClient

from luanti_bridge.app import create_app
from luanti_bridge.config import Settings
from luanti_bridge.db import Database
from tests.fakes import RecordingPublisher


WORLD_UUID = "11111111-2222-3333-4444-555555555555"
SESSION_ID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"


class FakeClock:
    def __init__(self, now):
        self.now = now

    def __call__(self):
        return self.now


@pytest.fixture
def client():
    settings = Settings.from_env({"BRIDGE_TOKEN": "bridge", "ADMIN_TOKEN": "admin"})
    db = Database(":memory:")
    db.initialize()
    clock = FakeClock(1000)
    app = create_app(
        settings=settings,
        db=db,
        clock=clock,
        start_watchdog=False,
        start_mqtt=False,
    )
    publisher = RecordingPublisher()
    app.state.service.set_publisher(publisher)
    with TestClient(app) as c:
        c.publisher = publisher
        c.clock = clock
        yield c


def sync_body(**overrides):
    body = {
        "name": "Test World",
        "session_id": SESSION_ID,
        "mod_version": "1.0.0",
        "time_of_day": 0.25,
        "players": [{"name": "Alice", "hp": 20}],
        "controls": [],
    }
    body.update(overrides)
    return body


def test_healthz_and_admin_page(client):
    response = client.get("/healthz")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}

    response = client.get("/admin")
    assert response.status_code == 200
    assert "text/html" in response.headers["content-type"]
    html = response.text
    for needle in (
        "sessionStorage",
        "luantibridge_admin_token",
        "/admin/worlds",
        "/unblock",
        "DELETE",
        "textContent",
        "sessionStorage.setItem",
        'type="password"',
    ):
        assert needle in html

    response = client.get("/", follow_redirects=False)
    assert response.status_code == 307
    assert response.headers["location"] == "/admin"


def test_auth_separation_and_wrong_tokens(client):
    url = f"/v1/worlds/{WORLD_UUID}/sync"

    response = client.post(url, json=sync_body())
    assert response.status_code == 401
    assert response.json() == {"error": "invalid_token"}

    response = client.post(
        url, json=sync_body(), headers={"Authorization": "Bearer admin"}
    )
    assert response.status_code == 401
    assert response.json() == {"error": "invalid_token"}

    response = client.get(
        "/admin/worlds", headers={"Authorization": "Bearer bridge"}
    )
    assert response.status_code == 401
    assert response.json() == {"error": "invalid_token"}

    for header in ("Basic bridge", "Bearer", "bridge", "Bearer bridge extra"):
        response = client.post(
            url, json=sync_body(), headers={"Authorization": header}
        )
        assert response.status_code == 401
        assert response.json() == {"error": "invalid_token"}

    response = client.post(
        url, json=sync_body(), headers={"Authorization": "Bearer bridge"}
    )
    assert response.status_code == 200
    assert response.json() == {"commands": []}


def test_sync_validation_errors(client):
    headers = {"Authorization": "Bearer bridge"}

    response = client.post(
        "/v1/worlds/not-a-uuid/sync", json=sync_body(), headers=headers
    )
    assert response.status_code == 422
    assert response.json() == {"error": "validation_error"}

    invalid_bodies = [
        sync_body(extra="field"),
        sync_body(time_of_day=1.0),
        sync_body(
            controls=[
                {"id": "s_a", "kind": "switch", "label": "A", "state": True},
                {"id": "s_a", "kind": "switch", "label": "B", "state": False},
            ]
        ),
    ]
    for body in invalid_bodies:
        response = client.post(
            f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=headers
        )
        assert response.status_code == 422
        assert response.json() == {"error": "validation_error"}

    body = sync_body(
        controls=[
            {"id": "s_z", "kind": "switch", "label": "Last", "state": True},
            {"id": "s_a", "kind": "switch", "label": "First", "state": False},
        ]
    )
    response = client.post(
        f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=headers
    )
    assert response.status_code == 200
    assert response.json() == {"commands": []}
    published = client.publisher.last()
    state_topic = f"luanti-bridge/worlds/{WORLD_UUID}/state"
    assert state_topic in published
    assert published[state_topic][1] is True
    assert json.loads(published[state_topic][0])["players_online"] == 1
    assert any(
        topic.startswith("homeassistant/") and retain
        for topic, (_, retain) in published.items()
    )

    response = client.delete(
        f"/admin/worlds/{WORLD_UUID}",
        headers={"Authorization": "Bearer admin"},
    )
    assert response.status_code == 204
    response = client.post(
        f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=headers
    )
    assert response.status_code == 410
    assert response.json() == {"error": "world_blocked"}


def test_admin_world_lifecycle(client):
    bridge_headers = {"Authorization": "Bearer bridge"}
    admin_headers = {"Authorization": "Bearer admin"}
    body = sync_body(
        controls=[
            {"id": "s_z", "kind": "switch", "label": "Last", "state": True},
            {"id": "s_a", "kind": "switch", "label": "First", "state": False},
        ]
    )

    response = client.post(
        f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=bridge_headers
    )
    assert response.status_code == 200

    expected_world = {
        "uuid": WORLD_UUID,
        "name": "Test World",
        "display_name": None,
        "mod_version": "1.0.0",
        "blocked": False,
        "online": True,
        "last_seen": 1000,
        "controls": [
            {"id": "s_a", "kind": "switch", "label": "First"},
            {"id": "s_z", "kind": "switch", "label": "Last"},
        ],
    }
    response = client.get("/admin/worlds", headers=admin_headers)
    assert response.status_code == 200
    assert response.json() == [expected_world]

    response = client.patch(
        f"/admin/worlds/{WORLD_UUID}",
        json={"display_name": "Renamed World"},
        headers=admin_headers,
    )
    assert response.status_code == 200
    renamed = response.json()
    assert renamed["display_name"] == "Renamed World"
    discovery_names = []
    for topic, (payload, retain) in client.publisher.last().items():
        if topic.startswith("homeassistant/") and retain:
            discovery_names.append(json.loads(payload)["device"]["name"])
    assert "Renamed World" in discovery_names

    response = client.patch(
        "/admin/worlds/99999999-2222-3333-4444-555555555555",
        json={"display_name": "Missing"},
        headers=admin_headers,
    )
    assert response.status_code == 404
    assert response.json() == {"error": "not_found"}

    response = client.patch(
        f"/admin/worlds/{WORLD_UUID}",
        json={"display_name": ""},
        headers=admin_headers,
    )
    assert response.status_code == 422
    assert response.json() == {"error": "validation_error"}

    response = client.delete(
        f"/admin/worlds/{WORLD_UUID}", headers=admin_headers
    )
    assert response.status_code == 204
    assert response.content == b""

    response = client.get("/admin/worlds", headers=admin_headers)
    assert response.status_code == 200
    blocked = response.json()
    assert len(blocked) == 1
    assert blocked[0]["blocked"] is True
    assert blocked[0]["online"] is False
    assert blocked[0]["controls"] == []

    response = client.post(
        f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=bridge_headers
    )
    assert response.status_code == 410
    assert response.json() == {"error": "world_blocked"}

    response = client.post(
        f"/admin/worlds/{WORLD_UUID}/unblock", headers=admin_headers
    )
    assert response.status_code == 200
    unblocked = response.json()
    assert unblocked["blocked"] is False
    assert unblocked["online"] is False
    assert unblocked["name"] == "Test World"

    response = client.post(
        f"/v1/worlds/{WORLD_UUID}/sync", json=body, headers=bridge_headers
    )
    assert response.status_code == 200
    response = client.get("/admin/worlds", headers=admin_headers)
    assert response.json()[0]["online"] is True

    response = client.delete(
        "/admin/worlds/99999999-2222-3333-4444-555555555555",
        headers=admin_headers,
    )
    assert response.status_code == 404
    assert response.json() == {"error": "not_found"}

    response = client.post(
        "/admin/worlds/99999999-2222-3333-4444-555555555555/unblock",
        headers=admin_headers,
    )
    assert response.status_code == 404
    assert response.json() == {"error": "not_found"}


def test_uuid_normalized_lowercase(client):
    bridge_headers = {"Authorization": "Bearer bridge"}
    upper = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    response = client.post(
        f"/v1/worlds/{upper}/sync", json=sync_body(), headers=bridge_headers
    )
    assert response.status_code == 200
    response = client.get(
        "/admin/worlds", headers={"Authorization": "Bearer admin"}
    )
    assert response.json()[0]["uuid"] == upper.lower()


def test_create_app_wires_mqtt_manager():
    class FakeManager:
        def __init__(self, settings, service):
            self.settings = settings
            self.service = service
            self.started = 0
            self.stopped = 0
            self.published = []

        def start(self):
            self.started += 1

        def stop(self):
            self.stopped += 1

        def publish(self, topic, payload="", retain=False):
            self.published.append((topic, payload, retain))
            return True

    settings = Settings.from_env({"BRIDGE_TOKEN": "bridge", "ADMIN_TOKEN": "admin"})
    db = Database(":memory:")
    manager = FakeManager(settings, None)
    app = create_app(
        settings=settings,
        db=db,
        clock=FakeClock(1000),
        start_watchdog=False,
        start_mqtt=True,
        mqtt_manager=manager,
    )
    assert app.state.mqtt is manager
    assert app.state.service._publisher is manager
    with TestClient(app):
        assert manager.started == 1
    assert manager.stopped == 1


def test_admin_page_handles_non_json_proxy_errors(client):
    html = client.get("/admin").text
    start = html.index("async function api")
    block = html[start : html.index("function el(", start)]
    assert "await response.json()" in block
    assert "try {" in block and "catch" in block
    assert '"HTTP " + response.status' in block

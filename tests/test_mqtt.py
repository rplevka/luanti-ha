from types import SimpleNamespace

import pytest

from luanti_bridge.config import Settings
from luanti_bridge.mqtt import MqttManager, parse_control_set_topic


class FakeClient:
    def __init__(self, client_id):
        self.client_id = client_id
        self.username = None
        self.password = None
        self.tls = None
        self.will = None
        self.reconnect_delay = None
        self.connect_async_args = None
        self.loop_started = 0
        self.loop_stopped = 0
        self.disconnected = 0
        self.subscriptions = []
        self.published = []
        self.on_connect = None
        self.on_disconnect = None
        self.on_message = None
        self.publish_rc = 0
        self.publish_error = None
        self.subscribe_result = (0, 1)
        self.subscribe_error = None

    def username_pw_set(self, username, password=None):
        self.username = username
        self.password = password

    def tls_set(self, **kwargs):
        self.tls = kwargs

    def will_set(self, topic, payload, qos=0, retain=False):
        self.will = (topic, payload, qos, retain)

    def reconnect_delay_set(self, min_delay=1, max_delay=120):
        self.reconnect_delay = (min_delay, max_delay)

    def connect_async(self, host, port, keepalive=60):
        self.connect_async_args = (host, port, keepalive)

    def loop_start(self):
        self.loop_started += 1

    def loop_stop(self):
        self.loop_stopped += 1

    def disconnect(self):
        self.disconnected += 1

    def subscribe(self, topic, qos=0):
        self.subscriptions.append((topic, qos))
        if self.subscribe_error is not None:
            raise self.subscribe_error
        return self.subscribe_result

    def publish(self, topic, payload, qos=0, retain=False):
        self.published.append((topic, payload, qos, retain))
        if self.publish_error is not None:
            raise self.publish_error
        return SimpleNamespace(rc=self.publish_rc)


class SpyService:
    def __init__(self):
        self.connects = []
        self.commands = []
        self.command_error = None

    def on_mqtt_connect(self):
        self.connects.append(True)

    def on_mqtt_control_command(self, world_uuid, control_id, payload, retain=False):
        if self.command_error is not None:
            raise self.command_error
        self.commands.append((world_uuid, control_id, payload, retain))


@pytest.fixture
def settings():
    return Settings.from_env(
        {
            "BRIDGE_TOKEN": "b",
            "ADMIN_TOKEN": "a",
            "MQTT_HOST": "broker.example",
            "MQTT_PORT": "1884",
            "MQTT_USERNAME": "user",
            "MQTT_PASSWORD": "pass",
            "MQTT_TLS": "true",
            "MQTT_CA_FILE": "/certs/ca.pem",
        }
    )


@pytest.fixture
def fake_client():
    return FakeClient("placeholder")


@pytest.fixture
def spy_service():
    return SpyService()


@pytest.fixture
def manager(settings, spy_service, fake_client):
    created = []

    def factory(client_id):
        created.append(client_id)
        fake_client.client_id = client_id
        return fake_client

    instance = MqttManager(settings, spy_service, client_factory=factory)
    instance.created_client_ids = created
    return instance


def test_parse_control_set_topic():
    assert parse_control_set_topic(
        "luanti-bridge/worlds/u1/controls/b_1_2_3/set", "luanti-bridge"
    ) == ("u1", "b_1_2_3")
    assert parse_control_set_topic(
        "luanti-bridge/worlds/u1/controls/s_porch/set", "luanti-bridge"
    ) == ("u1", "s_porch")
    assert (
        parse_control_set_topic(
            "luanti-bridge/worlds/u1/controls/s_porch/state", "luanti-bridge"
        )
        is None
    )
    assert (
        parse_control_set_topic(
            "other/worlds/u1/controls/s_a/set", "luanti-bridge"
        )
        is None
    )
    assert (
        parse_control_set_topic(
            "luanti-bridge/worlds//controls/s_a/set", "luanti-bridge"
        )
        is None
    )
    assert (
        parse_control_set_topic(
            "luanti-bridge/worlds/u1/controls//set", "luanti-bridge"
        )
        is None
    )
    assert (
        parse_control_set_topic(
            "luanti-bridge/worlds/u1/controls/s_a/set/extra", "luanti-bridge"
        )
        is None
    )
    assert parse_control_set_topic("", "luanti-bridge") is None
    assert (
        parse_control_set_topic(
            "luanti-bridge/worlds/u1/controls/s_a/set", "luanti-bridge/"
        )
        == ("u1", "s_a")
    )


def test_start_connects_with_lwt_and_connect_subscribes_then_calls_service(
    manager, fake_client, spy_service
):
    manager.start()

    assert len(manager.created_client_ids) == 1
    client_id = manager.created_client_ids[0]
    assert client_id.startswith("luanti-bridge-")
    assert len(client_id) == len("luanti-bridge-") + 12
    assert all(c in "0123456789abcdef" for c in client_id[len("luanti-bridge-") :])
    assert fake_client.username == "user"
    assert fake_client.password == "pass"
    assert fake_client.tls == {"ca_certs": "/certs/ca.pem"}
    assert fake_client.will == ("luanti-bridge/status", "offline", 1, True)
    assert fake_client.reconnect_delay == (1, 30)
    assert fake_client.connect_async_args == ("broker.example", 1884, 60)
    assert fake_client.loop_started == 1
    assert callable(fake_client.on_connect)
    assert callable(fake_client.on_disconnect)
    assert callable(fake_client.on_message)
    assert manager.publish("luanti-bridge/status", "online", True) is False
    assert fake_client.published == []

    fake_client.on_connect(fake_client, None, None, 0, None)

    assert fake_client.subscriptions == [
        ("luanti-bridge/worlds/+/controls/+/set", 1),
    ]
    assert spy_service.connects == [True]
    assert manager.publish("luanti-bridge/status", "online", True) is True
    assert fake_client.published == [("luanti-bridge/status", "online", 1, True)]


def test_start_is_idempotent_and_skips_optional_credentials_and_tls(spy_service):
    created = []
    client = FakeClient("placeholder")

    def factory(client_id):
        created.append(client_id)
        return client

    plain_settings = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    manager = MqttManager(plain_settings, spy_service, client_factory=factory)

    manager.start()
    manager.start()

    assert len(created) == 1
    assert client.username is None
    assert client.tls is None
    assert client.will == ("luanti-bridge/status", "offline", 1, True)
    assert client.connect_async_args == ("localhost", 1883, 60)
    assert client.loop_started == 1


def test_connect_failure_logs_without_subscribe_or_service_call(
    manager, fake_client, spy_service, caplog
):
    class FailingReason:
        is_failure = True

        def __int__(self):
            return 135

    manager.start()
    fake_client.on_connect(fake_client, None, None, FailingReason(), None)

    assert fake_client.subscriptions == []
    assert spy_service.connects == []
    assert manager.publish("luanti-bridge/status", "online", True) is False
    assert caplog.records


def test_subscribe_error_is_logged_and_client_kept(
    manager, fake_client, spy_service, caplog
):
    def broken_subscribe(topic, qos=0):
        raise RuntimeError("subscribe hidden failure-do-not-match")

    fake_client.subscribe = broken_subscribe
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)

    assert spy_service.connects == []
    assert manager.publish("luanti-bridge/status", "online", True) is True
    assert caplog.records


def test_service_connect_exception_is_logged_and_keeps_client(
    manager, fake_client, spy_service, caplog
):
    def broken_connect():
        raise RuntimeError("service connect hidden failure-do-not-match")

    spy_service.on_mqtt_connect = broken_connect
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)

    assert fake_client.subscriptions == [
        ("luanti-bridge/worlds/+/controls/+/set", 1),
    ]
    assert manager.publish("luanti-bridge/status", "online", True) is True
    assert caplog.records


def test_on_disconnect_marks_disconnected(manager, fake_client, spy_service):
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)
    assert manager.publish("t", "p") is True

    fake_client.on_disconnect(fake_client, None, None, 0, None)

    assert manager.publish("t", "p") is False
    assert len(fake_client.published) == 1


def test_on_message_forwards_retain_and_ignores_malformed(
    manager, fake_client, spy_service, caplog
):
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)

    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/b_1_2_3/set",
            payload=b"ON",
            retain=False,
        ),
    )
    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/s_porch/set",
            payload="OFF".encode(),
            retain=True,
        ),
    )

    assert spy_service.commands == [
        ("u1", "b_1_2_3", "ON", False),
        ("u1", "s_porch", "OFF", True),
    ]

    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/s_porch/state",
            payload=b"ON",
            retain=False,
        ),
    )
    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/s_porch/set",
            payload=b"\xff\xfe",
            retain=False,
        ),
    )
    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/s_porch/set",
            payload=None,
            retain=False,
        ),
    )

    assert len(spy_service.commands) == 2
    assert caplog.records


def test_on_message_logs_service_errors(manager, fake_client, spy_service, caplog):
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)
    spy_service.command_error = RuntimeError("boom")

    fake_client.on_message(
        fake_client,
        None,
        SimpleNamespace(
            topic="luanti-bridge/worlds/u1/controls/s_porch/set",
            payload=b"ON",
            retain=False,
        ),
    )

    assert caplog.records


def test_publish_returns_false_without_connection_and_true_on_rc_success(
    manager, fake_client, spy_service
):
    assert manager.publish("luanti-bridge/status", "online", True) is False
    assert fake_client.published == []

    manager.start()
    assert manager.publish("luanti-bridge/status", "online", True) is False
    fake_client.on_connect(fake_client, None, None, 0, None)
    assert manager.publish("topic/a", "payload", True) is True
    assert fake_client.published == [("topic/a", "payload", 1, True)]

    fake_client.publish_rc = 1
    assert manager.publish("topic/a", "payload") is False

    fake_client.publish_rc = 0
    fake_client.publish_error = RuntimeError("publish boom")
    assert manager.publish("topic/a", "payload") is False

    manager.stop()
    assert fake_client.disconnected == 1
    assert fake_client.loop_stopped == 1
    assert manager.publish("topic/a", "payload") is False
    assert manager._client is None


def test_stop_safe_when_not_started(manager, fake_client):
    manager.stop()
    manager.stop()
    assert fake_client.disconnected == 0
    assert fake_client.loop_stopped == 0


def test_stop_safe_when_disconnect_raises(manager, fake_client):
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)

    def failing_disconnect():
        raise RuntimeError("disconnect boom")

    fake_client.disconnect = failing_disconnect
    manager.stop()
    assert manager.publish("t", "p") is False
    assert manager._client is None


def test_subscribe_return_code_failure_is_logged_without_service_connect(
    manager, fake_client, spy_service, caplog
):
    fake_client.subscribe_result = (4, None)
    manager.start()
    fake_client.on_connect(fake_client, None, None, 0, None)

    assert fake_client.subscriptions == [
        ("luanti-bridge/worlds/+/controls/+/set", 1),
    ]
    assert spy_service.connects == []
    assert caplog.records


def test_start_setup_exception_clears_client_and_allows_retry(spy_service):
    created = []

    class BrokenClient(FakeClient):
        fail = True

        def connect_async(self, host, port, keepalive=60):
            if self.fail:
                raise RuntimeError("connect setup boom")
            super().connect_async(host, port, keepalive=keepalive)

    def factory(client_id):
        client = BrokenClient(client_id)
        client.fail = len(created) == 0
        created.append(client)
        return client

    plain_settings = Settings.from_env({"BRIDGE_TOKEN": "b", "ADMIN_TOKEN": "a"})
    manager = MqttManager(plain_settings, spy_service, client_factory=factory)

    with pytest.raises(RuntimeError):
        manager.start()
    assert manager._client is None

    manager.start()
    assert len(created) == 2
    assert manager._client is created[1]
    assert created[1].loop_started == 1

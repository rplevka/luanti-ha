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

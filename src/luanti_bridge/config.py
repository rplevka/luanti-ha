import os
import re
from collections.abc import Mapping
from dataclasses import dataclass


_SEGMENT_RE = re.compile(r"^[A-Za-z0-9_-]+$")


def normalize_topic_path(field_name: str, value: str, default: str) -> str:
    if value is None:
        return default
    stripped = value.strip()
    if stripped == "":
        return default
    stripped = stripped.strip("/")
    if stripped == "":
        raise ValueError(f"{field_name} is invalid")
    segments = stripped.split("/")
    for segment in segments:
        if not segment or len(segment) > 64 or not _SEGMENT_RE.match(segment):
            raise ValueError(f"{field_name} is invalid")
    return "/".join(segments)


def _optional_str(env: Mapping[str, str], name: str, default: str | None) -> str | None:
    value = env.get(name)
    if value is None or value == "":
        return default
    return value


def _parse_int(
    env: Mapping[str, str],
    name: str,
    default: int,
    *,
    minimum: int,
    maximum: int | None = None,
) -> int:
    raw = env.get(name)
    if raw is None or raw == "":
        return default
    try:
        value = int(raw)
    except (TypeError, ValueError):
        raise ValueError(f"{name} must be an integer") from None
    if value < minimum or (maximum is not None and value > maximum):
        if maximum is not None:
            raise ValueError(f"{name} must be between {minimum} and {maximum}")
        raise ValueError(f"{name} must be positive")
    return value


def _parse_bool(env: Mapping[str, str], name: str) -> bool:
    raw = env.get(name)
    if raw is None or raw == "":
        return False
    normalized = raw.strip().lower()
    if normalized in {"1", "true", "yes", "on"}:
        return True
    if normalized in {"0", "false", "no", "off"}:
        return False
    raise ValueError("MQTT_TLS must be a boolean")


@dataclass(frozen=True)
class Settings:
    db_path: str
    bridge_token: str
    admin_token: str
    mqtt_host: str
    mqtt_port: int
    mqtt_username: str
    mqtt_password: str
    mqtt_tls: bool
    mqtt_ca_file: str | None
    discovery_prefix: str
    base_topic: str
    world_timeout_seconds: int
    command_ttl_seconds: int

    @classmethod
    def from_env(cls, env: Mapping[str, str] | None = None) -> "Settings":
        if env is None:
            env = os.environ

        bridge_token = env.get("BRIDGE_TOKEN")
        if not bridge_token:
            raise ValueError("BRIDGE_TOKEN is required")
        admin_token = env.get("ADMIN_TOKEN")
        if not admin_token:
            raise ValueError("ADMIN_TOKEN is required")

        return cls(
            db_path=_optional_str(env, "DB_PATH", "/data/bridge.db") or "/data/bridge.db",
            bridge_token=bridge_token,
            admin_token=admin_token,
            mqtt_host=_optional_str(env, "MQTT_HOST", "localhost") or "localhost",
            mqtt_port=_parse_int(env, "MQTT_PORT", 1883, minimum=1, maximum=65535),
            mqtt_username=_optional_str(env, "MQTT_USERNAME", "") or "",
            mqtt_password=_optional_str(env, "MQTT_PASSWORD", "") or "",
            mqtt_tls=_parse_bool(env, "MQTT_TLS"),
            mqtt_ca_file=_optional_str(env, "MQTT_CA_FILE", None),
            discovery_prefix=normalize_topic_path(
                "DISCOVERY_PREFIX", env.get("DISCOVERY_PREFIX") or "", "homeassistant"
            ),
            base_topic=normalize_topic_path(
                "BASE_TOPIC", env.get("BASE_TOPIC") or "", "luanti-bridge"
            ),
            world_timeout_seconds=_parse_int(
                env, "WORLD_TIMEOUT_SECONDS", 15, minimum=1
            ),
            command_ttl_seconds=_parse_int(
                env, "COMMAND_TTL_SECONDS", 10, minimum=1
            ),
        )

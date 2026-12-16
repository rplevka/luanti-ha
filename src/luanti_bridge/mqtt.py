import logging
import secrets
from collections.abc import Callable
from typing import Any

import paho.mqtt.client as mqtt

from luanti_bridge.config import Settings
from luanti_bridge.discovery import status_topic


logger = logging.getLogger(__name__)

_CONTROL_SET_SUFFIX_LENGTH = 5


def parse_control_set_topic(topic: str, base_topic: str) -> tuple[str, str] | None:
    prefix = base_topic.strip("/")
    if not prefix:
        return None
    prefix_parts = prefix.split("/")
    parts = topic.split("/")
    if len(parts) != len(prefix_parts) + _CONTROL_SET_SUFFIX_LENGTH:
        return None
    if parts[: len(prefix_parts)] != prefix_parts:
        return None
    rest = parts[len(prefix_parts) :]
    if rest[0] != "worlds" or rest[2] != "controls" or rest[4] != "set":
        return None
    world_uuid = rest[1]
    control_id = rest[3]
    if not world_uuid or not control_id:
        return None
    return world_uuid, control_id


def _new_client(client_id: str) -> mqtt.Client:
    return mqtt.Client(
        callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
        client_id=client_id,
        protocol=mqtt.MQTTv311,
    )


def _reason_is_failure(reason_code: Any) -> bool:
    try:
        if int(reason_code) != 0:
            return True
    except (TypeError, ValueError):
        pass
    return bool(getattr(reason_code, "is_failure", False))


def _subscribe_failed(result: Any) -> bool:
    if result is None:
        return False
    if isinstance(result, (tuple, list)):
        if not result:
            return False
        reason_code = result[0]
    else:
        reason_code = getattr(result, "rc", result)
    return _reason_is_failure(reason_code)


class MqttManager:
    def __init__(
        self,
        settings: Settings,
        service: Any,
        client_factory: Callable[[str], Any] | None = None,
    ) -> None:
        self._settings = settings
        self._service = service
        self._client_factory = client_factory if client_factory is not None else _new_client
        self._client: Any | None = None
        self._connected = False

    def start(self) -> None:
        if self._client is not None:
            return
        client_id = f"luanti-bridge-{secrets.token_hex(6)}"
        client = self._client_factory(client_id)
        self._client = client
        self._connected = False
        try:
            client.on_connect = self._on_connect
            client.on_disconnect = self._on_disconnect
            client.on_message = self._on_message
            if self._settings.mqtt_username:
                client.username_pw_set(
                    self._settings.mqtt_username, self._settings.mqtt_password
                )
            if self._settings.mqtt_tls:
                client.tls_set(ca_certs=self._settings.mqtt_ca_file)
            client.will_set(
                status_topic(self._settings), "offline", qos=1, retain=True
            )
            client.reconnect_delay_set(1, 30)
            client.connect_async(
                self._settings.mqtt_host, self._settings.mqtt_port, keepalive=60
            )
            client.loop_start()
        except Exception:
            self._client = None
            self._connected = False
            logger.exception("MQTT client setup failed")
            raise

    def _on_connect(
        self,
        client: Any,
        userdata: Any,
        flags: Any,
        reason_code: Any,
        properties: Any,
    ) -> None:
        if _reason_is_failure(reason_code):
            self._connected = False
            logger.error("MQTT connection failed: reason_code=%r", reason_code)
            return
        self._connected = True
        try:
            result = client.subscribe(
                f"{self._settings.base_topic}/worlds/+/controls/+/set", qos=1
            )
        except Exception:
            logger.exception("MQTT subscribe failed")
            return
        if _subscribe_failed(result):
            logger.error("MQTT subscribe failed: result=%r", result)
            return
        try:
            self._service.on_mqtt_connect()
        except Exception:
            logger.exception("MQTT connect handling failed")

    def _on_disconnect(
        self,
        client: Any,
        userdata: Any,
        disconnect_flags: Any,
        reason_code: Any,
        properties: Any,
    ) -> None:
        self._connected = False
        logger.info("MQTT disconnected: reason_code=%r", reason_code)

    def _on_message(self, client: Any, userdata: Any, message: Any) -> None:
        try:
            parsed = parse_control_set_topic(message.topic, self._settings.base_topic)
            if parsed is None:
                logger.warning("Ignoring malformed MQTT control topic: %r", message.topic)
                return
            text = message.payload.decode("utf-8", errors="replace")
            if "\ufffd" in text:
                logger.warning("Ignoring invalid UTF-8 MQTT control payload")
                return
            world_uuid, control_id = parsed
            self._service.on_mqtt_control_command(
                world_uuid, control_id, text, bool(message.retain)
            )
        except Exception:
            logger.exception("MQTT message handling failed")

    def publish(self, topic: str, payload: str = "", retain: bool = False) -> bool:
        if self._client is None or not self._connected:
            logger.debug("MQTT client not connected; skipping publish to %s", topic)
            return False
        try:
            result = self._client.publish(topic, payload, qos=1, retain=retain)
            return result.rc == mqtt.MQTT_ERR_SUCCESS
        except Exception:
            logger.exception("MQTT publish failed for topic %s", topic)
            return False

    def stop(self) -> None:
        client = self._client
        self._client = None
        self._connected = False
        if client is None:
            return
        try:
            client.disconnect()
        except Exception:
            logger.exception("MQTT disconnect failed")
        try:
            client.loop_stop()
        except Exception:
            logger.exception("MQTT loop stop failed")

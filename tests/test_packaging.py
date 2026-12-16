import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def _text(name):
    return (ROOT / name).read_text(encoding="utf-8")


def test_dockerfile_packages_service():
    dockerfile = _text("Dockerfile")
    assert "FROM python:3.12-slim" in dockerfile
    assert re.search(r"(?m)^COPY\s+src\b", dockerfile)
    assert "pip install --no-cache-dir ." in dockerfile
    assert re.search(r"(?m)^EXPOSE\s+8080\b", dockerfile)
    cmd_line = next(line for line in dockerfile.splitlines() if line.startswith("CMD "))
    assert "uvicorn" in cmd_line
    assert "luanti_bridge.main:app" in cmd_line
    assert "0.0.0.0" in cmd_line
    assert "8080" in cmd_line
    assert "DB_PATH=/data/bridge.db" in dockerfile
    assert "PYTHONDONTWRITEBYTECODE=1" in dockerfile
    assert "PYTHONUNBUFFERED=1" in dockerfile


def test_pyproject_includes_static_package_data():
    pyproject = _text("pyproject.toml")
    assert "[tool.setuptools.package-data]" in pyproject
    assert 'luanti_bridge = ["static/*"]' in pyproject
    assert 'pythonpath = ["."]' in pyproject


def test_dockerignore_excludes_local_artifacts():
    dockerignore = _text(".dockerignore")
    entries = {line.strip() for line in dockerignore.splitlines() if line.strip()}
    for expected in (
        ".git",
        ".venv",
        "__pycache__",
        "tests",
        "mod",
        "docs",
        "data",
        "*.egg-info",
        ".pytest_cache",
    ):
        assert expected in entries


def test_docker_compose_definition():
    compose = _text("docker-compose.yml")
    assert "luanti-bridge:" in compose
    assert "build: ." in compose
    assert "restart: unless-stopped" in compose
    assert 'ports: ["8080:8080"]' in compose
    assert 'volumes: ["./data:/data"]' in compose
    assert "env_file" in compose
    assert ".env" in compose
    assert "BRIDGE_TOKEN" in compose
    assert "ADMIN_TOKEN" in compose
    assert "${BRIDGE_TOKEN}" in compose
    assert "${ADMIN_TOKEN}" in compose
    assert "DB_PATH: /data/bridge.db" in compose
    assert "TLS" in compose
    assert "reverse proxy" in compose.lower()
    assert "luantibridge.url" in compose
    assert "https://" in compose


def test_env_example_lists_every_setting_without_real_secrets():
    env_example = _text(".env.example")
    variables = {
        "BRIDGE_TOKEN",
        "ADMIN_TOKEN",
        "MQTT_HOST",
        "MQTT_PORT",
        "MQTT_USERNAME",
        "MQTT_PASSWORD",
        "MQTT_TLS",
        "MQTT_CA_FILE",
        "DISCOVERY_PREFIX",
        "BASE_TOPIC",
        "WORLD_TIMEOUT_SECONDS",
        "COMMAND_TTL_SECONDS",
        "DB_PATH",
    }
    values = {}
    for line in env_example.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, value = stripped.split("=", 1)
        values[key] = value
    assert variables <= set(values)
    assert "change-me" in values["BRIDGE_TOKEN"]
    assert "change-me" in values["ADMIN_TOKEN"]
    assert values["DB_PATH"] == "/data/bridge.db"
    assert values["MQTT_HOST"] == "localhost"
    assert values["MQTT_PORT"] == "1883"
    assert values["MQTT_TLS"] == "false"
    assert values["DISCOVERY_PREFIX"] == "homeassistant"
    assert values["BASE_TOPIC"] == "luanti-bridge"
    assert values["WORLD_TIMEOUT_SECONDS"] == "15"
    assert values["COMMAND_TTL_SECONDS"] == "10"


def test_readme_contains_operator_guide():
    readme = _text("README.md")
    required = [
        "Requirements",
        "MQTT broker",
        "Bridge service",
        "Install the mod",
        "Blocks",
        "Virtual switches",
        "Mesecons",
        "Home Assistant",
        "Backup",
        "Security",
        "MQTT topics",
        "Manual acceptance checklist",
        "Deferred and future work",
        "/giveme luantibridge:lever_off",
        "/giveme luantibridge:lamp_off",
        "/giveme luantibridge:blinds_closed",
        "/giveme luantibridge:button_off",
        "register_switch",
        "Luanti 5.8",
        "Home Assistant 2024.1",
        "Python 3.12",
        "sqlite3 data/bridge.db",
        "secure.http_mods",
        "world.mt",
        "/admin",
        "luantibridge_reset_uuid",
        "Mesecons",
        "blocked",
        "unblock",
    ]
    for needle in required:
        assert needle in readme, f"README missing {needle!r}"


def test_readme_manual_acceptance_covers_all_steps():
    readme = _text("README.md")
    checklist = readme.split("## Manual acceptance checklist", 1)[1]
    checklist = checklist.split("## Deferred and future work", 1)[0]
    for number in range(1, 14):
        assert f"{number}." in checklist, f"Missing checklist step {number}"
    for needle in (
        "time of day",
        "right-click",
        "unavailable",
        "Restart",
        "Dig",
        "virtual switch",
        "Rename",
        "Block",
        "Unblock",
        "restart Home Assistant",
        "broker",
    ):
        assert needle.lower() in checklist.lower(), f"Missing acceptance detail {needle!r}"

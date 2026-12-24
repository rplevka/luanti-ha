# Luanti MQTT Bridge

A small self-hosted bridge that gives Home Assistant live visibility into
running Luanti worlds over MQTT, plus control of a set of bridge-owned
in-game blocks.

The project has three moving parts and one external dependency:

- **Luanti mod** (`mod/mqttbridge`): sends world telemetry and control state
  to the bridge over HTTP, receives queued commands in the sync response, and
  provides interactive bridge-owned blocks plus a Lua API for virtual switches.
- **Bridge service** (`src/luanti_bridge`): FastAPI service with a SQLite
  registry. It validates mod sync requests, publishes MQTT discovery and
  state, exposes availability, and queues Home Assistant control commands for
  the owning world.
- **MQTT broker**: an existing broker (for example Mosquitto, including the
  Home Assistant Mosquitto add-on). The bridge connects as a client and does
  not embed a broker.
- **Home Assistant**: uses only the built-in MQTT integration. No custom
  component or HACS install is needed.

Command latency is normally about one sync interval (2 seconds by default;
0.5 seconds is supported for faster switch response).
Gameplay is unaffected when the bridge is down or slow: blocks toggle locally
on right-click, and the mod retries with bounded backoff.

## Requirements

- **Luanti 5.8** or newer, tested with current 5.18.x, in singleplayer or on
  a dedicated server. The mod has no game dependency.
- **Home Assistant 2024.1** or newer with the built-in MQTT integration.
- **Python 3.12** or newer for the bridge service. The provided `Dockerfile`
  uses `python:3.12-slim`.
- Docker Engine with Docker Compose v2, or a manual Python 3.12+ installation.
- An MQTT broker reachable by both the bridge service and Home Assistant.
- Mesecons is optional. No game or Mesecons dependency is declared.

Limits in v1: one world sync payload accepts at most 64 players and 128
controls per world (bridge blocks plus virtual switches combined). Control
labels are 1 to 80 characters. The mod sync interval is 0.25 to 10 seconds,
default 2 seconds. Values below 0.5 seconds increase HTTP, MQTT, and Home
Assistant recorder load; 0.5 seconds is the recommended fast setting.

## MQTT broker

Use an existing broker or deploy a dedicated one. The Home Assistant
Mosquitto add-on is sufficient; any MQTT 3.1.1 broker works.

1. Create a dedicated MQTT login for the bridge in your broker, for example
   with `mosquitto_passwd` or the Mosquitto add-on's login configuration.
   Grant it read/write access to the discovery prefix (`homeassistant/#` by
   default) and the bridge base topic (`luanti-bridge/#` by default).
2. Make sure Home Assistant's MQTT integration connects to the same broker.
   The bridge does not connect to Home Assistant directly.
3. Put the broker connection settings in `.env` (see the bridge service
   section). `MQTT_HOST` and `MQTT_PORT` are the address and port as seen from
   the bridge container. `MQTT_USERNAME` and `MQTT_PASSWORD` are the login
   created in step 1.
4. For encrypted broker connections, set `MQTT_TLS=true`, use the broker's TLS
   port (commonly `8883`), and optionally set `MQTT_CA_FILE` to the CA
   certificate path inside the container. Mount that certificate read-only
   into the container with a compose volume. TLS is strongly recommended when
   the broker is not confined to a fully trusted LAN segment.
5. Leave `DISCOVERY_PREFIX=homeassistant` unless Home Assistant has a custom
   discovery prefix configured in its MQTT integration. `BASE_TOPIC` defaults
   to `luanti-bridge`.

If the broker requires no username, leave `MQTT_USERNAME` and `MQTT_PASSWORD`
empty. Configuring a broker login is recommended because MQTT payloads
include player names, health, block labels, and block coordinates.

## Bridge service

The service reads configuration from environment variables. Start from the
example file:

```bash
cp .env.example .env
```

Edit `.env` and replace at least both `change-me` token placeholders:

- `BRIDGE_TOKEN`: bearer token used by the Luanti mod. Generate a separate
  random value, for example with `openssl rand -hex 32`.
- `ADMIN_TOKEN`: separate bearer token for the admin API and the `/admin`
  page. Never give this token to the mod or game server.
- Set the MQTT broker values described above.

The full environment variable set, with defaults:

| Variable | Default | Purpose |
|---|---|---|
| `BRIDGE_TOKEN` | required | Bearer token for mod sync requests |
| `ADMIN_TOKEN` | required | Bearer token for the admin API and `/admin` page |
| `MQTT_HOST` | `localhost` | Broker hostname |
| `MQTT_PORT` | `1883` | Broker port |
| `MQTT_USERNAME` | empty | Broker username |
| `MQTT_PASSWORD` | empty | Broker password |
| `MQTT_TLS` | `false` | Enable TLS to the broker |
| `MQTT_CA_FILE` | unset | Optional CA file path for broker TLS |
| `DISCOVERY_PREFIX` | `homeassistant` | Home Assistant MQTT discovery prefix |
| `BASE_TOPIC` | `luanti-bridge` | Root topic for bridge data |
| `WORLD_TIMEOUT_SECONDS` | `15` | No-sync interval before a world goes offline |
| `COMMAND_TTL_SECONDS` | `10` | Lifetime of an unacknowledged control command |
| `DB_PATH` | `/data/bridge.db` | SQLite registry path |

Start the service with Compose:

```bash
docker compose up -d --build
docker compose logs -f luanti-bridge
```

The compose file publishes port 8080 on the host and mounts `./data` at
`/data` for the SQLite registry. It runs one replica because latest state,
pending commands, and the watchdog live in memory. Check liveness at:

```bash
curl http://localhost:8080/healthz
```

Open `http://localhost:8080/admin` in a browser and enter `ADMIN_TOKEN`.
The admin page can:

- list known worlds with UUID, display name, mod version, online state,
  last-seen time, blocked state, and controls;
- **Rename** a world display name, which updates the Home Assistant device
  name without changing topics or unique IDs;
- **Block** a world (the delete action). This clears its retained discovery,
  state, and availability topics, drops pending commands, and marks the world
  blocked so a still-running world cannot recreate its entities;
- **Unblock** a blocked world using the unblock action. Its entities reappear
  on the next sync.

The service is intended to sit behind a reverse proxy for non-local access.
In production, terminate TLS at a reverse proxy (such as Caddy, nginx, or
Traefik) in front of port 8080, expose only the HTTPS endpoint, and set the
mod's `mqttbridge.url` to that HTTPS URL. The example compose file is not a
public-facing TLS terminator by itself. Do not publish port 8080 directly to
the internet.

To run the service without Docker, use a Python 3.12+ virtual environment,
install the package, and start Uvicorn with the environment loaded:

```bash
python -m venv .venv
.venv/bin/pip install .
set -a; . ./.env; set +a
.venv/bin/uvicorn luanti_bridge.main:app --host 0.0.0.0 --port 8080
```

## Install the mod

Install into a Luanti game directory with the helper script:

```bash
bash scripts/install_mod.sh /path/to/luanti/game
```

The script replaces `<game>/mods/mqttbridge`, copies the mod and its
textures, and prints the configuration lines to add. If you prefer to copy
manually, copy `mod/mqttbridge` to `<game>/mods/mqttbridge` and keep the
`textures/` directory alongside the Lua files.

Add or update these lines in the game's `minetest.conf` (newer Luanti
releases use the same setting names):

```ini
secure.http_mods = mqttbridge
mqttbridge.url = https://bridge.example.lan
mqttbridge.token = <BRIDGE_TOKEN>
mqttbridge.interval = 2
```

- `mqttbridge.url` is the base URL of the bridge service reachable from
  the Luanti server. Use HTTPS when requests cross an untrusted network.
- `mqttbridge.token` must match the bridge service's `BRIDGE_TOKEN`.
- `mqttbridge.interval` is seconds between syncs, allowed range 0.25 to 10,
  default 2 (`0.5` for faster response).
- `secure.http_mods` must include `mqttbridge`; otherwise Luanti does not
  give the mod access to the HTTP API. If other HTTP mods are already in use,
  list every one of them on the same line, for example
  `secure.http_mods = mqttbridge, other_http_mod`.

Enable the mod for the game globally or per world. For an existing world, add
the following line to that world's `world.mt` (or enable the mod in the world
configuration screen):

```ini
load_mod_mqttbridge = true
```

Restart the world or server after changing configuration or `world.mt`.

Each world generates and stores a random UUID in mod storage on first load.
Renaming a world folder does not change its identity. To clone a world for
simultaneous use, run the server-privilege chat command
`/mqttbridge_reset_uuid` in the clone. It replaces only the local UUID and
reports the old and new values; it does not delete or block the original UUID
in the bridge. If a clone replaces an abandoned world, block the old world in
the admin page.

### Upgrading from `luantibridge`

The mod was renamed to `mqttbridge`. Existing worlds keep their identity when
migrated:

1. Stop the world/server and replace `<game>/mods/luantibridge` with
   `<game>/mods/mqttbridge`.
2. In `minetest.conf`, replace `luantibridge` with `mqttbridge` in
   `secure.http_mods` and rename `luantibridge.*` settings to `mqttbridge.*`.
3. In each existing world's `world.mt`, remove `load_mod_luantibridge = true`
   and add `load_mod_mqttbridge = true`.
4. Before first load, copy the old world UUID into that world's `world.mt`:

   ```ini
   mqttbridge.world_uuid = <old-uuid>
   ```

   The old UUID is visible in the bridge admin page. While this line is
   present it overrides the UUID stored in the new mod, so the Home Assistant
   device and entities stay the same even if the new mod already generated a
   different UUID. Remove the line after the world syncs successfully; after
   that the UUID stored by the new mod is used, including after
   `/mqttbridge_reset_uuid`. If omitted, the world gets a new UUID and appears
   as a new Home Assistant device while the old device goes unavailable.
5. Placed blocks keep working: `luantibridge:*` node names are registered as
   aliases to `mqttbridge:*`, and the refresh LBM re-registers them as their
   chunks load.

## Blocks

The mod registers four bridge-owned block families. They work in any game
and can be toggled by right-click in game without the bridge. Their state is
reported to Home Assistant on the next sync when the bridge is reachable.

| Block | Resting node | Active node | Home Assistant entity |
|---|---|---|---|
| Lever | `mqttbridge:lever_off` | `mqttbridge:lever_on` | `switch` |
| Lamp | `mqttbridge:lamp_off` | `mqttbridge:lamp_on` | `light` (on/off only) |
| Window blinds | `mqttbridge:blinds_closed` | `mqttbridge:blinds_open` | `cover` (shutter) |
| Push button | `mqttbridge:button_off` | `mqttbridge:button_on` | `button` |

Obtain the blocks in creative mode or with the server command:

```text
/giveme mqttbridge:lever_off
/giveme mqttbridge:lamp_off
/giveme mqttbridge:blinds_closed
/giveme mqttbridge:button_off
```

The `_on` / `_open` nodes are internal state nodes: they do not appear in the
creative inventory, drop the resting block, and should not be given directly.
There are no crafting recipes in v1; game packs can add their own later. The
mod contains no adapters for existing game blocks, doors, chests, or redstone
systems. Only bridge-owned blocks are discovered and controlled.

Behavior:

- Right-click toggles a lever, lamp, or blinds block locally. State changes
  are matched by the game even when the bridge is offline.
- A lever is solid and toggles on/off.
- A lamp toggles on/off. Its on state emits light (`light_source` 14). There
  is no brightness or color control in v1.
- Window blinds are solid in both states. Closed blinds block light and view;
  open blinds are see-through and let light pass. The cover entity supports
  only fully open and fully closed; there is no position or stop control.
- A right-click on a push button gives a one-second pulse, then returns to
  off. A second right-click during the pulse is ignored. Buttons have no
  state entity in Home Assistant.
- A block's control ID is derived from its coordinates as
  `b_<x>_<y>_<z>`, with negative coordinates encoded with `m` (for example
  `-3` becomes `m3`). Digging a block removes its registry entry; placing a
  different block at those coordinates creates a new entity.
- At most 128 controls (blocks plus virtual switches) are allowed per world.
  Placement over the limit is refused without consuming the item and is
  logged. Default labels look like `Lamp (8, 64, 2)`; labels are fixed in v1
  (entity names can be changed in Home Assistant).
- Blocks in unloaded chunks stay registered with their last known state.
  Commands targeting them are not acknowledged and expire if the chunk stays
  unloaded; they are retried while the command is alive.

### Mesecons

Mesecons is optional and detected at runtime; the mod has no hard dependency
on it. When Mesecons is installed and its expected API is present, the mod
adds wiring hooks only to bridge-owned blocks:

- Lever acts as a Mesecons receptor; turning it on emits power and turning
  it off removes power.
- Button acts as a receptor pulse when pressed.
- Lamp and blinds act as effectors: powered turns the lamp on or opens the
  blinds; unpowered turns the lamp off or closes the blinds.
- Manual right-click or Home Assistant commands also set lamp and blinds.
  Whichever change happens last wins, and the resulting state is reported on
  the next sync.

Existing Mesecons levers, wires, and game redstone systems are not touched.

## Virtual switches

Other Luanti mods can register virtual boolean switches through the
`mqttbridge` global table. Each switch appears in Home Assistant as a
`switch` entity with a control ID of `s_<id>`.

```lua
mqttbridge.register_switch("porch", {
    label = "Porch switch",
    get = function() return porch_state end,
    set = function(value) porch_state = value end,
})
```

Register after `mqttbridge` has loaded, for example from
`core.register_on_mods_loaded` or by declaring a dependency on the mod for
load order. Rules:

- Switch IDs match `^[a-z0-9_]{1,40}$` and must be unique per world. `label`
  is optional and defaults to the switch ID.
- `register_switch` returns `true` on success or `false, reason` on failure.
  It logs an error and fails for invalid IDs, duplicate IDs, missing
  callbacks, or reaching the 128-control limit.
- `mqttbridge.unregister_switch(id)` removes a switch. The next sync omits
  it, and the bridge clears its discovery and state topics.
- `set(value)` receives a boolean target for the `ON` / `OFF` commands. It
  succeeds when it returns `nil` or `true` without raising. A raised error or
  an explicit `false` return means the command failed and is not acknowledged,
  so the bridge may retry until the command expires. Make `set` idempotent.
- `get()` must return a boolean. If it raises or returns a non-boolean, the
  mod logs a throttled warning and reports the last known valid state. If the
  switch has never returned a valid state, it is omitted from sync until it
  does. A broken getter never fails the sync or other controls.
- All callbacks run in protected calls, so an error in one switch does not
  stop telemetry or other controls.

## Home Assistant

1. Ensure Home Assistant's built-in **MQTT** integration is configured and
   connected to the same broker as the bridge (Settings → Devices & services →
   Add integration → MQTT).
2. Start the bridge and a Luanti world with the mod configured. On the first
   sync, Home Assistant discovers one device per world, named after the world
   folder (or its renamed display name).
3. Open the device in Home Assistant. Fixed entities are:
   - **Time of day** sensor in minutes with clock and fraction attributes;
   - **Sun elevation** sensor in degrees, calculated from Luanti's sky model
     (default `shadow_sky_body_orbit_tilt = 0`, peaks at 90° at midday);
   - **Natural light** sensor: average of `core.get_natural_light(player_pos)`
     (sky sunlight/moonlight, `0–15`; caves and roofs reduce it);
   - **Light level** sensor: average of `core.get_node_light(player_pos)`
     (combined sky and torch/block light, `0–15`);
   - **Players online** sensor with per-player `name`, `hp`, `natural_light`,
     and `light_level` attributes;
   - **Playing** binary sensor, on when at least one player is connected;
   - **Lowest health** sensor, or unknown when nobody is online.
4. Bridge blocks and virtual switches appear as control entities under the
   same world device:

   | Control | Home Assistant entity | Commands accepted on `<base>/worlds/<uuid>/controls/<control_id>/set` |
   |---|---|---|
   | Lever, virtual switch | `switch` | `ON`, `OFF` |
   | Lamp | `light` | `ON`, `OFF` |
   | Blinds | `cover` (shutter) | `OPEN`, `CLOSE` |
   | Button | `button` | `PRESS` |

   There is no optimistic state: Home Assistant updates only when the next
   sync reports the new state. Buttons have no state entity.

Availability uses two retained topics on every entity: the bridge status
topic and the world's availability topic, combined with
`availability_mode: all`. Entities are available only when both are `online`.
A stopped world becomes unavailable after `WORLD_TIMEOUT_SECONDS`. If the
bridge crashes or stops, its MQTT last will marks the bridge `offline` and all
entities become unavailable. Home Assistant or broker restarts recover
retained discovery and state from the broker, and the bridge republishes its
stored registry data after reconnecting.

Use the admin page to **rename** a world: the Home Assistant device name
updates without duplicate entities. Use **block** (delete) to remove a
world's entities and prevent it from recreating them while the world keeps
running; the world is listed as blocked and the mod logs a rejected sync and
backs off. **Unblock** lets the next sync recreate its entities automatically.

## MQTT topics

Defaults: `<base>` is `luanti-bridge`, `<discovery>` is `homeassistant`,
`<uuid>` is the world UUID, and `<control_id>` is `b_<x>_<y>_<z>` or `s_<id>`.

| Topic | Retained | Payload |
|---|---|---|
| `<base>/status` | yes | `online` / `offline`; bridge availability, also configured as MQTT last will |
| `<base>/worlds/<uuid>/state` | yes | Normalized world telemetry JSON |
| `<base>/worlds/<uuid>/availability` | yes | `online` / `offline` |
| `<base>/worlds/<uuid>/controls/<control_id>/state` | yes | `ON` / `OFF` for switch and light, `open` / `closed` for cover, absent for button |
| `<base>/worlds/<uuid>/controls/<control_id>/set` | no | Command payload: `ON`, `OFF`, `OPEN`, `CLOSE`, or `PRESS` |
| `<discovery>/<component>/luanti_world_<uuid>/<object_id>/config` | yes | Home Assistant discovery JSON |

State JSON contains `time_of_day` (rounded minutes in `[0, 1440)`),
`time_of_day_fraction`, `clock` (`HH:MM`), `players` (list of name and hp),
`players_online`, `playing`, `lowest_health`, and `updated_at`. Control state
is published on separate state topics. Command messages are never retained by
the bridge, and retained incoming command messages are ignored. Discovery
payloads and retained state are cleared explicitly when a world is blocked,
a control is removed, or a control kind changes. Discovery device identifiers
are `luanti_world_<uuid>` and entity unique IDs are
`luanti_world_<uuid>_<object_id>`.

## Backup

The only persistent service data is the SQLite registry in the `./data` volume
(`/data/bridge.db` in the container). Back up the populated `.env` separately
with appropriate file permissions.

Take a consistent online SQLite backup from the repository directory:

```bash
sqlite3 data/bridge.db ".backup 'data/bridge-backup.db'"
```

Copy the backup file somewhere safe. To restore, stop the service, replace
`data/bridge.db` with the backup (and remove stale `-wal` / `-shm` files if
present), then start the service again. After restoring, the next syncs
repopulate in-memory telemetry, and retained discovery is republished from
the stored registry. Losing latest in-memory state on a restart is expected;
the registry survives.

## Security

- The bridge is intended for a trusted home LAN or private server, not
  hostile players. Anyone who can read the game server's `minetest.conf` can
  read `BRIDGE_TOKEN` and post world state for that token.
- Keep `ADMIN_TOKEN` separate from `BRIDGE_TOKEN`. The admin token is never
  sent to the mod or game server. There are no per-world tokens; one bridge
  token covers all worlds, and there is no per-user access control.
- Broker credentials live only in the service environment and are never sent
  to game clients or Home Assistant. The service never logs tokens or broker
  passwords.
- MQTT messages include player names, health, block labels, and block
  coordinates. Enable broker authentication and TLS when the network is not
  fully trusted, and restrict broker access to the bridge, Home Assistant, and
  trusted clients.
- Terminate TLS at a reverse proxy for any non-local deployment and use an
  HTTPS `mqttbridge.url`. Do not expose port 8080 directly to the internet.
- Keep `.env` and backups private; do not commit populated secrets. Only
  `GET /healthz` is unauthenticated; all mod and admin routes require their
  bearer tokens, compared in constant time.
- Commands can toggle only bridge-owned levers, lamps, blinds, buttons, and
  virtual switches. They cannot modify arbitrary world nodes, run chat
  commands, or control the Luanti server itself.

## Manual acceptance checklist

Run this checklist with a real MQTT broker, Luanti world, and Home Assistant
before deploying a release. All 13 steps match the design acceptance criteria.

1. Start the broker, bridge service, and a singleplayer world with the mod
   configured. One Home Assistant device appears, and its time of day,
   players online, playing, and lowest health entities update.
2. Place one of each bridge block. Each appears in Home Assistant as a
   switch, light, cover, and button with labels grouped under the world
   device. Right-click each block in game; its Home Assistant state updates
   within one sync interval.
3. Toggle the lever and lamp from Home Assistant; the blocks swap state in
   game, the lamp lights up and down, and state confirms on the next sync.
   Open and close the blinds from Home Assistant and observe the visual and
   light-propagation change. Press the button from Home Assistant; the in-game
   button pulses for one second.
4. With Mesecons installed, wire a lever or button to a lamp or existing
   circuit. In-game and Home Assistant changes drive the circuit, and
   Mesecons changes to lamps and blinds report back to Home Assistant.
5. Dig a bridge block. Its Home Assistant entity disappears, and no retained
   discovery or state topics remain for it.
6. Register a virtual switch through the Lua API. It appears as a switch,
   toggles from Home Assistant and from the game callback, and label changes
   update the Home Assistant name.
7. Stop the world. All entities become unavailable after the timeout.
8. Restart the world. Entities and control states become available again and
   update on sync.
9. Stop the bridge service. Entities become unavailable via the bridge MQTT
   last will. Restart the bridge and confirm entities recover.
10. Rename the world in the admin page. The Home Assistant device name updates
    without duplicate entities.
11. Block the world in the admin page while it is running. All its entities
    disappear from Home Assistant and no retained topics remain. The world
    keeps syncing without recreating entities and logs that it is blocked.
    Unblock the world and confirm entities reappear on the next sync.
12. Restart Home Assistant. Entities and last state restore from retained
    messages.
13. Restart the broker while the bridge stays down, then start the bridge
    with a previous world stopped. Stored discovery is republished; that
    world's entities exist and are unavailable until the world starts.

## Deferred and future work

Not implemented in v1:

- Adapters or binding for existing game blocks, doors, chests, Mesecons
  levers, or VoxeLibre/MineClone redstone systems.
- Crafting recipes for bridge blocks.
- Lamp brightness or color and blind position control.
- Per-player Home Assistant entities and generic custom sensors from Lua.
- Per-world tokens, throughput limits, or per-user access control.
- A broker configuration web UI or a Home Assistant add-on wrapper.
- ContentDB publishing for the mod and registry publishing for container
  images.

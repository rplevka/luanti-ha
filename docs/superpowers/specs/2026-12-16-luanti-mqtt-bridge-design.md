# Luanti MQTT Bridge — Design

Date: 2026-12-16
Status: Proposed

## Intent

A small self-hosted bridge that gives Home Assistant live visibility into
running Luanti worlds over MQTT, plus control of a set of bridge-owned
in-game blocks. A Luanti mod sends world and block state to the bridge over
HTTP; the bridge publishes MQTT discovery, state, availability, and control
commands. Home Assistant needs only its built-in MQTT integration: no custom
component, no HACS install.

This is a new standalone project. It is not part of timeboxd and shares no
tokens, storage, or playtime concepts with it. It has no knowledge of kids or
their play sessions.

## Goals

- Auto-discover one Home Assistant device per running Luanti world.
- Publish useful world telemetry: time of day, players online, whether
  anybody is playing, and player health.
- Provide bridge-owned interactive blocks that appear in Home Assistant and
  work from both sides:
  - **lever** exposes a `switch` entity;
  - **lamp** exposes a `light` entity (on/off);
  - **window blinds** expose a `cover` entity (open/closed);
  - **push button** exposes a `button` entity.
- Let Luanti mods register additional virtual boolean switches through Lua;
  they expose `switch` entities.
- Report honest availability: a world is unavailable when it stops syncing,
  and every world is unavailable when the bridge itself is down.
- Remove stale retained discovery and state when a world, block, or switch
  disappears.
- Keep Luanti gameplay unaffected when the bridge is down or slow, and keep
  bridge-owned blocks usable in game without the bridge.
- Fit a home NAS: one small Python service, one Luanti mod, existing MQTT
  broker, SQLite registry, one Docker image.

## Non-goals (v1)

- No Home Assistant custom integration.
- No adapters for existing game blocks, doors, chests, Mesecons levers, or
  arbitrary mod state. Bridge-owned blocks are the supported interactive
  units in v1. Existing blocks cannot be discovered or controlled.
- No VoxeLibre/MineClone redstone integration. Optional Mesecons hooks apply
  only to bridge-owned blocks.
- No crafting recipes for bridge-owned blocks. Games vary in materials; v1
  blocks are obtained from creative inventory or `/giveme`. Game packs may
  add recipes later.
- No brightness, color, or blind position control. Lamp is on/off only;
  blinds are fully open or fully closed.
- No generic custom-sensor API from Lua. Fixed telemetry is exposed; custom
  sensors can be added later.
- No per-player Home Assistant entities. Player details travel as attributes
  of one world entity.
- No multi-user accounts, per-world tokens, or per-world access control. One
  mod token covers all worlds.
- No broker configuration UI. Broker settings come from environment variables.
- No historical storage or charts beyond Home Assistant's own recorder.
- No control of the Luanti server itself (start, stop, kick, broadcast).
- No support for two simultaneously running copies of the same world UUID.

## Constraints

- Luanti server mods have no raw sockets or direct MQTT access. They can only
  make asynchronous HTTP requests through `core.request_http_api()`. All
  bridge communication therefore starts from the mod over HTTP.
- Luanti HTTP is callback based on the server thread. The mod must never block
  the game tick, and only one request may be in flight per world at a time.
- The bridge cannot push to a mod. Commands return in the response to the
  mod's periodic sync request.
- Luanti has no generic right-click or block-toggle API. Bridge-owned blocks
  must be their own node definitions; existing game blocks stay outside v1.
- World identity must survive restarts and world-folder renames. It must not
  be derived from the world path or folder name.
- Retained MQTT discovery and state survive broker and Home Assistant
  restarts. Every deletion path must clear retained topics explicitly.
- Home Assistant can combine bridge-level and world-level availability topics.
  Both must be online before entities are available.
- Unloaded chunks cannot be modified by the server mod. Commands targeting a
  bridge block in an unloaded chunk cannot be applied.
- MQTT is required. The bridge connects as a client to an existing broker; it
  does not embed a broker.

## Approaches considered

1. **Extend timeboxd.** Cheapest for this NAS because it already has MQTT,
   tokens, and discovery. Rejected for this project: it couples a generic
   world bridge to playtime control and child data, and keeps the bridge
   locked to that product.
2. **Custom Home Assistant integration over HTTP.** Native entities and no
   broker, but requires Python code inside Home Assistant, HACS packaging, an
   HA test harness, and ongoing HA compatibility work. Rejected because MQTT
   discovery already provides native entities with no HA-side code.
3. **Mod posts directly to Home Assistant REST or webhook.** No discovery
   over plain REST, no device/entity registry, missing entities after restart,
   and an HA token would live on every game client. Rejected.
4. **Standalone HTTP-to-MQTT bridge service plus Luanti mod.** The mod only
   needs HTTP, which Luanti supports. The service holds broker credentials and
   discovery logic in one place. Home Assistant talks only MQTT.
5. **Interactive blocks: adapters for existing game blocks vs bridge-owned
   blocks.** Existing blocks need one adapter per block type and per game;
   Luanti has no generic toggle API. Bridge-owned blocks have known state,
   identity, callbacks, and assets, work in any game, and need optional
   adapters only for wiring systems. Chosen: bridge-owned blocks. Existing
   block adapters stay out of v1.

## Architecture

```text
Luanti world (mod: luantibridge)
  -- POST /v1/worlds/<uuid>/sync (Bearer mod token) -->  luanti-bridge service
  <-- commands + acknowledgements in sync response ----  (FastAPI + SQLite)
                                                           |
                                                           | MQTT client (outbound)
                                                           v
                                                    existing MQTT broker
                                                           |
                                                           v
                                                Home Assistant MQTT integration
                                                           |
                                                 discovered device + entities
                                                 (world sensors + controls)

Admin browser -- /admin (admin token) --> luanti-bridge service
```

The service owns four jobs:

- persist the world registry, control metadata, and which retained discovery
  topics it created;
- validate and store the latest state of each online world and its controls;
- publish MQTT discovery, telemetry state, control state, availability, and
  bridge status;
- queue control commands from MQTT and return them to the owning mod.

### World identity

The mod creates a random UUID on first load of a world and stores it in the
world's mod storage (`core.get_mod_storage()`). Copying a world folder copies
its UUID, which is desired for backups and moving a world between computers.
Cloning a world for simultaneous use requires a new UUID: the mod provides a
server-privilege chat command `/luantibridge_reset_uuid` that replaces the
stored UUID and reports the old and new UUIDs. Resetting only changes the
local world; it does not retire, block, or delete the old UUID in the bridge,
because the original copy may still be running under that UUID. If a clone
replaces an abandoned copy, an administrator blocks the old world in the
bridge admin page. The service treats the UUID as the world key everywhere;
world names are display labels only.

The mod reports its world folder basename as the initial display name. An
administrator may rename the display name in the service; this changes the
Home Assistant device name and discovery payloads without changing topics or
unique IDs. Renaming the world folder does not break the device.

## Luanti mod

Repository path: `mod/luantibridge`.

### Configuration

Settings live in the world's or client's `minetest.conf`:

```ini
secure.http_mods = luantibridge
luantibridge.url = https://bridge.example.lan
luantibridge.token = <BRIDGE_TOKEN>
luantibridge.interval = 2
```

- `url` and `token` are required. If either is missing, the mod logs one
  warning and stays idle.
- `interval` is seconds between syncs, allowed range 1–10, default 2.
- `secure.http_mods` must include `luantibridge`; installation docs show the
  line. If other HTTP mods are already listed, the list must include all of
  them.

### Sync loop

The mod schedules one timer with `core.after`. When the timer fires, it sends
one `POST /v1/worlds/<uuid>/sync` request and schedules the next timer only
after the callback completes. There are never overlapping requests. On HTTP
or network failure the next attempt uses bounded backoff (2 s growing to 60 s)
and never changes game state.

Each sync body includes:

```json
{
  "name": "My World",
  "session_id": "<ephemeral-uuid>",
  "mod_version": "0.1.0",
  "time_of_day": 0.425,
  "players": [{"name": "kuba", "hp": 20}],
  "controls": [
    {"id": "b_10_64_m3", "kind": "lever", "label": "Lever (10, 64, -3)", "state": true},
    {"id": "b_8_64_2", "kind": "lamp", "label": "Lamp (8, 64, 2)", "state": false},
    {"id": "b_12_64_5", "kind": "blinds", "label": "Blinds (12, 64, 5)", "state": true},
    {"id": "b_9_64_5", "kind": "button", "label": "Button (9, 64, 5)"},
    {"id": "s_porch", "kind": "switch", "label": "Porch switch", "state": true}
  ],
  "acks": ["<command-id>"]
}
```

- `session_id` is a random UUID generated once each time the mod loads into a
  running world. It is not persisted; a world restart produces a new value.
  The service uses it to drop commands queued for the previous run.
- `time_of_day` is the raw `core.get_timeofday()` value in `[0, 1)`.
- `players` contains each connected player's name and `player:get_hp()`.
- `controls` contains every registered bridge-owned block and every virtual
  switch. State is a boolean for lever, lamp, switch, and blinds (for blinds
  `true` means open, `false` means closed). Button entries omit `state`.
- `acks` lists command IDs successfully applied since the previous sync.
  It is omitted when empty.

The response is:

```json
{
  "commands": [
    {"id": "<uuid>", "control": "b_10_64_m3", "action": "on"}
  ]
}
```

The mod keeps a small in-memory set of recently applied command IDs so a
resent command after a lost response is not applied twice. Commands are
delivered at least once until acknowledged or expired. A failing apply (for
example a block in an unloaded chunk) is not acknowledged, so the service may
retry until the command expires. A successful apply is acknowledged in the
next sync. For a button, the action is considered applied once the pulse is
scheduled; it is acknowledged on the next sync.

A sync response of `410 Gone` with `world_blocked` is treated like a
permanent service response: the mod logs it once, applies nothing, and retries
with the bounded backoff. It starts syncing again automatically if an
administrator unblocks the world.

### Bridge-owned interactive blocks

The mod registers four node families. Every block can be placed in any game,
can be toggled by right-click in game without the bridge, and reports state
through sync when the bridge is reachable.

| Block | Node names | Visual/behavior | Home Assistant entity |
|---|---|---|---|
| Lever | `luantibridge:lever_off`, `luantibridge:lever_on` | Wall/floor-field switch block; right-click toggles. With Mesecons, acts as receptor and emits power while on | `switch` |
| Lamp | `luantibridge:lamp_off`, `luantibridge:lamp_on` | Lamp block; on state emits light (`light_source` 14). Right-click toggles. With Mesecons, acts as effector | `light` |
| Window blinds | `luantibridge:blinds_closed`, `luantibridge:blinds_open` | Shutter block over an opening; closed blocks light and view, open is see-through and lets light pass. Right-click toggles. With Mesecons, acts as effector | `cover` (`device_class: shutter`) |
| Push button | `luantibridge:button_off`, `luantibridge:button_on` | Button block; right-click gives a one-second pulse, then returns off. With Mesecons, acts as receptor pulse | `button` |

- Only the resting/official state appears in creative inventory and `/giveme`:
  `luantibridge:lever_off`, `luantibridge:lamp_off`,
  `luantibridge:blinds_closed`, `luantibridge:button_off`. The other state
  nodes are internal (`not_in_creative_inventory`), with `drop` pointing to
  the resting node.
- Blocks ship 16×16 textures in `mod/luantibridge/textures/`, created for this
  project (no borrowed game textures). Names: `lever_off.png`, `lever_on.png`,
  `lamp_off.png`, `lamp_on.png`, `blinds_closed.png`, `blinds_open.png`,
  `button_off.png`, `button_on.png`.
- Bridge blocks work without Mesecons installed. If the Mesecons mod is
  loaded, the mod registers optional Mesecons hooks for the block families
  above. No hard dependency on Mesecons or any game mod is declared.
- Lamp and blinds remain solid blocks in both states. Blinds use light
  propagation and transparency to show open/closed; collision stays solid.
- Button on state is transient for one second then swaps back to off. A
  second right-click during the pulse is ignored until it resets.
- No block recipes in v1.

#### Block identity and registry

A placed block's control ID is derived from its world coordinates:
`b_<x>_<y>_<z>`, encoding negative numbers with `m` (for example
`-3` becomes `m3`). Coordinates are stable for a placed node; digging and
placing a different block creates a new entity and clears the old one.

The mod persists its registry of placed bridge blocks in mod storage: control
ID, kind, label, and last known state. `after_place_node` adds an entry;
`after_dig_node` removes it. State changes in game (right-click, command, or
Mesecons action) update the node and the registry's last known state. On
server start, the registry is loaded from mod storage; a Lua block modifier
(LBM) on chunk load verifies bridge blocks against the registry, repairs
entries, and drops entries whose block no longer exists. Entries in unloaded
chunks remain registered with their last known state; commands targeting them
cannot be applied until the chunk is loaded, because the node cannot be read
or changed.

Default label is `<Kind> (<x>, <y>, <z>)`, for example `Lamp (8, 64, 2)`.
Labels are not editable in v1; Home Assistant's own entity rename can change
what the user sees there.

Limit: at most 128 controls per world total (bridge blocks plus virtual
switches). Placement and registration are refused over the limit without
consuming the item; virtual registrations return an error. The refusal is
logged. The sync payload validator enforces the same bound.

#### Mesecons behavior (optional)

When Mesecons is present:

- Lever on/off swaps node and calls receptor on/off with the node's rules.
- Button swaps to on, calls receptor on, schedules swap back to off after one
  second, and calls receptor off.
- Lamp is an effector: powered switches it on, unpowered switches it off.
  Manual right-click or HA command also sets it; whichever changes it last
  wins, and the resulting state is reported on the next sync.
- Blinds are an effector: powered opens, unpowered closes. Manual right-click
  or HA command also sets it; last change wins.

Mesecons wiring is not a dependency and is not discovered automatically.
Existing Mesecons levers and other game redstone systems are untouched.

### Lua API (virtual switches and controls)

A mod registers a virtual boolean switch with:

```lua
luantibridge.register_switch("porch", {
    label = "Porch switch",
    get = function() return porch_state end,
    set = function(value) porch_state = value end,
})
```

- Switch IDs match `^[a-z0-9_]{1,40}$` and are unique per world. Their control
  ID is `s_<id>`.
- `label` is optional; it defaults to the switch ID.
- `get` returns a boolean; `set` receives a boolean.
- Registration fails visibly (error log and return value) for invalid IDs,
  duplicate IDs, missing callbacks, or the 128-control limit.
- `luantibridge.unregister_switch(id)` removes the switch; the next sync
  omits it, and the service clears its discovery and state topics.
- Failure contract: `set(value)` succeeds when it returns `nil` or `true` and
  does not raise; an error or an explicit `false` return means the command
  failed and must not be acknowledged. `get()` must return a boolean. If
  `get()` errors or returns a non-boolean, the mod logs a throttled warning
  and reports the switch's last known valid state; if it has never returned a
  valid state, the switch is omitted from sync until it does. A bad getter
  never fails the sync or other controls.
- Callbacks run inside protected calls; an error in one switch does not stop
  telemetry or other controls.
- Virtual switch commands are `on`/`off`; `set(value)` must be idempotent
  because commands are delivered at least once until acknowledged. A failing
  `set` is not acknowledged.

### Compatibility targets

- Luanti 5.8.0 or newer, tested on current 5.18.x; mod runs in singleplayer
  and on a dedicated server. Older versions are unsupported.
- Home Assistant 2024.1 or newer with the built-in MQTT integration; this
  covers MQTT button/cover discovery and combined availability.
- Mesecons is optional. When Mesecons is loaded, hooks are enabled only if the
  expected receptor/effector API is present; otherwise blocks work without
  wiring. Test matrix includes one current Mesecons release.
- No game dependency. Blocks and telemetry must work in any Luanti game;
  manual verification uses at least two games with different mod sets (one
  with Mesecons, one without).
- Service container runs Python 3.12 or newer.

### Built-in telemetry

Collected on each sync when the server thread runs the timer:

- time of day;
- connected players and their health;
- bridge-owned blocks and virtual switches.

No positions, inventories, chat, or player identifiers beyond Luanti player
names are sent. Block coordinates are encoded in control IDs and labels, so
the Home Assistant device reveals where bridge blocks sit in the world.
Health, player names, and block state are visible to anyone with access to
the MQTT broker; deployment docs say to protect the broker with
authentication.

## Service

Repository path: `src/luanti_bridge` (project name `luanti-bridge`).

### Configuration

Environment variables:

| Variable | Default | Purpose |
|---|---|---|
| `BRIDGE_TOKEN` | required | Bearer token for mod sync endpoint |
| `ADMIN_TOKEN` | required | Bearer token for admin API and admin page |
| `MQTT_HOST` | `localhost` | Broker hostname |
| `MQTT_PORT` | `1883` | Broker port |
| `MQTT_USERNAME` | empty | Broker username |
| `MQTT_PASSWORD` | empty | Broker password |
| `MQTT_TLS` | `false` | Enable TLS to broker |
| `MQTT_CA_FILE` | unset | Optional CA file for broker TLS |
| `DISCOVERY_PREFIX` | `homeassistant` | Home Assistant MQTT discovery prefix |
| `BASE_TOPIC` | `luanti-bridge` | Root topic for bridge data |
| `WORLD_TIMEOUT_SECONDS` | `15` | No-sync interval before a world goes offline |
| `COMMAND_TTL_SECONDS` | `10` | Lifetime of an unacknowledged control command |
| `DB_PATH` | `/data/bridge.db` | SQLite registry path |

Required tokens must be non-empty; startup fails with a clear error otherwise.
Base topic and discovery prefix are normalized by trimming slashes and
restricting path parts to safe topic characters. Invalid settings fail
startup.

### HTTP API

- `POST /v1/worlds/{uuid}/sync` — requires `Authorization: Bearer
  <BRIDGE_TOKEN>`. Validates the body with strict size limits: at most 64
  players, 128 controls, bounded string lengths, allowed control kinds and
  labels, state boolean where required, `time_of_day` in range. Rejects
  invalid UUIDs with 400 and invalid bodies with 422. Upserts the world,
  reconciles controls, stores latest state in memory, updates last-seen time,
  and returns pending commands for that world.
- `GET /admin/worlds` — admin token. Lists known worlds with UUID, display
  name, mod version, online state, last-seen time, blocked status, and
  controls (ID, kind, label).
- `PATCH /admin/worlds/{uuid}` — admin token. Changes display name only.
  Republishes discovery payloads with the new device name.
- `DELETE /admin/worlds/{uuid}` — admin token. Clears all retained discovery
  and state topics for the world, drops pending commands and in-memory state,
  and marks the registry row **blocked**. A blocked world keeps its registry
  metadata but stays offline. Sync requests for a blocked UUID return `410
  Gone` with error `world_blocked` and do not recreate or publish the world.
  This makes deletion stick even while the world is still running.
- `POST /admin/worlds/{uuid}/unblock` — admin token. Clears the blocked flag;
  the next sync recreates discovery and brings the world online.
- `GET /admin` — small self-contained HTML page served by the service. The
  operator enters the admin token; the page keeps it in session storage and
  calls the admin API to list, rename, block (delete), and unblock worlds,
  and to view controls. Blocked worlds are listed separately with an unblock
  action. No server-side user accounts or sessions.
- `GET /healthz` — unauthenticated liveness response with no secrets.

There is no public API without a token. All comparisons use constant-time
token comparison.

### SQLite registry

SQLite stores only data that must survive restarts:

- worlds: UUID, initial name, display name (nullable), mod version, blocked
  flag, first and last seen timestamps;
- controls: world UUID, control ID, kind, label, state topic, unique ID, with
  cascade delete; these rows represent currently known controls and are
  reconciled from sync;
- discovery topics: world UUID, exact config topic string, and the exact
  discovery payload last published there, with cascade delete;
- pending clears: retained topic strings that must be emptied once the MQTT
  connection is available again.

Discovery payloads are stored so the service can republish every retained
config from SQLite after a broker reconnect, even for worlds that are not
currently syncing. Pending clears make deletion stick when an administrator
blocks a world, removes a control, or renames a kind while the broker is
disconnected: the empty retained payloads are retried on the next connect. Latest telemetry state, control state, online status, and
pending commands are in memory. Losing state on restart is acceptable because
the next mod sync repopulates it within one interval. Discovery persists
across restart; startup marks all non-blocked worlds offline until they sync.

Control rows exist so world deletion, control removal, kind changes, and
retained state cleanup can find every state and discovery topic without
relying on in-memory state. Discovery payloads are regenerated when a label,
kind, or device name changes, and compared against stored payloads to avoid
unnecessary republishes.

A blocked world has no stored controls or discovery topics; unblocking starts
discovery from scratch on the next sync.

### MQTT topics and payloads

Defaults: base topic `luanti-bridge`, discovery prefix `homeassistant`.

| Topic | Retained | Payload |
|---|---|---|
| `<base>/status` | yes | `online` / `offline`, bridge availability (LWT offline) |
| `<base>/worlds/<uuid>/state` | yes | normalized world telemetry JSON |
| `<base>/worlds/<uuid>/availability` | yes | `online` / `offline` |
| `<base>/worlds/<uuid>/controls/<control_id>/state` | yes | `ON`/`OFF` for switch/light; `open`/`closed` for cover; absent for button |
| `<base>/worlds/<uuid>/controls/<control_id>/set` | no | command payload, see command delivery |
| `<discovery>/<component>/luanti_world_<uuid>/<object_id>/config` | yes | discovery JSON |

Control IDs are safe topic segments: `b_<x>_<y>_<z>` for bridge blocks and
`s_<id>` for virtual switches. Negative coordinates encode as `m<number>`.
`object_id` is the control ID.

Normalized telemetry state JSON published to the world state topic:

```json
{
  "time_of_day": 612,
  "time_of_day_fraction": 0.425,
  "clock": "10:12",
  "players": [{"name": "kuba", "hp": 20}],
  "players_online": 1,
  "playing": true,
  "lowest_health": 20,
  "updated_at": 1790000000
}
```

`time_of_day` is rounded minutes in `[0, 1440)`. `clock` is the same time as
`HH:MM`. `lowest_health` is the minimum `hp` of connected players; it is
`null` when nobody is online. Controls are not repeated in this payload; each
control has its own state topic.

Discovery device per world:

- identifiers: `["luanti_world_<uuid>"]`
- name: `<display name>`
- manufacturer: `Luanti`
- model: `Luanti world`
- sw_version: reported mod version

Every entity uses the same device and has `has_entity_name: true`. Unique IDs
are `luanti_world_<uuid>_<object_id>` (for fixed telemetry entities the object
ID is listed below; for controls it is the control ID). Every entity uses
combined availability: both `<base>/status` and the world availability topic,
`availability_mode: all`, with payloads `online` and `offline`.

Fixed entities in v1:

| Component | Object ID | HA name | State | Extra attributes |
|---|---|---|---|---|
| `sensor` | `time_of_day` | Time of day | minutes 0–1440, unit `min`, icon `mdi:clock-outline` | `clock` "HH:MM", `time_of_day_fraction` |
| `sensor` | `players_online` | Players online | count, icon `mdi:account-group-outline` | `players` list of name/hp |
| `binary_sensor` | `playing` | Playing | ON when count > 0 | none |
| `sensor` | `lowest_health` | Lowest health | minimum hp, `unknown` when no players | none |

Attributes are supplied from the world state topic with
`json_attributes_topic` and `json_attributes_template` extracts; discovery
must not require extra HTTP calls or per-attribute topics.

Control entities in v1:

| Control kind | HA component | State topic payload | Command setup |
|---|---|---|---|
| `lever`, `switch` | `switch` | `ON` / `OFF` | command topic set; `ON` / `OFF` |
| `lamp` | `light` | `ON` / `OFF` | command topic set; `ON` / `OFF`; on/off only (no brightness or color) |
| `blinds` | `cover` (`device_class: shutter`) | `open` / `closed` | command topic set; `OPEN` / `CLOSE`; no position, no stop |
| `button` | `button` | none | command topic set; `PRESS`; no state topic |

All control entities have the control label as their entity name and the
world device as their device. Switch and light discovery uses the control
state topic and command topic, `payload_on: ON`, `payload_off: OFF`,
`optimistic: false`, and no retain flag on commands. Cover discovery uses
state topic and command topic with `payload_open: OPEN`, `payload_close:
CLOSE`, `state_open: open`, `state_closed: closed`, and no command retain.
Button discovery uses the command topic with `payload_press: PRESS` and no
state topic. Exact HA MQTT schema fields are verified by tests against the
MQTT discovery contract.

Control reconciliation runs on every sync:

- A new control ID: publish discovery config, publish state topic if the kind
  is stateful (lever, lamp, blinds, switch), store control and discovery rows.
  Buttons get discovery only.
- Same control ID and kind but changed label: rebuild discovery payload and
  republish only if it differs from the stored payload. Unique ID and objects
  stay the same; HA updates the entity name without duplication.
- Same control ID with changed kind: clear the old discovery topic and old
  state topic (empty retained payload), publish the new discovery config and
  state topic, and update stored control/discovery rows.
- Removed control: clear its discovery config and state topic with empty
  retained payloads, drop pending commands for it, delete its rows. A removed
  control does not delete the world device.
- World blocked/deleted: clear world state, world availability, and every
  control discovery and state topic recorded for the world.

### Command delivery

- MQTT subscription listens on
  `<base>/worlds/+/controls/+/set`.
- Accepted payloads by control kind:
  - `lever`, `switch`, `lamp`: `ON` -> action `on`, `OFF` -> action `off`;
  - `blinds`: `OPEN` -> action `open`, `CLOSE` -> action `close`;
  - `button`: `PRESS` -> action `press`.
- Retained command messages are ignored. Unknown world, unknown control,
  payload not valid for the control kind, or offline world is dropped and
  logged; nothing is queued for an unavailable world.
- A valid command gets a UUID and an expiry of `COMMAND_TTL_SECONDS`.
  Commands wait in memory for that world's next sync response.
- The sync response includes all unexpired, unacknowledged commands for the
  world, with control ID and lowercase action. The mod applies them and
  reports IDs in the next request's `acks`. Acknowledged and expired commands
  are removed. If a control is removed while a command is pending, the
  pending commands for that control are dropped.
- Pending commands are also dropped when the world transitions to offline, and
  when a sync arrives with a different `session_id` than the previous sync.
  A world restart therefore never fires commands queued for the last run, even
  if the restart happens inside the availability timeout.
- A command delivered to a mod whose block cannot be changed (unloaded chunk)
  is not acknowledged; it is retried on later syncs until expiry or until the
  block loads.
- There is no optimistic update of world/control state. Home Assistant sees a
  state change only when a later sync reports the new state. Buttons have no
  state entity and reflect no state.
- Latency is bounded by the sync interval plus callback/queue time:
  typically about 2 s with defaults. In-game right-click changes reach HA in
  up to one sync interval; HA commands reach the game in up to one sync
  interval plus command apply.

### Availability and lifecycle

- On MQTT connect, the service waits for subscription setup, then flushes any
  pending retained-topic clears, marks every non-blocked world offline in
  memory and resets its in-memory online flag. It publishes `offline` to every
  registered world's availability topic (to clear stale retained `online` from
  a previous run), republishes stored discovery payloads for every non-blocked
  world and the latest known state if present, and then publishes
  `<base>/status` `online`. A broker that lost retained messages converges
  from SQLite without waiting for stopped worlds to start.
- After reconnect, each world comes online when its mod next syncs and
  transitions offline to online. An already-syncing world recovers within one
  sync interval.
- A valid sync marks the world online in memory and publishes availability
  `online` only on the transition from offline. World state topic is
  published every sync because time of day changes continuously. Control
  state topics are published on control add/kind change and whenever the
  reported control state changes.
- A watchdog task runs at least once per second and marks a world offline when
  `now - last_seen > WORLD_TIMEOUT_SECONDS`. Going offline publishes
  availability `offline` and drops pending commands for that world; retained
  state remains but entities become unavailable.
- On graceful shutdown, publish world availability `offline` for online
  worlds and bridge status `offline` (also configured as MQTT LWT for abrupt
  death). Pending commands are discarded.
- On startup, all registered worlds start offline and no state or discovery is
  assumed published until MQTT connect handling runs.
- World deletion blocks the world and clears all retained topics recorded for
  it. Control removal clears only that control's discovery and state topics.

### Service internals

The service uses FastAPI, Pydantic, paho-mqtt, and SQLite like timeboxd, but
is a separate project and codebase. MQTT callbacks run in the paho network
thread; state changes and command handling must be marshalled to the asyncio
thread in a thread-safe way. The implementation should keep MQTT, registry,
discovery building, and HTTP routes in separate modules so discovery payloads
can be unit-tested without a broker.

## Failure behavior

| Failure | Observed behavior |
|---|---|
| Bridge unreachable from mod | Mod backs off and retries; gameplay and blocks work locally; HA entities go unavailable after timeout |
| Mod/game stops cleanly or crashes | No sync; watchdog publishes world unavailable; state retained |
| Service crashes | MQTT LWT marks bridge `offline`, making all entities unavailable; on restart worlds reset offline then come online as they sync |
| Broker restarts and loses retained data | On reconnect service republishes discovery, state, and availability for known worlds; control state returns on next sync or when it changes |
| Home Assistant restarts | Retained discovery and state restore entities; availability shows current bridge/world status |
| Command sent while world offline | Dropped and logged; no delayed action when world returns |
| World restarts inside availability timeout | New `session_id` drops pending commands from old run; no stale action fires |
| Command sent for block in unloaded chunk | Mod cannot apply, does not ack; command expires, state unchanged |
| Command response lost after mod applied it | Retry deduplicated by applied-ID set; idempotent set/action required |
| Block dug while command pending | Sync omits control; service clears discovery/state and drops pending commands for it |
| World deleted from service | All retained discovery/state/availability cleared; HA removes discovered entities; world is blocked |

## Security and trust

- The mod token is stored in each game install's config. Anyone with those
  files can post world state and claim any UUID; the bridge is intended for a
  trusted home LAN and private server, not hostile players.
- The admin token is separate and never sent to the mod.
- Broker credentials live only in the service environment and are never
  exposed to game clients or Home Assistant.
- Public deployments terminate TLS at a reverse proxy in front of the bridge;
  the mod URL should use HTTPS. Example compose and README cover the reverse
  proxy setup without assuming a specific one.
- The bridge validates all payloads and caps list sizes and lengths. It never
  logs tokens or broker passwords.
- MQTT payloads contain player names, health, block labels, and block
  coordinates. Protect the broker and use broker authentication and TLS where
  the network is not fully trusted.
- Commands can toggle lamps, blinds, levers, and buttons only on bridge-owned
  blocks. They cannot modify arbitrary world nodes.

## Deployment and packaging

Repository layout:

```text
mod/luantibridge/      Luanti mod (Lua) and textures/
src/luanti_bridge/     FastAPI service, MQTT, registry, discovery, admin static page
tests/                 Python API/MQTT/watchdog/discovery tests
tests/mod/             Lua stub-core tests for mod logic
scripts/install_mod.sh Mod installer into a Luanti game directory
Dockerfile
docker-compose.yml     Service plus volume; example configuration
.env.example
README.md
docs/superpowers/specs/ this design and later implementation plan
```

- Service image exposes the HTTP port and uses a mounted `/data` volume for
  SQLite. Example compose uses an env file and runs one replica (in-memory
  state and watchdog are single-process).
- Mod release zip and script installation match the convenience of the
  timeboxd mod install: copy into a game directory, set `secure.http_mods`,
  URL, token, and interval in `minetest.conf`, then load a world.
- README includes: creating the HA MQTT user/broker config, example compose
  with a broker or pointing at an existing broker, mod install, singleplayer
  verified setup, finding entities in HA, placing and using bridge blocks,
  Mesecons note, virtual switch example, and backup of SQLite registry.
- No CI/release publishing is required by this design; tests, Dockerfile, and
  compose example must work locally. A release workflow can follow the
  timeboxd pattern later.

## Testing and acceptance

Automated:

- Mod Lua tests: UUID creation/persistence, reset command privilege and old
  UUID left untouched, session ID regenerated per load, sync payload shape
  including every control kind, block placement/dig registry, coordinate IDs
  including negatives, label generation, state swaps and persistence,
  unloaded-chunk command failure, button pulse timer, Mesecons hook
  registration/actions with stubbed mesecons, control limit refusal, virtual
  switch registration validation and unregister, callback isolation, getter
  error/non-boolean fallback and setter false/error failure contract, backoff
  and no overlapping requests with stub HTTP, acks and duplicate command
  suppression, blocked 410 behavior.
- Service tests: bearer auth, payload validation limits and kinds, session ID
  change dropping pending commands, world upsert and display rename, fixed
  discovery payloads and unique IDs, control discovery for each kind (switch,
  light, cover, button), control add/remove/kind change/label change cleanup
  and republish, no button state topic, command payload validation per kind,
  queue ack/expiry/offline/drop on watchdog offline/invalid/retained handling,
  combined availability topics, watchdog timeout, startup reset/offline
  sequence, reconnect resetting online flags and republishing stored
  discovery payloads, blocking a still-syncing world returns 410 and
  unblocking recreates it, admin delete clearing every retained discovery and
  state topic, registry persistence across restart.
- Discovery tests assert exact topics, retained flags, templates, payloads,
  and availability fields against fixed sample state.

Manual acceptance with a real Luanti world and Home Assistant:

1. Start broker, bridge, and a singleplayer world with the mod; one device
   appears with time, players, playing, and health entities updating.
2. Place one of each bridge block; each appears in HA as switch, light,
   cover, and button with labels and device grouping. Right-click each block
   in game; HA state updates within one sync interval.
3. Toggle the lever and lamp from HA; block state swaps in game, lamp lights
   up/down, and state confirms on the next sync. Open/close blinds from HA;
   block appearance/propagation changes. Press button from HA; in-game button
   pulses for one second.
4. With Mesecons installed, wire a lever or button to a lamp or existing
   circuit; in-game and HA changes drive the circuit, and Mesecons changes to
   lamps/blinds report back to HA.
5. Dig a bridge block; its HA entity disappears and no retained config/state
   topics remain.
6. Register a virtual switch with Lua API; it appears as a switch, toggles
   from HA and game callback, and its label change updates the HA name.
7. Stop the world; all entities become unavailable after the timeout.
8. Restart the world; entities and control states become available and update.
9. Stop the bridge; entities become unavailable via bridge LWT. Restart it;
   entities recover.
10. Rename the world in admin; HA device name updates without duplicate
    entities.
11. Block the world in admin while it is running; all entities disappear from
    HA and no retained topics remain. The world keeps syncing without
    recreating entities and logs that it is blocked. Unblock it; entities
    reappear on the next sync.
12. Restart Home Assistant; entities and last state restore from retained
    messages.
13. Restart the broker while the bridge stays down, then start the bridge
    with a previous world stopped; stored discovery is republished and that
    world's entities exist and are unavailable until the world starts.

## Deferred and future work

- Adapters or binding for existing game blocks (Mesecons levers, doors,
  VoxeLibre/MineClone redstone).
- Crafting recipes for bridge blocks.
- Lamp brightness/color and blinds position.
- Per-player entities, generic custom sensors from Lua.
- Per-world tokens and throughput/rate limits beyond validation sizes.
- Web UI for broker settings, or a Home Assistant add-on wrapper.
- Publishing the mod to ContentDB and container images to a registry.

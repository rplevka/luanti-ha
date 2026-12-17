#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
    echo "usage: $0 <luanti-game-directory>" >&2
    exit 2
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo_dir="$(cd "$script_dir/.." && pwd)"
game_dir="$1"

if [ ! -d "$game_dir" ]; then
    echo "error: game directory does not exist: $game_dir" >&2
    exit 2
fi

source_mod="$repo_dir/mod/mqttbridge"
if [ ! -d "$source_mod" ]; then
    echo "error: mod source not found: $source_mod" >&2
    exit 1
fi

target="$game_dir/mods/mqttbridge"
mkdir -p "$game_dir/mods"
rm -rf "$target"
cp -R "$source_mod" "$target"

echo "Installed mqttbridge into $target"
echo
echo "Add these lines to minetest.conf:"
echo
cat <<'EOF'
secure.http_mods = mqttbridge
mqttbridge.url = https://bridge.example.lan
mqttbridge.token = <BRIDGE_TOKEN>
mqttbridge.interval = 2
EOF
echo
echo "If other HTTP mods are in use, include all of them in secure.http_mods, for example:"
echo "secure.http_mods = mqttbridge, other_http_mod"
echo
echo "Enable the mod for each existing world in world.mt, or through the world configuration screen:"
echo
echo "load_mod_mqttbridge = true"
echo
echo "Set mqttbridge.url to the bridge URL reachable from the Luanti server and"
echo "replace <BRIDGE_TOKEN> with the value of BRIDGE_TOKEN from the bridge's .env."

import subprocess


def test_install_script_copies_mod_and_prints_config(tmp_path):
    game = tmp_path / "game"; game.mkdir()
    result = subprocess.run(["bash", "scripts/install_mod.sh", str(game)], check=True, capture_output=True, text=True)
    target = game / "mods" / "luantibridge"
    assert (target / "mod.conf").exists()
    assert (target / "init.lua").exists()
    assert (target / "blocks.lua").exists()
    assert (target / "textures" / "lamp_on.png").exists()
    assert "secure.http_mods" in result.stdout
    assert "luantibridge.url" in result.stdout
    assert "luantibridge.token" in result.stdout
    assert "load_mod_luantibridge = true" in result.stdout


def test_install_script_requires_argument():
    result = subprocess.run(["bash", "scripts/install_mod.sh"], capture_output=True, text=True)
    assert result.returncode == 2
    assert "usage" in result.stderr.lower()

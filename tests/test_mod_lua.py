import os
from pathlib import Path
import lupa

ROOT = Path(__file__).resolve().parents[1]
LUA_TESTS = ["test_store.lua", "test_api.lua", "test_controls.lua", "test_sync.lua", "test_init.lua", "test_blocks.lua", "test_mesecons.lua"]  # extend in later tasks


def _run(script):
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    previous = os.getcwd()
    os.chdir(ROOT)
    try:
        lua.execute('package.path = "' + str(ROOT / "?.lua") + ';" .. package.path')
        lua.execute(f'dofile("{ROOT / script}")')
    finally:
        os.chdir(previous)


def test_lua_tests():
    for name in LUA_TESTS:
        _run(f"tests/mod/{name}")


def test_mod_lua_sources_compile():
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    for path in sorted((ROOT / "mod/luantibridge").glob("*.lua")):
        lua.execute(f'assert(loadfile("{path}"))')

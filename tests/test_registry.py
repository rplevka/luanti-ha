import pytest
from luanti_bridge.db import Database
from luanti_bridge import registry as r


@pytest.fixture
def db():
    d = Database(":memory:")
    d.initialize()
    yield d
    d.close()


def test_world_upsert_preserves_first_seen_and_display_name(db):
    with db.transaction() as conn:
        w = r.upsert_world(conn, "w1", "World One", "0.1.0", 100)
        r.rename_world(conn, "w1", "My World")
        w2 = r.upsert_world(conn, "w1", "Renamed Folder", "0.2.0", 200)
    assert (w.first_seen, w.last_seen) == (100, 100)
    assert (w2.name, w2.display_name, w2.mod_version, w2.last_seen) == (
        "Renamed Folder", "My World", "0.2.0", 200
    )
    assert w2.first_seen == 100 and w2.blocked is False


def test_block_contents_and_pending_clears(db):
    with db.transaction() as conn:
        r.upsert_world(conn, "w1", "W", "1", 10)
        r.upsert_control(conn, "w1", "b_1_2_3", "lamp", "Lamp", "state/t")
        r.set_discovery(conn, "w1", "disc/t", '{"a":1}')
        r.set_discovery(conn, "w1", "disc/t", '{"a":2}')
        assert r.list_discovery(conn, "w1") == {"disc/t": '{"a":2}'}
        r.delete_discovery(conn, "w1", "disc/t")
        assert r.list_discovery(conn, "w1") == {}
        r.add_pending_clear(conn, "x"); r.add_pending_clear(conn, "y"); r.add_pending_clear(conn, "x")
        assert r.list_pending_clears(conn) == ["x", "y"]
        r.remove_pending_clear(conn, "x")
        assert r.list_pending_clears(conn) == ["y"]
        assert r.set_blocked(conn, "w1", True) is True
        assert r.get_world(conn, "w1").blocked is True
        r.clear_world_contents(conn, "w1")
        assert r.list_controls(conn, "w1") == []
        assert r.get_world(conn, "w1") is not None


def test_missing_world_operations(db):
    with db.transaction() as conn:
        assert r.get_world(conn, "nope") is None
        assert r.rename_world(conn, "nope", "X") is None
        assert r.set_blocked(conn, "nope", True) is False
        assert r.list_worlds(conn) == []

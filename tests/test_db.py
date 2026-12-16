from luanti_bridge.db import Database


def test_initialize_is_idempotent_and_cascades():
    db = Database(":memory:")
    db.initialize()
    db.initialize()
    with db.transaction() as conn:
        conn.execute("INSERT INTO worlds VALUES ('w1','World',NULL,'0.1.0',0,1,1)")
        conn.execute("INSERT INTO controls VALUES ('w1','b_1_2_3','lever','Lever','st')")
        conn.execute("INSERT INTO discovery_topics VALUES ('w1','t/x','{}')")
        conn.execute("DELETE FROM worlds WHERE uuid='w1'")
        assert conn.execute("SELECT COUNT(*) FROM controls").fetchone()[0] == 0
        assert conn.execute("SELECT COUNT(*) FROM discovery_topics").fetchone()[0] == 0
    db.close()

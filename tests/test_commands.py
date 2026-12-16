import pytest
from luanti_bridge.commands import ACTIONS_BY_KIND, CommandQueue, parse_control_payload


def test_payload_mapping():
    assert parse_control_payload("lever", "ON") == "on"
    assert parse_control_payload("lamp", "OFF") == "off"
    assert parse_control_payload("blinds", "OPEN") == "open"
    assert parse_control_payload("blinds", "CLOSE") == "close"
    assert parse_control_payload("button", "PRESS") == "press"
    assert parse_control_payload("lever", "PRESS") is None
    assert parse_control_payload("unknown", "ON") is None
    assert set(ACTIONS_BY_KIND["blinds"].values()) == {"open", "close"}


def test_ack_expiry_drop_and_ttl_boundary():
    q = CommandQueue()
    c1 = q.enqueue("w1", "b_1_2_3", "on", now=100, ttl=10)
    c2 = q.enqueue("w1", "s_porch", "off", now=100, ttl=10)
    assert q.pending("w1", now=109) == [c1, c2]
    assert q.pending("w1", now=110) == []
    c3 = q.enqueue("w1", "s_porch", "off", now=200, ttl=10)
    q.ack("w1", [c3.id])
    assert q.pending("w1", now=201) == []
    c4 = q.enqueue("w1", "s_porch", "off", now=300, ttl=10)
    q.drop_control("w1", "s_porch")
    assert q.pending("w1", now=301) == []
    c5 = q.enqueue("w2", "s_a", "on", now=400, ttl=10)
    q.drop_world("w1")
    assert q.pending("w2", now=401) == [c5]
    assert c4.id != c5.id

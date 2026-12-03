import json

import pytest
from fastapi.testclient import TestClient

from app import main


class FakeProducer:
    def __init__(self):
        self.sent = []
        self.flushed = False

    def produce(self, topic, value, key, on_delivery=None):
        self.sent.append((topic, key, json.loads(value)))

    def poll(self, timeout):
        return 0

    def flush(self, timeout):
        self.flushed = True
        return 0


def point(vid="TRK-001", ts=1000.0):
    return {"vehicle_id": vid, "ts": ts, "lat": 13.7, "lon": 100.5, "speed_kmh": 40.0,
            "heading_deg": 90, "ignition": True}


@pytest.fixture
def client_and_producer():
    fake = FakeProducer()
    main.app.state.producer_factory = lambda: fake
    with TestClient(main.app) as c:
        yield c, fake
    assert fake.flushed, "producer must be flushed on shutdown"


def test_accepts_batch_and_stamps_recv_ts(client_and_producer):
    c, fake = client_and_producer
    r = c.post("/v1/positions", json=[point("TRK-001"), point("TRK-002")])
    assert r.status_code == 202
    assert [k for _, k, _ in fake.sent] == [b"TRK-001", b"TRK-002"]
    topic, _, body = fake.sent[0]
    assert topic == "gps.raw"
    assert body["recv_ts"] >= body["ts"]


def test_client_cannot_set_recv_ts(client_and_producer):
    c, fake = client_and_producer
    p = point()
    p["recv_ts"] = 1.0
    assert c.post("/v1/positions", json=[p]).status_code == 202
    assert fake.sent[0][2]["recv_ts"] != 1.0


def test_rejects_invalid_id_with_422_and_counts(client_and_producer):
    c, fake = client_and_producer
    before = main.INGEST_REJECTED._value.get()
    r = c.post("/v1/positions", json=[point("truck-1")])
    assert r.status_code == 422
    assert main.INGEST_REJECTED._value.get() == before + 1
    assert fake.sent == []


def test_rejects_oversized_batch(client_and_producer):
    c, _ = client_and_producer
    assert c.post("/v1/positions", json=[point()] * 501).status_code == 422

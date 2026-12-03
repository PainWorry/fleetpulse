import fakeredis
from prometheus_client import CollectorRegistry, generate_latest

from app.main import LastSeenCollector, read_vehicles


def seed(r, vid, ts):
    r.hset(f"vehicle:{vid}:last_pos", mapping={"ts": ts, "lat": 13.7, "lon": 100.5,
                                               "speed_kmh": 40, "heading_deg": 90})
    r.sadd("fleet:vehicles", vid)


def test_collector_one_series_per_vehicle_with_stored_ts():
    r = fakeredis.FakeRedis()
    seed(r, "TRK-001", 1000.5)
    seed(r, "TRK-002", 2000.0)
    reg = CollectorRegistry()
    reg.register(LastSeenCollector(r))
    text = generate_latest(reg).decode()
    assert 'fleet_vehicle_last_seen_timestamp_seconds{vehicle_id="TRK-001"} 1000.5' in text
    assert 'fleet_vehicle_last_seen_timestamp_seconds{vehicle_id="TRK-002"} 2000.0' in text


def test_collector_survives_valkey_outage():
    class Broken:
        def smembers(self, key):
            raise ConnectionError("down")

    reg = CollectorRegistry()
    reg.register(LastSeenCollector(Broken()))
    assert "fleet_vehicle_last_seen" not in generate_latest(reg).decode()


def test_api_marks_stale_and_metrics_exposed(monkeypatch):
    from fastapi.testclient import TestClient

    from app import main

    r = fakeredis.FakeRedis()
    seed(r, "TRK-001", 1.0)  # ancient -> stale
    monkeypatch.setattr(main, "make_valkey", lambda: r)
    with TestClient(main.app) as c:
        body = c.get("/v1/vehicles").json()
        assert body["vehicles"][0]["stale"] is True
        assert 'vehicle_id="TRK-001"' in c.get("/metrics").text
        assert c.get("/").status_code == 200


def test_register_does_not_touch_valkey():
    class Counting:
        calls = 0

        def smembers(self, key):
            Counting.calls += 1
            return set()

    reg = CollectorRegistry(auto_describe=True)
    reg.register(LastSeenCollector(Counting()))
    assert Counting.calls == 0


def test_read_vehicles_skips_missing_hash():
    r = fakeredis.FakeRedis()
    seed(r, "TRK-001", 10.0)
    r.sadd("fleet:vehicles", "TRK-099")
    assert [v["vehicle_id"] for v in read_vehicles(r)] == ["TRK-001"]

import re

from fastapi.testclient import TestClient

from app import main
from app.main import Fleet


def test_fleet_ids_and_positions():
    f = Fleet(50, 13.75, 100.5, seed=1)
    batch = f.tick(1.0, 1000.0)
    assert len(batch) == 50
    assert all(re.fullmatch(r"TRK-\d{3}", p["vehicle_id"]) for p in batch)
    assert {p["ts"] for p in batch} == {1000.0}


def test_silence_and_restore():
    f = Fleet(10, 13.75, 100.5, seed=1)
    chosen = f.silence(3)
    assert len(chosen) == 3
    ids = {p["vehicle_id"] for p in f.tick(1.0, 1.0)}
    assert ids.isdisjoint(chosen) and len(ids) == 7
    assert f.restore() == chosen
    assert len(f.tick(1.0, 2.0)) == 10


def test_admin_api(monkeypatch):
    monkeypatch.setattr(main, "fleet", Fleet(10, 13.75, 100.5, seed=2))

    async def no_loop(_client):
        return None

    monkeypatch.setattr(main, "send_loop", no_loop)
    with TestClient(main.app) as c:
        r = c.post("/admin/silence", json={"count": 5})
        assert r.status_code == 200 and len(r.json()["silenced"]) == 5
        assert len(c.post("/admin/restore").json()["restored"]) == 5
        assert c.get("/healthz").status_code == 200
        assert "fleet_app_info" in c.get("/metrics").text

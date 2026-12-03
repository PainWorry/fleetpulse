import json
import time

import fakeredis
from fastapi.testclient import TestClient

from app import main
from app.main import PositionWriter, Worker, consumer_config


def msg(vid="TRK-001", ts=100.0, recv_ts=100.1, lat=13.7):
    return {"vehicle_id": vid, "ts": ts, "recv_ts": recv_ts, "lat": lat, "lon": 100.5,
            "speed_kmh": 40.0, "heading_deg": 90, "ignition": True}


class FakeMessage:
    def __init__(self, body):
        self._v = json.dumps(body).encode()

    def value(self):
        return self._v

    def error(self):
        return None


class FakePartition:
    def __init__(self, n):
        self.partition = n


class FakeConsumer:
    def __init__(self, messages):
        self.messages = list(messages)
        self.stored = []
        self.closed_on_thread = None
        self.poll_thread = None

    def subscribe(self, topics, on_assign=None):
        on_assign(self, [FakePartition(0), FakePartition(1)])

    def poll(self, timeout):
        import threading

        self.poll_thread = threading.current_thread()
        if self.messages:
            return FakeMessage(self.messages.pop(0))
        time.sleep(0.01)
        return None

    def store_offsets(self, message):
        self.stored.append(message)

    def close(self):
        import threading

        self.closed_on_thread = threading.current_thread()


def test_ts_guard_rejects_older_positions():
    r = fakeredis.FakeRedis()
    w = PositionWriter(r)
    assert w.write(msg(ts=200.0, lat=1.0)) is True
    assert w.write(msg(ts=100.0, lat=2.0)) is False  # older: ignored
    assert w.write(msg(ts=200.0, lat=3.0)) is False  # duplicate: ignored (idempotent)
    assert float(r.hget("vehicle:TRK-001:last_pos", "lat")) == 1.0
    assert r.smembers("fleet:vehicles") == {b"TRK-001"}


def test_consumer_config_contract():
    c = consumer_config()
    assert c["partition.assignment.strategy"] == "cooperative-sticky"
    assert c["enable.auto.offset.store"] is False
    assert c["allow.auto.create.topics"] is False
    assert c["session.timeout.ms"] == 10000


def test_offsets_stored_after_write_and_close_on_poll_thread():
    fake = FakeConsumer([msg("TRK-001", 1.0), msg("TRK-002", 2.0)])
    w = Worker(lambda: fake, PositionWriter(fakeredis.FakeRedis()), clock=lambda: 5.0)
    w.start()
    deadline = time.time() + 2
    while len(fake.stored) < 2 and time.time() < deadline:
        time.sleep(0.01)
    assert len(fake.stored) == 2
    assert w.assigned_once.is_set()
    w.shutdown(timeout=2)
    assert w.closed.is_set()
    assert fake.closed_on_thread is fake.poll_thread  # close() never called from another thread


def test_bad_message_counted_and_skipped():
    fake = FakeConsumer([{"vehicle_id": "TRK-001"}])  # missing fields
    before = main.ERRORS._value.get()
    w = Worker(lambda: fake, PositionWriter(fakeredis.FakeRedis()))
    w.start()
    deadline = time.time() + 2
    while not fake.stored and time.time() < deadline:
        time.sleep(0.01)
    w.shutdown(timeout=2)
    assert main.ERRORS._value.get() == before + 1
    assert len(fake.stored) == 1


def test_readyz_waits_for_assignment():
    class NoAssign(FakeConsumer):
        def subscribe(self, topics, on_assign=None):
            pass

    fake = NoAssign([])
    main.app.state.worker_factory = lambda: Worker(lambda: fake, PositionWriter(fakeredis.FakeRedis()))
    with TestClient(main.app) as c:
        assert c.get("/readyz").status_code == 503
        c.app.state.worker.assigned_once.set()
        assert c.get("/readyz").status_code == 200
        assert c.get("/healthz").status_code == 200
    assert fake.closed_on_thread is not None, "shutdown path must call consumer.close()"

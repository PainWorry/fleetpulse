"""FleetPulse processor: consumes gps.raw, writes last-known position to Valkey.

Contract: docs/BUILD_PLAN.md §4.4-§4.5.
- At-least-once: the offset is stored only AFTER the Valkey write (enable.auto.offset.store=false).
- Order-safe and idempotent: the Lua script writes only if ts is newer than the stored ts.
- Graceful shutdown: lifespan sets a stop event; the poll thread itself calls consumer.close()
  (sends LeaveGroup), so a rollout never waits for a session timeout.
- /readyz is 200 only after the consumer has been assigned partitions at least once,
  so canary analysis never measures a pod that isn't consuming yet.
- PROCESS_DELAY_MS is the fault-injection knob used by the demo's bad release.
"""

from __future__ import annotations

import json
import logging
import os
import threading
import time
from collections.abc import Callable
from contextlib import asynccontextmanager

from fastapi import FastAPI, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

log = logging.getLogger("processor")

APP_VERSION = os.getenv("APP_VERSION", "dev")
KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "redpanda.fleet.svc:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "gps.raw")
KAFKA_GROUP = os.getenv("KAFKA_GROUP", "fleet-processor")
VALKEY_URL = os.getenv("VALKEY_URL", "redis://valkey.fleet.svc:6379/0")
PROCESS_DELAY_MS = int(os.getenv("PROCESS_DELAY_MS", "0"))

BUCKETS = (0.1, 0.25, 0.5, 1, 2, 5, 10, 30, 60)
PROCESSED = Counter("fleet_points_processed_total", "GPS points written to Valkey")
ERRORS = Counter("fleet_processing_errors_total", "GPS points that failed processing")
E2E = Histogram("fleet_e2e_latency_seconds", "now - recv_ts after the Valkey write", buckets=BUCKETS)
DEVICE_AGE = Histogram("fleet_device_age_seconds", "now - device ts (informational)", buckets=BUCKETS)
APP_INFO = Gauge("fleet_app_info", "Build info (always 1)", ["version"])
APP_INFO.labels(version=APP_VERSION).set(1)

# KEYS[1] = vehicle:{id}:last_pos, KEYS[2] = fleet:vehicles
# ARGV = vehicle_id, ts, lat, lon, speed_kmh, heading_deg
WRITE_LUA = """
local stored = redis.call('HGET', KEYS[1], 'ts')
if stored and tonumber(stored) >= tonumber(ARGV[2]) then
  return 0
end
redis.call('HSET', KEYS[1], 'ts', ARGV[2], 'lat', ARGV[3], 'lon', ARGV[4],
           'speed_kmh', ARGV[5], 'heading_deg', ARGV[6])
redis.call('SADD', KEYS[2], ARGV[1])
return 1
"""


def consumer_config() -> dict:
    return {
        "bootstrap.servers": KAFKA_BOOTSTRAP,
        "group.id": KAFKA_GROUP,
        "partition.assignment.strategy": "cooperative-sticky",
        "session.timeout.ms": 10000,
        "heartbeat.interval.ms": 3000,
        "auto.offset.reset": "latest",
        "allow.auto.create.topics": False,
        "enable.auto.commit": True,
        "enable.auto.offset.store": False,
    }


class PositionWriter:
    def __init__(self, valkey) -> None:
        self._script = valkey.register_script(WRITE_LUA)

    def write(self, msg: dict) -> bool:
        vid = msg["vehicle_id"]
        return bool(
            self._script(
                keys=[f"vehicle:{vid}:last_pos", "fleet:vehicles"],
                args=[vid, msg["ts"], msg["lat"], msg["lon"], msg["speed_kmh"], msg["heading_deg"]],
            )
        )


class Worker:
    """Owns the consumer. Every consumer call, including close(), happens on the poll thread."""

    def __init__(self, consumer_factory: Callable, writer: PositionWriter,
                 delay_ms: int = 0, clock: Callable[[], float] = time.time) -> None:
        self._consumer_factory = consumer_factory
        self._writer = writer
        self._delay = delay_ms / 1000.0
        self._clock = clock
        self.stop = threading.Event()
        self.assigned_once = threading.Event()
        self.closed = threading.Event()
        self._thread = threading.Thread(target=self._run, name="poll", daemon=True)

    def start(self) -> None:
        self._thread.start()

    def shutdown(self, timeout: float = 20.0) -> None:
        self.stop.set()
        self._thread.join(timeout)

    def _on_assign(self, consumer, partitions) -> None:
        if partitions:
            self.assigned_once.set()
        log.info("assigned %s", [p.partition for p in partitions])

    def handle(self, raw: bytes) -> None:
        msg = json.loads(raw)
        if self._delay:
            time.sleep(self._delay)
        self._writer.write(msg)
        now = self._clock()
        E2E.observe(max(0.0, now - float(msg["recv_ts"])))
        DEVICE_AGE.observe(max(0.0, now - float(msg["ts"])))
        PROCESSED.inc()

    def _run(self) -> None:
        consumer = self._consumer_factory()
        try:
            consumer.subscribe([KAFKA_TOPIC], on_assign=self._on_assign)
            while not self.stop.is_set():
                m = consumer.poll(0.5)
                if m is None:
                    continue
                if m.error():
                    log.warning("consumer error: %s", m.error())
                    continue
                try:
                    self.handle(m.value())
                except Exception:
                    ERRORS.inc()
                    log.exception("processing failed")
                # Store the offset only after the write (at-least-once). Failed messages
                # are also stored so a poison message can't block the partition.
                consumer.store_offsets(message=m)
        finally:
            consumer.close()  # LeaveGroup -> fast cooperative rebalance
            self.closed.set()


def make_consumer():
    from confluent_kafka import Consumer

    return Consumer(consumer_config())


def make_worker() -> Worker:
    import redis

    return Worker(make_consumer, PositionWriter(redis.Redis.from_url(VALKEY_URL)), PROCESS_DELAY_MS)


@asynccontextmanager
async def lifespan(app: FastAPI):
    worker = app.state.worker_factory()
    app.state.worker = worker
    worker.start()
    yield
    worker.shutdown()


app = FastAPI(title="fleetpulse-processor", lifespan=lifespan)
app.state.worker_factory = make_worker


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok", "version": APP_VERSION}


@app.get("/readyz")
def readyz() -> Response:
    if app.state.worker.assigned_once.is_set():
        return Response('{"ready":true}', media_type="application/json")
    return Response('{"ready":false}', status_code=503, media_type="application/json")


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

"""FleetPulse fleet-map: live Leaflet map + the per-vehicle "last seen" gauge.

Contract: docs/BUILD_PLAN.md §4.2 and §4.5.
fleet_vehicle_last_seen_timestamp_seconds is emitted HERE, read from Valkey on every scrape.
Valkey is the source of truth and this Deployment is never part of a canary, so the series
for a silent truck survives processor rollouts and restarts (review finding B1).
"""

from __future__ import annotations

import logging
import os
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Response
from fastapi.responses import FileResponse
from prometheus_client import CONTENT_TYPE_LATEST, REGISTRY, Gauge, generate_latest
from prometheus_client.core import GaugeMetricFamily
from prometheus_client.registry import Collector

log = logging.getLogger("fleet-map")

APP_VERSION = os.getenv("APP_VERSION", "dev")
VALKEY_URL = os.getenv("VALKEY_URL", "redis://valkey.fleet.svc:6379/0")
STALE_AFTER_SECONDS = float(os.getenv("STALE_AFTER_SECONDS", "10"))
STATIC = Path(__file__).parent / "static"

APP_INFO = Gauge("fleet_app_info", "Build info (always 1)", ["version"])
APP_INFO.labels(version=APP_VERSION).set(1)


def read_vehicles(valkey) -> list[dict]:
    """SMEMBERS fleet:vehicles + one pipelined HGETALL per vehicle."""
    ids = sorted(v.decode() if isinstance(v, bytes) else v for v in valkey.smembers("fleet:vehicles"))
    pipe = valkey.pipeline(transaction=False)
    for vid in ids:
        pipe.hgetall(f"vehicle:{vid}:last_pos")
    out = []
    for vid, h in zip(ids, pipe.execute(), strict=True):
        if not h:
            continue
        h = {(k.decode() if isinstance(k, bytes) else k): float(v) for k, v in h.items()}
        out.append({"vehicle_id": vid, **h})
    return out


class LastSeenCollector(Collector):
    NAME = "fleet_vehicle_last_seen_timestamp_seconds"
    HELP = "Device ts of the newest stored position per vehicle (from Valkey)"

    def __init__(self, valkey) -> None:
        self._valkey = valkey

    def describe(self):
        # Without describe(), REGISTRY.register() calls collect() and hits Valkey at startup.
        return [GaugeMetricFamily(self.NAME, self.HELP, labels=["vehicle_id"])]

    def collect(self):
        g = GaugeMetricFamily(self.NAME, self.HELP, labels=["vehicle_id"])
        try:
            for v in read_vehicles(self._valkey):
                g.add_metric([v["vehicle_id"]], v["ts"])
        except Exception as exc:
            log.warning("valkey read failed during scrape: %s", exc)
            return
        yield g


def make_valkey():
    import redis

    return redis.Redis.from_url(VALKEY_URL, socket_timeout=2)


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.valkey = make_valkey()
    collector = LastSeenCollector(app.state.valkey)
    REGISTRY.register(collector)
    yield
    REGISTRY.unregister(collector)


app = FastAPI(title="fleetpulse-fleet-map", lifespan=lifespan)


def valkey():
    return app.state.valkey


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok", "version": APP_VERSION}


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/v1/vehicles")
def vehicles() -> dict:
    now = time.time()
    vs = read_vehicles(valkey())
    for v in vs:
        v["stale"] = now - v["ts"] > STALE_AFTER_SECONDS
    return {"now": now, "stale_after_seconds": STALE_AFTER_SECONDS, "version": APP_VERSION, "vehicles": vs}


@app.get("/")
def index() -> FileResponse:
    return FileResponse(STATIC / "index.html")

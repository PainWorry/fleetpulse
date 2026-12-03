"""FleetPulse simulator: N trucks random-walking around a centre point.

Contract: docs/BUILD_PLAN.md §4.2. POSTs a batch of positions to the receiver every INTERVAL_SECONDS.
Silenced trucks stop sending, which is how the demo makes "VehicleSilent" fire.
"""

from __future__ import annotations

import asyncio
import logging
import math
import os
import random
import time
from contextlib import asynccontextmanager
from dataclasses import dataclass, field

import httpx
from fastapi import FastAPI, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, generate_latest
from pydantic import BaseModel, Field

log = logging.getLogger("simulator")

APP_VERSION = os.getenv("APP_VERSION", "dev")
VEHICLE_COUNT = int(os.getenv("VEHICLE_COUNT", "50"))
INTERVAL_SECONDS = float(os.getenv("INTERVAL_SECONDS", "1"))
RECEIVER_URL = os.getenv("RECEIVER_URL", "http://receiver.fleet.svc:8080/v1/positions")
CENTER_LAT = float(os.getenv("CENTER_LAT", "13.7563"))
CENTER_LON = float(os.getenv("CENTER_LON", "100.5018"))

POINTS_SENT = Counter("fleet_points_sent_total", "GPS points sent to the receiver")
APP_INFO = Gauge("fleet_app_info", "Build info (always 1)", ["version"])
APP_INFO.labels(version=APP_VERSION).set(1)


@dataclass
class Truck:
    vehicle_id: str
    lat: float
    lon: float
    heading_deg: float = field(default_factory=lambda: random.uniform(0, 360))
    speed_kmh: float = field(default_factory=lambda: random.uniform(20, 70))

    def step(self, dt: float) -> None:
        self.heading_deg = (self.heading_deg + random.uniform(-15, 15)) % 360
        self.speed_kmh = min(90.0, max(0.0, self.speed_kmh + random.uniform(-5, 5)))
        dist_km = self.speed_kmh * dt / 3600.0
        rad = math.radians(self.heading_deg)
        self.lat += (dist_km / 111.0) * math.cos(rad)
        self.lon += (dist_km / (111.0 * math.cos(math.radians(self.lat)))) * math.sin(rad)

    def position(self, now: float) -> dict:
        return {
            "vehicle_id": self.vehicle_id,
            "ts": round(now, 3),
            "lat": round(self.lat, 6),
            "lon": round(self.lon, 6),
            "speed_kmh": round(self.speed_kmh, 1),
            "heading_deg": round(self.heading_deg),
            "ignition": self.speed_kmh > 0,
        }


class Fleet:
    def __init__(self, count: int, lat: float, lon: float, seed: int | None = None) -> None:
        rng = random.Random(seed)
        self.trucks = [
            Truck(f"TRK-{i:03d}", lat + rng.uniform(-0.05, 0.05), lon + rng.uniform(-0.05, 0.05))
            for i in range(1, count + 1)
        ]
        self.silenced: set[str] = set()

    def silence(self, count: int) -> list[str]:
        active = [t.vehicle_id for t in self.trucks if t.vehicle_id not in self.silenced]
        chosen = sorted(random.sample(active, min(count, len(active))))
        self.silenced.update(chosen)
        return chosen

    def restore(self) -> list[str]:
        restored = sorted(self.silenced)
        self.silenced.clear()
        return restored

    def tick(self, dt: float, now: float) -> list[dict]:
        batch = []
        for t in self.trucks:
            t.step(dt)
            if t.vehicle_id not in self.silenced:
                batch.append(t.position(now))
        return batch


fleet = Fleet(VEHICLE_COUNT, CENTER_LAT, CENTER_LON)


async def send_loop(client: httpx.AsyncClient) -> None:
    while True:
        started = time.monotonic()
        batch = fleet.tick(INTERVAL_SECONDS, time.time())
        if batch:
            try:
                r = await client.post(RECEIVER_URL, json=batch, timeout=5)
                if r.status_code == 202:
                    POINTS_SENT.inc(len(batch))
                else:
                    log.warning("receiver returned %s", r.status_code)
            except httpx.HTTPError as exc:
                log.warning("send failed: %s", exc)
        await asyncio.sleep(max(0.0, INTERVAL_SECONDS - (time.monotonic() - started)))


@asynccontextmanager
async def lifespan(_: FastAPI):
    client = httpx.AsyncClient()
    task = asyncio.create_task(send_loop(client))
    yield
    task.cancel()
    await client.aclose()


app = FastAPI(title="fleetpulse-simulator", lifespan=lifespan)


class SilenceRequest(BaseModel):
    count: int = Field(default=5, ge=1, le=500)


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok", "version": APP_VERSION}


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.post("/admin/silence")
def silence(req: SilenceRequest) -> dict:
    chosen = fleet.silence(req.count)
    log.info("silenced %s", chosen)
    return {"silenced": chosen, "total_silenced": len(fleet.silenced)}


@app.post("/admin/restore")
def restore() -> dict:
    return {"restored": fleet.restore()}

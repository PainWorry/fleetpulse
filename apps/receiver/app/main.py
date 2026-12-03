"""FleetPulse receiver: validates GPS batches, stamps recv_ts, produces to Kafka (Redpanda).

Contract: docs/BUILD_PLAN.md §4.2-§4.5. recv_ts is stamped here and drives the end-to-end SLO,
so device clock skew or store-and-forward backfill can't page anyone falsely.
"""

from __future__ import annotations

import json
import logging
import os
import time
from contextlib import asynccontextmanager
from typing import Annotated, Protocol

from fastapi import FastAPI, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, generate_latest
from pydantic import BaseModel, Field

log = logging.getLogger("receiver")

APP_VERSION = os.getenv("APP_VERSION", "dev")
KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "redpanda.fleet.svc:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "gps.raw")
MAX_BATCH = 500

POINTS_RECEIVED = Counter("fleet_points_received_total", "GPS points accepted by the receiver")
INGEST_REJECTED = Counter("fleet_ingest_rejected_total", "Requests rejected by validation")
APP_INFO = Gauge("fleet_app_info", "Build info (always 1)", ["version"])
APP_INFO.labels(version=APP_VERSION).set(1)


class Position(BaseModel):
    vehicle_id: Annotated[str, Field(pattern=r"^TRK-\d{3}$")]
    ts: Annotated[float, Field(gt=0)]
    lat: Annotated[float, Field(ge=-90, le=90)]
    lon: Annotated[float, Field(ge=-180, le=180)]
    speed_kmh: Annotated[float, Field(ge=0, le=300)]
    heading_deg: Annotated[float, Field(ge=0, lt=360)]
    ignition: bool


Batch = Annotated[list[Position], Field(min_length=1, max_length=MAX_BATCH)]


class Producer(Protocol):
    def produce(self, topic: str, value: bytes, key: bytes, on_delivery=None) -> None: ...
    def poll(self, timeout: float) -> int: ...
    def flush(self, timeout: float) -> int: ...


def make_producer() -> Producer:
    from confluent_kafka import Producer as KafkaProducer

    return KafkaProducer(
        {
            "bootstrap.servers": KAFKA_BOOTSTRAP,
            "allow.auto.create.topics": False,
            "acks": "all",
            "linger.ms": 20,
        }
    )


def _on_delivery(err, msg) -> None:
    if err is not None:
        log.warning("delivery failed: %s", err)


def to_message(p: Position, recv_ts: float) -> tuple[bytes, bytes]:
    body = p.model_dump()
    body["recv_ts"] = round(recv_ts, 3)
    return p.vehicle_id.encode(), json.dumps(body, separators=(",", ":")).encode()


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.producer = app.state.producer_factory()
    yield
    remaining = app.state.producer.flush(10)
    if remaining:
        log.warning("%d messages not delivered at shutdown", remaining)


app = FastAPI(title="fleetpulse-receiver", lifespan=lifespan)
app.state.producer_factory = make_producer


@app.exception_handler(RequestValidationError)
async def on_invalid(_: Request, exc: RequestValidationError) -> JSONResponse:
    INGEST_REJECTED.inc()
    return JSONResponse(status_code=422, content={"detail": exc.errors()[:10]})


@app.post("/v1/positions", status_code=202)
def ingest(batch: Batch, request: Request) -> dict:
    producer: Producer = request.app.state.producer
    recv_ts = time.time()
    for p in batch:
        key, value = to_message(p, recv_ts)
        producer.produce(KAFKA_TOPIC, value=value, key=key, on_delivery=_on_delivery)
    producer.poll(0)
    POINTS_RECEIVED.inc(len(batch))
    return {"accepted": len(batch)}


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok", "version": APP_VERSION}


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

"""Offline manifest contract checks (no cluster, no kustomize binary needed).

Run: python scripts/check_manifests.py
Checks: every YAML/JSON under gitops/ parses; the fleet base renders the processor env exactly as
kustomize would apply the JSON6902 release patch (each release var exactly once, none in the base);
the 4 apps carry the §4.1 labels and a named `http` port 8080; processor readiness is /readyz every 2 s;
PrometheusRule annotations contain no < > & (Telegram HTML, §4.7); every image is pinned (no `latest`).
Exits 1 on the first failed group, printing every problem in it.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
GITOPS = ROOT / "gitops"
BASE = GITOPS / "fleet" / "base"
APPS = {"simulator", "receiver", "processor", "fleet-map"}
RELEASE_VARS = {"APP_VERSION", "PROCESS_DELAY_MS"}

problems: list[str] = []


def load_all(path: Path) -> list[dict]:
    return [d for d in yaml.safe_load_all(path.read_text(encoding="utf-8")) if d]


def check_parse() -> None:
    for p in sorted([*GITOPS.rglob("*"), *(ROOT / ".github" / "workflows").glob("*.yml")]):
        if p.suffix in {".yaml", ".yml"}:
            try:
                load_all(p)
            except yaml.YAMLError as exc:
                problems.append(f"{p.relative_to(ROOT)}: YAML error {exc}")
            if p.read_bytes().startswith(b"\xef\xbb\xbf"):
                problems.append(f"{p.relative_to(ROOT)}: has a UTF-8 BOM")
        elif p.suffix == ".json":
            try:
                json.loads(p.read_text(encoding="utf-8"))
            except json.JSONDecodeError as exc:
                problems.append(f"{p.relative_to(ROOT)}: JSON error {exc}")


def base_docs() -> list[dict]:
    kust = yaml.safe_load((BASE / "kustomization.yaml").read_text(encoding="utf-8"))
    docs: list[dict] = []
    for r in kust["resources"]:
        docs += load_all(BASE / r)
    return docs


def apply_release_patch(rollout: dict) -> list[dict]:
    kust = yaml.safe_load((BASE / "kustomization.yaml").read_text(encoding="utf-8"))
    (patch_ref,) = [p for p in kust["patches"] if p["path"] == "processor-release-patch.yaml"]
    t = patch_ref["target"]
    want = ("argoproj.io", "v1alpha1", "Rollout", "processor")
    if (t.get("group"), t.get("version"), t.get("kind"), t.get("name")) != want:
        problems.append(f"release patch target is wrong: {t}")
    ops = yaml.safe_load((BASE / "processor-release-patch.yaml").read_text(encoding="utf-8"))
    env = list(rollout["spec"]["template"]["spec"]["containers"][0].get("env") or [])
    for op in ops:
        if op["op"] != "add" or op["path"] != "/spec/template/spec/containers/0/env/-":
            problems.append(f"unexpected release patch op: {op}")
        env.append(op["value"])
    return env


def check_fleet() -> None:
    docs = base_docs()
    workloads = {d["metadata"]["name"]: d for d in docs if d["kind"] in {"Deployment", "Rollout"}}
    if set(workloads) != APPS:
        problems.append(f"fleet workloads {sorted(workloads)} != {sorted(APPS)}")
    for name, w in workloads.items():
        tpl = w["spec"]["template"]
        labels = tpl["metadata"].get("labels", {})
        if labels.get("app.kubernetes.io/name") != name or labels.get("fleetpulse/scrape") != "true":
            problems.append(f"{name}: pod labels missing app.kubernetes.io/name / fleetpulse/scrape")
        c = tpl["spec"]["containers"][0]
        if {"name": "http", "containerPort": 8080} not in c.get("ports", []):
            problems.append(f"{name}: needs port named http 8080")
        if "resources" not in c or "limits" not in c["resources"]:
            problems.append(f"{name}: missing resources/limits")
        if c["image"] != f"fleetpulse/{name}":
            problems.append(f"{name}: image must be fleetpulse/{name} (set by kustomize images)")

    ro = workloads.get("processor")
    if ro is not None:
        if ro["kind"] != "Rollout":
            problems.append("processor must be a Rollout")
        base_env = {e["name"] for e in ro["spec"]["template"]["spec"]["containers"][0].get("env", [])}
        if base_env & RELEASE_VARS:
            problems.append(f"processor base env must not contain {sorted(base_env & RELEASE_VARS)}")
        env = apply_release_patch(ro)
        for v in RELEASE_VARS:
            n = sum(1 for e in env if e["name"] == v)
            if n != 1:
                problems.append(f"processor rendered env has {v} x{n}, want exactly 1")
        rp = ro["spec"]["template"]["spec"]["containers"][0]["readinessProbe"]
        if rp["httpGet"]["path"] != "/readyz" or rp.get("periodSeconds") != 2:
            problems.append("processor readiness must be /readyz with periodSeconds 2")
        if ro["spec"]["replicas"] != 4:
            problems.append("processor replicas must be 4 (25% = 1 pod = 3 of 12 partitions)")

    kust = yaml.safe_load((BASE / "kustomization.yaml").read_text(encoding="utf-8"))
    names = {i["name"] for i in kust["images"]}
    if names != {f"fleetpulse/{a}" for a in APPS}:
        problems.append(f"kustomization images {sorted(names)} do not cover the 4 apps")


def check_rules() -> None:
    for d in load_all(BASE / "prometheusrule.yaml"):
        for g in d["spec"]["groups"]:
            for r in g["rules"]:
                lab = r.get("labels", {})
                if lab.get("team") != "fleetpulse" or lab.get("namespace") != "fleet":
                    problems.append(f"{r['alert']}: needs labels team=fleetpulse, namespace=fleet")
                for k, v in r.get("annotations", {}).items():
                    if any(ch in v for ch in "<>&"):
                        problems.append(f"{r['alert']}.{k}: contains < > or & (breaks Telegram HTML)")
                if "runbook_url" not in r.get("annotations", {}):
                    problems.append(f"{r['alert']}: missing runbook_url")


def check_images() -> None:
    for p in sorted(GITOPS.rglob("*.yaml")):
        for d in load_all(p):
            text = json.dumps(d)
            if ":latest" in text:
                problems.append(f"{p.relative_to(ROOT)}: uses a :latest image")


def main() -> int:
    for check in (check_parse, check_fleet, check_rules, check_images):
        check()
        if problems:
            print(f"FAIL {check.__name__}:")
            for p in problems:
                print(f"  - {p}")
            return 1
        print(f"ok   {check.__name__}")
    placeholders = [
        str(p.relative_to(ROOT))
        for p in GITOPS.rglob("*")
        if p.is_file() and ("PIN-ME" in p.read_text(encoding="utf-8") or "/OWNER/" in p.read_text(encoding="utf-8"))
    ]
    if placeholders:
        print(
            f"note: placeholders (PIN-ME / OWNER) still in {len(placeholders)} files; "
            "bootstrap.ps1 refuses to run until pinned"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Exercise catalogue, preview, and selective restore on synthetic data."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[1]
APP = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / "artifacts/拾光恢復.app"
WORKER = APP / "Contents/MacOS/RecoveryWorker"
CORE = ROOT / "build/CoreChecks"
FIXTURES = ROOT / "build/fixtures"


def digest(data):
    return hashlib.sha256(data).hexdigest()


def payload(image, candidate):
    with image.open("rb") as data:
        return b"".join(os.pread(data.fileno(), run["length"], run["offset"]) for run in candidate["runs"])


def transfer(config, candidates, folder=None):
    token = str(uuid4()).upper()
    primary = config.parent / f"transfer-{token}.json"
    saved = config.parent / f"receipt-{token}.json"
    request = {"candidates": [f"{item['runs'][0]['offset']}:{item['size']}:{item['name']}" for item in candidates]}
    if folder is not None:
        request["destination"] = folder.as_uri()
    primary.write_text(json.dumps(request), encoding="utf-8")
    result = subprocess.run([WORKER, "--config", config, "--transfer", token], capture_output=True, timeout=30, check=True)
    return json.loads(saved.read_bytes()), result.stdout


with tempfile.TemporaryDirectory(prefix="catalog-check-") as temporary:
    work = Path(temporary).resolve()
    image = work / "媒體映像 sample.img"
    shutil.copyfile(FIXTURES / "fixture.img", image)
    source_hash = digest(image.read_bytes())
    config = Path(subprocess.check_output([CORE, "prepare-catalog", image, work], text=True).strip())
    target = work / "自選位置"
    target.mkdir()

    process = subprocess.run([WORKER, "--config", config], capture_output=True, timeout=60, check=True)
    state = json.loads((config.parent / "掃描狀態.json").read_bytes())
    assert state["phase"] == "completed", state
    assert not list(config.parent.glob("recup_dir.*")), "Scanning created a media output directory"
    assert not list(target.iterdir()), "Scanning wrote to the separate recovery folder"
    records = [json.loads(line) for line in (config.parent / "candidates.jsonl").read_bytes().splitlines()]
    expected = {ext: (FIXTURES / f"sample.{ext}").read_bytes() for ext in ("jpg", "png", "heic", "mp4")}
    exact = {ext: next(row for row in records if row["name"].endswith("." + ext) and payload(image, row) == data)
             for ext, data in expected.items()}
    assert digest(image.read_bytes()) == source_hash
    print("PASS: catalogue records exact JPEG, PNG, HEIC and MP4 source ranges and writes no media")

    receipt, preview = transfer(config, [exact["jpg"]])
    assert preview.startswith(b"\xff\xd8") and not receipt.get("error")
    assert not list(target.iterdir()) and not list(config.parent.glob("recup_dir.*"))
    print("PASS: on-demand photo preview, no recovered file written")

    selected = [exact["png"], exact["mp4"]]
    conflict = target / exact["png"]["name"]
    conflict.write_bytes(b"existing file")
    receipt, _ = transfer(config, selected, target)
    assert not receipt.get("error") and len(receipt["recovered"]) == 2, receipt
    outputs = list(target.iterdir())
    assert sorted(p.suffix for p in outputs) == [".mp4", ".png", ".png"], outputs
    assert conflict.read_bytes() == b"existing file"
    assert {digest(p.read_bytes()) for p in outputs if p != conflict} == {digest(expected["png"]), digest(expected["mp4"])}
    assert digest(image.read_bytes()) == source_hash
    print("PASS: only chosen files are written to the chosen folder, without overwriting names")

    other = work / "changed-source"
    other.mkdir()
    position = exact["jpg"]["runs"][0]["offset"]
    with image.open("r+b") as data:
        data.seek(position)
        byte = data.read(1)
        data.seek(position)
        data.write(bytes([byte[0] ^ 0xFF]))
    receipt, _ = transfer(config, [exact["jpg"]], other)
    assert receipt.get("error") and not receipt["recovered"] and not list(other.iterdir()), receipt
    print("PASS: changed source data is detected before writing a candidate")

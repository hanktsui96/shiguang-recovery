#!/usr/bin/env python3
"""End-to-end checks use synthetic images only, never the user's physical HDD."""
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
APP = Path(os.environ.get("SHIGUANG_BUILD_APP_PATH", ROOT / "artifacts/拾光恢復.app"))
WORKER = APP / "Contents/MacOS/RecoveryWorker"
CORE = ROOT / "build/CoreChecks"
RUN = ROOT / "build" / ("Integration Tests " + str(time.time_ns()))
RUN.mkdir()
FIXTURES = ROOT / "build/fixtures"


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(8 * 1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def prepare(image):
    path = subprocess.check_output([str(CORE), "prepare", str(image), str(RUN)], text=True).strip()
    return Path(path)


def state(config):
    try:
        return json.loads((config.parent / "掃描狀態.json").read_text())
    except (OSError, ValueError):
        return {}


def execute(config, resume=False):
    return subprocess.Popen([str(WORKER), "--config", str(config)] + (["--resume"] if resume else []), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)


def wait_for(process, timeout=60):
    out, err = process.communicate(timeout=timeout)
    return process.returncode, out, err


def matching(config, exts=("jpg", "png", "heic", "mp4")):
    for ext in exts:
        expected = digest(FIXTURES / ("sample." + ext))
        recovered = list(config.parent.glob("recup_dir.*/*." + ext))
        assert any(digest(p) == expected for p in recovered), (ext, recovered, state(config))


image = RUN / "含 空格的測試映像.img"
shutil.copyfile(FIXTURES / "fixture.img", image)
before = digest(image)
config = prepare(image)
code, out, err = wait_for(execute(config))
assert code == 0, (code, err, state(config))
assert state(config)["phase"] == "completed", state(config)
matching(config)
assert digest(image) == before, "Source image changed"
print("PASS: native worker, Chinese/spaced source and destination paths, JPEG/PNG/HEIC/MP4 exact hashes, source unchanged", flush=True)

# Simulate the real privilege hand-off: open a read-only capability, then make
# reopening its pathname impossible. A normal image owned by the current user
# does not exercise this raw-device permission difference on Darwin.
delegated = RUN / "delegated-fd"
delegated.mkdir()
engine = APP / "Contents/Resources/engine/photorec"
environment = dict(os.environ, SHIGUANG_UID=str(os.getuid()), SHIGUANG_GID=str(os.getgid()))
command = [str(engine), "/log", "/d", "recup_dir", "/cmd", "/dev/fd/0", "partition_none,blocksize,512,fileopt,everything,disable,jpg,enable,png,enable,mov,enable,wholespace,search"]
with image.open("rb") as inherited:
    image.chmod(0)
    try:
        result = subprocess.run(command, stdin=inherited, cwd=delegated, env=environment, capture_output=True, text=True, timeout=20)
    finally:
        image.chmod(0o600)
assert result.returncode == 0 and '"ok":true' in result.stdout, (result.stdout, result.stderr)
for ext in ("jpg", "png", "heic", "mp4"):
    assert any(digest(p) == digest(FIXTURES / ("sample." + ext)) for p in delegated.glob("recup_dir.*/*." + ext))
with image.open("r+b") as writable:
    result = subprocess.run(command, stdin=writable, cwd=delegated, env=environment, capture_output=True, text=True, timeout=20)
assert '"ok":true' not in result.stdout and "Permission denied" in result.stdout
assert digest(image) == before
print("PASS: delegated read-only descriptor works after path access revoked; writable descriptors rejected", flush=True)

# A sparse image allows real checkpoint/resume and concurrent-job testing
# without allocating gigabytes of storage or touching any external source.
large = RUN / "pause-resume.img"
shutil.copyfile(FIXTURES / "fixture.img", large)
with large.open("r+b") as stream:
    # Allow time for the second worker's disk checks, a nonzero speed sample,
    # and the first worker's pause tick even on a fast cached APFS volume.
    stream.truncate(128 * 1024**3)
    stream.seek(24 * 1024**3)
    stream.write((FIXTURES / "sample.mp4").read_bytes())
config = prepare(large)
other_image = RUN / "parallel-source.img"
shutil.copyfile(FIXTURES / "fixture.img", other_image)
with other_image.open("r+b") as stream:
    stream.truncate(12 * 1024**3)
other_config = prepare(other_image)
same_source_config = prepare(large)
process = execute(config)
deadline = time.monotonic() + 20
while time.monotonic() < deadline and state(config).get("phase") != "scanning":
    assert process.poll() is None, (process.communicate(), state(config))
    time.sleep(0.02)
assert state(config).get("phase") == "scanning", state(config)
duplicate = execute(config)
duplicate_code, _, duplicate_error = wait_for(duplicate)
assert duplicate_code != 0 and "已在執行" in duplicate_error, duplicate_error
assert state(config)["phase"] == "scanning", "Duplicate launch corrupted active state"
conflict = execute(same_source_config)
conflict_code, _, conflict_error = wait_for(conflict)
assert conflict_code != 0 and "另一項工作" in conflict_error, conflict_error
parallel = execute(other_config)
deadline = time.monotonic() + 15
while time.monotonic() < deadline and state(other_config).get("phase") != "scanning":
    assert parallel.poll() is None, (parallel.communicate(), state(other_config))
    time.sleep(0.02)
assert state(config)["phase"] == state(other_config)["phase"] == "scanning"
deadline = time.monotonic() + 15
while time.monotonic() < deadline and state(config).get("bytesPerSecond", 0) <= 0:
    assert process.poll() is None, (process.communicate(), state(config))
    time.sleep(0.02)
rate = state(config).get("bytesPerSecond", 0)
assert math.isfinite(rate) and rate > 0, state(config)
print("PASS: live worker reports finite positive scan throughput", flush=True)
(config.parent / "暫停請求").write_text("pause\n")
code, out, err = wait_for(process)
assert code == 0 and state(config)["phase"] == "paused", (code, err, state(config))
assert (config.parent / "photorec.ses").exists()
parallel_code, _, parallel_error = wait_for(parallel, timeout=90)
assert parallel_code == 0 and state(other_config)["phase"] == "completed", parallel_error
matching(other_config)
assert not (other_config.parent / "暫停請求").exists()
print("PASS: two simultaneous source images, shared destination, independent output and pause, same source rejected across job IDs", flush=True)
print("PASS: duplicate-job lock, graceful pause, persisted PhotoRec session", flush=True)
saved_state = (config.parent / "掃描狀態.json").read_bytes()
checkpoint = config.parent / "photorec.ses"
saved_session = checkpoint.read_bytes()
try:
    checkpoint.write_bytes(b"incomplete test session")
    code, _, reason = wait_for(execute(config, resume=True))
    assert code != 0 and "進度檔" in reason, reason
    assert (config.parent / "掃描狀態.json").read_bytes() == saved_state
finally:
    checkpoint.write_bytes(saved_session)
print("PASS: real worker rejects an invalid resume without resetting a paused scan", flush=True)
(config.parent / "暫停請求").unlink()
code, out, err = wait_for(execute(config, resume=True), timeout=90)
assert code == 0 and state(config)["phase"] == "completed", (code, err, state(config))
matching(config)
late_videos = list(config.parent.glob("recup_dir.*/*.mp4"))
assert len(late_videos) >= 2, late_videos
print("PASS: resume to completion, recovered media before and after checkpoint, late video found", flush=True)

# Change the image after creating a valid job so the worker reaches the
# source-identity check even when Foundation canonicalizes the job path.
changed_image = RUN / "changed source.img"
shutil.copyfile(FIXTURES / "fixture.img", changed_image)
bad = prepare(changed_image)
saved_state = (bad.parent / "掃描狀態.json").read_bytes()
with changed_image.open("ab") as stream:
    stream.write(bytes(512))
code, _, err = wait_for(execute(bad))
assert code != 0 and "已被替換或大小有變" in err, err
assert (bad.parent / "掃描狀態.json").read_bytes() == saved_state
assert not (bad.parent / "source.raw").exists() and not list(bad.parent.glob("recup_dir.*"))
print("PASS: replaced source identity rejected before worker writes", flush=True)

report = {"status": "passed", "run": str(RUN), "checks": ["exact_media_hashes", "unicode_spaced_paths", "source_unchanged", "duplicate_job_lock", "pause", "resume", "late_media", "changed_source_rejected"]}
(ROOT / "build/integration-result.json").write_text(json.dumps(report, ensure_ascii=False, indent=2))
print("All integration checks passed.", flush=True)

#!/bin/bash
# Run from any directory. Optional argument: path to an existing CommsDeck executable.
set -eu
exec /usr/bin/python3 - "${BASH_SOURCE[0]}" "${1:-}" <<'PY'
import hashlib
import math
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def probe(command, timeout=5):
    try:
        result = subprocess.run(
            command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL, text=True, check=True, timeout=timeout,
        )
        return result.stdout.strip()
    except (OSError, subprocess.SubprocessError):
        return ""


def field(key, value):
    print(f"env.{key}={value or 'unavailable'}", flush=True)


def version(name, *args):
    executable = shutil.which(name)
    if executable is None:
        return "not on PATH"
    return next(iter(probe([executable, *args]).splitlines()), "unavailable")


binary_override = Path(sys.argv[2]).resolve() if sys.argv[2] else None
os.chdir(Path(sys.argv[1]).resolve().parent.parent)
binary = binary_override or Path(".build/debug/CommsDeck").resolve()
field("os", probe(["/usr/bin/sw_vers", "-productName"]))
field("os_version", probe(["/usr/bin/sw_vers", "-productVersion"]))
field("os_build", probe(["/usr/bin/sw_vers", "-buildVersion"]))
field("arch", probe(["/usr/bin/uname", "-m"]))

hardware = {}
for line in probe(["/usr/sbin/system_profiler", "SPHardwareDataType"], timeout=20).splitlines():
    key, _, value = line.strip().partition(": ")
    hardware[key] = value
field("model", hardware.get("Model Identifier"))
field("cpu", hardware.get("Chip") or hardware.get("Processor Name"))
field("cpu_cores", hardware.get("Total Number of Cores"))
field("ram", hardware.get("Memory"))

for name in ("swift", "git", "gh", "codex", "claude", "grok", "devin", "vibe", "vibe-acp"):
    field(name + "_version", version(name, "--version"))
field("python_version", sys.version.split()[0])
field("git_head", probe(["/usr/bin/git", "rev-parse", "HEAD"]))
field("app_version_file", Path("VERSION").read_text().strip() if Path("VERSION").is_file() else "")
field("binary", str(binary))
field("binary_sha256", hashlib.sha256(binary.read_bytes()).hexdigest() if binary.is_file() else "")

print("unmeasured=GUI launch and memory, time-to-first-event, long feeds, large diffs, multi-agent throughput")
if not binary.is_file() or not os.access(binary, os.X_OK):
    sys.exit("Local workload unavailable: build CommsDeck or supply an existing executable.")

samples = 20
elapsed_ms = []
peak_rss_bytes = []
print("workload=CommsDeck --choose-orbital --root <temporary fixture> --kinds codex --json")
print("fixture=one eligible seat, no quota snapshot or saved order")
print(f"repetitions={samples}")
with tempfile.TemporaryDirectory(prefix="commsdeck-perf-") as fixture:
    policy = Path(fixture) / "config" / "tools" / "codex.json"
    policy.parent.mkdir(parents=True)
    policy.write_text('{"enabled":["subagents"]}\n')
    command = [str(binary), "--choose-orbital", "--root", fixture, "--kinds", "codex", "--json"]
    environment = dict(os.environ, COMMS_DECK_HOME=fixture)
    # Check the fixture independently before collecting successful process exits.
    check = subprocess.run(command, env=environment, capture_output=True, text=True, check=True)
    if json.loads(check.stdout).get("recommended") != "codex":
        sys.exit("Unexpected fixture result.")
    with open(os.devnull, "r+") as discard:
        for _ in range(samples):
            started = time.monotonic_ns()
            pid = os.posix_spawn(
                str(binary), command, environment,
                file_actions=[(os.POSIX_SPAWN_DUP2, discard.fileno(), fd) for fd in (0, 1, 2)],
            )
            _, status, usage = os.wait4(pid, 0)
            elapsed = (time.monotonic_ns() - started) / 1_000_000
            if status != 0:
                sys.exit(f"Local workload failed (wait status {status}).")
            elapsed_ms.append(elapsed)
            if usage.ru_maxrss > 0:
                peak_rss_bytes.append(usage.ru_maxrss)

p95 = sorted(elapsed_ms)[math.ceil(0.95 * samples) - 1]
print(f"successful_completions={len(elapsed_ms)}/{samples}")
print("launch_to_exit_ms=" + ",".join(f"{elapsed:.3f}" for elapsed in elapsed_ms))
print(f"launch_to_exit_p95_ms={p95:.3f}")
print("peak_rss_bytes_max=" + (str(max(peak_rss_bytes)) if peak_rss_bytes else "unavailable"))
PY

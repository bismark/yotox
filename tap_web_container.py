#!/usr/bin/env python3

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Candidate:
    pid: int
    kind: str
    command: str


@dataclass
class ProbeState:
    streak: int = 0
    best_bytes: int = 0


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Launch a macOS Safari Web App container, find likely WebKit helper PIDs, "
            "probe GPU helper PID(s) until stable, then start audiotee with "
            "--include-processes."
        )
    )
    parser.add_argument(
        "--app-path",
        required=True,
        help="Absolute path to .app bundle (for example /Users/.../Apple Music - Cocomelon.app).",
    )
    parser.add_argument(
        "--open-url",
        default=None,
        help="Optional URL to open in the app after launch.",
    )
    parser.add_argument(
        "--target-url",
        default=None,
        help="Accepted for compatibility; currently not used for PID selection.",
    )
    parser.add_argument(
        "--audiotee-bin",
        default=None,
        help="Path to audiotee binary. Auto-detected if omitted.",
    )
    parser.add_argument("--sample-rate", type=int, default=48_000)
    parser.add_argument("--mute", action="store_true", default=False)
    parser.add_argument(
        "--launch-timeout-sec",
        type=float,
        default=20.0,
        help="Max wait for app process to appear.",
    )
    parser.add_argument(
        "--resolve-timeout-sec",
        dest="resolve_timeout_sec",
        type=float,
        default=60.0,
        help="Max wait for working GPU WebKit helper PID(s).",
    )
    parser.add_argument(
        "--webkit-timeout-sec",
        dest="resolve_timeout_sec",
        type=float,
        help=argparse.SUPPRESS,
    )
    parser.add_argument(
        "--webcontent-timeout-sec",
        dest="resolve_timeout_sec",
        type=float,
        help=argparse.SUPPRESS,
    )
    parser.add_argument(
        "--poll-sec",
        type=float,
        default=0.5,
        help="Polling interval while resolving processes.",
    )
    parser.add_argument(
        "--probe-sec",
        type=float,
        default=1.5,
        help="Probe duration per candidate PID and per round. Set 0 to skip probing.",
    )
    parser.add_argument(
        "--probe-min-bytes",
        type=int,
        default=4096,
        help="Minimum probe bytes required to count as success.",
    )
    parser.add_argument(
        "--stable-rounds",
        type=int,
        default=2,
        help="Required consecutive successful probe rounds before selecting PID(s).",
    )
    parser.add_argument(
        "--max-probe-candidates",
        type=int,
        default=6,
        help="Max GPU candidates to probe each round (0 = no limit).",
    )
    parser.add_argument(
        "--max-include-pids",
        type=int,
        default=3,
        help="Max successful GPU PIDs to pass to --include-processes.",
    )
    parser.add_argument(
        "--nearby-pid-window",
        type=int,
        default=120,
        help="Include WebKit helper PIDs within +/- this distance from app PID.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        default=False,
        help="Print chosen command without executing audiotee.",
    )
    parser.add_argument(
        "audiotee_passthrough",
        nargs=argparse.REMAINDER,
        help="Additional args passed to audiotee (place after --).",
    )
    return parser.parse_args()


def log(msg: str) -> None:
    print(msg, file=sys.stderr, flush=True)


def run(cmd: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, capture_output=True, text=True, check=False)


def parse_pid_lines(raw: str) -> list[int]:
    result: list[int] = []
    for line in raw.splitlines():
        value = line.strip()
        if value.isdigit():
            result.append(int(value))
    return result


def read_bundle_id(app_path: Path) -> str | None:
    plist = app_path / "Contents" / "Info.plist"
    if not plist.is_file():
        return None

    res = run(["/usr/libexec/PlistBuddy", "-c", "Print :CFBundleIdentifier", str(plist)])
    if res.returncode != 0:
        return None
    bundle_id = res.stdout.strip()
    return bundle_id if bundle_id else None


def app_pids_for_bundle(bundle_id: str) -> list[int]:
    applescript = """
on run argv
  set bundleID to item 1 of argv
  tell application "System Events"
    set pidList to unix id of every process whose bundle identifier is bundleID
  end tell
  if (count of pidList) = 0 then
    return ""
  end if
  set AppleScript's text item delimiters to "\\n"
  return pidList as text
end run
""".strip()
    res = subprocess.run(
        ["osascript", "-", bundle_id],
        input=applescript,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        return []
    return parse_pid_lines(res.stdout)


def wait_for_app_pid(bundle_id: str, timeout_sec: float, poll_sec: float) -> int | None:
    deadline = time.time() + timeout_sec
    while time.time() < deadline:
        pids = app_pids_for_bundle(bundle_id)
        if pids:
            return max(pids)
        time.sleep(poll_sec)
    return None


def classify_webkit_kind(command: str) -> str | None:
    cmd = command.lower()
    if "com.apple.webkit.gpu" in cmd:
        return "gpu"
    if "com.apple.webkit.networking" in cmd:
        return "networking"
    if "com.apple.webkit.webcontent" in cmd or "safari web content" in cmd:
        return "webcontent"
    return None


def webkit_candidates() -> dict[int, Candidate]:
    res = run(["ps", "-axo", "pid=,command="])
    if res.returncode != 0:
        return {}

    out: dict[int, Candidate] = {}
    for raw_line in res.stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2:
            continue
        pid_s, command = parts
        if not pid_s.isdigit():
            continue
        kind = classify_webkit_kind(command)
        if kind is None:
            continue
        pid = int(pid_s)
        out[pid] = Candidate(pid=pid, kind=kind, command=command)
    return out


def nearby_candidates(app_pid: int, window: int, current: dict[int, Candidate]) -> list[Candidate]:
    if window < 0:
        window = 0
    return [c for c in current.values() if c.pid != app_pid and abs(c.pid - app_pid) <= window]


def ordered_candidates(
    app_pid: int, spawned: list[Candidate], nearby: list[Candidate]
) -> list[Candidate]:
    kind_priority = {"gpu": 0, "networking": 1, "webcontent": 2}

    by_pid: dict[int, Candidate] = {}
    for candidate in spawned + nearby:
        by_pid[candidate.pid] = candidate

    spawned_ids = {c.pid for c in spawned}
    candidates = list(by_pid.values())
    candidates.sort(
        key=lambda c: (
            0 if c.pid in spawned_ids else 1,
            kind_priority.get(c.kind, 99),
            abs(c.pid - app_pid),
            c.pid,
        )
    )
    return candidates


def gpu_only_candidates(candidates: list[Candidate]) -> list[Candidate]:
    return [candidate for candidate in candidates if candidate.kind == "gpu"]


def merged_gpu_candidates(
    app_pid: int, ordered_subset: list[Candidate], all_current: dict[int, Candidate]
) -> list[Candidate]:
    """Return GPU candidates with ordered subset first, then any remaining GPUs."""
    primary = gpu_only_candidates(ordered_subset)
    seen = {candidate.pid for candidate in primary}

    extras = [
        candidate
        for candidate in all_current.values()
        if candidate.kind == "gpu" and candidate.pid not in seen
    ]
    extras.sort(key=lambda c: (abs(c.pid - app_pid), c.pid))
    return primary + extras


def discover_gpu_candidates(
    app_pid: int, baseline_pids: set[int], nearby_window: int
) -> tuple[list[Candidate], list[Candidate], list[Candidate]]:
    current = webkit_candidates()
    spawned = [c for pid, c in current.items() if pid not in baseline_pids]
    nearby = nearby_candidates(app_pid, nearby_window, current)
    ordered = ordered_candidates(app_pid, spawned, nearby)
    return spawned, nearby, merged_gpu_candidates(app_pid, ordered, current)


def resolve_audiotee_bin(explicit: str | None) -> str | None:
    if explicit:
        return explicit

    from_path = shutil.which("audiotee")
    if from_path:
        return from_path

    here = Path(__file__).resolve().parent
    candidates = [
        here.parent / "vendor/audiotee/.build/arm64-apple-macosx/release/audiotee",
        here.parent / "vendor/audiotee/.build/arm64-apple-macosx/debug/audiotee",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return str(candidate)
    return None


def launch_app(app_path: str, open_url: str | None) -> None:
    cmd = ["open", "-na", app_path]
    if open_url:
        cmd.append(open_url)
    res = run(cmd)
    if res.returncode != 0:
        stderr = res.stderr.strip()
        raise RuntimeError(f"Failed to launch app: {stderr or res.returncode}")


def build_audiotee_cmd(
    audiotee_bin: str,
    pids: list[int],
    sample_rate: int,
    mute: bool,
    passthrough: list[str],
) -> list[str]:
    if not pids:
        raise ValueError("pids must not be empty")

    cmd = [
        audiotee_bin,
        "--include-processes",
        *[str(pid) for pid in pids],
        "--sample-rate",
        str(sample_rate),
    ]
    if mute:
        cmd.append("--mute")
    cmd.extend(passthrough)
    return cmd


def probe_candidate(
    audiotee_bin: str,
    candidate: Candidate,
    sample_rate: int,
    mute: bool,
    probe_sec: float,
    probe_min_bytes: int,
) -> tuple[bool, int, str]:
    cmd = build_audiotee_cmd(
        audiotee_bin=audiotee_bin,
        pids=[candidate.pid],
        sample_rate=sample_rate,
        mute=mute,
        passthrough=[],
    )

    with tempfile.NamedTemporaryFile(prefix="audiotee_probe_", suffix=".pcm") as out_fh:
        with tempfile.NamedTemporaryFile(prefix="audiotee_probe_", suffix=".log", mode="w+") as err_fh:
            proc = subprocess.Popen(cmd, stdout=out_fh, stderr=err_fh)
            time.sleep(max(0.1, probe_sec))

            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(timeout=1.0)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait(timeout=1.0)

            out_fh.flush()
            err_fh.flush()
            bytes_written = os.path.getsize(out_fh.name)
            err_fh.seek(0)
            tail = "\n".join(err_fh.read().splitlines()[-6:])
            return bytes_written >= probe_min_bytes, bytes_written, tail


def choose_candidates_with_probe(
    app_pid: int,
    baseline_pids: set[int],
    audiotee_bin: str,
    resolve_timeout_sec: float,
    poll_sec: float,
    nearby_pid_window: int,
    sample_rate: int,
    mute: bool,
    probe_sec: float,
    probe_min_bytes: int,
    stable_rounds: int,
    max_probe_candidates: int,
    max_include_pids: int,
) -> list[Candidate] | None:
    deadline = time.time() + resolve_timeout_sec
    states: dict[int, ProbeState] = {}
    known: dict[int, Candidate] = {}
    last_spawned_ids: tuple[int, ...] | None = None
    last_nearby_ids: tuple[int, ...] | None = None
    last_probe_ids: tuple[int, ...] | None = None

    while time.time() < deadline:
        spawned, nearby, gpu_candidates = discover_gpu_candidates(
            app_pid=app_pid,
            baseline_pids=baseline_pids,
            nearby_window=nearby_pid_window,
        )

        spawned_ids = tuple(sorted(c.pid for c in spawned))
        if spawned_ids and spawned_ids != last_spawned_ids:
            log("Spawned WebKit candidate PID(s): " + " ".join(str(pid) for pid in spawned_ids))
            last_spawned_ids = spawned_ids

        nearby_ids = tuple(sorted(c.pid for c in nearby))
        if nearby_ids and nearby_ids != last_nearby_ids:
            log("Nearby WebKit candidate PID(s): " + " ".join(str(pid) for pid in nearby_ids))
            last_nearby_ids = nearby_ids

        if not gpu_candidates:
            time.sleep(poll_sec)
            continue

        if max_probe_candidates > 0:
            gpu_candidates = gpu_candidates[:max_probe_candidates]

        for candidate in gpu_candidates:
            known[candidate.pid] = candidate

        probe_ids = tuple(candidate.pid for candidate in gpu_candidates)
        if probe_ids != last_probe_ids:
            log("GPU probe order: " + ", ".join(f"{c.pid}:{c.kind}" for c in gpu_candidates))
            last_probe_ids = probe_ids

        if probe_sec <= 0:
            limit = max(1, max_include_pids)
            selected = gpu_candidates[:limit]
            log("Probe disabled; selecting GPU PID(s): " + " ".join(str(c.pid) for c in selected))
            return selected

        for candidate in gpu_candidates:
            ok, bytes_written, err_tail = probe_candidate(
                audiotee_bin=audiotee_bin,
                candidate=candidate,
                sample_rate=sample_rate,
                mute=mute,
                probe_sec=probe_sec,
                probe_min_bytes=probe_min_bytes,
            )
            state = states.setdefault(candidate.pid, ProbeState())
            if ok:
                state.streak += 1
                state.best_bytes = max(state.best_bytes, bytes_written)
                log(
                    f"Probe ok for PID {candidate.pid} ({candidate.kind}, "
                    f"{bytes_written} bytes, streak {state.streak}/{stable_rounds})"
                )
            else:
                state.streak = 0
                log(
                    f"Probe failed for PID {candidate.pid} ({candidate.kind}, "
                    f"{bytes_written} bytes). Recent log:\n{err_tail}"
                )

        required_streak = max(1, stable_rounds)
        order_index = {candidate.pid: idx for idx, candidate in enumerate(gpu_candidates)}
        stable = [
            known[candidate.pid]
            for candidate in gpu_candidates
            if states.get(candidate.pid, ProbeState()).streak >= required_streak
        ]
        if stable:
            stable.sort(
                key=lambda candidate: (
                    -states[candidate.pid].streak,
                    -states[candidate.pid].best_bytes,
                    order_index.get(candidate.pid, 99_999),
                    candidate.pid,
                )
            )
            limit = max(1, max_include_pids)
            selected = stable[:limit]
            log("Selected stable GPU PID(s): " + " ".join(str(candidate.pid) for candidate in selected))
            return selected

        time.sleep(poll_sec)

    return None


def main() -> int:
    args = parse_args()
    app_path = Path(args.app_path).expanduser().resolve()

    if not app_path.is_dir() or app_path.suffix != ".app":
        print(f"Invalid --app-path: {app_path}", file=sys.stderr)
        return 2

    bundle_id = read_bundle_id(app_path)
    if not bundle_id:
        print(
            f"Could not read CFBundleIdentifier from {app_path}/Contents/Info.plist",
            file=sys.stderr,
        )
        return 2

    audiotee_bin = resolve_audiotee_bin(args.audiotee_bin)
    if not audiotee_bin:
        print("Could not find audiotee binary. Set --audiotee-bin explicitly.", file=sys.stderr)
        return 2
    if not Path(audiotee_bin).is_file():
        print(f"audiotee binary not found: {audiotee_bin}", file=sys.stderr)
        return 2

    passthrough = args.audiotee_passthrough or []
    if passthrough and passthrough[0] == "--":
        passthrough = passthrough[1:]

    if args.target_url:
        log("Note: --target-url is currently ignored; PID selection is spawn/probe based.")

    baseline_pids = set(webkit_candidates().keys())

    log(f"Launching app: {app_path}")
    launch_app(str(app_path), args.open_url)

    app_pid = wait_for_app_pid(bundle_id, args.launch_timeout_sec, args.poll_sec)
    if app_pid is None:
        print(f"Timed out waiting for app process for bundle id {bundle_id}", file=sys.stderr)
        return 1
    log(f"App PID: {app_pid}")

    selected = choose_candidates_with_probe(
        app_pid=app_pid,
        baseline_pids=baseline_pids,
        audiotee_bin=audiotee_bin,
        resolve_timeout_sec=args.resolve_timeout_sec,
        poll_sec=args.poll_sec,
        nearby_pid_window=args.nearby_pid_window,
        sample_rate=args.sample_rate,
        mute=args.mute,
        probe_sec=args.probe_sec,
        probe_min_bytes=args.probe_min_bytes,
        stable_rounds=args.stable_rounds,
        max_probe_candidates=args.max_probe_candidates,
        max_include_pids=args.max_include_pids,
    )
    if selected is None:
        print(
            "No translatable GPU WebKit PID produced stable audio before timeout. "
            "No fallback configured.",
            file=sys.stderr,
        )
        return 1

    selected_pids = [candidate.pid for candidate in selected]
    cmd = build_audiotee_cmd(
        audiotee_bin=audiotee_bin,
        pids=selected_pids,
        sample_rate=args.sample_rate,
        mute=args.mute,
        passthrough=passthrough,
    )

    log("Running: " + " ".join(cmd))
    if args.dry_run:
        return 0

    return subprocess.run(cmd).returncode


if __name__ == "__main__":
    raise SystemExit(main())

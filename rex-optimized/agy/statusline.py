#!/usr/bin/python3
"""Rich status line for Antigravity CLI (agy) with Rex OSC 7577 resume reporting.

Displays:
  <Model> │ ctx <pct>% │ 5h <rem>% (<dur>) · 7d <rem>% (<dur>) │ Q:<q> · bg:<bg> · ag:<ag> │ <branch> │ <cwd>
"""

from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

# ANSI colors
RESET = "\033[0m"
DIM = "\033[2m"
CYAN = "\033[36m"
MAGENTA = "\033[35m"
BLUE = "\033[34m"
GREEN = "\033[32m"
YELLOW = "\033[33m"
RED = "\033[31m"
WHITE = "\033[37m"

SEP = f" {DIM}│{RESET} "

_SUBPROCESS_ERRORS = (OSError, subprocess.SubprocessError)
_PARSE_ERRORS = (OSError, ValueError, TypeError)
_BACKOFF_SCHEDULE = (5.0, 15.0, 30.0, 60.0)
_CACHE_TTL_SECONDS = 7 * 24 * 60 * 60
_FINISHED_SUBAGENT_STATES = frozenset({
    "done",
    "completed",
    "failed",
    "cancelled",
    "canceled",
    "stopped",
    "error",
})


def _xdg_dir(env_name: str, default_rel: str) -> Path:
    raw = os.environ.get(env_name, "").strip()
    return Path(raw).expanduser() if raw else Path(default_rel).expanduser()


def _write_cache_atomic(cache_dir: Path, cache_file: Path, value: str) -> None:
    cache_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    if cache_dir.is_symlink():
        return
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=str(cache_dir),
            prefix=".agy-",
            suffix=".tmp",
            delete=False,
        ) as fh:
            tmp_path = Path(fh.name)
            fh.write(value)
        tmp_path.replace(cache_file)
        tmp_path = None
    finally:
        if tmp_path is not None:
            with contextlib.suppress(OSError):
                tmp_path.unlink()


def _prune_stale_cache(cache_dir: Path, now: float, keep_names: frozenset[str]) -> None:
    if cache_dir.is_symlink() or not cache_dir.is_dir():
        return
    try:
        with os.scandir(cache_dir) as entries:
            for entry in entries:
                name = entry.name
                if name in keep_names or not name.startswith("agy-"):
                    continue
                if not name.endswith((".state", ".fail")):
                    continue
                if entry.is_symlink():
                    continue
                try:
                    st = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                if now - st.st_mtime > _CACHE_TTL_SECONDS:
                    with contextlib.suppress(OSError):
                        Path(entry.path).unlink(missing_ok=True)
    except OSError:
        pass


def _read_fail_state(fail_file: Path, cache_key: str) -> tuple[int, float]:
    try:
        if fail_file.is_symlink():
            return 0, 0.0
        data = json.loads(fail_file.read_text(encoding="utf-8"))
        if isinstance(data, dict) and data.get("key") == cache_key:
            return int(data["count"]), float(data["retry_after"])
    except _PARSE_ERRORS:
        pass
    return 0, 0.0


def _report_rex_resume(state: dict[str, Any]) -> None:
    token = os.environ.get("OSC7577_TOKEN")
    if not token:
        return
    conv_id = state.get("conversation_id") or state.get("session_id")
    if not isinstance(conv_id, str) or not conv_id:
        return
    reporter = _xdg_dir("XDG_CONFIG_HOME", "~/.config") / "rex" / "osc7577-report.py"
    if not reporter.is_file():
        return

    workspace = state.get("workspace") or {}
    cwd = state.get("cwd") or (
        workspace.get("current_dir") if isinstance(workspace, dict) else None
    )
    cwd_str = cwd if isinstance(cwd, str) else ""
    ppid = os.getppid()
    token_hash = hashlib.sha256(token.encode()).hexdigest()[:16]
    cache_key = f"{conv_id}\t{cwd_str}\t{token_hash}"

    cache_dir = _xdg_dir("XDG_CACHE_HOME", "~/.cache") / "rex-osc7577"
    cache_file = cache_dir / f"agy-{ppid}.state"
    fail_file = cache_dir / f"agy-{ppid}.fail"
    try:
        if (
            not cache_dir.is_symlink()
            and not cache_file.is_symlink()
            and cache_file.read_text(encoding="utf-8") == cache_key
        ):
            return
    except OSError:
        pass

    now = time.time()
    fail_count, retry_after = _read_fail_state(fail_file, cache_key)
    if fail_count > 0 and now < retry_after:
        return

    cmd = [
        "/usr/bin/python3",
        str(reporter),
        "agy",
        "--quiet",
        "--strict-exit",
        "--id",
        conv_id,
        "--pid",
        str(ppid),
    ]
    if cwd_str:
        cmd.extend(["--cwd", cwd_str])
    succeeded = False
    try:
        res = subprocess.run(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=2,
            check=False,
        )
        succeeded = res.returncode == 0
    except _SUBPROCESS_ERRORS:
        succeeded = False

    with contextlib.suppress(OSError):
        if succeeded:
            _write_cache_atomic(cache_dir, cache_file, cache_key)
            if not fail_file.is_symlink():
                fail_file.unlink(missing_ok=True)
            _prune_stale_cache(
                cache_dir, now, frozenset({cache_file.name, fail_file.name})
            )
        else:
            next_count = fail_count + 1
            delay = _BACKOFF_SCHEDULE[min(next_count - 1, len(_BACKOFF_SCHEDULE) - 1)]
            _write_cache_atomic(
                cache_dir,
                fail_file,
                json.dumps({
                    "key": cache_key,
                    "count": next_count,
                    "retry_after": round(now + delay, 3),
                }),
            )


def format_model(model: Any) -> str:
    if not isinstance(model, dict):
        return ""
    name = (model.get("display_name") or model.get("id") or "").strip()
    effort = (model.get("effort") or "").strip()
    if not name:
        return ""
    name = re.sub(r"\s*\(([^()]+)\)\s*$", r" \1", name)
    if effort and effort.lower() not in name.lower():
        name = f"{name} {effort.capitalize()}"
    return name


def format_cwd(data: dict[str, Any]) -> str:
    ws = data.get("workspace")
    cwd = ""
    if isinstance(ws, dict):
        cwd = ws.get("current_dir") or ws.get("project_dir") or ""
    if not cwd:
        cwd = data.get("cwd") or ""
    if not cwd:
        return ""
    home = os.path.expanduser("~")
    if cwd == home:
        return "~"
    if cwd.startswith(home + os.sep):
        return "~" + cwd[len(home) :]
    return cwd


def get_branch(data: dict[str, Any]) -> str:
    vcs = data.get("vcs")
    dirty = False
    branch = ""
    if isinstance(vcs, dict):
        branch = (vcs.get("branch") or "").strip()
        dirty = bool(vcs.get("dirty"))
    if not branch:
        ws = data.get("workspace")
        cwd = (ws.get("current_dir") if isinstance(ws, dict) else None) or data.get("cwd")
        if cwd and os.path.isdir(cwd):
            with contextlib.suppress(Exception):
                res = subprocess.run(
                    ["git", "-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"],
                    capture_output=True,
                    text=True,
                    timeout=0.5,
                    check=False,
                )
                if res.returncode == 0:
                    candidate = res.stdout.strip()
                    if candidate and candidate != "HEAD":
                        branch = candidate
    if branch and dirty:
        return f"{branch}*"
    return branch


def parse_remaining_seconds(bucket: dict[str, Any]) -> int | None:
    for key in ("reset_in_seconds", "resets_in_seconds", "remaining_seconds"):
        val = bucket.get(key)
        if isinstance(val, (int, float)):
            return max(0, int(val))
    for key in ("reset_time", "resets_at", "reset_at"):
        val = bucket.get(key)
        if isinstance(val, (int, float)):
            now = datetime.now(timezone.utc).timestamp()
            return max(0, int(val - now))
        if isinstance(val, str) and val.strip():
            s = val.strip()
            try:
                if s.endswith("Z"):
                    s = s[:-1] + "+00:00"
                dt = datetime.fromisoformat(s)
                if dt.tzinfo is None:
                    dt = dt.replace(tzinfo=timezone.utc)
                delta = (dt - datetime.now(timezone.utc)).total_seconds()
                return max(0, int(delta))
            except ValueError:
                pass
    return None


def format_duration(seconds: int | None) -> str:
    if seconds is None:
        return ""
    if seconds < 60:
        return "<1m"
    total_mins = seconds // 60
    days, rem_mins = divmod(total_mins, 24 * 60)
    hours, mins = divmod(rem_mins, 60)
    if days > 0:
        return f"{days}d{hours}h"
    if hours > 0:
        return f"{hours}h{mins}m"
    return f"{mins}m"


def parse_remaining_pct(bucket: dict[str, Any]) -> int | None:
    if isinstance(bucket.get("remaining_fraction"), (int, float)):
        return max(0, min(100, round(bucket["remaining_fraction"] * 100)))
    if isinstance(bucket.get("remaining_percentage"), (int, float)):
        return max(0, min(100, round(bucket["remaining_percentage"])))
    if isinstance(bucket.get("used_percentage"), (int, float)):
        return max(0, min(100, round(100 - bucket["used_percentage"])))
    if isinstance(bucket.get("used_fraction"), (int, float)):
        return max(0, min(100, round((1 - bucket["used_fraction"]) * 100)))
    return None


def _collect_quota_entries(data: dict[str, Any]) -> list[tuple[str, dict[str, Any]]]:
    entries: list[tuple[str, dict[str, Any]]] = []
    quota = data.get("quota")
    if isinstance(quota, dict):
        if isinstance(quota.get("buckets"), list):
            for b in quota["buckets"]:
                if isinstance(b, dict) and b.get("disabled") is not True:
                    bname = str(
                        b.get("id") or b.get("name") or b.get("display_name") or ""
                    ).lower()
                    entries.append((bname, b))
        else:
            for k, v in quota.items():
                if isinstance(v, dict) and v.get("disabled") is not True:
                    entries.append((str(k).lower(), v))

    rate_limits = data.get("rate_limits")
    if isinstance(rate_limits, dict):
        for k, v in rate_limits.items():
            if isinstance(v, dict) and v.get("disabled") is not True:
                entries.append((str(k).lower(), v))
    return entries


def extract_quota_buckets(
    data: dict[str, Any],
) -> tuple[dict[str, Any] | None, dict[str, Any] | None, list[tuple[str, dict[str, Any]]]]:
    model = data.get("model") if isinstance(data.get("model"), dict) else {}
    model_str = f"{model.get('id', '')} {model.get('display_name', '')}".lower()
    is_3p = any(
        kw in model_str
        for kw in ("claude", "opus", "sonnet", "haiku", "gpt", "openai", "codex")
    )
    prefer_prefix = "3p" if is_3p else "gemini"
    entries = _collect_quota_entries(data)

    def pick(window_keywords: tuple[str, ...]) -> dict[str, Any] | None:
        matched = [
            (name, b)
            for name, b in entries
            if any(kw in name for kw in window_keywords)
        ]
        if not matched:
            return None
        for name, b in matched:
            if prefer_prefix in name:
                return b
        return matched[0][1]

    b5h = pick(("5h", "five_hour", "5_hour"))
    b7d = pick(("weekly", "7d", "seven_day", "7_day"))
    return b5h, b7d, entries


def quota_color(rem_pct: int) -> str:
    if rem_pct <= 10:
        return RED
    if rem_pct <= 25:
        return YELLOW
    return GREEN


def format_quota(data: dict[str, Any]) -> str:
    b5h, b7d, entries = extract_quota_buckets(data)
    items: list[str] = []
    for label, bucket in (("5h", b5h), ("7d", b7d)):
        if not bucket:
            continue
        pct = parse_remaining_pct(bucket)
        if pct is None:
            continue
        rem_secs = parse_remaining_seconds(bucket)
        dur = "" if (rem_secs == 0 and pct == 100) else format_duration(rem_secs)
        color = quota_color(pct)
        part = f"{DIM}{label}{RESET} {color}{pct}%{RESET}"
        if dur:
            part += f" {DIM}({dur}){RESET}"
        items.append(part)
    if items:
        return f" {DIM}·{RESET} ".join(items)

    # Fallback if neither 5h nor 7d keywords matched any enabled bucket
    fallback_pcts = [
        pct
        for _, bucket in entries
        for pct in (parse_remaining_pct(bucket),)
        if pct is not None
    ]
    if fallback_pcts:
        min_pct = min(fallback_pcts)
        return f"{DIM}min{RESET} {quota_color(min_pct)}{min_pct}%{RESET}"
    return ""


def format_context(data: dict[str, Any]) -> str:
    cw = data.get("context_window")
    if not isinstance(cw, dict):
        return ""
    pct: float | None = None
    if isinstance(cw.get("used_percentage"), (int, float)):
        pct = max(0.0, min(100.0, float(cw["used_percentage"])))
    elif isinstance(cw.get("used_tokens"), (int, float)) and isinstance(
        cw.get("context_window_size"), (int, float)
    ):
        size = cw["context_window_size"]
        if size > 0:
            pct = max(0.0, min(100.0, float(cw["used_tokens"]) / float(size) * 100.0))
    if pct is None:
        return ""
    if pct >= 80:
        color = RED
    elif pct >= 60:
        color = YELLOW
    else:
        color = WHITE
    return f"{DIM}ctx{RESET} {color}{pct:.1f}%{RESET}"


def _int_or_zero(value: Any) -> int:
    return int(value) if isinstance(value, (int, float)) and not isinstance(value, bool) else 0


def format_activity(data: dict[str, Any]) -> str:
    queued = max(0, _int_or_zero(data.get("pending_input_count")))
    bg_tasks = _int_or_zero(data.get("task_count"))
    if bg_tasks == 0:
        for key in ("background_tasks", "tasks"):
            seq = data.get(key)
            if isinstance(seq, list):
                bg_tasks = len(seq)
                break
    bg_tasks = max(0, bg_tasks)

    subagents = data.get("subagents")
    ag_active = 0
    ag_total = 0
    if isinstance(subagents, list):
        ag_total = len(subagents)
        for sub in subagents:
            if isinstance(sub, dict):
                st = str(sub.get("status") or sub.get("state") or "").strip().lower()
                if st not in _FINISHED_SUBAGENT_STATES:
                    ag_active += 1
            else:
                ag_active += 1

    q_part = f"{YELLOW}Q:{queued}{RESET}" if queued > 0 else f"{DIM}Q:0{RESET}"
    bg_part = f"{CYAN}bg:{bg_tasks}{RESET}" if bg_tasks > 0 else f"{DIM}bg:0{RESET}"
    if ag_total > ag_active:
        ag_label = f"ag:{ag_active}/{ag_total}"
    else:
        ag_label = f"ag:{ag_active}"
    ag_part = f"{CYAN}{ag_label}{RESET}" if ag_active > 0 else f"{DIM}{ag_label}{RESET}"

    parts = [q_part, bg_part, ag_part]

    agent_state = data.get("agent_state")
    if isinstance(agent_state, str):
        lower = agent_state.strip().lower()
        if any(kw in lower for kw in ("wait", "block", "approv", "question", "perm", "auth")):
            parts.insert(0, f"{YELLOW}⏳{agent_state.strip()}{RESET}")

    return f" {DIM}·{RESET} ".join(parts)


def main() -> None:
    raw = sys.stdin.read()
    if not raw.strip():
        return
    try:
        state = json.loads(raw)
    except json.JSONDecodeError:
        return
    if not isinstance(state, dict):
        return

    _report_rex_resume(state)

    segments: list[str] = []

    model_str = format_model(state.get("model"))
    if model_str:
        segments.append(f"{CYAN}{model_str}{RESET}")

    ctx_str = format_context(state)
    if ctx_str:
        segments.append(ctx_str)

    quota_str = format_quota(state)
    if quota_str:
        segments.append(quota_str)

    segments.append(format_activity(state))

    branch = get_branch(state)
    if branch:
        segments.append(f"{MAGENTA}{branch}{RESET}")

    cwd = format_cwd(state)
    if cwd:
        segments.append(f"{BLUE}{cwd}{RESET}")

    if segments:
        sys.stdout.write(SEP.join(segments) + "\n")


if __name__ == "__main__":
    main()

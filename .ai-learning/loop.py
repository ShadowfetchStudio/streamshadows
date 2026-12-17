#!/usr/bin/env python3
"""Validate the project's experiment log and choose the next test for each pass."""
import argparse
import fcntl
import json
import os
import subprocess
import tempfile
import math
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
PASSES = ("Destruction", "Reconstruction", "Acceleration", "Refinement", "Certification")
RANK = ("blocked", "regressed", "open", "pending", "passed")
FIELDS = {"round", "revision", "pass", "case", "status", "metric", "unit", "direction",
          "fixture", "value", "evidence", "lesson", "next", "check"}


def validate(rows):
    history = {}
    last = 0
    for number, row in enumerate(rows, 1):
        def require(condition, message):
            if not condition:
                raise ValueError(f"Record {number} — {message}")

        require(isinstance(row, dict) and set(row) == FIELDS, "unexpected or missing fields")
        require(all(isinstance(row[k], str) and row[k].strip() for k in FIELDS - {"round", "value"}),
                "provide text for all descriptive fields")
        current = row["round"]
        require(type(current) is int and current >= max(last, 1), "append rounds in order")
        last = current
        require(re.fullmatch(r"[a-f0-9]{7,40}", row["revision"]), "use a tested Git revision")
        require(row["pass"] in PASSES and row["status"] in RANK, "unknown pass or status")
        require(row["direction"] in ("lower", "higher"), "direction must be lower or higher")
        value = row["value"]
        require((value is None and row["status"] != "passed") or
                (type(value) in (float, int) and math.isfinite(value) and value >= 0),
                "use a finite nonnegative measurement or null for an unverified result")
        path = (HERE / row["evidence"]).resolve()
        require(path.parent == HERE and path.suffix == ".md" and path.is_file(), "cite a local learning note")
        series = history.setdefault((row["pass"], row["case"]), [])
        require(not series or current > series[-1]["round"], "duplicate case in a round")
        series.append(row)
    if {k[0] for k in history} != set(PASSES):
        raise ValueError("Include all five passes, marking missing evidence pending")
    return history


def conditions(row):
    return tuple(row[k] for k in ("metric", "unit", "fixture", "direction"))


def unresolved(series):
    outstanding = {}
    for row in series:
        key = conditions(row)
        if row["status"] == "blocked":
            outstanding[key] = row
        elif row["status"] == "passed" and row["value"] is not None:
            outstanding.pop(key, None)
    return outstanding.values()


def compare(series):
    latest = series[-1]
    # A changed fixture or unit starts a separate baseline. Never bridge a missing result.
    if len(series) < 2 or latest["value"] is None:
        return None
    previous = series[-2]
    if previous["value"] is None or conditions(previous) != conditions(latest):
        return None
    return latest["value"] - previous["value"]


def plan(history):
    tasks = []
    for series in history.values():
        row = series[-1]
        delta = compare(series)
        worse = delta is not None and (delta > 0 if row["direction"] == "lower" else delta < 0)
        status = row["status"]
        # Require a matched passing rerun to clear an earlier blocker. A missing,
        # renamed or incomparable trial cannot retire it.
        if unresolved(series):
            status = "blocked"
        if worse and RANK.index(status) > RANK.index("regressed"):
            status = "regressed"
        tasks.append((RANK.index(status), PASSES.index(row["pass"]), row["case"], row, delta))
    return sorted(tasks)


def draft(history, revision):
    number = max(series[-1]["round"] for series in history.values()) + 1
    return [row | {"round": number, "status": "pending", "value": None, "lesson": "",
                   "revision": revision, "evidence": ""} for _, _, _, row, _ in plan(history)]


def append_round(log, original, records):
    # Reject stale drafts and concurrent writers. The directory lock survives rename.
    fd = os.open(log.parent, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        if log.is_symlink() or log.read_text(encoding="utf-8") != original:
            raise ValueError("Log changed. Review it before importing.")
        old = [json.loads(line) for line in original.splitlines()]
        history = validate(old + records)
        number = old[-1]["round"] + 1
        incoming = {(r["pass"], r["case"]) for r in records}
        if incoming != set(history) or any(r["round"] != number for r in records):
            raise ValueError("Include each existing case once in the next round")
        text = original.rstrip("\n") + "\n" + "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in records)
        with tempfile.NamedTemporaryFile(dir=log.parent, mode="w", encoding="utf-8", delete=False) as tmp:
            tmp.write(text)
            tmp.flush()
            os.fsync(tmp.fileno())
        os.replace(tmp.name, log)
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="validate the log without scoring the app")
    mode.add_argument("--draft", action="store_true", help="write the next round to stdout with measurements cleared")
    mode.add_argument("--append", type=Path, help="validate and append a reviewed JSONL draft")
    args = parser.parse_args()
    try:
        log = HERE / "experiments.jsonl"
        original = log.read_text(encoding="utf-8")
        lines = original.splitlines()
        history = validate([json.loads(line) for line in lines])
        if args.draft:
            rev = subprocess.check_output(["git", "rev-parse", "--short", "HEAD"], cwd=HERE, text=True).strip()
            for row in draft(history, rev):
                print(json.dumps(row, ensure_ascii=False))
            return
        if args.append:
            records = [json.loads(line) for line in args.append.read_text(encoding="utf-8").splitlines()]
            append_round(log, original, records)
            print(f"Recorded {len(records)} cases. Review the diff before committing.")
            return
    except (ValueError, OSError, OverflowError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    tasks = plan(history)
    print(f"{len(lines)} observations, {len(tasks)} cases, {sum(t[0] == 0 for t in tasks)} blocked cases. See the Crucible review for release status.")
    if not args.check:
        for rank, _, case, row, delta in tasks:
            trend = "no matched comparison" if delta is None else f"change {delta:+g} {row['unit']}"
            observed = "unmeasured" if row["value"] is None else f"{row['value']:g} {row['unit']}"
            print(f"\n[{RANK[rank]}] {row['pass']} · {case} · round {row['round']}")
            print(f"  {row['metric']} · {observed} · {trend}")
            for blocker in unresolved(history[(row["pass"], case)]):
                print(f"  Blocked since round {blocker['round']} · {blocker['fixture']} · {blocker['evidence']}")
            for field in ("lesson", "next", "check", "evidence"):
                print(f"  {field.capitalize()} — {row[field]}")


if __name__ == "__main__":
    main()

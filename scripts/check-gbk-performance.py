#!/usr/bin/env python3
"""Measure the editor's GBK open path or compare two saved runs. Never update the baseline."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
from statistics import median
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
BASELINE = ROOT / "docs/performance/gbk-open.json"
TEST = ROOT / "Tests/NotepadMacTests/GBKOpenPerformanceTests.swift"
SIZES = ("4194180", "10485720", "52428735")


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def collect(logs):
    samples = {size: [] for size in SIZES}
    logs.mkdir(parents=True, exist_ok=True)
    for i in range(6):
        name = str(i) if i else "warmup"
        path = logs / (name + ".log")
        if not path.exists():
            cmd = ["swift", "test"] + (["--skip-build"] if i else []) + ["--filter", "gbkNovelOpen"]
            with path.open("x") as f:
                subprocess.run(cmd, cwd=ROOT, env=dict(os.environ, GBK_OPEN_EXTENDED="1"),
                               stdout=f, stderr=subprocess.STDOUT, check=True)
        log = path.read_text()
        rows = re.findall(r"GBK editor open \((\d+) bytes\): ([\d.]+) seconds", log)
        if tuple(size for size, _ in rows) != SIZES or "Test gbkNovelOpen() passed" not in log:
            raise ValueError(f"Missing or failed GBK cases in {path}")
        if i:
            for size, value in rows:
                samples[size].append(float(value))
    return {
        "date": datetime.date.today().isoformat(),
        "base_commit": output("git", "rev-parse", "HEAD"),
        "codec_sha256": hashlib.sha256((ROOT / "Sources/NotepadMacCore/TextFileCodec.swift").read_bytes()).hexdigest(),
        "environment": {
            "cpu": output("sysctl", "-n", "machdep.cpu.brand_string"),
            "macOS": output("sw_vers", "-productVersion"),
            "swift": output("swift", "--version"),
            "configuration": "debug",
            "test_sha256": hashlib.sha256(TEST.read_bytes()).hexdigest(),
        },
        "seconds_by_bytes": samples,
    }


def compare(previous, current):
    if previous["environment"] != current["environment"]:
        sys.exit("环境或用例不同。请在同一环境用相同用例复测上次通过的代码。")
    for run in (previous, current):
        if set(run["seconds_by_bytes"]) != set(SIZES):
            sys.exit("场景不完整或规模发生变化")
    passed = True
    for size in SIZES:
        values = [run["seconds_by_bytes"][size] for run in (previous, current)]
        if any(len(row) != 5 or not all(0 < x < float("inf") for x in row) for row in values):
            sys.exit("每个场景需要五个有效样本")
        old, new = map(median, values)
        print(f"{size} bytes: {old:.6f}s -> {new:.6f}s ({new/old-1:+.2%})")
        passed &= new <= old
    return passed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, default=BASELINE)
    parser.add_argument("--report", type=Path, help="compare an existing report without running tests")
    args = parser.parse_args()
    if args.report:
        report = json.loads(args.report.read_text())
    else:
        (ROOT / ".build").mkdir(exist_ok=True)
        logs = Path(tempfile.mkdtemp(prefix="gbk-perf.", dir=ROOT / ".build"))
        print(logs, flush=True)
        report = collect(logs)
        (logs / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    if not compare(json.loads(args.baseline.read_text()), report):
        sys.exit("存在性能退化，禁止下调基线。")

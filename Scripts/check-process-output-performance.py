#!/usr/bin/env python3
"""Compare exact pre/post ProcessRunner sources on local synthetic output.

macOS hosted native runner only. No user media, internet or app settings.
Each process is freshly launched: warm file-system cache, cold process.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
BASE = "af3d349fd56cfadb5dc99d10fe5ff82def138a56"
RUNNER = "MKVStudio/Core/Services/ProcessRunner.swift"
HARN = ROOT / "Performance/ProcessOutputBenchmark.swift"
PAIRS = 5
PREFIX = "[Ранний вывод сокращён]\n".encode()


def create_fixtures(folder):
    # Distinct UTF-8 and ASCII lines with real CR/LF separators. No pathological
    # overlong partial lines here: the full integration suite covers those.
    metadata = b"".join(
        f'{{"track":{i},"title":"Synthetic \u041f\u0440\u0438\u043c\u0435\u0440 {i:06d}","duration":123.45,"codec":"synthetic","padding":"0123456789abcdef"}}\n'.encode()
        for i in range(35_000))
    entries = []
    diagnostics = bytearray()
    progress = None
    for i in range(60_000):
        line = f"Diagnostic {i:06d}: synthetic \u0441\u0442\u0440\u043e\u043a\u0430 data 0123456789abcdef"
        diagnostics.extend(line.encode())
        diagnostics.extend((b"\r\n", b"\n", b"\r")[i % 3])
        entries.append(line)
        if i % 20 == 0:
            progress = f"#GUI#progress {i % 101}%"
            diagnostics.extend(progress.encode() + b"\r")
    # Last progress and final unterminated diagnostic exercise finish().
    progress = "#GUI#progress 100%"
    diagnostics.extend(progress.encode() + b"\r")
    entries.append("final diagnostic without newline")
    diagnostics.extend(entries[-1].encode())
    # Independent expected mailbox: suffix of ordinary lines with total
    # <=100,000 UTF-8 bytes, followed by latest progress slot.
    kept = []
    budget = 100_000
    for line in reversed(entries):
        size = len(line.encode())
        if size > budget:
            break
        kept.append(line)
        budget -= size
    expected_mailbox = list(reversed(kept)) + [progress]
    cases = {}
    for mode, data, limit, mailbox in [
        ("metadata", metadata, 32 * 1024 * 1024, []),
        ("diagnostics", bytes(diagnostics), 256 * 1024, expected_mailbox)
    ]:
        path = folder / (mode + ".txt")
        path.write_bytes(data)
        # ProcessRunner decodes the trailing bounded byte capture as UTF-8.
        expected = (PREFIX if len(data) > limit else b"") + data[-limit:].decode("utf-8", errors="replace").encode()
        cases[mode] = (path, limit, expected, mailbox)
    return cases


def build(folder):
    before = folder / "BeforeProcessRunner.swift"
    before.write_bytes(subprocess.check_output(
        ["git", "show", f"{BASE}:{RUNNER}"], cwd=ROOT))
    result = {}
    for label, src in [("before", before), ("after", ROOT / RUNNER)]:
        binary = folder / (label + "-benchmark")
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library",
                        "-O", "-module-cache-path", str(folder / "modules"),
                        str(src), str(HARN), "-o", str(binary)], check=True, timeout=120)
        result[label] = binary
    return result


def time_stat(stderr, label):
    match = re.search(r"^\s*(\d+)\s+" + re.escape(label) + r"\s*$", stderr, flags=re.M)
    return int(match.group(1)) if match else None


def run(folder, binary, mode, case, tag):
    payload, limit, expected, expected_mailbox = case
    payload.read_bytes()  # warm the disk cache before each sample
    dest = folder / tag
    dest.mkdir()
    completed = subprocess.run(["/usr/bin/time", "-l", str(binary), mode, str(payload),
                                str(limit), str(dest)], text=True, capture_output=True,
                               check=True, timeout=90, env={**os.environ, "LC_ALL": "C"})
    report = json.loads(completed.stdout)
    output = (dest / "output.bin").read_bytes()
    mailbox = json.loads((dest / "mailbox.json").read_bytes())
    if report["exit_code"] != 0 or output != expected or mailbox != expected_mailbox:
        raise RuntimeError(f"{mode} {tag}: exact result/reference parity failed")
    report.update({
        "max_rss_bytes_time_l": time_stat(completed.stderr, "maximum resident set size"),
        "peak_footprint_bytes_time_l": time_stat(completed.stderr, "peak memory footprint"),
        "output_sha256": hashlib.sha256(output).hexdigest(),
        "mailbox_sha256": hashlib.sha256(
            json.dumps(mailbox, ensure_ascii=False, separators=(",", ":")).encode()).hexdigest()
    })
    # Explicitly compare exact outputs with independent reference; checksums
    # retained for audit. Delete trial data, preserving only measurement facts.
    for file in (dest / "output.bin", dest / "mailbox.json"):
        file.unlink()
    dest.rmdir()
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("Native macOS Swift benchmark required")
    if args.report.exists():
        parser.error("Refusing to overwrite previous benchmark report")
    report = {
        "baseline": BASE,
        "candidate": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip(),
        "pairs": PAIRS,
        "swift": subprocess.check_output(["xcrun", "swift", "--version"], text=True).strip(),
        "sw_vers": subprocess.check_output(["sw_vers"], text=True).strip(),
        "architecture": subprocess.check_output(["uname", "-m"], text=True).strip(),
        "scenarios": {},
        "scope": "Actual ProcessRunner Release Swift code; synthetic local cat payload; process peak includes result serialization"
    }
    with tempfile.TemporaryDirectory(prefix="mkvstudio-process-bench-") as temp:
        folder = Path(temp)
        cases = create_fixtures(folder)
        binaries = build(folder)
        for mode, case in cases.items():
            sample = {"payload_bytes": case[0].stat().st_size, "limit": case[1], "trials": []}
            for label in ("before", "after"):
                run(folder, binaries[label], mode, case, mode + "-" + label + "-warmup")
            for i in range(PAIRS):
                order = ("before", "after") if i % 2 == 0 else ("after", "before")
                pair = {"order": list(order)}
                for label in order:
                    pair[label] = run(folder, binaries[label], mode, case, f"{mode}-{i}-{label}")
                for key in ("output_sha256", "mailbox_sha256", "exit_code", "output_bytes", "mailbox_entries"):
                    if pair["before"][key] != pair["after"][key]:
                        raise RuntimeError(f"{mode} {key} before/after mismatch")
                sample["trials"].append(pair)
            for key in ("wall_s", "wrapper_cpu_s", "child_cpu_s",
                        "max_rss_bytes_time_l", "peak_footprint_bytes_time_l"):
                sample[key] = {}
                for label in ("before", "after"):
                    values = [trial[label][key] for trial in sample["trials"]]
                    sample[key][label] = ({"median": statistics.median(values),
                                           "min": min(values), "max": max(values)}
                                          if all(value is not None for value in values) else None)
            report["scenarios"][mode] = sample
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("PASS: exact ProcessRunner capture, exit status, and mailbox parity in every warm-up and paired trial")
    for mode, data in report["scenarios"].items():
        print(mode, json.dumps({key: value for key, value in data.items() if key != "trials"}, ensure_ascii=False))


if __name__ == "__main__":
    main()

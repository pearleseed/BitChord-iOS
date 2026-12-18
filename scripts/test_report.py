"""Summarize one offline XCTest run. Keep cases and individual attempts separate."""
import hashlib
import json
import os
import re
import subprocess
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path


def attempts(lines):
    # Capture raw XCTest and Swift Testing output before xcbeautify buffers or reformats retries.
    # Simulator stderr can end mid-line just before a complete test result line.
    xctest_case = re.compile(r"Test Case '-\[([^ ]+) ([^\]]+)\]' (passed|failed|skipped)\b")
    swift_testing_xc = re.compile(r"Test Case '([^-\'][^']*)' (passed|failed|skipped)\b")
    swift_testing_cli = re.compile(
        r'^[✔✘◇↷] Test (?:"(.+?)"|(\S+)) (?:with \d+ test cases? )?(passed|failed|skipped)\b'
    )
    parallel_case = re.compile(r"Test case '(.+?)' (passed|failed|skipped) on '")
    parallel = {}
    records = {}
    for line in lines:
        for match in xctest_case.finditer(line):
            if match.start() and not re.match(r" \([\d.,]+ seconds\)\.", line[match.end():]):
                continue
            suite, method, outcome = match.groups()
            identifier = suite.replace(".", "/") + "/" + method
            records.setdefault(identifier, []).append(outcome)
        for match in swift_testing_xc.finditer(line):
            if match.start() and not re.match(r" \([\d.,]+ seconds\)\.", line[match.end():]):
                continue
            raw_name, outcome = match.groups()
            identifier = raw_name.removesuffix("()").replace(".", "/")
            records.setdefault(identifier, []).append(outcome)
        for match in parallel_case.finditer(line):
            name, outcome = match.groups()
            identifier = name.removesuffix("()").replace(".", "/")
            results = parallel.setdefault(identifier, [])
            # Parallel Xcode prints one row per argument without the argument value.
            # Match the parent test in xcresult and keep the worst outcome.
            if name.endswith(":)") and results:
                priority = {"skipped": 0, "passed": 1, "failed": 2}
                results[0] = max(results[0], outcome, key=priority.get)
            else:
                results.append(outcome)
        for match in swift_testing_cli.finditer(line):
            quoted_name, bare_name, outcome = match.groups()
            identifier = (quoted_name or bare_name).removesuffix("()").replace(".", "/")
            records.setdefault(identifier, []).append(outcome)
    return records or parallel


def case_results(nodes):
    cases = {}
    seconds = 0.0

    def visit(node, bundle):
        nonlocal seconds
        kind = node["nodeType"]
        if kind.lower().endswith("test bundle"):
            bundle = node["name"]
        if kind == "Test Case":
            identifier = (node.get("nodeIdentifier") or node.get("name", "")).removesuffix("()")
            cases[f"{bundle}/{identifier}"] = node["result"]
            seconds += node.get("durationInSeconds", 0)
        for child in node.get("children", []):
            visit(child, bundle)

    for root in nodes:
        visit(root, "")
    return cases, seconds


def digests(cases):
    def digest(names):
        return hashlib.sha256("\n".join(sorted(names)).encode()).hexdigest()
    return digest(cases), digest(key for key, outcome in cases.items() if outcome == "Skipped")


def attempt_warning(cases, records):
    # Parallel Xcode omits the bundle. Resolve only unambiguous short names.
    by_suffix = {}
    for identifier in cases:
        short = identifier.partition("/")[2]
        by_suffix[short] = identifier if short not in by_suffix else None
    records = {key if key in cases else by_suffix.get(key) or key: outcomes
               for key, outcomes in records.items()}
    missing = cases.keys() - records.keys()
    if missing:
        return f"Attempt log incomplete for {len(missing)} cases. Retry counts may be understated."
    if records.keys() != cases.keys() or any(
            records[key][-1] != result.lower() for key, result in cases.items()):
        return "Attempt log inconsistent with result bundle. Inspect individual outcomes."
    return ""


def stage_summary(stages, lines):
    timings = {}
    for row in stages:
        name, start, end, status = row.split()
        timings[name] = (int(start), int(end), status)
    rows = ["| Stage | Elapsed | Exit |", "| --- | ---: | ---: |"]
    for name in ("boot", "build", "audio", "fallback", "ready", "test"):
        if name in timings:
            start, end, status = timings[name]
            rows.append(f"| {name} | {end-start}s | {status} |")
        else:
            rows.append(f"| {name} | — | — |")
    first = "—"
    startup = "—"
    if "test" in timings:
        for line in lines:
            match = re.match(r"Test Suite '.*?' started at (\d+-\d+-\d+ [\d:]+\.\d+)", line)
            if match:
                timestamp = datetime.fromisoformat(match[1]).timestamp()
                first = f"{timestamp - timings['test'][0]:.1f}s"
                if "build" in timings and "boot" in timings:
                    start = min(timings["boot"][0], timings["build"][0])
                    startup = f"{timestamp - start:.1f}s"
                break
    rows.append(f"\nTime from test command to first suite (approximate) — {first}")
    rows.append(f"\nTime from start of build or boot to first suite (approximate) — {startup}")
    return "\n".join(rows)


def read_lines(path):
    return path.read_text(errors="replace").splitlines() if path.exists() else []


def run_summary(run):
    # Actions only knows runner cleanup and queue times after the job ends.
    def delta(start, end):
        def parse(value):
            return datetime.fromisoformat(value.replace("Z", "+00:00"))
        if not start or not end or start.startswith("0001-") or end.startswith("0001-"):
            return "—"
        seconds = int((parse(end) - parse(start)).total_seconds())
        return f"{seconds}s" if seconds >= 0 else "—"

    rows = ["| Job | Result | From trigger to start | Runner |", "| --- | --- | ---: | ---: |"]
    for job in run["jobs"]:
        queue = delta(run["createdAt"], job["startedAt"])
        elapsed = delta(job["startedAt"], job["completedAt"])
        rows.append(f"| {job['name']} | {job['conclusion']} | {queue} | {elapsed} |")
    rows.append(f"\nTrigger to verdict — {delta(run['createdAt'], run['updatedAt'])}")
    return "\n".join(rows)


def main():
    if sys.argv[1:] == ["--run"]:
        print(run_summary(json.load(sys.stdin)))
        return 0
    directory = Path(os.environ["RUNNER_TEMP"])
    lines = read_lines(directory / "xctest.log")
    print("## BitChord · full offline plan")
    for name in ("GITHUB_SHA", "RUNNER_OS", "RUNNER_ARCH", "DEVELOPER_DIR",
                 "SIM_NAME", "SIM_UDID", "TRIAL", "PACKAGE_CACHE"):
        print(f"- {name} `{os.getenv(name) or '—'}`")
    print()
    print(stage_summary(read_lines(directory / "stages.txt"), lines))
    records = attempts(lines)
    if records:
        counts = Counter(result for results in records.values() for result in results)
        print(f"\n{sum(counts.values())} completed attempts · {len(records)} unique IDs · "
              f"{sum(counts.values())-len(records)} retries · {counts['failed']} failed attempts")
        for name, outcomes in records.items():
            if "failed" in outcomes or len(outcomes) > 1:
                print(f"- `{name}` {' → '.join(outcomes)}")
    else:
        print("\nAttempt data unavailable.")

    bundle = directory / "BitChord.xcresult"
    if not bundle.exists():
        print("\nNo result bundle available.")
        return 1 if os.getenv("TEST_OUTCOME") == "success" else 0
    data = subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                    "tests", "--path", str(bundle)])
    cases, seconds = case_results(json.loads(data)["testNodes"])
    targets = Counter(key.split("/")[0] for key in cases)
    outcomes = Counter(cases.values())
    digest, skipped = digests(cases)
    warning = attempt_warning(cases, records)
    if warning:
        print(f"\n**{warning}**")
    print(f"\n{len(targets)} targets · {len(cases)} unique cases · "
          f"{outcomes['Skipped']} skipped · {outcomes['Failed']} failed · "
          f"{seconds:.2f}s summed case time")
    print(f"\nTest ID SHA-256 `{digest}`")
    print(f"\nSkipped ID SHA-256 `{skipped}`")
    print("\n" + " · ".join(f"{name} {targets[name]}" for name in sorted(targets)))
    plan = json.loads(Path("App/BitChord.xctestplan").read_text())
    missing = {entry["target"]["name"] for entry in plan["testTargets"]} - targets.keys()
    if missing:
        print("\nMissing test targets — " + ", ".join(sorted(missing)))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

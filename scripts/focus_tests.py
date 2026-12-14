#!/usr/bin/env python3
"""Run exact target[/suite[/test]] selections together and verify each selection."""
import argparse
import re
import subprocess
import sys
import time
from collections import Counter
from pathlib import Path

from test_report import attempts


def command(platform, selectors):
    if platform == "sim":
        return ["scripts/sim-test.sh", *("-only-testing:" + item for item in selectors)]
    # SwiftPM matches Target.Suite/test. Anchor both ends to avoid similarly named cases.
    patterns = []
    for item in selectors:
        name = item.replace("/", ".", 1)
        patterns.append("^" + re.escape(name) + [r"\.", "/", "$"][item.count("/")])
    return ["scripts/kit-test.sh", "--filter", "|".join(patterns)]


def selected(records, selector):
    return {name: results for name, results in records.items()
            if name == selector or name.startswith(selector + "/")}


def verified(records, selector):
    results = selected(records, selector)
    outcomes = {result for values in results.values() for result in values}
    return "passed" in outcomes and "failed" not in outcomes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=["kit", "sim"])
    parser.add_argument("selectors", nargs="+", metavar="Target[/Suite[/test]]")
    args = parser.parse_args()
    for item in args.selectors:
        if not re.fullmatch(r"\w+(/\w+){0,2}", item):
            parser.error(f"Expected Target[/Suite[/test]], got {item!r}")

    start = time.monotonic()
    def stream(lines):
        for line in lines:
            print(line, end="")
            yield line

    with subprocess.Popen(command(args.platform, args.selectors), cwd=Path(__file__).resolve().parents[1],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace") as proc:
        records = attempts(stream(proc.stdout))
        status = proc.wait()

    print(f"\nFocused {args.platform} run · {time.monotonic()-start:.2f}s")
    for item in args.selectors:
        matches = selected(records, item)
        counts = Counter(result for results in matches.values() for result in results)
        suites = sorted({name.rsplit("/", 1)[0] for name in matches})
        print(f"{item} — {len(matches)} selected, {counts['passed']} passed, "
              f"{counts['skipped']} skipped, {counts['failed']} failed")
        print("  " + (", ".join(suites) if suites else "No matches"))
        if not verified(records, item):
            print(f"Unverified selection — {item}", file=sys.stderr)
            status = status or 1
    return status


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Report phase progress from the T01–T50 checkboxes in docs/PORTING.md."""

import re
from pathlib import Path

DOCS = Path(__file__).resolve().parents[1] / "docs"
PLANS = DOCS / "superpowers/plans"


def report(checklist, roadmap):
    status = {}
    for mark, task in re.findall(r"^- \[([ xX])\].*?\[(T\d+)\]\(", checklist, re.M):
        if task in status:
            raise ValueError(f"Repeated checklist entry for {task}")
        status[task] = mark.lower() == "x"

    lines = []
    assigned = set()
    for name, sequence in re.findall(
        r"^\| \[(\d+ · [^\]]+)\]\(phases/[^)]+\) \| ([^|]+) \|", roadmap, re.M
    ):
        tasks = re.findall(r"T\d+", sequence)
        if not tasks:
            raise ValueError(f"Missing tasks in {name}")
        for task in tasks:
            if task in assigned:
                raise ValueError(f"Repeated phase assignment for {task}")
            if task not in status:
                raise ValueError(f"No checklist entry for {task}")
            assigned.add(task)
        remaining = [task for task in tasks if not status[task]]
        count = len(tasks) - len(remaining)
        lines.append(f"{name:<39} {count}/{len(tasks)}  {' '.join(remaining) or 'Complete'}")

    if not lines or assigned != status.keys():
        raise ValueError(f"Check roadmap format and unassigned tasks {sorted(status.keys() - assigned)}")
    done = sum(status.values())
    return "\n".join([f"{done}/{len(status)} tasks closed · {len(status) - done} open", "", *lines])


if __name__ == "__main__":
    try:
        print(report(
            (DOCS / "PORTING.md").read_text(encoding="utf-8"),
            (PLANS / "2026-12-12-feature-checklist.md").read_text(encoding="utf-8"),
        ))
    except ValueError as error:
        raise SystemExit(str(error))

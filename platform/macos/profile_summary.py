"""Prints where the main thread's time went, from the text that macOS's `sample` writes. speed_test.sh uses it.

Usage: python3 profile_summary.py <file> [<lines>]
"""

import re
import sys
from collections import Counter

ENTRY = re.compile(r"^(?P<depth>[ +!:|]*)(?P<count>\d+) (?P<name>.+?)  \(in (?P<binary>[^)]+)\)")
IDLE = "mach_msg2_trap"


def main_thread(lines):
    """The depth, samples, name and binary of each call of the main thread."""
    inside = False
    for line in lines:
        if re.match(r"^\s+\d+ Thread_", line):
            inside = "main" in line.lower()
        elif line.startswith("Total number"):
            return
        elif inside and (found := ENTRY.match(line)):
            yield len(found["depth"]), int(found["count"]), found["name"], found["binary"]


def summary(lines):
    calls = list(main_thread(lines))
    total = max((count for _, count, _, _ in calls), default=0)
    idle = sum(count for _, count, name, _ in calls if name == IDLE)
    times = Counter()
    above = []
    for depth, count, name, binary in calls:
        while above and above[-1][0] >= depth:
            above.pop()
        # A function that calls itself counts once.
        if all(name != other for _, other in above):
            times[f"{name[:140]} ({binary})"] += count
        above.append((depth, name))
    return total, total - idle, times


if __name__ == "__main__":
    with open(sys.argv[1], encoding="utf-8", errors="replace") as file:
        total, busy, times = summary(file)
    print(f"The main thread was busy in {busy} of {total} samples")
    shown = [(name, count) for name, count in times.most_common() if count <= busy * 0.98]
    for name, count in shown[: int(sys.argv[2]) if len(sys.argv) > 2 else 60]:
        print(f"{count / max(1, busy):5.0%}  {name}")

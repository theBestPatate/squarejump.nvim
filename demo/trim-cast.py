#!/usr/bin/env python3
"""Trim the dead air at both ends of an asciinema cast.

A recording made by "start the shell, type nvim, ... , :qa!, exit" is mostly
shell: the prompt, the typed command, and the exit sequence. None of that shows
anything about the thing being demoed, and it costs the viewer several seconds.

This keeps only the span where the full-screen program owns the terminal, i.e.
from the alternate-screen switch on to the one that gives the terminal back, and
rebases the timestamps so the cast starts at 0.

    ./trim-cast.py demo/x.cast            rewrite in place
    ./trim-cast.py --dry-run demo/*.cast  report what would be cut
    ./trim-cast.py --max-idle 2 demo/*.cast

Exit status is 0 when every file was trimmed (or skipped with a reason), 1 when
at least one file could not be parsed.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

ENTER = "\x1b[?1049h"
LEAVE = "\x1b[?1049l"


def load(path: Path):
    lines = [l for l in path.read_text().splitlines() if l.strip()]
    header = json.loads(lines[0])
    events = []
    for line in lines[1:]:
        try:
            ev = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(ev, list) and len(ev) >= 3:
            events.append(ev)
    return header, events


def trim(path: Path, max_idle: float | None, dry: bool) -> str:
    header, events = load(path)
    if not events:
        return f"{path.name}: no events, skipped"

    total = events[-1][0] or 1.0
    start = next((i for i, e in enumerate(events) if ENTER in e[2]), None)
    if start is not None:
        stop = next((i for i, e in enumerate(events) if i > start and LEAVE in e[2]), None)
        if stop is None:
            return f"{path.name}: no exit from the alternate screen, left alone"
    else:
        # Shell demos have no alternate screen. Cut at the screen clear that
        # follows the prompt/PS1 set-up, and at the final typed "exit".
        clears = [i for i, e in enumerate(events)
                  if e[0] <= max(5.0, total * 0.25) and ("\x1b[H\x1b[J" in e[2] or "\x1b[2J" in e[2])]
        exits = [i for i, e in enumerate(events)
                 if e[0] >= total * 0.7 and e[2].lstrip().startswith("exit")]
        if not clears and not exits:
            return f"{path.name}: nothing to trim (no screen clear, no trailing exit)"
        start = clears[-1] if clears else 0
        stop = exits[0] if exits else len(events)

    kept = events[start:stop]
    # drop the shell prefix inside the first kept event, but keep its timestamp
    t0 = kept[0][0]
    head = kept[0][2]
    if ENTER in head:
        kept[0] = [t0, kept[0][1], head[head.index(ENTER):]]
    out = []
    prev = 0.0
    for ev in kept:
        t = round(max(0.0, ev[0] - t0), 3)
        if max_idle is not None and t - prev > max_idle:
            t = round(prev + max_idle, 3)
        out.append([t, ev[1], ev[2]])
        prev = t

    original = kept[-1][0] - t0
    if dry:
        return (f"{path.name}: would keep {len(out)} events, "
                f"{original:.1f}s (was {events[-1][0]:.1f}s)")

    with path.open("w") as fh:
        fh.write(json.dumps(header) + "\n")
        for ev in out:
            fh.write(json.dumps(ev) + "\n")
    return f"{path.name}: {len(out)} events, {prev:.1f}s (was {events[-1][0]:.1f}s)"


def main(argv: list[str]) -> int:
    args = argv[1:]
    dry = "--dry-run" in args
    args = [a for a in args if a != "--dry-run"]
    max_idle = None
    if "--max-idle" in args:
        i = args.index("--max-idle")
        max_idle = float(args[i + 1])
        del args[i:i + 2]
    files = [Path(a) for a in args]
    if not files:
        print("usage: trim-cast.py [--dry-run] [--max-idle N] file.cast ...", file=sys.stderr)
        return 2
    rc = 0
    for path in files:
        try:
            print(trim(path, max_idle, dry))
        except Exception as exc:  # noqa: BLE001 - report and keep going
            print(f"{path.name}: FAILED {exc}", file=sys.stderr)
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))

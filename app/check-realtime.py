#!/usr/bin/env python3
"""Fail when the real-time audio path grows a non-real-time construct.

The IOProc and the sample loop it calls run on an audio thread. They may use
preallocated buffers, arithmetic and atomics; they may not allocate, lock, log,
format strings or touch AppKit. This is a static guard, not a proof: it parses
the named functions and rejects a denylist of constructs, so a future edit that
reintroduces logging or a String fails the build instead of shipping.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FILES = {
    "app/Sources/AudioChannel.swift": ["audioChannelIOProc"],
    "app/Sources/PermissionProbe.swift": ["permissionProbeIOProc"],
    "app/Sources/RealtimeDSP.swift": ["render"],
}

FORBIDDEN = [
    "Log",
    "print",
    "String",
    "NSString",
    "NSObject",
    "NSImage",
    "NSRunningApplication",
    "DispatchQueue",
    "Timer",
    "NotificationCenter",
    "os_log",
    "Logger",
    "malloc",
    "calloc",
    "realloc",
    "free",
    "allocate",
    "Array",
    "Dictionary",
    "Set",
    "assert",
    "precondition",
    "fatalError",
    "try",
    "throw",
    "await",
    "Task",
    "lock",
    "Lock",
    "synchronized",
]


def strip_comments(source: str) -> str:
    """Blank out comments while preserving length and newlines."""
    out: list[str] = []
    index = 0
    length = len(source)
    while index < length:
        char = source[index]
        following = source[index + 1] if index + 1 < length else ""
        if char == "/" and following == "/":
            while index < length and source[index] != "\n":
                out.append(" ")
                index += 1
        elif char == "/" and following == "*":
            depth = 1
            out.append(" ")
            out.append(" ")
            index += 2
            while index < length and depth > 0:
                if source[index] == "/" and index + 1 < length and source[index + 1] == "*":
                    depth += 1
                    out.append(" ")
                    out.append(" ")
                    index += 2
                elif source[index] == "*" and index + 1 < length and source[index + 1] == "/":
                    depth -= 1
                    out.append(" ")
                    out.append(" ")
                    index += 2
                else:
                    out.append("\n" if source[index] == "\n" else " ")
                    index += 1
        else:
            out.append(char)
            index += 1
    return "".join(out)


def function_body(source: str, name: str) -> str | None:
    match = re.search(rf"\bfunc\s+{re.escape(name)}\s*\(", source)
    if match is None:
        return None

    start = source.find("{", match.end())
    if start < 0:
        return None

    depth = 0
    for index in range(start, len(source)):
        char = source[index]
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return source[start : index + 1]
    return None


def blank_strings(source: str) -> tuple[str, int]:
    """Replace string literal contents with spaces and count the literals."""
    out: list[str] = []
    index = 0
    length = len(source)
    count = 0
    while index < length:
        if source[index] != '"':
            out.append(source[index])
            index += 1
            continue

        count += 1
        delimiter = '"""' if source.startswith('"""', index) else '"'
        out.append(delimiter)
        index += len(delimiter)
        while index < length:
            if source.startswith(delimiter, index):
                out.append(delimiter)
                index += len(delimiter)
                break
            if source[index] == "\\" and index + 1 < length:
                out.append(" ")
                out.append(" ")
                index += 2
                continue
            out.append("\n" if source[index] == "\n" else " ")
            index += 1
    return "".join(out), count


def main() -> int:
    failed = False

    for relative, names in FILES.items():
        path = ROOT / relative
        if not path.is_file():
            print(f"check-realtime: missing {relative}", file=sys.stderr)
            failed = True
            continue

        source = strip_comments(path.read_text())
        for name in names:
            body = function_body(source, name)
            if body is None:
                print(
                    f"check-realtime: {relative} has no function named {name}",
                    file=sys.stderr,
                )
                failed = True
                continue

            without_strings, string_count = blank_strings(body)
            if string_count:
                print(
                    f"check-realtime: {relative} {name} contains a string literal",
                    file=sys.stderr,
                )
                failed = True

            for token in FORBIDDEN:
                if re.search(rf"\b{re.escape(token)}\b", without_strings):
                    print(
                        f"check-realtime: {relative} {name} uses {token!r}, "
                        "which is not allowed on the audio thread",
                        file=sys.stderr,
                    )
                    failed = True

    if failed:
        print(
            "check-realtime: keep the IOProc to preallocated buffers, arithmetic "
            "and atomics; move everything else to the main thread",
            file=sys.stderr,
        )
        return 1

    print("check-realtime: IOProc and sample loop are free of non-real-time constructs")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

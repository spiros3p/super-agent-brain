#!/usr/bin/env python3
"""Tiny wordcount CLI for the demo fixture. Stdlib only.

Planted bug: count_lines is off by one (subtracts 1). The demo's stubbed
executor fixes that single line; test_cli.py fails until then.
"""
import sys


def count_lines(text):
    return len(text.splitlines()) - 1  # BUG: off-by-one, fix me


def count_words(text):
    return len(text.split())


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    if len(argv) != 1:
        print("usage: cli.py FILE", file=sys.stderr)
        return 2
    with open(argv[0], encoding="utf-8") as fh:
        text = fh.read()
    print("%d %d" % (count_lines(text), count_words(text)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

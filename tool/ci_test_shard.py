#!/usr/bin/env python3
"""Deterministic round-robin Flutter test shard runner for CI and local runs.

Distributes sorted `test/**/*_test.dart` files across shards using modulo slicing
(`files[shard - 1 :: total]`) so heavy feature directories stay evenly balanced.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path


def append_summary(markdown: str) -> None:
    summary_path = os.environ.get('GITHUB_STEP_SUMMARY')
    if not summary_path:
        return
    with Path(summary_path).open('a', encoding='utf-8') as handle:
        handle.write(markdown)
        if not markdown.endswith('\n'):
            handle.write('\n')


def main() -> int:
    parser = argparse.ArgumentParser(description='Run a Flutter test shard.')
    parser.add_argument('--shard', type=int, required=True, help='1-based shard index')
    parser.add_argument('--total', type=int, required=True, help='Total shard count')
    parser.add_argument(
        '--concurrency',
        type=int,
        default=2,
        help='flutter test -j concurrency (default: 2)',
    )
    args = parser.parse_args()

    if args.total < 1 or not (1 <= args.shard <= args.total):
        parser.error(f'--shard must be within 1..{args.total}')

    all_files = sorted(
        p.as_posix() for p in Path('test').rglob('*_test.dart') if p.is_file()
    )
    shard_files = all_files[args.shard - 1 :: args.total]
    print(
        f'Shard {args.shard}/{args.total}: running {len(shard_files)} '
        f'of {len(all_files)} test files (concurrency={args.concurrency})',
        flush=True,
    )
    if not shard_files:
        return 0

    cmd = [
        'flutter',
        'test',
        '--no-pub',
        '-j',
        str(args.concurrency),
        '--reporter',
        'compact',
        *shard_files,
    ]
    proc = subprocess.run(cmd, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    raw_output = proc.stdout or ''
    normalized_lines = [
        line.strip()
        for line in raw_output.replace('\r', '\n').splitlines()
        if line.strip()
    ]

    summary_line = normalized_lines[-1] if normalized_lines else ''
    m_pass = re.search(r'\+(\d+)', summary_line)
    m_skip = re.search(r'~(\d+)', summary_line)
    m_fail = re.search(r'-(\d+)', summary_line)
    passed = int(m_pass.group(1)) if m_pass else 0
    skipped = int(m_skip.group(1)) if m_skip else 0
    failed = int(m_fail.group(1)) if m_fail else 0

    if proc.returncode != 0:
        # Print full details on failure so GitHub Actions logs show exact traces.
        sys.stdout.write(raw_output)
        if not raw_output.endswith('\n'):
            sys.stdout.write('\n')
        sys.stdout.flush()
    else:
        print(summary_line, flush=True)

    status = 'passed' if proc.returncode == 0 else 'failed'
    append_summary(
        f'### Flutter Test Shard {args.shard}/{args.total} ({status})\n\n'
        f'| Files | Passed | Skipped | Failed |\n'
        f'| --- | --- | --- | --- |\n'
        f'| `{len(shard_files)}` | `+{passed}` | `~{skipped}` | `-{failed}` |\n'
    )
    return proc.returncode


if __name__ == '__main__':
    raise SystemExit(main())

#!/usr/bin/env python3
"""Repository static analysis gate for local development and GitHub Actions.

Runs `flutter analyze` and fails on:
- Any `error` diagnostic.
- Any `warning` or `info` outside the documented baseline exceptions
  (Flutter 3.47+ `package:flutter/material.dart` deprecation notices and
  pre-existing `riverpod_lint` advisory rules).
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from collections import Counter
from pathlib import Path

BASELINE_RIVERPOD_CODES = frozenset(
    {
        'provider_dependencies',
        'scoped_providers_should_specify_dependencies',
        'only_use_keep_alive_inside_keep_alive',
        'avoid_public_notifier_properties',
    }
)

DIAGNOSTIC_RE = re.compile(
    r'^\s*(error|warning|info)\s+[•\-]\s+(.+?)\s+[•\-]\s+(.+?:\d+:\d+)\s+[•\-]\s+(\S+)\s*$'
)


def is_baseline_exception(severity: str, message: str, code: str) -> bool:
    if severity == 'error':
        return False
    if code == 'deprecated_member_use' and "'package:flutter/material.dart'" in message:
        return True
    if code in BASELINE_RIVERPOD_CODES:
        return True
    return False


def append_summary(markdown: str) -> None:
    summary_path = os.environ.get('GITHUB_STEP_SUMMARY')
    if not summary_path:
        return
    with Path(summary_path).open('a', encoding='utf-8') as handle:
        handle.write(markdown)
        if not markdown.endswith('\n'):
            handle.write('\n')


def main() -> int:
    cmd = ['flutter', 'analyze', *sys.argv[1:]]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    combined = proc.stdout + ('\n' + proc.stderr if proc.stderr else '')

    blocking: list[tuple[str, str, str, str]] = []
    baseline_counts: Counter[tuple[str, str]] = Counter()
    parsed_any = False

    for raw_line in combined.splitlines():
        match = DIAGNOSTIC_RE.match(raw_line)
        if not match:
            continue
        parsed_any = True
        severity, message, location, code = match.groups()
        if is_baseline_exception(severity, message, code):
            baseline_counts[(severity, code)] += 1
        else:
            blocking.append((severity, message, location, code))

    # If flutter analyze exited non-zero without structured diagnostics (e.g.
    # tool/environment failure), surface raw output and fail.
    if proc.returncode != 0 and not parsed_any:
        sys.stderr.write(combined)
        return proc.returncode

    print('=== flutter analyze summary ===')
    print(f'Blocking issues: {len(blocking)}')
    if baseline_counts:
        print('Baseline exceptions (non-blocking):')
        for (sev, code), count in baseline_counts.most_common():
            print(f'  {count:4d}  {sev:<8s}  {code}')

    if blocking:
        print('\nBlocking diagnostics:')
        for sev, msg, loc, code in blocking:
            print(f'  {sev:<8s} • {msg} • {loc} • {code}')

    lines = [
        '### Flutter Analyze',
        '',
        f'- **Blocking issues**: `{len(blocking)}`',
        f'- **Baseline exceptions**: `{sum(baseline_counts.values())}`',
        '',
    ]
    if blocking:
        lines.append('| Severity | Code | Location | Message |')
        lines.append('| --- | --- | --- | --- |')
        for sev, msg, loc, code in blocking[:50]:
            safe_msg = msg.replace('|', '\\|')
            lines.append(f'| `{sev}` | `{code}` | `{loc}` | {safe_msg} |')
        if len(blocking) > 50:
            lines.append(f'\n_...and {len(blocking) - 50} more blocking issues._')
    append_summary('\n'.join(lines) + '\n')

    return 1 if blocking else 0


if __name__ == '__main__':
    raise SystemExit(main())

#!/usr/bin/env python3
"""Read-only ADB sampler for the Rust preview. Print numbers, never raw dumps."""

import argparse
import json
import re
import statistics
import subprocess
import time

PACKAGE = 'com.apex.apexduanju.rust'


def shell(*args):
    try:
        result = subprocess.run(['adb', 'shell', *args], timeout=12,
                                capture_output=True, text=True, errors='replace')
    except FileNotFoundError:
        raise SystemExit('找不到 adb，请先安装 Android Platform Tools。') from None
    except subprocess.TimeoutExpired:
        return ''
    return result.stdout if result.returncode == 0 else ''


def read_number(text, pattern, scale=1):
    match = re.search(pattern, text, re.MULTILINE)
    return int(match[1]) / scale if match else None


def sample(query=shell):
    memory = query('dumpsys', 'meminfo', PACKAGE)
    proc = re.search(r'MEMINFO in pid (\d+) \[' + re.escape(PACKAGE) + r'\]', memory)
    if not proc:
        return None
    # Never attribute another process's rows to the foreground player.
    memory = memory[proc.end():].split('MEMINFO in pid', 1)[0]
    pid = proc[1]
    cpu = query('top', '-b', '-n', '2', '-d', '1', '-p', pid, '-o', 'PID,%CPU')
    # Use the second (one-second interval) sample only, not CPU since launch.
    rows = re.findall(r'^\s*' + pid + r'\s+(\d+(?:\.\d+)?)%?\s*$', cpu, re.MULTILINE)
    battery = query('dumpsys', 'battery')
    return {
        'pss_mib': read_number(memory, r'^\s*TOTAL(?: PSS:)?\s+(\d+)', 1024),
        'graphics_pss_mib': read_number(memory, r'^\s*Graphics:\s+(\d+)', 1024),
        'native_heap_pss_mib': read_number(memory, r'^\s*Native Heap:\s+(\d+)', 1024),
        'cpu_one_core_percent': float(rows[-1]) if len(rows) >= 2 else None,
        'battery_c': read_number(battery, r'^\s*temperature:\s*(-?\d+)', 10),
        'external_power': any('true' in line for line in battery.splitlines()
                              if 'powered:' in line) if 'powered:' in battery else None,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--samples', type=int, default=12)
    parser.add_argument('--interval', type=int, default=10, help='seconds between starts')
    args = parser.parse_args()
    if not 1 <= args.samples <= 720 or not 5 <= args.interval <= 300:
        parser.error('samples: 1–720; interval: 5–300')
    start = time.monotonic()
    results = []
    for index in range(args.samples):
        if index:
            time.sleep(max(0, args.interval - (time.monotonic() - previous)))
        previous = time.monotonic()
        point = sample()
        if not point and not results:
            raise SystemExit('请连接一台已授权的安卓设备并打开 ApexDrama Rust，确认 adb 可用。')
        results.append({'seconds': round(previous - start, 2), 'metrics': point})
    medians = {}
    for field in results[0]['metrics']:
        if field == 'external_power':
            continue
        values = [item['metrics'][field] for item in results
                  if item['metrics'] and item['metrics'][field] is not None]
        medians[field] = {'n': len(values), 'median': statistics.median(values) if values else None}
    print(json.dumps({'package': PACKAGE, 'samples': results, 'summary': medians}, indent=2))


if __name__ == '__main__':
    main()

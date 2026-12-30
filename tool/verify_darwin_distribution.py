"""Run actual playback from an externally staged Apple package build."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import uuid


def _runtime_sort_key(runtime_name):
    nums = [int(n) for n in re.findall(r'\d+', runtime_name)]
    return (1 if 'iOS' in runtime_name else 0, nums, runtime_name)


def _select_iphone_template(devices_by_runtime):
    for runtime in sorted(devices_by_runtime.keys(), key=_runtime_sort_key, reverse=True):
        for entry in devices_by_runtime[runtime]:
            if entry.get('isAvailable', True) and 'iPhone' in entry.get('name', ''):
                return (runtime, entry)
    raise RuntimeError('No available iPhone simulator device type found via simctl')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--packages', required=True)
    parser.add_argument('--fixtures', required=True)
    parser.add_argument('--platform', required=True, choices=['ios', 'macos'])
    parser.add_argument('--report-prefix', choices=['device', 'recovery'], default='device')
    args = parser.parse_args()
    output = Path(args.packages).resolve()
    stage = Path(json.loads((output / 'packaging-report.json').read_text(encoding="utf-8"))['stagingPath'])
    runner = stage / 'sdk/player_api/tool/run_device_validation.py'
    if not runner.is_file():
        raise RuntimeError('External package stage missing; package with --keep-staging')
    device = 'macos'
    owned = None
    try:
        if args.platform == 'ios':
            devices = json.loads(subprocess.check_output(
                ['xcrun', 'simctl', 'list', 'devices', 'available', '--json'], text=True, encoding="utf-8"))['devices']
            template = _select_iphone_template(devices)
            owned = subprocess.check_output([
                'xcrun', 'simctl', 'create', 'XPlayer-Package-' + uuid.uuid4().hex[:8],
                template[1]['deviceTypeIdentifier'], template[0]], text=True, encoding="utf-8").strip()
            device = owned
            subprocess.run(['xcrun', 'simctl', 'boot', device], check=True, timeout=60)
            subprocess.run(['xcrun', 'simctl', 'bootstatus', device, '-b'], check=True, timeout=240)
        return subprocess.run([
            sys.executable, str(runner), '--platform', args.platform, '--device', device,
            '--fixtures', str(Path(args.fixtures).resolve()), '--report',
            str(output / (args.report_prefix + '-' + args.platform + '.json'))], timeout=1800).returncode
    finally:
        if owned:
            subprocess.run(['xcrun', 'simctl', 'shutdown', owned], capture_output=True, timeout=60)
            subprocess.run(['xcrun', 'simctl', 'delete', owned], capture_output=True, timeout=60)


if __name__ == '__main__':
    raise SystemExit(main())

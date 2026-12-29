#!/usr/bin/env python3
"""Check the cloud-built coexist APK before exposing it as an artifact."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import zipfile


def verify(apk, sdk):
    with zipfile.ZipFile(apk) as archive:
        names = archive.namelist()
        abis = sorted({name.split('/')[1] for name in names
                       if name.startswith('lib/') and name.endswith('.so')})
        if abis != ['arm64-v8a']:
            raise ValueError(f'Unexpected native ABIs: {abis}')
        required = {'lib/arm64-v8a/libapp.so', 'lib/arm64-v8a/libflutter.so'}
        if not required.issubset(names):
            raise ValueError('Flutter release libraries missing')
        if not any(name.startswith('lib/arm64-v8a/') and 'mpv' in name for name in names):
            raise ValueError('Video playback native library missing')

    tools = sorted((sdk / 'build-tools').glob('*/aapt'),
                   key=lambda p: tuple(int(n) for n in re.findall(r'\d+', p.parent.name)))
    if not tools:
        raise ValueError('Android build-tools unavailable')
    aapt = tools[-1]
    badging = subprocess.run([str(aapt), 'dump', 'badging', str(apk)],
                             check=True, capture_output=True, text=True).stdout
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'",
                        badging, re.MULTILINE)
    if not package or package[1] != 'com.apex.apexduanju.perf':
        raise ValueError('APK application ID is not the isolated performance ID')
    if "application-label:'ApexDrama 性能版'" not in badging:
        raise ValueError('APK launcher label is not distinguishable')
    if 'application-debuggable' in badging:
        raise ValueError('Expected release-mode APK, not a debuggable build')
    subprocess.run([str(aapt.parent / 'apksigner'), 'verify', str(apk)],
                   check=True, capture_output=True)
    return {'application_id': package[1], 'version_code': int(package[2]),
            'version_name': package[3], 'label': 'ApexDrama 性能版',
            'abis': abis, 'signature_verified': True, 'signing': 'temporary test key',
            'build_mode': 'release', 'upstream_auto_update': 'disabled'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--commit', required=True)
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{40}', args.commit):
        parser.error('Expected full Git commit SHA')
    sdk = Path(os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME'])
    metadata = verify(args.apk, sdk)
    metadata['commit'] = args.commit
    with args.apk.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    metadata['sha256'] = digest
    metadata['bytes'] = args.apk.stat().st_size
    args.output.mkdir(parents=True, exist_ok=True)
    name = f"ApexDrama-perf-v{metadata['version_name']}-{args.commit[:8]}-arm64-v8a.apk"
    shutil.copyfile(args.apk, args.output / name)
    (args.output / 'SHA256SUMS').write_text(f'{digest}  {name}\n')
    (args.output / 'build-info.json').write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(metadata, ensure_ascii=False))


if __name__ == '__main__':
    main()

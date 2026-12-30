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
import tempfile
import zipfile


def verify_preview_icons(archive, aot):
    """Reject missing Material glyphs and references to the omitted font."""
    root = 'assets/flutter_assets/'
    manifest = archive.read(root + 'FontManifest.json')
    names = archive.namelist()
    for token in ('CupertinoIcons', 'cupertino_icons'):
        if (any(token in name for name in names) or token.encode() in manifest
                or token.encode() in aot or token.encode('utf-16le') in aot):
            raise ValueError('Review Cupertino icon usage before omitting the font')
    material = 'fonts/MaterialIcons-Regular.otf'
    if not any(font['family'] == 'MaterialIcons' and
               any(item['asset'] == material for item in font['fonts'])
               for font in json.loads(manifest)):
        raise ValueError('Missing MaterialIcons registration')
    if not archive.read(root + material) or b'MaterialIcons' not in aot:
        raise ValueError('Missing MaterialIcons font or binding')


def verify(apk, sdk, *, rust=False):
    app_id = 'com.apex.apexduanju.rust' if rust else 'com.apex.apexduanju.perf'
    label = 'ApexDrama Rust' if rust else 'ApexDrama 性能版'
    extra = {}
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
        if rust:
            lib = 'libapex_core.so'
            symbol = 'apex_danmaku_schedule_v1'
            core = archive.read('lib/arm64-v8a/' + lib)
            if core[:6] != b'\x7fELF\x02\x01' or core[18:20] != b'\xb7\x00':
                raise ValueError('Expected ARM64 Rust core')
            with tempfile.TemporaryDirectory() as folder:
                native = Path(folder) / lib
                native.write_bytes(core)
                exports = subprocess.check_output(
                    ['nm', '-D', '--defined-only', str(native)], text=True)
                if not re.search(r' T ' + symbol + r'$', exports, re.MULTILINE):
                    raise ValueError('Missing Rust scheduling ABI')
            aot = archive.read('lib/arm64-v8a/libapp.so')
            if symbol.encode() not in aot or lib.encode() not in aot:
                raise ValueError('Flutter AOT has no Rust binding')
            verify_preview_icons(archive, aot)
            extra['preview_icons'] = {'material': True, 'cupertino_icons': False}
            extra['rust_core'] = {'library': lib, 'symbol': symbol,
                                  'sha256': hashlib.sha256(core).hexdigest()}

    tools = sorted((sdk / 'build-tools').glob('*/aapt'),
                   key=lambda p: tuple(int(n) for n in re.findall(r'\d+', p.parent.name)))
    if not tools:
        raise ValueError('Android build-tools unavailable')
    aapt = tools[-1]
    badging = subprocess.run([str(aapt), 'dump', 'badging', str(apk)],
                             check=True, capture_output=True, text=True).stdout
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'",
                        badging, re.MULTILINE)
    if not package or package[1] != app_id:
        raise ValueError('Unexpected isolated application ID')
    if f"application-label:'{label}'" not in badging:
        raise ValueError('APK launcher label is not distinguishable')
    if 'application-debuggable' in badging:
        raise ValueError('Expected release-mode APK, not a debuggable build')
    subprocess.run([str(aapt.parent / 'apksigner'), 'verify', str(apk)],
                   check=True, capture_output=True)
    return {'application_id': package[1], 'version_code': int(package[2]),
            'version_name': package[3], 'label': label, **extra,
            'abis': abis, 'signature_verified': True, 'signing': 'temporary test key',
            'build_mode': 'release', 'upstream_auto_update': 'disabled'}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--commit', required=True)
    parser.add_argument('--rust', action='store_true')
    args = parser.parse_args()
    if not re.fullmatch(r'[0-9a-f]{40}', args.commit):
        parser.error('Expected full Git commit SHA')
    sdk = Path(os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME'])
    metadata = verify(args.apk, sdk, rust=args.rust)
    metadata['commit'] = args.commit
    with args.apk.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    metadata['sha256'] = digest
    metadata['bytes'] = args.apk.stat().st_size
    args.output.mkdir(parents=True, exist_ok=True)
    variant = 'rust' if args.rust else 'perf'
    name = f"ApexDrama-{variant}-v{metadata['version_name']}-{args.commit[:8]}-arm64-v8a.apk"
    shutil.copyfile(args.apk, args.output / name)
    (args.output / 'SHA256SUMS').write_text(f'{digest}  {name}\n')
    (args.output / 'build-info.json').write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(metadata, ensure_ascii=False))


if __name__ == '__main__':
    main()

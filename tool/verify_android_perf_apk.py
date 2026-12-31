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


def compare_payloads(standard, compact):
    """Signing blocks are outside the ZIP payload; only extraction policy may differ."""
    required = {'lib/arm64-v8a/' + name + '.so' for name in (
        'libapp', 'libapex_core', 'libflutter', 'libmpv', 'libgojni', 'libdartjni',
        'libmediakitandroidhelper', 'libdatastore_shared_counter')}
    with zipfile.ZipFile(standard) as direct, zipfile.ZipFile(compact) as small:
        entries = set(direct.namelist())
        for apk, method in [(direct, zipfile.ZIP_STORED), (small, zipfile.ZIP_DEFLATED)]:
            if len(apk.namelist()) != len(entries) or set(apk.namelist()) != entries:
                raise ValueError('Duplicate or different APK members')
            if {n for n in entries if n.endswith('.so')} != required:
                raise ValueError('Unexpected native library set')
            if any(apk.getinfo(n).compress_type != method for n in required):
                raise ValueError('Unexpected native library packaging')
        for name in entries - {'AndroidManifest.xml'}:
            if direct.read(name) != small.read(name):
                raise ValueError(f'APK payload changed: {name}')
        return len(entries) - 1


def single_signer(output):
    """Read one verified APK certificate, not the public key or source stamp."""
    # Build Tools 37 labels the same certificate "V2 Signer:" instead of
    # "Signer #1". Require the independent verbose count and one digest.
    counts = [line for line in output.splitlines() if line.startswith('Number of signers:')]
    certs = [line for line in output.splitlines() if 'certificate SHA-256 digest:' in line]
    if counts != ['Number of signers: 1'] or len(certs) != 1:
        raise ValueError('Expected exactly one APK signer and certificate')
    match = re.fullmatch(
        r'(?:Signer #1|V2 Signer:) certificate SHA-256 digest: ([0-9a-fA-F]{64})',
        certs[0])
    if not match:
        raise ValueError('Unrecognized APK signing certificate format')
    return match[1].lower()


def verify(apk, sdk, *, rust=False, compact=False):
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
    signed = subprocess.check_output([str(aapt.parent / 'apksigner'), 'verify',
                                      '--verbose', '--print-certs', str(apk)], text=True)
    if rust:
        subprocess.run([str(aapt.parent / 'zipalign'), '-c', '-P', '16', '4', str(apk)],
                       check=True, capture_output=True)
        xml = subprocess.check_output([str(aapt), 'dump', 'xmltree', str(apk),
                                       'AndroidManifest.xml'], text=True)
        flags = [line for line in xml.splitlines() if 'android:extractNativeLibs' in line]
        if len(flags) > 1 or (not flags and not compact):
            raise ValueError('Missing or ambiguous native library policy')
        if flags:
            value = re.search(r'\(type 0x12\)(0x[0-9a-fA-F]+)', flags[0])
            if not value or bool(int(value[1], 16)) != compact:
                raise ValueError('Incorrect extractNativeLibs flag')
        extra['native_packaging'] = 'extract' if compact else 'direct'
    return {'application_id': package[1], 'version_code': int(package[2]),
            'version_name': package[3], 'label': label, **extra,
            'abis': abis, 'signature_verified': True, 'signing': 'temporary test key',
            'build_mode': 'release', 'upstream_auto_update': 'disabled'}, single_signer(signed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--commit', required=True)
    parser.add_argument('--rust', action='store_true')
    parser.add_argument('--compact', type=Path)
    args = parser.parse_args()
    if args.compact and not args.rust:
        parser.error('Compact packaging is only enabled for Rust previews')
    if not re.fullmatch(r'[0-9a-f]{40}', args.commit):
        parser.error('Expected full Git commit SHA')
    sdk = Path(os.environ.get('ANDROID_SDK_ROOT') or os.environ['ANDROID_HOME'])
    metadata, signer = verify(args.apk, sdk, rust=args.rust)
    if args.compact:
        other, other_signer = verify(args.compact, sdk, rust=True, compact=True)
        if signer != other_signer or other != dict(metadata, native_packaging='extract'):
            raise ValueError('APK metadata or signer mismatch')
        members = compare_payloads(args.apk, args.compact)
        if args.compact.stat().st_size >= args.apk.stat().st_size:
            raise ValueError('Compact APK did not get smaller')
    metadata['commit'] = args.commit
    with args.apk.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    metadata['sha256'] = digest
    metadata['bytes'] = args.apk.stat().st_size
    args.output.mkdir(parents=True, exist_ok=True)
    variant = 'rust' if args.rust else 'perf'
    name = f"ApexDrama-{variant}-v{metadata['version_name']}-{args.commit[:8]}-arm64-v8a.apk"
    shutil.copyfile(args.apk, args.output / name)
    sums = f'{digest}  {name}\n'
    if args.compact:
        small_name = name.replace('-arm64-v8a.apk', '-compact-arm64-v8a.apk')
        with args.compact.open('rb') as stream:
            small_digest = hashlib.file_digest(stream, 'sha256').hexdigest()
        metadata['compact'] = dict(other, sha256=small_digest, bytes=args.compact.stat().st_size,
                                   same_signer=True, identical_non_manifest_entries=members)
        shutil.copyfile(args.compact, args.output / small_name)
        sums += f'{small_digest}  {small_name}\n'
    (args.output / 'SHA256SUMS').write_text(sums)
    (args.output / 'build-info.json').write_text(
        json.dumps(metadata, ensure_ascii=False, indent=2) + '\n')
    print(json.dumps(metadata, ensure_ascii=False))


if __name__ == '__main__':
    main()

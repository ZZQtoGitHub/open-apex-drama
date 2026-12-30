#!/usr/bin/env python3
"""Inspect the device IPA without running it or requiring an Apple toolchain."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import plistlib
import re
import struct
import zipfile

from verify_darwin_video_plugin import check_ios


def check_macho(stream):
    header = stream.read(32)
    if len(header) != 32 or header[:4] != b'\xcf\xfa\xed\xfe':
        raise ValueError('Expected a thin little-endian Mach-O 64 binary')
    _, cpu, _, _, commands, size, _, _ = struct.unpack('<8I', header)
    if cpu != 0x0100000c or size > 1024 * 1024 or commands > size // 8:
        raise ValueError('Expected ARM64 with bounded load commands')
    data = stream.read(size)
    if len(data) != size:
        raise ValueError('Truncated Mach-O load commands')
    cursor = 0
    device = False
    signed = False
    for _ in range(commands):
        if cursor + 8 > len(data):
            raise ValueError('Truncated load command')
        kind, length = struct.unpack_from('<II', data, cursor)
        if length < 8 or cursor + length > len(data):
            raise ValueError('Invalid load command')
        if kind == 0x32:  # LC_BUILD_VERSION; platform 2 is iOS device, 7 is simulator.
            if length < 24 or struct.unpack_from('<I', data, cursor + 8)[0] != 2:
                raise ValueError('Mach-O platform is not iOS device')
            device = True
        elif kind == 0x25:  # LC_VERSION_MIN_IPHONEOS, older device binaries.
            if length < 16:
                raise ValueError('Invalid minimum iOS version command')
            device = True
        elif kind == 0x1d:
            signed = True
        cursor += length
    if cursor != size or not device:
        raise ValueError('Missing valid iOS device platform commands')
    return signed


def inspect(path):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError('Duplicate IPA entries')
        if any(PurePosixPath(n).is_absolute() or '..' in PurePosixPath(n).parts for n in names):
            raise ValueError('Unsafe IPA path')
        root = 'Payload/Runner.app/'
        info = plistlib.loads(archive.read(root + 'Info.plist'))
        if info.get('CFBundleIdentifier') != 'com.apex.apexduanju.perf':
            raise ValueError('Unexpected bundle identifier')
        if info.get('CFBundleDisplayName') != 'ApexDrama 性能版':
            raise ValueError('Unexpected application display name')
        if info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
            raise ValueError('Expected device IPA, not simulator')
        if info.get('CFBundleExecutable') != 'Runner':
            raise ValueError('Unexpected main executable')
        if any(n.startswith(root + '_CodeSignature/') or n == root + 'embedded.mobileprovision' for n in names):
            raise ValueError('Expected an unsigned main application')
        for executable in ('Runner', 'Frameworks/App.framework/App', 'Frameworks/Flutter.framework/Flutter'):
            with archive.open(root + executable) as stream:
                signed = check_macho(stream)
            if executable == 'Runner' and signed:
                raise ValueError('Main executable contains a code signature')
        problems = check_ios(archive)
        if problems:
            raise ValueError('; '.join(problems))
        return {'bundle_identifier': info['CFBundleIdentifier'],
                'display_name': info['CFBundleDisplayName'],
                'version': info.get('CFBundleShortVersionString'),
                'build_number': info.get('CFBundleVersion'),
                'minimum_ios_version': info.get('MinimumOSVersion'),
                'supported_platforms': info['CFBundleSupportedPlatforms'],
                'architecture': 'arm64', 'main_app_unsigned': True,
                'video_plugin_verified': True, 'device_tested': False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('--commit', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    if not re.fullmatch('[0-9a-f]{40}', args.commit):
        parser.error('Expected full Git commit SHA')
    info = inspect(args.ipa)
    with args.ipa.open('rb') as stream:
        checksum = hashlib.file_digest(stream, 'sha256').hexdigest()
    info.update(commit=args.commit, sha256=checksum, bytes=args.ipa.stat().st_size,
                build_mode='release', signing='unsigned; user must re-sign',
                upstream_auto_update='disabled by APEX_COEXIST=true')
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / 'ios-build-info.json').write_text(json.dumps(info, ensure_ascii=False, indent=2) + '\n')
    (args.output / 'IOS-SHA256SUMS').write_text(f'{checksum}  {args.ipa.name}\n')
    print(json.dumps(info, ensure_ascii=False))


if __name__ == '__main__':
    main()

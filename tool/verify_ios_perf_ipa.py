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


def _check_thin_macho(stream, binary_size, expected_subtype=None):
    header = stream.read(32)
    if len(header) != 32 or header[:4] != b'\xcf\xfa\xed\xfe':
        raise ValueError('Expected a thin little-endian Mach-O 64 binary')
    _, cpu, subtype, _, commands, size, _, _ = struct.unpack('<8I', header)
    if cpu != 0x0100000c or size > 1024 * 1024 or commands > size // 8:
        raise ValueError('Expected ARM64 with bounded load commands')
    if expected_subtype is not None and subtype != expected_subtype:
        raise ValueError('Universal architecture does not match its Mach-O slice')
    if 32 + size > binary_size:
        raise ValueError('Load commands extend beyond the Mach-O slice')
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


def check_macho(stream, binary_size=None):
    # Flutter's device framework can retain a universal header even when it
    # contains only ARM64. Inspect every slice; never just trust the outer CPU.
    if binary_size is None:
        stream.seek(0, 2)
        binary_size = stream.tell()
    stream.seek(0)
    magic = stream.read(4)
    if magic == b'\xcf\xfa\xed\xfe':
        stream.seek(0)
        return _check_thin_macho(stream, binary_size)
    formats = {b'\xca\xfe\xba\xbe': ('>', False), b'\xbe\xba\xfe\xca': ('<', False),
               b'\xca\xfe\xba\xbf': ('>', True), b'\xbf\xba\xfe\xca': ('<', True)}
    if magic not in formats:
        raise ValueError(f'Unsupported Mach-O magic: {magic.hex()}')
    endian, wide = formats[magic]
    count_data = stream.read(4)
    if len(count_data) != 4:
        raise ValueError('Truncated universal Mach-O header')
    count = struct.unpack(endian + 'I', count_data)[0]
    if not 1 <= count <= 16:
        raise ValueError('Invalid universal architecture count')
    entry_size = 32 if wide else 20
    table_end = 8 + count * entry_size
    table = stream.read(count * entry_size)
    if len(table) != count * entry_size:
        raise ValueError('Truncated universal architecture table')
    slices = []
    subtypes = set()
    for index in range(count):
        fields = struct.unpack_from(endian + ('IIQQII' if wide else 'IIIII'),
                                    table, index * entry_size)
        cpu, subtype, offset, length, alignment = fields[:5]
        if cpu != 0x0100000c or subtype in subtypes:
            raise ValueError('Expected unique ARM64 universal slices')
        if wide and fields[5] != 0:
            raise ValueError('Invalid universal reserved field')
        if (alignment > 31 or offset < table_end or offset % (1 << alignment)
                or length < 32 or offset + length > binary_size):
            raise ValueError('Invalid universal slice bounds or alignment')
        if any(offset < start + size and start < offset + length
               for start, size, _ in slices):
            raise ValueError('Overlapping universal slices')
        slices.append((offset, length, subtype))
        subtypes.add(subtype)
    signed = False
    for offset, length, subtype in slices:
        stream.seek(offset)
        slice_signed = _check_thin_macho(stream, length, subtype)
        signed = signed or slice_signed
    return signed


def inspect(path, *, rust=False):
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError('Duplicate IPA entries')
        if any(PurePosixPath(n).is_absolute() or '..' in PurePosixPath(n).parts for n in names):
            raise ValueError('Unsafe IPA path')
        root = 'Payload/Runner.app/'
        info = plistlib.loads(archive.read(root + 'Info.plist'))
        bundle = 'com.apex.apexduanju.rust' if rust else 'com.apex.apexduanju.perf'
        label = 'ApexDrama Rust' if rust else 'ApexDrama 性能版'
        if info.get('CFBundleIdentifier') != bundle:
            raise ValueError('Unexpected bundle identifier')
        if info.get('CFBundleDisplayName') != label:
            raise ValueError('Unexpected application display name')
        if info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
            raise ValueError('Expected device IPA, not simulator')
        if info.get('CFBundleExecutable') != 'Runner':
            raise ValueError('Unexpected main executable')
        if any(n.startswith(root + '_CodeSignature/') or n == root + 'embedded.mobileprovision' for n in names):
            raise ValueError('Expected an unsigned main application')
        for executable in ('Runner', 'Frameworks/App.framework/App', 'Frameworks/Flutter.framework/Flutter'):
            with archive.open(root + executable) as stream:
                try:
                    signed = check_macho(stream, archive.getinfo(root + executable).file_size)
                except ValueError as error:
                    raise ValueError(f'{executable}: {error}') from error
            if executable == 'Runner' and signed:
                raise ValueError('Main executable contains a code signature')
        problems = check_ios(archive)
        if problems:
            raise ValueError('; '.join(problems))
        extra = {}
        if rust:
            # The macOS job additionally checks the final Runner's export trie
            # with dyld_info. Also require the Dart binding inside the IPA.
            symbol = b'apex_danmaku_schedule_v1'
            if b'_' + symbol not in archive.read(root + 'Runner'):
                raise ValueError('Missing Rust entry point in Runner')
            if symbol not in archive.read(root + 'Frameworks/App.framework/App'):
                raise ValueError('Missing Rust binding in Flutter AOT')
            extra['rust_core'] = {'library': 'Runner', 'symbol': symbol.decode()}
        return {**extra, 'bundle_identifier': info['CFBundleIdentifier'],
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
    parser.add_argument('--rust', action='store_true')
    args = parser.parse_args()
    if not re.fullmatch('[0-9a-f]{40}', args.commit):
        parser.error('Expected full Git commit SHA')
    info = inspect(args.ipa, rust=args.rust)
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

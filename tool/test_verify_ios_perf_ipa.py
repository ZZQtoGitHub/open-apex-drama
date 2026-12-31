"""Offline regressions for device IPA inspection; no Apple toolchain required."""
import io
import plistlib
import struct
import unittest
import zipfile

from verify_ios_perf_ipa import check_macho, inspect


ARM64 = 0x0100000c


def thin(*, cpu=ARM64, subtype=0, platform=2, signed=False, legacy=False):
    command = (struct.pack('<4I', 0x25, 16, 0, 0) if legacy
               else struct.pack('<6I', 0x32, 24, platform, 0, 0, 0))
    if signed:
        command += struct.pack('<4I', 0x1d, 16, 0, 0)
    return struct.pack('<8I', 0xfeedfacf, cpu, subtype, 2,
                       2 if signed else 1, len(command), 0, 0) + command


def universal(slices, *, endian='>', wide=False):
    entry_size = 32 if wide else 20
    offset = 8 + len(slices) * entry_size
    entries, payload = [], bytearray()
    for cpu, subtype, data in slices:
        fields = (cpu, subtype, offset, len(data), 0)
        entries.append(struct.pack(endian + ('IIQQII' if wide else 'IIIII'),
                                   *(fields + (0,) if wide else fields)))
        payload.extend(data)
        offset += len(data)
    return (struct.pack(endian + 'II', 0xcafebabf if wide else 0xcafebabe, len(slices))
            + b''.join(entries) + payload)


def ipa(*, engine=None, runner=None, info_changes=None, extra=None, video=True, aot=b''):
    root = 'Payload/Runner.app/'
    info = {'CFBundleIdentifier': 'com.apex.apexduanju.perf',
            'CFBundleDisplayName': 'ApexDrama 性能版',
            'CFBundleSupportedPlatforms': ['iPhoneOS'], 'CFBundleExecutable': 'Runner'}
    info.update(info_changes or {})
    result = io.BytesIO()
    with zipfile.ZipFile(result, 'w') as archive:
        archive.writestr(root + 'Info.plist', plistlib.dumps(info))
        archive.writestr(root + 'Runner',
                         (thin() if runner is None else runner)
                         + (b'VideoOutputManager.Create' if video else b''))
        archive.writestr(root + 'Frameworks/App.framework/App', thin() + aot)
        archive.writestr(root + 'Frameworks/Flutter.framework/Flutter',
                         thin() if engine is None else engine)
        if extra:
            archive.writestr(extra, b'fixture')
    result.seek(0)
    return result


class MachOTests(unittest.TestCase):
    def test_thin_device_and_legacy(self):
        for legacy in (False, True):
            self.assertFalse(check_macho(io.BytesIO(thin(legacy=legacy))))
        self.assertTrue(check_macho(io.BytesIO(thin(signed=True))))

    def test_all_universal_encodings(self):
        for endian in ('>', '<'):
            for wide in (False, True):
                with self.subTest(endian=endian, wide=wide):
                    data = universal([(ARM64, 0, thin())], endian=endian, wide=wide)
                    self.assertFalse(check_macho(io.BytesIO(data)))

    def test_checks_every_slice_and_propagates_signatures(self):
        data = universal([(ARM64, 0, thin()), (ARM64, 2, thin(subtype=2, signed=True))])
        self.assertTrue(check_macho(io.BytesIO(data)))
        data = universal([(ARM64, 0, thin(signed=True)),
                          (ARM64, 2, thin(subtype=2, platform=7))])
        with self.assertRaises(ValueError):
            check_macho(io.BytesIO(data))

    def test_wrong_architecture_platform_or_subtype(self):
        cases = [thin(cpu=0x01000007), thin(platform=7),
                 universal([(0x01000007, 0, thin(cpu=0x01000007))]),
                 universal([(ARM64, 0, thin(cpu=0x01000007))]),
                 universal([(ARM64, 0, thin(platform=7))]),
                 universal([(ARM64, 2, thin())]),
                 universal([(ARM64, 0, thin()), (ARM64, 0, thin())])]
        for data in cases:
            with self.subTest(data=data[:28].hex()), self.assertRaises(ValueError):
                check_macho(io.BytesIO(data))

    def test_truncation_and_malformed_tables(self):
        valid = universal([(ARM64, 0, thin())])
        cases = [b'', thin()[:31], thin()[:-1], valid[:7], valid[:27], valid[:-1],
                 struct.pack('>2I', 0xcafebabe, 0),
                 struct.pack('>2I', 0xcafebabe, 17)]
        for position, value in ((16, 4), (20, 0xffff), (24, 32), (24, 4)):
            malformed = bytearray(valid)
            struct.pack_into('>I', malformed, position, value)
            cases.append(bytes(malformed))
        malformed = bytearray(universal([(ARM64, 0, thin()), (ARM64, 2, thin(subtype=2))]))
        struct.pack_into('>I', malformed, 36, 48)  # Second slice overlaps the first.
        cases.append(bytes(malformed))
        malformed = bytearray(universal([(ARM64, 0, thin())], wide=True))
        struct.pack_into('>I', malformed, 36, 1)  # Reserved field must be zero.
        cases.append(bytes(malformed))
        for data in cases:
            with self.subTest(size=len(data)), self.assertRaises(ValueError):
                check_macho(io.BytesIO(data))

    def test_commands_cannot_escape_universal_slice(self):
        truncated_slice = thin()[:32]
        data = universal([(ARM64, 0, truncated_slice), (ARM64, 2, thin(subtype=2))])
        with self.assertRaisesRegex(ValueError, 'beyond the Mach-O slice'):
            check_macho(io.BytesIO(data))


class IPATests(unittest.TestCase):
    def test_rust_preview_requires_its_own_id_and_both_sides_of_ffi(self):
        info = {'CFBundleIdentifier': 'com.apex.apexduanju.rust',
                'CFBundleDisplayName': 'ApexDrama Rust'}
        symbol = b'apex_danmaku_schedule_v1'
        options = dict(info_changes=info, runner=thin() + b'_' + symbol, aot=symbol)
        self.assertEqual(inspect(ipa(**options), rust=True)['rust_core']['symbol'],
                         symbol.decode())
        with self.assertRaises(ValueError):
            inspect(ipa(**options))
        for change in ({'info_changes': {}}, {'runner': thin()}, {'aot': b''}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                inspect(ipa(**{**options, **change}), rust=True)

    def test_thin_and_universal_device_frameworks(self):
        for engine in (thin(), universal([(ARM64, 0, thin())])):
            result = inspect(ipa(engine=engine))
            self.assertEqual(result['architecture'], 'arm64')
            self.assertTrue(result['main_app_unsigned'])
            self.assertTrue(result['video_plugin_verified'])

    def test_signed_main_application_is_rejected(self):
        for runner in (thin(signed=True), universal([(ARM64, 0, thin(signed=True))])):
            with self.assertRaisesRegex(ValueError, 'code signature'):
                inspect(ipa(runner=runner))
        with self.assertRaises(ValueError):
            inspect(ipa(extra='Payload/Runner.app/_CodeSignature/CodeResources'))

    def test_metadata_platform_paths_and_video_guard(self):
        for change in ({'CFBundleIdentifier': 'com.apex.apexduanju'},
                       {'CFBundleSupportedPlatforms': ['iPhoneSimulator']},
                       {'CFBundleDisplayName': 'Original'}, {'CFBundleExecutable': 'Other'}):
            with self.assertRaises(ValueError):
                inspect(ipa(info_changes=change))
        for extra in ('../unsafe', '/absolute', 'Payload/Runner.app/embedded.mobileprovision'):
            with self.assertRaises(ValueError):
                inspect(ipa(extra=extra))
        with self.assertRaises(ValueError):
            inspect(ipa(video=False))

    def test_failure_names_the_framework(self):
        with self.assertRaisesRegex(ValueError, r'Frameworks/Flutter.framework/Flutter:'):
            inspect(ipa(engine=b'not a Mach-O binary'))


if __name__ == '__main__':
    unittest.main()

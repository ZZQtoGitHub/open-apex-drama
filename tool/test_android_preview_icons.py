import io
import json
import unittest
import zipfile

from verify_android_perf_apk import compare_payloads, single_signer, verify_preview_icons


class SignerTest(unittest.TestCase):
    count = 'Number of signers: 1\n'
    cert = 'V2 Signer: certificate SHA-256 digest: ' + 'ab' * 32 + '\n'

    def test_build_tools_31_and_37(self):
        key = 'V2 Signer: public key SHA-256 digest: ' + '12' * 32 + '\n'
        old = self.cert.replace('V2 Signer:', 'Signer #1').replace('ab', 'AB')
        self.assertEqual(single_signer(self.count + old), 'ab' * 32)
        self.assertEqual(single_signer(self.count + self.cert + key), 'ab' * 32)

    def test_requires_one_unambiguous_certificate(self):
        for output in (self.count, self.cert, self.count + self.count + self.cert,
                       'Number of signers: 2\n' + self.cert, self.count + self.cert * 2,
                       self.count + self.cert[:-2], self.count + self.cert.replace('ab', 'zz'),
                       self.count + self.cert.replace('V2 Signer:', 'Source Stamp Signer'),
                       self.count + self.cert.replace('certificate', 'public key')):
            with self.subTest(output=output), self.assertRaises(ValueError):
                single_signer(output)


class PreviewPairTest(unittest.TestCase):
    def build(self, compact, *, skip='', change='', extra=''):
        result = io.BytesIO()
        with zipfile.ZipFile(result, 'w') as apk:
            apk.writestr('AndroidManifest.xml', str(compact))
            apk.writestr('classes.dex', b'code')
            apk.writestr('font', b'changed' if change == 'font' else b'font')
            if extra:
                apk.writestr(extra, b'unknown')
            for name in ('app', 'apex_core', 'flutter', 'mpv', 'gojni', 'dartjni',
                         'mediakitandroidhelper', 'datastore_shared_counter'):
                if name != skip:
                    apk.writestr('lib/arm64-v8a/lib' + name + '.so',
                                 b'changed' if change == name else name.encode(),
                                 zipfile.ZIP_DEFLATED if compact else zipfile.ZIP_STORED)
        return result

    def test_only_native_packaging_may_change(self):
        direct = self.build(False)
        self.assertEqual(compare_payloads(direct, self.build(True)), 10)
        for other in (self.build(False), self.build(True, skip='mpv'),
                      self.build(True, change='app'), self.build(True, change='font'),
                      self.build(True, extra='unexpected')):
            with self.assertRaises(ValueError):
                compare_payloads(direct, other)
        with self.assertRaises(ValueError):
            compare_payloads(self.build(False, skip='gojni'), self.build(True, skip='gojni'))


class PreviewIconsTest(unittest.TestCase):
    def check_bundle(self, *, aot=b'MaterialIcons', font=b'glyphs', entries=None, extra=None):
        root = 'assets/flutter_assets/'
        material = 'fonts/MaterialIcons-Regular.otf'
        if entries is None:
            entries = [{'family': 'MaterialIcons', 'fonts': [{'asset': material}]}]
        with zipfile.ZipFile(io.BytesIO(), 'w') as apk:
            apk.writestr(root + 'FontManifest.json', json.dumps(entries))
            apk.writestr(root + material, font)
            if extra:
                apk.writestr(root + extra, b'font')
            verify_preview_icons(apk, aot)

    def test_material_only(self):
        self.check_bundle()

    def test_missing_material(self):
        for case in ({'entries': []}, {'font': b''}, {'aot': b''}):
            with self.subTest(case=case), self.assertRaisesRegex(ValueError, 'MaterialIcons'):
                self.check_bundle(**case)

    def test_cupertino_reference_or_payload(self):
        for case in ({'aot': b'MaterialIcons CupertinoIcons'},
                     {'aot': b'MaterialIcons' + 'cupertino_icons'.encode('utf-16le')},
                     {'entries': [{'family': 'packages/cupertino_icons/CupertinoIcons'}]},
                     {'extra': 'packages/cupertino_icons/assets/CupertinoIcons.ttf'}):
            with self.subTest(case=case), self.assertRaisesRegex(ValueError, 'Cupertino'):
                self.check_bundle(**case)


if __name__ == '__main__':
    unittest.main()

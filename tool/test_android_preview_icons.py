import io
import json
import unittest
import zipfile

from verify_android_perf_apk import verify_preview_icons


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

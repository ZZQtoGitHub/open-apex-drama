import unittest

from sample_android_rust import PACKAGE, sample


class SamplerTest(unittest.TestCase):
    def test_main_process_only(self):
        memory = f'''** MEMINFO in pid 43 [{PACKAGE}:other] **
            TOTAL PSS: 16384
            ** MEMINFO in pid 42 [{PACKAGE}] **
            Native Heap: 512
            Graphics: 2048
            TOTAL PSS: 102400    TOTAL RSS: 150000'''
        def query(*args):
            if args[0] == 'top':
                return 'PID %CPU\n42 9.9\nPID %CPU\n42 118.4\n43 10\n'
            return memory if args[1] == 'meminfo' else '  temperature: 329\n  USB powered: true'
        self.assertEqual(sample(query), {
            'pss_mib': 100, 'graphics_pss_mib': 2, 'native_heap_pss_mib': 0.5,
            'cpu_one_core_percent': 118.4, 'battery_c': 32.9, 'external_power': True,
        })

    def test_missing_counters_are_not_zero(self):
        memory = f'** MEMINFO in pid 42 [{PACKAGE}] **\n  TOTAL 20480 13000 512'
        point = sample(lambda *a: memory if a[1] == 'meminfo' else '42 40.0')
        self.assertEqual(point['pss_mib'], 20)
        self.assertIsNone(point['cpu_one_core_percent'])
        self.assertIsNone(point['battery_c'])
        self.assertIsNone(point['external_power'])
        self.assertIsNone(sample(lambda *a: ''))


if __name__ == '__main__':
    unittest.main()

import tempfile
import unittest
from pathlib import Path

from web_mapper import Mapper, NativeHID, usage, parse_mapping, Conflict
from unittest.mock import patch
from subprocess import CompletedProcess


class FakeHID:
    current = {}
    def read(self):
        return dict(self.current)
    def write(self, mapping):
        self.current = dict(mapping)
    def learn(self, expected=None):
        self.expected = expected
        return usage(7, 0x52)


class MappingTest(unittest.TestCase):
    def test_learn_edit_reopen_reconnect_restore_and_conflict(self):
        with tempfile.TemporaryDirectory() as data:
            path = Path(data) / 'state.json'
            hid = FakeHID()
            mapper = Mapper(path, hid)
            row = mapper.learn('up')
            self.assertEqual(hid.expected, usage(7, 0x52))
            self.assertEqual((row['source'], row['observed']), (usage(7, 0x52), True))
            target = usage(7, 0x1A)
            mapper.change('up', target)
            self.assertEqual(hid.current, {row['source']: target})
            self.assertEqual(Mapper(path, hid).snapshot()['rows'][0]['target'], target)
            hid.current = {}
            restarted = Mapper(path, hid)
            restarted.sync()
            self.assertEqual(hid.current, {row['source']: target})
            restarted.change('up', None)
            self.assertEqual(hid.current, {})
            self.assertEqual(Mapper(path, hid).snapshot()['rows'][0]['target'], None)
            hid.current = {usage(7, 0x73): usage(7, 0x72)}
            with self.assertRaises(Conflict):
                restarted.change('up', target)
            self.assertEqual(hid.current, {usage(7, 0x73): usage(7, 0x72)})

    def test_expected_source_mismatch_does_not_modify_saved_map(self):
        with tempfile.TemporaryDirectory() as data:
            hid = FakeHID()
            path = Path(data) / 'state.json'
            mapper = Mapper(path, hid)
            mapper.change('up', usage(7, 6))
            before = path.read_bytes()
            hid.learn = lambda *_: usage(7, 62)
            with self.assertRaises(ValueError):
                mapper.learn('up')
            self.assertEqual(path.read_bytes(), before)
            self.assertEqual(hid.current, {usage(7, 82): usage(7, 6)})

    def test_verified_consumer_keys_save_and_restore_with_keyboard_mapping(self):
        with tempfile.TemporaryDirectory() as data:
            path = Path(data) / 'state.json'
            hid = FakeHID()
            mapper = Mapper(path, hid)
            mapper.change('up', usage(7, 6))
            cases = {'home': 0x223, 'back': 0x224, 'menu': 0x40, 'volup': 0xE9, 'voldown': 0xEA}
            for ident, code in cases.items():
                mapper.rows[ident].update(source=usage(12, code), observed=True)
                mapper.change(ident, usage(7, 41))
            mapper.rows['tv'] = dict(id='tv', label='TV 电源', source=None, observed=False, target=None)
            self.assertEqual(hid.current, {usage(7, 82): usage(7, 6), **{usage(12, c): usage(7, 41) for c in cases.values()}})
            with self.assertRaisesRegex(ValueError, '先识别'):
                mapper.change('tv', usage(7, 41))
            mapper.rows['tv'].update(source=usage(12, 0x30), observed=True)
            with self.assertRaisesRegex(ValueError, '尚未验证'):
                mapper.change('tv', usage(7, 41))
            reopened = Mapper(path, hid)
            rows = {row['id']: row for row in reopened.snapshot()['rows']}
            self.assertTrue(all(rows[ident]['can_map'] for ident in cases))
            for ident in cases:
                reopened.change(ident, None)
            self.assertEqual(hid.current, {usage(7, 82): usage(7, 6)})

    def test_native_expected_and_any_are_explicit(self):
        driver = NativeHID(Path('/tmp/fixture-learn'))
        with patch('web_mapper.subprocess.run', return_value=CompletedProcess([],0,'READY\nKEY 7 82\n','')) as run:
            self.assertEqual(driver.learn(usage(7,82)), usage(7,82))
            self.assertEqual(run.call_args.args[0][-3:], ['--expect','7','82'])
            self.assertEqual(driver.learn(), usage(7,82))
            self.assertEqual(run.call_args.args[0][-1], '--skip-voice')
        with patch('web_mapper.subprocess.run', return_value=CompletedProcess([],4,'READY\nTIMEOUT_OTHER\n','')):
            with self.assertRaisesRegex(ValueError, '没有等到所选按键'):
                driver.learn(usage(7,82))

    def test_no_report_tv_cannot_take_power_code(self):
        with tempfile.TemporaryDirectory() as data:
            hid = FakeHID()
            path = Path(data) / 'state.json'
            mapper = Mapper(path, hid)
            mapper.rows['power'].update(source=usage(7, 102), observed=True)
            mapper.rows['tv'] = dict(id='tv', label='TV 电源', source=None, observed=False,
                                     target=None, capture_status='no_bluetooth_report')
            mapper._save(mapper.rows)
            before = path.read_bytes()
            hid.learn = lambda *_: usage(7, 102)
            with self.assertRaisesRegex(ValueError,'另一颗已知按键'):
                mapper.learn('tv')
            self.assertEqual(path.read_bytes(), before)

    def test_native_readback_empty_and_multiple_services(self):
        header = 'RegistryID  Key                   Value\n'
        self.assertEqual(parse_mapping(header+'10000ab7d   UserKeyMapping   (\n)\n'), {})
        with self.assertRaises(Conflict):
            parse_mapping(header+'10000ab7d UserKeyMapping (null)\n10000cd44 UserKeyMapping (null)\n')
        with self.assertRaises(Conflict):
            parse_mapping(header+'10000ab7d UserKeyMapping (\n garbage\n)\n')


if __name__ == '__main__':
    unittest.main()

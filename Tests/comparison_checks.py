#!/usr/bin/env python3
"""Synthetic tests: real full-content decisions, read errors and pause retention."""
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('comparison', ROOT/'Scripts/compare_existing.py')
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)

class Checks(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.base=Path(self.temp.name).resolve()
        self.source=self.base/'來源 相簿';self.source.mkdir()
        self.job=self.base/'工作';self.job.mkdir();(self.job/'recup_dir.1').mkdir()
        (self.job/'掃描狀態.json').write_text('{"phase":"paused"}')
        (self.job/'photorec.ses').write_bytes(b'fixture checkpoint\n')
        self.checkpoint=hashlib.sha256((self.job/'photorec.ses').read_bytes()).hexdigest()
    def tearDown(self):self.temp.cleanup()
    def comparator(self):return m.Comparator(self.job,[{'path':str(self.source)}],verify_readonly=False)
    def snapshot(self):return json.loads((self.job/m.SNAPSHOT).read_text())
    def test_exact_and_sample_collision(self):
        content=bytes(range(256))*4096
        original=self.source/'原名.jpg';original.write_bytes(content)
        copied=self.job/'recup_dir.1/f123.jpg';copied.write_bytes(content)
        collision=bytearray(content);collision[200000]^=0xff
        changed=self.job/'recup_dir.1/f124.jpg';changed.write_bytes(collision)
        fragment=self.job/'recup_dir.1/f125.mp4';fragment.write_bytes(b'fragment')
        (self.source/'.Trashes').mkdir();(self.source/'.Trashes/hidden.mp4').write_bytes(b'fragment')
        (self.source/'link.jpg').symlink_to(fragment)
        c=self.comparator();self.assertEqual(c.hash_file(original,m.file_stamp(original),sample=True),c.hash_file(changed,m.file_stamp(changed),sample=True))
        c.run();j=self.snapshot()
        self.assertEqual(j['files'][str(copied)]['status'],'existing')
        self.assertEqual(j['files'][str(changed)]['status'],'unmatched')
        self.assertEqual(j['files'][str(fragment)]['status'],'unmatched')
        self.assertEqual(j['existing'],1);self.assertEqual(j['sourceCount'],1)
        self.assertEqual(original.read_bytes(),content);self.assertEqual(copied.read_bytes(),content)
        self.assertEqual(self.checkpoint,hashlib.sha256((self.job/'photorec.ses').read_bytes()).hexdigest())
    def test_vcd_dat_is_compared_but_unrelated_dat_is_excluded(self):
        video = b'RIFF' + bytes(4) + b'CDXA' + bytes(100)
        (self.source/'AVSEQ01.DAT').write_bytes(video)
        (self.source/'preferences.dat').write_bytes(b'ordinary data' * 12)
        found = self.job / 'recup_dir.1' / 'f1.mpg'
        found.write_bytes(video)
        (self.job/'recup_dir.1/data.dat').write_bytes(b'ordinary data' * 12)
        self.comparator().run()
        result = self.snapshot()
        self.assertEqual(result['sourceCount'], 1)
        self.assertEqual(result['files'][str(found)]['status'], 'existing')
        self.assertEqual(len(result['files']), 1)

    def test_unreadable_stays_visible(self):
        original=self.source/'a.jpg';original.write_bytes(b'x'*300000)
        copied=self.job/'recup_dir.1/f1.jpg';copied.write_bytes(original.read_bytes())
        c=self.comparator();real=c.hash_file
        def fail(path,stamp,sample=False):
            if str(path)==str(original):raise OSError('injected read failure')
            return real(path,stamp,sample)
        with patch.object(c,'hash_file',fail):c.run()
        j=self.snapshot();self.assertEqual(j['existing'],0);self.assertEqual(j['files'][str(copied)]['status'],'error');self.assertGreater(j['readErrors'],0)
    def test_stop_and_scan_guard_preserve_progress(self):
        (self.job/m.STOP_FILE).write_text('stop')
        self.comparator().run();self.assertEqual(self.snapshot()['phase'],'paused')
        (self.job/m.STOP_FILE).unlink();(self.job/'掃描狀態.json').write_text('{"phase":"scanning"}')
        self.comparator().run();self.assertEqual(self.snapshot()['phase'],'paused')
        self.assertEqual(self.checkpoint,hashlib.sha256((self.job/'photorec.ses').read_bytes()).hexdigest())
    def test_root_guard_rejects_writable_or_replaced_volume(self):
        c=m.Comparator(self.job,[{'path':str(self.source),'device':'fixture','uuid':'fixture'}])
        with patch.object(m,'disk_plist',return_value={'WritableVolume':True,'VolumeUUID':'fixture','MountPoint':str(self.source)}):
            with self.assertRaises(RuntimeError):c.check_roots()
        with patch.object(m,'disk_plist',return_value={'WritableVolume':False,'VolumeUUID':'other','MountPoint':str(self.source)}):
            with self.assertRaises(RuntimeError):c.check_roots()
if __name__=='__main__':unittest.main()

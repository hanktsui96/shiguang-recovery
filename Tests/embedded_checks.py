#!/usr/bin/env python3
"""Hints are never verdicts: complete slice bytes must match, source is unchanged."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'Scripts'))
import compare_existing as base
from compare_embedded import EmbeddedComparator, IntervalIndex

class Checks(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.root=Path(self.temp.name).resolve()
        self.source=self.root/'來源';self.source.mkdir()
        self.job=self.root/'工作';self.job.mkdir();(self.job/'recup_dir.1').mkdir()
        (self.job/'掃描狀態.json').write_text('{"phase":"paused"}')
        self.config={'source':{'disk':{'blockSize':512,'size':1_000_000_000,'partitionUUIDs':['fixture']}}}
        self.c=EmbeddedComparator(self.job,[{'path':str(self.source)}],ROOT/'build/ExtentMap',self.config,verify_readonly=False)
        self.c.open()
    def tearDown(self):
        self.c.db.close();self.c.lock.close();self.temp.cleanup()
    def fixture(self,original,recovered=None):
        source=self.source/'目前仍在的RAW.tif';source.write_bytes(b'P'*100+original+b'S'*300)
        photo=self.job/'recup_dir.1/f0000100.jpg';photo.write_bytes(original if recovered is None else recovered)
        stamp=base.file_stamp(photo)
        self.c.save_verdict(photo,stamp,'unmatched',reason='size')
        self.c.total=1
        rows=[(51100,51100+source.stat().st_size,str(source),0,base.file_stamp(source))]
        return source,photo,IntervalIndex(rows)
    def status(self,path):return self.c.db.execute('SELECT status,reason FROM recovered WHERE path=?',(str(path),)).fetchone()
    def test_exact_embedded_content_and_source_unchanged(self):
        source,photo,index=self.fixture(bytes(range(256))*100)
        before=hashlib.sha256(source.read_bytes()).digest()
        self.c.verify_candidates(index)
        self.assertEqual(self.status(photo),('existing','embedded_sha256:100'))
        self.assertEqual(hashlib.sha256(source.read_bytes()).digest(),before)
        self.assertTrue(photo.is_file())
    def test_overlap_and_matching_samples_are_not_enough(self):
        original=bytes(range(256))*4096
        changed=bytearray(original);changed[200000]^=1
        source,photo,index=self.fixture(original,changed)
        self.c.verify_candidates(index)
        self.assertEqual(self.status(photo)[0],'unmatched')
        self.assertEqual(self.c.embedded_existing,0)
    def test_stale_source_hint_never_hides(self):
        source,photo,index=self.fixture(b'A'*1000)
        source.write_bytes(b'B'*1400)
        self.c.verify_candidates(index)
        self.assertEqual(self.status(photo)[0],'unmatched')
        self.assertGreater(self.c.read_errors,0)
    def test_unmapped_and_partial_ranges_remain_visible(self):
        source,photo,_=self.fixture(b'A'*1000)
        index=IntervalIndex([(51100,51500,str(source),0,base.file_stamp(source))])
        self.c.verify_candidates(index)
        self.assertEqual(self.status(photo)[0],'unmatched')
    def test_changed_recovery_does_not_keep_old_existing_verdict(self):
        source,photo,index=self.fixture(b'A'*1000)
        self.c.save_verdict(photo,base.file_stamp(photo),'existing',original=str(source),reason='sha256')
        photo.write_bytes(b'B'*1200)
        self.c.verify_candidates(index)
        self.assertEqual(self.status(photo)[0],'unmatched')
    def test_interval_index_handles_clones_and_overlap(self):
        index=IntervalIndex([(0,100,'a',0,()),(40,60,'b',0,()),(0,100,'clone',0,()),(100,200,'c',0,())])
        self.assertEqual({x[2] for x in index.containing(50,5)},{'a','b','clone'})
        self.assertEqual({x[2] for x in index.containing(90,11)},set())
        self.assertEqual({x[2] for x in index.containing(100,100)},{'c'})
    def test_native_mapper_rejects_symlinks_and_preserves_source(self):
        source=self.source/'含 空格.jpg';source.write_bytes(b'x'*200000)
        link=self.source/'link.jpg';link.symlink_to(source)
        before=source.read_bytes()
        result=subprocess.check_output([str(ROOT/'build/ExtentMap')],input=str(source).encode()+b'\0'+str(link).encode()+b'\0')
        rows=[json.loads(x) for x in result.splitlines()]
        self.assertEqual([r['index'] for r in rows],[0,1])
        self.assertEqual(rows[0]['size'],len(before));self.assertNotEqual(rows[1]['error'],0)
        self.assertEqual(source.read_bytes(),before)
    def test_stop_while_helper_is_silent(self):
        source=self.source/'a.jpg';source.write_bytes(b'A'*1000)
        self.c.db.execute('INSERT INTO source VALUES(?,?,?,?,?,?,?)',(str(source),*base.file_stamp(source),'fixture',None,None))
        helper=self.root/'silent-helper';helper.write_text('#!/usr/bin/python3\nimport time\ntime.sleep(30)\n');helper.chmod(0o700)
        self.c.helper=helper
        timer=threading.Timer(.3,lambda:setattr(self.c,'stop_requested',True));timer.start()
        try:
            with self.assertRaises(base.StopComparison):self.c.build_intervals({str(self.source):0})
        finally:timer.cancel()
if __name__=='__main__':unittest.main()

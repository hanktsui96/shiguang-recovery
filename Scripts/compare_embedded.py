#!/usr/bin/env python3
"""Use read-only physical hints to find exact content inside current media files.

Neither physical overlap nor a sample hash proves a match. Only a full SHA-256
of the recovered file and the complete corresponding live-file slice hides it.
"""
import argparse
import bisect
import hashlib
import json
import os
from pathlib import Path
import re
import selectors
import signal
import sqlite3
import subprocess
import sys
import threading
import time

import compare_existing as base


class IntervalIndex:
    def __init__(self, rows):
        self.rows = sorted(rows, key=lambda row: row[0])
        self.starts = [row[0] for row in self.rows]
        self.ends = []
        end = -1
        for row in self.rows:
            end = max(end, row[1])
            self.ends.append(end)

    def containing(self, start, length):
        if start < 0 or length <= 0:
            return
        stop = start + length
        i = bisect.bisect_right(self.starts, start) - 1
        while i >= 0 and self.ends[i] >= stop:
            row = self.rows[i]
            if row[1] >= stop:
                yield row
            i -= 1


def mapping_offsets(config, roots):
    """Only single-store, unencrypted APFS is enabled for physical hints.

    A wrong hint can miss a candidate but cannot hide it: full live-slice hashes
    remain the final authority. Never infer deletion from unmapped blocks.
    """
    offsets = {}
    expected = config['source']['disk']
    containers = base.disk_plist('apfs', 'list', '-plist').get('Containers', [])
    for root in roots:
        for container in containers:
            if not any(v['DeviceIdentifier'] == root['device'] for v in container.get('Volumes', [])):
                continue
            stores = container.get('PhysicalStores', [])
            if len(stores) != 1:
                continue
            info = base.disk_plist('info', '-plist', stores[0]['DeviceIdentifier'])
            if info.get('DiskUUID') not in expected['partitionUUIDs']:
                raise RuntimeError('來源分割區身份已改變。')
            offset = info.get('PartitionMapPartitionOffset')
            if isinstance(offset, int) and 0 <= offset < expected['size']:
                offsets[root['path']] = offset
    return offsets


class EmbeddedComparator(base.Comparator):
    def __init__(self, job, roots, helper, config, verify_readonly=True):
        super().__init__(job, roots, verify_readonly=verify_readonly)
        self.helper = Path(helper)
        self.config = config
        self.source_mapped = 0
        self.mapping_errors = 0
        self.embedded_checked = 0
        self.embedded_total = 0
        self.embedded_existing = 0

    def extra_snapshot(self):
        return {'sourceMapped': self.source_mapped, 'sourceMappingErrors': self.mapping_errors,
                'embeddedChecked': self.embedded_checked, 'embeddedTotal': self.embedded_total,
                'embeddedExisting': self.embedded_existing}

    def slice_digest(self, path, stamp, logical, size):
        if logical < 0 or size <= 0 or logical + size > stamp[0]:
            raise OSError('Slice outside current file')
        self.guard()
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            st = os.fstat(fd)
            if (st.st_size, st.st_mtime_ns, st.st_ino) != stamp:
                raise OSError('Source changed')
            digest = hashlib.sha256()
            offset = logical
            remaining = size
            while remaining:
                self.guard()
                block = os.pread(fd, min(1024 * 1024, remaining), offset)
                if not block:
                    raise OSError('Short source slice')
                digest.update(block)
                remaining -= len(block)
                offset += len(block)
                self.bytes_read += len(block)
            st = os.fstat(fd)
            if (st.st_size, st.st_mtime_ns, st.st_ino) != stamp:
                raise OSError('Source changed during comparison')
            return digest.hexdigest()
        finally:
            os.close(fd)

    def build_intervals(self, offsets):
        self.guard(force=True)
        self.check_roots()
        sources = []
        for path, size, mtime, inode in self.db.execute('SELECT path,size,mtime,inode FROM source'):
            parent = next((root for root in self.roots if Path(root['path']) in Path(path).parents and root['path'] in offsets), None)
            if parent is not None:
                sources.append((path, (size, mtime, inode), offsets[parent['path']]))
        self.phase = 'mapping'
        self.publish(force=True)
        if not sources:
            return IntervalIndex([])
        process = subprocess.Popen([str(self.helper)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        def feed():
            try:
                for path, _, _ in sources:
                    process.stdin.write(path.encode('utf-8') + b'\0')
                process.stdin.close()
            except (OSError, ValueError):
                pass
        writer = threading.Thread(target=feed, daemon=True)
        writer.start()
        intervals = []
        selector = selectors.DefaultSelector()
        selector.register(process.stdout, selectors.EVENT_READ)
        buffer = bytearray()
        received = 0
        last_root_check = time.monotonic()
        try:
            eof = False
            while not eof:
                self.guard()
                if time.monotonic() - last_root_check > 5:
                    self.check_roots(); last_root_check = time.monotonic()
                if not selector.select(timeout=0.2):
                    continue
                block = os.read(process.stdout.fileno(), 65536)
                if not block:
                    eof = True
                    break
                buffer.extend(block)
                while b'\n' in buffer:
                    line, _, rest = buffer.partition(b'\n'); buffer = bytearray(rest)
                    result = json.loads(line)
                    index = result['index']
                    if index != received or index >= len(sources):
                        raise RuntimeError('Unexpected extent helper output')
                    received += 1
                    path, stamp, shift = sources[index]
                    actual = (result['size'], result['mtime'], result['inode'])
                    if actual != stamp:
                        self.mapping_errors += 1
                        continue
                    if result['error']:
                        self.mapping_errors += 1
                    else:
                        self.source_mapped += 1
                    # Even a partial hint must be content-verified before use.
                    for logical, physical, length in result['extents']:
                        start = physical + shift
                        if logical < 0 or physical < 0 or length <= 0 or logical + length > stamp[0] or start + length > self.config['source']['disk']['size']:
                            continue
                        intervals.append((start, start + length, path, logical, stamp))
                    self.publish()
            if buffer or received != len(sources) or process.wait(timeout=3) != 0:
                raise RuntimeError('Incomplete extent helper output')
        finally:
            selector.close()
            if process.poll() is None:
                process.terminate()
                try: process.wait(timeout=3)
                except subprocess.TimeoutExpired: process.kill(); process.wait(timeout=3)
            process.stdout.close()
            if not process.stdin.closed:
                process.stdin.close()
            writer.join(timeout=1)
        self.check_roots()
        return IntervalIndex(intervals)

    def verify_candidates(self, intervals):
        items = []
        for path, stamp, _ in self.recovered_items():
            old = self.db.execute('SELECT status,size,mtime,inode FROM recovered WHERE path=?', (str(path),)).fetchone()
            if old and old[0] == 'existing' and tuple(old[1:]) == stamp:
                continue
            if old and tuple(old[1:]) != stamp:
                self.save_verdict(path, stamp, 'unmatched', reason='changed_since_comparison')
            items.append((path, stamp))
        self.embedded_total = len(items)
        self.phase = 'embedded'
        self.publish(force=True)
        sector = int(self.config['source']['disk']['blockSize'])
        for path, stamp in items:
            self.guard()
            name = re.match(r'^[fb](\d+)(?:[._]|$)', path.name)
            if name:
                start = int(name[1]) * sector
                recovery_digest = None
                attempted = set()
                for physical, stop, source, logical, source_stamp in intervals.containing(start, stamp[0]):
                    slice_offset = logical + start - physical
                    key = source, slice_offset
                    if key in attempted:
                        continue
                    attempted.add(key)
                    try:
                        if recovery_digest is None:
                            recovery_digest = self.hash_file(path, stamp)
                        digest = self.slice_digest(source, source_stamp, slice_offset, stamp[0])
                        if digest == recovery_digest:
                            self.save_verdict(path, stamp, 'existing', original=source, digest=digest, reason='embedded_sha256:' + str(slice_offset))
                            self.embedded_existing += 1
                            break
                    except OSError:
                        self.read_errors += 1
            self.embedded_checked += 1
            self.publish()
        self.check_roots()

    def extend(self):
        offsets = mapping_offsets(self.config, self.roots) if self.verify_readonly else {root['path']: 0 for root in self.roots}
        if offsets and self.helper.is_file():
            intervals = self.build_intervals(offsets)
            self.verify_candidates(intervals)
        self.phase = 'complete'
        self.completed = True
        self.publish(force=True)

    def compare(self):
        super().compare()
        self.extend()

    def run_extension(self):
        self.open()
        try:
            self.guard(force=True); self.check_roots()
            # Preserve the original whole-file classifications as a local backup.
            backup = self.job / '完整檔案比對備份.sqlite'
            if not backup.exists():
                with sqlite3.connect(str(backup)) as connection:
                    self.db.backup(connection)
            old = json.loads((self.job / base.SNAPSHOT).read_text())
            self.source_count = old['sourceCount']; self.source_errors = old['sourceErrors']
            self.read_errors = old['readErrors']; self.catalog_complete = old['catalogComplete']
            self.total = len(self.recovered_items())
            self.extend()
        except base.StopComparison:
            self.phase = 'paused'; self.publish(force=True)
        except Exception as error:
            self.phase = 'error'; self.message = str(error); self.publish(force=True); raise
        finally:
            self.db.close(); self.lock.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--config', required=True)
    parser.add_argument('--helper')
    parser.add_argument('--extend-existing', action='store_true')
    args = parser.parse_args()
    config_path = Path(args.config).resolve()
    config = json.loads(config_path.read_text())
    job = Path(config['jobPath']).resolve()
    if config.get('ownerUID') != os.getuid() or config_path != job / '工作設定.json':
        raise RuntimeError('工作身份或路徑不符。')
    phase = json.loads((job / '掃描狀態.json').read_text()).get('phase')
    if phase in ('preparing', 'authorizing', 'scanning', 'pausing'):
        raise RuntimeError('請先暫停掃描。')
    with base.comparison_roots(config, job) as roots:
        helper = Path(args.helper) if args.helper else Path(__file__).resolve().parent.parent / 'MacOS/ExtentMap'
        comparator = EmbeddedComparator(job, roots, helper, config)
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, lambda *_: setattr(comparator, 'stop_requested', True))
        if args.extend_existing:
            comparator.run_extension()
        else:
            comparator.run()

if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

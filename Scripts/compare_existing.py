#!/usr/bin/env python3
"""Read-only source inventory + exact-content filtering. Never labels a file deleted."""
import argparse
from contextlib import contextmanager, ExitStack
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import sqlite3
import stat
import subprocess
import sys
import time
import uuid

PHOTOS = set('jpg jpeg png heic heif gif tif tiff bmp webp jp2 cr2 cr3 crw nef arw dng orf rw2 raf mrw x3f pef sr2'.split())
VIDEOS = set('avi divx flv asf wmv dv dif rm rmvb mkv webm mov qt mp4 m4v 3gp 3gpp 3g2 3gpp2 f4v mpg mpeg mpe m1v m2v m2p vob dat mod m2ts mts mt2s ts m2t tod'.split())
SKIP_DIRS = {'.Trashes', '.Trash', '.Spotlight-V100', '.fseventsd', '.TemporaryItems', '.DocumentRevisions-V100'}
SNAPSHOT = '現有檔案比對.json'
STOP_FILE = '停止檔案比對'
LOCK_FILE = '現有檔案比對.lock'


class StopComparison(Exception):
    pass


def is_media(path):
    ext = path.suffix.lower().lstrip('.')
    if ext != 'dat':
        return ext in PHOTOS or ext in VIDEOS
    fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return False
        header = os.read(fd, 24)
        return len(header) == 24 and (
            (header[:4] == b'RIFF' and header[8:12] == b'CDXA')
            or (header[:4] == bytes((0, 0, 1, 0xba)) and (header[4] >> 4 == 2 or header[4] >> 6 == 1)))
    finally:
        os.close(fd)


def disk_plist(*args):
    p = subprocess.run(['/usr/sbin/diskutil', *args], capture_output=True, timeout=45)
    if p.returncode:
        raise RuntimeError(p.stdout.decode(errors='replace') + p.stderr.decode(errors='replace'))
    return plistlib.loads(p.stdout)


def resolve_disk(config):
    expected = config['source'].get('disk')
    if not expected:
        raise RuntimeError('磁盘映像没有可直接比对的来源目录。')
    disks = disk_plist('list', '-plist', 'external', 'physical').get('AllDisksAndPartitions', [])
    matches = [d for d in disks if sorted(p.get('DiskUUID', '') for p in d.get('Partitions', []) if p.get('DiskUUID')) == sorted(expected['partitionUUIDs']) and d.get('Size') == expected['size']]
    if len(matches) != 1:
        raise RuntimeError('来源硬盘身份不符或未连接。')
    disk = matches[0]
    info = disk_plist('info', '-plist', disk['DeviceIdentifier'])
    if info.get('Internal') is not False or info.get('MediaName') != expected['mediaName']:
        raise RuntimeError('来源不是原来的外接硬盘。')
    return disk


@contextmanager
def comparison_roots(config, job):
    """Share the worker's disk locks before mounting or opening any files."""
    disk = resolve_disk(config)
    root = next(path for path in (job, *job.parents) if path.is_mount())
    info = disk_plist('info', '-plist', str(root))
    stores = info.get('APFSPhysicalStores', [])
    outputs = {disk_plist('info', '-plist', s['APFSPhysicalStore'])['ParentWholeDisk'] for s in stores}
    if not outputs:
        outputs = {info['ParentWholeDisk']}
    if disk['DeviceIdentifier'] in outputs:
        raise RuntimeError('請把恢復結果儲存到另一顆實體磁碟。')
    directory = Path.home() / 'Library/Application Support/ShiguangRecovery/Locks'
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    with ExitStack() as locks:
        for device in sorted(outputs | {disk['DeviceIdentifier']}):
            fd = os.open(directory / ('store-' + device), os.O_RDONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
            locks.callback(os.close, fd)
            try:
                fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise RuntimeError('另一項工作正在掃描這顆磁碟。') from exc
        if resolve_disk(config)['DeviceIdentifier'] != disk['DeviceIdentifier']:
            raise RuntimeError('來源磁碟的身分已改變。')
        yield resolve_roots(config, disk)


def resolve_roots(config, disk=None):
    disk = disk or resolve_disk(config)
    parts = disk.get('Partitions', [])
    part_ids = {p['DeviceIdentifier'] for p in parts}
    volumes = [p['DeviceIdentifier'] for p in parts if p.get('Content') not in ('EFI', 'Apple_APFS')]
    for container in disk_plist('apfs', 'list', '-plist').get('Containers', []):
        stores = container.get('PhysicalStores', [])
        if part_ids.intersection(s['DeviceIdentifier'] for s in stores):
            if len(stores) != 1:
                raise RuntimeError('不支持跨硬盘的来源容器。')
            volumes.extend(v['DeviceIdentifier'] for v in container.get('Volumes', []))
    roots = []
    for device in volumes:
        vi = disk_plist('info', '-plist', device)
        if vi.get('Encryption') or vi.get('FileVault') or vi.get('Locked'):
            raise RuntimeError('不支持加密的来源卷宗。')
        if not vi.get('MountPoint'):
            result = subprocess.run(['/usr/sbin/diskutil', 'mount', 'readOnly', '/dev/' + device], capture_output=True, timeout=45)
            if result.returncode:
                raise RuntimeError('无法以只读方式挂载来源。')
            vi = disk_plist('info', '-plist', device)
        if not vi.get('MountPoint') or vi.get('WritableVolume') is not False:
            raise RuntimeError('来源必须以只读方式挂载。')
        root = Path(vi['MountPoint']).resolve()
        roots.append({'path': str(root), 'device': device, 'uuid': vi.get('VolumeUUID', '')})
    if not roots:
        raise RuntimeError('没有可读取的来源卷宗。')
    return roots


def file_stamp(path):
    s = os.stat(path, follow_symlinks=False)
    if not stat.S_ISREG(s.st_mode):
        raise OSError('Not a regular file')
    return s.st_size, s.st_mtime_ns, s.st_ino


class Comparator:
    def __init__(self, job, roots, verify_readonly=True):
        self.job = Path(job).resolve()
        self.roots = roots
        self.verify_readonly = verify_readonly
        self.phase = 'indexing'
        self.message = ''
        self.source_count = 0
        self.source_errors = 0
        self.read_errors = 0
        self.bytes_read = 0
        self.last_publish = 0
        self.last_guard = 0
        self.stop_requested = False
        self.catalog_complete = False
        self.total = 0
        self.lock = None
        self.db = None
        self.completed = False

    def guard(self, force=False):
        now = time.monotonic()
        if self.stop_requested or (self.job / STOP_FILE).exists():
            raise StopComparison()
        if not force and now - self.last_guard < 1:
            return
        self.last_guard = now
        try:
            phase = json.loads((self.job / '掃描狀態.json').read_text()).get('phase')
        except (OSError, ValueError):
            phase = None
        if phase in ('preparing', 'authorizing', 'scanning', 'pausing'):
            self.message = '扫描中'
            raise StopComparison()

    def open(self):
        self.lock = (self.job / LOCK_FILE).open('a+b')
        try:
            fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError('比对已经在运行。')
        self.db = sqlite3.connect(str(self.job / '現有檔案比對.sqlite'))
        self.db.execute('PRAGMA journal_mode=WAL')
        self.db.execute('PRAGMA busy_timeout=5000')
        self.db.executescript('''
          CREATE TABLE IF NOT EXISTS source(path TEXT PRIMARY KEY,size INTEGER,mtime INTEGER,inode INTEGER,generation TEXT,sample TEXT,digest TEXT);
          CREATE INDEX IF NOT EXISTS source_size ON source(size);
          CREATE TABLE IF NOT EXISTS recovered(path TEXT PRIMARY KEY,size INTEGER,mtime INTEGER,inode INTEGER,status TEXT,original TEXT,digest TEXT,reason TEXT);
        ''')
        self.db.commit()

    def publish(self, force=False):
        now = time.monotonic()
        if not force and now - self.last_publish < 4:
            return
        self.last_publish = now
        self.db.commit()
        files = {}
        counts = {'existing': 0, 'unmatched': 0, 'error': 0}
        for path, size, mtime, inode, status, original, reason in self.db.execute('SELECT path,size,mtime,inode,status,original,reason FROM recovered'):
            files[path] = {'size': size, 'modified': mtime / 1_000_000_000, 'inode': inode, 'status': status, 'original': original or '', 'reason': reason or ''}
            counts[status] = counts.get(status, 0) + 1
        checked = sum(counts.values())
        value = {'version': 1, 'phase': self.phase, 'message': self.message, 'pid': os.getpid(), 'updated': time.time(),
                 'sourceCount': self.source_count, 'sourceErrors': self.source_errors, 'readErrors': self.read_errors,
                 'catalogComplete': self.catalog_complete, 'bytesRead': self.bytes_read, 'total': self.total, 'checked': checked,
                 'existing': counts['existing'], 'unmatched': counts['unmatched'], 'pending': max(0, self.total - checked), 'files': files}
        value.update(self.extra_snapshot())
        temp = self.job / ('.compare-' + uuid.uuid4().hex + '.tmp')
        with temp.open('w') as stream:
            json.dump(value, stream, ensure_ascii=False, separators=(',', ':'))
        os.replace(temp, self.job / SNAPSHOT)

    def extra_snapshot(self):
        return {}

    def check_roots(self):
        if not self.verify_readonly:
            return
        for root in self.roots:
            vi = disk_plist('info', '-plist', root['device'])
            if vi.get('WritableVolume') is not False or vi.get('VolumeUUID') != root['uuid'] or vi.get('MountPoint') != root['path']:
                raise RuntimeError('来源挂载状态改变，比对已停止。')

    def catalog(self):
        self.guard(force=True)
        self.check_roots()
        generation = uuid.uuid4().hex
        # Re-evaluate visibility against the current inventory, retaining only
        # source hashes whose full file stamps remain identical.
        self.db.execute('DELETE FROM recovered')
        def error(_):
            self.source_errors += 1
        for root in self.roots:
            base = Path(root['path']).resolve()
            if self.job == base or base in self.job.parents:
                raise RuntimeError('结果位置不能位于来源硬盘中。')
            for directory, dirs, names in os.walk(base, followlinks=False, onerror=error):
                self.guard()
                dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not (Path(directory) / d).is_symlink()]
                for name in names:
                    path = Path(directory) / name
                    if path.is_symlink():
                        continue
                    try:
                        if not is_media(path):
                            continue
                        size, mtime, inode = file_stamp(path)
                        if size <= 0:
                            continue
                        old = self.db.execute('SELECT size,mtime,inode,sample,digest FROM source WHERE path=?', (str(path),)).fetchone()
                        sample, digest = (old[3], old[4]) if old and tuple(old[:3]) == (size, mtime, inode) else (None, None)
                        self.db.execute('INSERT OR REPLACE INTO source VALUES(?,?,?,?,?,?,?)', (str(path), size, mtime, inode, generation, sample, digest))
                        self.source_count += 1
                    except OSError:
                        self.source_errors += 1
                    self.publish()
        self.db.execute('DELETE FROM source WHERE generation!=?', (generation,))
        self.catalog_complete = self.source_errors == 0
        self.db.commit()
        self.check_roots()

    def hash_file(self, path, expected, sample=False):
        self.guard()
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            before = os.fstat(fd)
            stamp = (before.st_size, before.st_mtime_ns, before.st_ino)
            if stamp != expected:
                raise OSError('文件已改变')
            digest = hashlib.sha256()
            if sample:
                digest.update(str(before.st_size).encode() + b'\0')
                for offset in sorted({0, max(0, before.st_size // 2 - 32768), max(0, before.st_size - 65536)}):
                    data = os.pread(fd, min(65536, before.st_size - offset), offset)
                    digest.update(offset.to_bytes(8, 'big') + data)
                    self.bytes_read += len(data)
            else:
                while True:
                    self.guard()
                    data = os.read(fd, 1024 * 1024)
                    if not data:
                        break
                    digest.update(data)
                    self.bytes_read += len(data)
                    self.publish()
            after = os.fstat(fd)
            if (after.st_size, after.st_mtime_ns, after.st_ino) != expected:
                raise OSError('文件正在写入')
            return digest.hexdigest()
        finally:
            os.close(fd)

    def recovered_items(self):
        items = []
        for folder in sorted(self.job.glob('recup_dir.*')):
            if not folder.is_dir() or folder.is_symlink():
                continue
            for directory, dirs, files in os.walk(folder, followlinks=False):
                dirs[:] = [d for d in dirs if not (Path(directory) / d).is_symlink()]
                for name in files:
                    path = Path(directory) / name
                    if path.is_symlink():
                        continue
                    try:
                        if not is_media(path):
                            continue
                        stamp = file_stamp(path)
                        if stamp[0] > 0:
                            items.append((path, stamp, path.suffix.lower().lstrip('.') in PHOTOS))
                    except OSError:
                        pass
        # Photos first, then short videos. Large clips never block early photos.
        return sorted(items, key=lambda x: (not x[2], x[1][0], str(x[0])))

    def save_verdict(self, path, stamp, status, original='', digest='', reason=''):
        self.db.execute('INSERT OR REPLACE INTO recovered VALUES(?,?,?,?,?,?,?,?)', (str(path), *stamp, status, original, digest, reason))

    def compare(self):
        items = self.recovered_items()
        self.total = len(items)
        self.phase = 'matching'
        self.publish(force=True)
        # Resolve every impossible size immediately so useful results appear
        # before reading the potentially large matching files.
        sizes = {s[0] for s in self.db.execute('SELECT DISTINCT size FROM source')}
        for path, stamp, _ in items:
            if stamp[0] not in sizes:
                self.save_verdict(path, stamp, 'unmatched', reason='size')
        self.publish(force=True)
        for path, stamp, _ in items:
            self.guard()
            if stamp[0] not in sizes:
                continue
            found = False
            candidate_error = False
            try:
                sample = self.hash_file(path, stamp, sample=True)
                recovery_digest = None
                rows = self.db.execute('SELECT path,size,mtime,inode,sample,digest FROM source WHERE size=?', (stamp[0],)).fetchall()
                for original, size, mtime, inode, original_sample, original_digest in rows:
                    self.guard()
                    original_stamp = (size, mtime, inode)
                    try:
                        if not original_sample:
                            original_sample = self.hash_file(original, original_stamp, sample=True)
                            self.db.execute('UPDATE source SET sample=? WHERE path=?', (original_sample, original))
                        if original_sample != sample:
                            continue
                        if recovery_digest is None:
                            recovery_digest = self.hash_file(path, stamp)
                        if not original_digest:
                            original_digest = self.hash_file(original, original_stamp)
                            self.db.execute('UPDATE source SET digest=? WHERE path=?', (original_digest, original))
                        if original_digest == recovery_digest:
                            self.save_verdict(path, stamp, 'existing', original=original, digest=recovery_digest, reason='sha256')
                            found = True
                            break
                    except OSError:
                        candidate_error = True
                        self.read_errors += 1
                if not found:
                    status = 'error' if candidate_error else 'unmatched'
                    self.save_verdict(path, stamp, status, reason='source_unreadable' if candidate_error else 'content')
            except OSError:
                self.read_errors += 1
                self.save_verdict(path, stamp, 'error', reason='file_changed_or_unreadable')
            self.publish()
        self.phase = 'complete'
        self.completed = True
        self.publish(force=True)

    def run(self):
        self.open()
        try:
            self.publish(force=True)
            self.catalog()
            self.compare()
        except StopComparison:
            self.phase = 'paused'
            self.publish(force=True)
        except Exception as error:
            self.phase = 'error'
            self.message = str(error)
            self.publish(force=True)
            raise
        finally:
            self.db.close()
            self.lock.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--config', required=True)
    args = parser.parse_args()
    config_path = Path(args.config).resolve()
    config = json.loads(config_path.read_text())
    job = Path(config['jobPath']).resolve()
    if config.get('ownerUID') != os.getuid() or config_path != job / '工作設定.json':
        raise RuntimeError('工作身份或路径不符。')
    phase = json.loads((job / '掃描狀態.json').read_text()).get('phase')
    if phase in ('preparing', 'authorizing', 'scanning', 'pausing'):
        raise RuntimeError('请先暂停扫描。')
    with comparison_roots(config, job) as roots:
        comparator = Comparator(job, roots)
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, lambda *_: setattr(comparator, 'stop_requested', True))
        comparator.run()


if __name__ == '__main__':
    try:
        main()
    except Exception as error:
        print(str(error), file=sys.stderr)
        sys.exit(1)

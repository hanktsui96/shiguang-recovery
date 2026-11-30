#!/usr/bin/env python3
"""Generate original test patterns, play the different encodings, then carve a synthetic disk."""
import hashlib
import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
FFMPEG = next((p for p in (Path('/opt/homebrew/bin/ffmpeg'), Path('/usr/local/bin/ffmpeg')) if p.is_file()), None)


def check(folder, checker):
    album = folder / 'recup_dir.1'
    album.mkdir()
    samples = []

    def encode(name, options, seconds=2, size='176x144', rate=12, audio=True):
        destination = album / name
        args = [str(FFMPEG), '-v', 'error', '-nostdin', '-y', '-f', 'lavfi', '-i', f'testsrc2=s={size}:r={rate}']
        if audio:
            args += ['-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=44100']
        subprocess.run(args + ['-t', str(seconds), '-threads', '2', *options, str(destination)], check=True, timeout=60)
        samples.append(dict(filename=name, seconds=seconds, audio=audio))
        return destination

    encode('camera-mjpeg.avi', ['-c:v', 'mjpeg', '-q:v', '5', '-c:a', 'pcm_u8', '-ac', '1'])
    encode('home-XVID.avi', ['-c:v', 'mpeg4', '-vtag', 'XVID', '-bf', '1', '-c:a', 'libmp3lame'], seconds=26)
    encode('packed-DivX.avi', ['-c:v', 'mpeg4', '-vtag', 'DIVX', '-c:a', 'libmp3lame'])
    encode('DV-AVI.avi', ['-pix_fmt', 'yuv420p', '-c:v', 'dvvideo', '-c:a', 'pcm_s16le', '-ar', '48000'], size='720x576', rate=25)
    encode('spark.flv', ['-c:v', 'flv', '-c:a', 'libmp3lame'], seconds=25)
    encode('avc.flv', ['-c:v', 'libx264', '-c:a', 'aac'])
    encode('archive-mpeg4.mkv', ['-c:v', 'mpeg4', '-bf', '1', '-c:a', 'libmp3lame'], seconds=26)
    encode('archive-h264.mkv', ['-c:v', 'libx264', '-c:a', 'aac'])
    encode('windows-media.wmv', ['-c:v', 'wmv2', '-c:a', 'wmav2'])
    encode('windows-black-lead.wmv', ['-vf', "drawbox=color=black:t=fill:enable='lt(t,4)'",
                                      '-c:v', 'wmv2', '-c:a', 'wmav2'], seconds=11)
    samples[-1]['firstVisible'] = 4
    late = encode('windows-late-scene.asf', ['-vf', "drawbox=color=black:t=fill:enable='lt(t,24)'",
                                            '-c:v', 'wmv2', '-c:a', 'wmav2'], seconds=42)
    with late.open('r+b') as stream:
        # Shape a large input without spending disk space or read time filling its tail.
        stream.truncate(129 * 1024 * 1024)
    samples[-1].update(firstVisible=24, excerptAt=20)
    encode('quicktime.mov', ['-c:v', 'cinepak', '-c:a', 'pcm_s16be'], rate=5)
    encode('miniDV.dv', ['-pix_fmt', 'yuv420p', '-c:v', 'dvvideo', '-f', 'dv'], size='720x576', rate=25, audio=False)
    encode('realvideo.rm', ['-c:v', 'rv20', '-c:a', 'ac3', '-ar', '44100', '-f', 'rm'])
    encode('phone.3gp', ['-c:v', 'h263', '-c:a', 'aac'])
    encode('DVD.vob', ['-target', 'pal-dvd', '-f', 'vob'], size='720x576', rate=25)
    mpg = encode('VideoCD.mpg', ['-target', 'pal-vcd', '-f', 'vcd'], size='352x288', rate=25)
    # A real CD-XA wrapper contains raw Mode 2 Form 2 sectors, with a repeated subheader.
    payload = mpg.read_bytes()
    assert len(payload) % 2324 == 0
    sectors = bytearray()
    for pos in range(0, len(payload), 2324):
        sectors.extend(b'\x00' + b'\xff'*10 + b'\x00\x00\x02\x00\x02' + b'\x01\x01\x62\x00'*2)
        sectors.extend(payload[pos:pos+2324] + bytes(4))
    content = b'CDXAfmt ' + struct.pack('<I', 16) + bytes(16) + b'data' + struct.pack('<I', len(sectors)) + sectors
    (album/'AVSEQ01.DAT').write_bytes(b'RIFF' + struct.pack('<I', len(content)) + content)
    samples.append(dict(filename='AVSEQ01.DAT', seconds=2, audio=True))
    (album/'other.DAT').write_bytes(b'unrelated application data'*30)
    (folder/'samples.json').write_text(json.dumps(samples))
    subprocess.run([str(checker), '--legacy-video', str(folder)], check=True, timeout=180)

    fixtures = ['camera-mjpeg.avi', 'spark.flv', 'archive-h264.mkv', 'miniDV.dv', 'realvideo.rm']
    image = folder/'media.img'
    with image.open('wb') as output:
        for name in fixtures:
            output.seek(((output.tell() // 65536) + 2) * 65536)
            output.write((album/name).read_bytes())
        output.write(bytes(65536))
    before = hashlib.sha256(image.read_bytes()).digest()
    config = Path(subprocess.check_output([str(ROOT/'build/CoreChecks'), 'prepare', str(image), str(folder)], text=True).strip())
    worker = ROOT/'artifacts/拾光恢復.app/Contents/MacOS/RecoveryWorker'
    subprocess.run([str(worker), '--config', str(config)], check=True, timeout=60, capture_output=True)
    carved = list(config.parent.glob('recup_dir.*/*'))
    for name in fixtures:
        data = (album/name).read_bytes()
        # Some header-based carvers include harmless padding or omit trailing indexes.
        matches = [p for p in carved if p.suffix == Path(name).suffix and p.read_bytes()[:1024] == data[:1024]]
        assert matches, (name, [(p.suffix, p.stat().st_size) for p in carved])
        probe = [str(FFMPEG), '-v', 'error', '-nostdin', '-i', str(matches[0]), '-map', '0:v:0', '-frames:v', '1', '-f', 'framehash', '-']
        decoded = subprocess.check_output(probe, stderr=subprocess.DEVNULL, timeout=20)
        assert any(line.startswith(b'0,') for line in decoded.splitlines()), name
    assert hashlib.sha256(image.read_bytes()).digest() == before
    print('PASS: recovered and decoded AVI, FLV, MKV, DV and RM from a read-only synthetic disk', flush=True)


if __name__ == '__main__':
    if not FFMPEG:
        print('SKIP: optional local FFmpeg legacy video tests')
    else:
        checker = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT/'build/MediaChecks').resolve()
        with tempfile.TemporaryDirectory(dir=ROOT/'build') as temporary:
            check(Path(temporary).resolve(), checker)


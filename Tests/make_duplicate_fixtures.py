"""Build disposable media with known duplicate relationships for the native scanner."""
import binascii
import json
import math
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import uuid
import zlib


def make(root):
    root = Path(root).resolve()
    root.mkdir(mode=0o700, parents=True, exist_ok=False)
    image = root / 'fixture.img'
    image.write_bytes(b'original disk image' * 100)
    media = root / 'recup_dir.1'
    media.mkdir()
    config = dict(version=1, id=str(uuid.uuid4()).upper(), createdAt='2026-01-01T00:00:00Z', ownerUID=os.getuid(),
                  source=dict(imagePath=str(image), imageSize=image.stat().st_size, imageResourceID=image.stat().st_ino),
                  jobPath=str(root), photos=True, videos=True, keepBroken=True)
    (root / '工作設定.json').write_text(json.dumps(config))
    def chunk(kind, body):
        return struct.pack('!I', len(body)) + kind + body + struct.pack('!I', binascii.crc32(kind + body) & 0xffffffff)
    def photo(name, burst=False):
        w, h = 320, 240
        pixels = bytearray()
        for y in range(h):
            pixels.append(0)
            for x in range(w):
                r = int(115 + 58 * math.sin(x/37 + y/53) + 16 * math.sin(y/8))
                g = int(120 + 66 * math.cos(x/41 - y/35))
                b = int(118 + 71 * math.sin(x/34 - y/47))
                if 20 < x < 55 and 40 < y < 75: r, g, b = 242, 220, 135
                if 180 < x < 204 and 65 < y < 91 and burst: r, g, b = 20, 20, 20
                pixels.extend((r, g, b))
        body = chunk(b'IHDR', struct.pack('!IIBBBBB', w, h, 8, 2, 0, 0, 0))
        (media / name).write_bytes(b'\x89PNG\r\n\x1a\n' + body + chunk(b'IDAT', zlib.compress(pixels)) + chunk(b'IEND', b''))
    photo('f01-master.png'); photo('f04-burst.png', True)
    shutil.copy(media / 'f01-master.png', media / 'f02-copy.png')
    ff = shutil.which('ffmpeg') or next(p for p in ['/opt/homebrew/bin/ffmpeg','/usr/local/bin/ffmpeg'] if Path(p).is_file())
    def render(*args):
        subprocess.run([ff, '-nostdin', '-hide_banner', '-loglevel', 'error', '-y', '-threads', '1', *map(str,args)],check=True)
    render('-i',media/'f01-master.png','-vf','scale=160:120','-q:v','2',media/'f03-small.jpg')
    render('-i',media/'f01-master.png','-vf','crop=260:196:30:22,scale=160:120','-q:v','2',media/'f05-crop.jpg')
    corrupt = (media/'f01-master.png').read_bytes()[:1400]
    (media/'f06-broken.png').write_bytes(corrupt); (media/'f07-broken-copy.png').write_bytes(corrupt)
    damaged = media/'f08-damaged-large.png'
    render('-i',media/'f01-master.png','-vf','scale=640:480',damaged)
    assert damaged.read_bytes()[-8:-4] == b'IEND'
    damaged.write_bytes(damaged.read_bytes()[:-12])
    base = media/'f10-master.mp4'
    render('-f','lavfi','-i','testsrc2=size=320x180:rate=12','-f','lavfi','-i','sine=frequency=440:sample_rate=44100',
           '-t','4','-c:v','libx264','-g','12','-crf','17','-c:a','aac','-metadata:s:a:0','language=und',base)
    shutil.copy(base,media/'f11-copy.mp4')
    render('-i',base,'-vf','scale=160:90','-c:v','mpeg4','-q:v','3','-c:a','aac',media/'f12-small.mp4')
    render('-i',base,'-f','lavfi','-i','sine=frequency=1800:sample_rate=44100','-map','0:v:0','-map','1:a:0',
           '-t','4','-c:v','copy','-c:a','aac',media/'f13-dub.mp4')
    render('-i',base,'-t','2.6','-c:v','libx264','-c:a','aac',media/'f14-cut.mp4')
    sub = root/'captions.srt'; sub.write_text('1\n00:00:00,100 --> 00:00:03,700\nTest caption\n')
    render('-i',base,'-i',sub,'-map','0','-map','1','-c','copy','-c:s','mov_text',media/'f15-caption.mp4')
    render('-i',base,'-vf','drawbox=x=15:y=140:w=290:h=25:color=white:t=fill','-c:v','libx264','-c:a','copy',media/'f16-burned.mp4')
    outside = root.parent / (root.name+'-outside.jpg'); shutil.copy(media/'f03-small.jpg',outside)
    (media/'f90-symlink.jpg').symlink_to(outside)
    return root


if __name__ == '__main__':
    print(make(sys.argv[1]))

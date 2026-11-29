"""Build the small FAT12 disk used in the playable opening from fictional photos."""
import struct
import sys
from pathlib import Path


def make_disk(assets, destination):
    sector = 512
    disk = bytearray(2880 * sector)
    disk[:11] = b"\xeb\x3c\x90SHIGUANG"
    struct.pack_into("<HBHBHHBHHHII", disk, 11, sector, 1, 1, 2, 224, 2880, 0xF0, 9, 18, 2, 0, 0)
    disk[38] = 0x29
    struct.pack_into("<I", disk, 39, 20020818)
    disk[43:54] = b"SUMMER 2002"
    disk[54:62] = b"FAT12   "
    disk[510:512] = b"\x55\xaa"
    fat = bytearray(9 * sector)
    fat[:3] = b"\xf0\xff\xff"
    root_start = 19 * sector
    disk[root_start:root_start + 12] = b"SUMMER 2002\x08"

    def allocate(cluster, following):
        offset = cluster * 3 // 2
        pair = int.from_bytes(fat[offset:offset + 2], "little")
        pair = (pair & 0x000F) | (following << 4) if cluster % 2 else (pair & 0xF000) | following
        struct.pack_into("<H", fat, offset, pair)

    cluster = 2
    for index, name in enumerate(["soda", "height", "lane"]):
        photo = (assets / (name + ".jpg")).read_bytes()
        if not photo.startswith(b"\xff\xd8\xff") or not photo.endswith(b"\xff\xd9"):
            raise ValueError(f"Invalid JPEG: {name}")
        count = (len(photo) + sector - 1) // sector
        start = (33 + cluster - 2) * sector
        if start + count * sector > len(disk):
            raise ValueError("Album photos exceed the floppy capacity")
        disk[start:start + len(photo)] = photo
        entry = root_start + (index + 1) * 32
        disk[entry:entry + 11] = f"IMG_{index + 16:04}JPG".encode("ascii")
        disk[entry + 11] = 0x20
        struct.pack_into("<HHHI", disk, entry + 22, 16 << 11, (22 << 9) | (8 << 5) | 18, cluster, len(photo))
        if name == "height":
            # FAT deletion marks the name and releases the chain. The sectors survive.
            disk[entry] = 0xE5
        else:
            for item in range(cluster, cluster + count):
                allocate(item, item + 1 if item < cluster + count - 1 else 0xFFF)
        cluster += count
    disk[sector:10 * sector] = fat
    disk[10 * sector:19 * sector] = fat
    destination.write_bytes(disk)


if __name__ == "__main__":
    make_disk(Path(sys.argv[1]), Path(sys.argv[2]))

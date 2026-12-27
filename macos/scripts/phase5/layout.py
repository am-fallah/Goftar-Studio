#!/usr/bin/env python3
"""Write a single Finder icon view on a freshly created HFS+ installer."""
from pathlib import Path
from struct import pack
import datetime
import plistlib
import sys


def words(*values):
    return pack('>' + 'I' * len(values), *values)


def alias(volume):
    # A v2 HFS+ file alias, built on this volume so the creation dates and
    # catalog IDs are correct. Finder-generated bookmarks can also embed the
    # developer's home path, original writable image and host volume UUID.
    folder = volume / '.background'
    picture = folder / 'background.tiff'
    volume_name, filename = volume.name.encode(), picture.name.encode()
    mac_epoch = 2082844800

    def times(item):
        created = int(item.stat().st_birthtime)
        offset = datetime.datetime.fromtimestamp(created).astimezone().utcoffset()
        utc = created + mac_epoch
        return utc + int(offset.total_seconds()), pack('>Q', utc << 16)

    def tag(kind, data):
        return pack('>hH', kind, len(data)) + data + bytes(len(data) % 2)

    def text(name):
        return pack('>H', len(name)) + name.encode('utf-16be')

    vol_date, vol_utc = times(volume)
    pic_date, pic_utc = times(picture)
    parent = folder.stat().st_ino
    fields = b''.join((
        tag(0, folder.name.encode()), tag(16, vol_utc), tag(17, pic_utc),
        tag(1, words(parent)), tag(2, volume_name + b':.background:\0' + filename),
        tag(14, text(picture.name)), tag(15, text(volume.name)),
        tag(18, b'/.background/background.tiff'), tag(19, b'/Volumes/' + volume_name),
        tag(-1, b'')
    ))
    return pack('>4xHHh28pI2shI64pII8xhhI12x', 150 + len(fields), 2, 0,
                volume_name, vol_date, b'H+', 5, parent, filename, picture.stat().st_ino,
                pic_date, -1, -1, 0x0d02) + fields


def finder_view(volume):
    def entry(item, key, kind, value):
        name = item.encode('utf-16be')
        if isinstance(value, dict):
            value = plistlib.dumps(value, fmt=plistlib.FMT_BINARY)
        if kind == b'blob':
            value = words(len(value)) + value
        return words(len(name) // 2) + name + key + kind + value

    def position(item, x, y):
        return entry(item, b'Iloc', b'blob', words(x, y, 0xffffffff, 0xffff0000))

    # Finder stores the outer frame. The compact title bar is 32 pt on the
    # packaging Mac. Locations use the content area's upper-left origin.
    window = dict(WindowBounds='{{440, 265}, {560, 370}}', ShowStatusBar=False,
                  ShowToolbar=False, ShowTabView=False, ShowSidebar=False,
                  ContainerShowSidebar=False, ShowPathbar=False, ShowPreviewPane=False)
    view = dict(viewOptionsVersion=1, backgroundType=2, backgroundImageAlias=alias(volume),
                backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0,
                gridOffsetX=0.0, gridOffsetY=0.0, gridSpacing=100.0, arrangeBy='none',
                showItemInfo=False, showIconPreview=False, labelOnBottom=True,
                iconSize=112.0, textSize=14.0, scrollPositionX=0.0, scrollPositionY=0.0)
    return [
        entry('.', b'bwsp', b'blob', window),
        entry('.', b'icvp', b'blob', view),
        entry('.', b'vSrn', b'long', words(1)),
        position('Applications', 420, 190),
        position('Goftar Studio.app', 140, 190),
    ]


def write_store(volume):
    # Minimal Finder Bud1 store. Three allocations: allocator directory,
    # DSDB header and a single sorted leaf. Zero all unused bytes.
    entries = finder_view(volume)
    page = words(0, len(entries)) + b''.join(entries)
    if len(page) > 4096:
        raise ValueError('Finder view exceeds one page')
    data = bytearray(0x2804)
    data[:20] = words(1) + b'Bud1' + words(0x2000, 0x800, 0x2000)
    data[0x44:0x58] = words(2, 0, len(entries), 1, 4096)
    data[0x1004:0x1004 + len(page)] = page
    data[0x2004:0x2018] = words(3, 0, 0x2000 | 11, 0x40 | 5, 0x1000 | 12)
    frees = {5: (0x20, 0x60), 11: (0x800, 0x2800), 12: (0x3000,)}
    for shift in (*range(7, 11), *range(14, 31)):
        frees[shift] = (1 << shift,)
    directory = words(1) + b'\x04DSDB' + words(1)
    for shift in range(32):
        blocks = frees.get(shift, ())
        directory += words(len(blocks), *blocks)
    data[0x240c:0x240c + len(directory)] = directory
    with (volume / '.DS_Store').open('xb') as output:
        output.write(data)


if __name__ == '__main__':
    target = Path(sys.argv[1])
    if not target.is_mount() or target.name != 'Goftar Studio':
        sys.exit('Expected a freshly mounted Goftar Studio disk')
    write_store(target)

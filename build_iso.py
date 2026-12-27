#!/usr/bin/env python3
# 把 DBOS-SA-BOOT.IMG 打成可引导 ISO（isolinux + memdisk，no-emulation）
import os, shutil, subprocess, sys

VER = sys.argv[1] if len(sys.argv) > 1 else '95n4b'
SRC = 'DBOS-SA-BOOT.IMG'
ISO = f'DBOS-{VER}.iso'
D = 'work/isocd'

os.makedirs(D, exist_ok=True)
shutil.copy('/usr/lib/ISOLINUX/isolinux.bin', D)
shutil.copy('/usr/lib/syslinux/modules/bios/ldlinux.c32', D)
shutil.copy('/usr/lib/syslinux/memdisk', D)
shutil.copy(SRC, os.path.join(D, 'DBOS.IMG'))
open(os.path.join(D, 'isolinux.cfg'), 'w').write(
    'default dbos\nprompt 0\ntimeout 30\n\nlabel dbos\n  kernel memdisk\n  append initrd=DBOS.IMG\n'
)
subprocess.run(['genisoimage', '-quiet', '-o', ISO, '-V', f'DBOS {VER}',
                '-b', 'isolinux.bin', '-c', 'boot.cat', '-no-emul-boot',
                '-boot-load-size', '4', '-boot-info-table', D], check=True)
print(ISO, os.path.getsize(ISO), 'bytes')

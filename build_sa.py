#!/usr/bin/env python3
# 构建 DBOS SA 启动盘：引导扇区 + 内核（reserved 区）+ 合法 FAT12 文件系统
import subprocess, os, sys

MINRES = 96          # 至少给内核留 95 扇区(≈48KB)
MAXSECT = 560        # 实测上限：559 扇区(≈286KB)可启动；560 起 reserved 会吃掉数据区
TOTAL = 2880
FATSZ = 9
ROOTENT = 224


def sh(c):
    print('+', c)
    subprocess.run(c, shell=True, check=True)


sh('nasm -f bin -o dbos_sa.com dbos_sa.asm 2>nasm_kernel.log || (cat nasm_kernel.log; exit 1)')
ksize = os.path.getsize('dbos_sa.com')
nsect = (ksize + 511) // 512
RESERVED = max(MINRES, ((nsect + 1 + 7) // 8) * 8)
print(f'kernel {ksize} bytes -> {nsect} sectors (reserved {RESERVED}, room {RESERVED-1})')
assert nsect <= MAXSECT, f'kernel too big: {nsect} sectors > {MAXSECT}'
assert nsect + 1 <= RESERVED, 'kernel too big for reserved area'
assert RESERVED + 2 * FATSZ + 14 < TOTAL, 'reserved area too big'

sh('nasm -f bin -D NSECT=%d -D RESERVED=%d -o boot.bin sa_boot.asm' % (nsect, RESERVED))
bs = open('boot.bin', 'rb').read()
assert len(bs) == 512 and bs[-2:] == b'\x55\xaa'
assert bs[3:11] == b'DBOSSA10', bs[3:11]

img = bytearray(1474560)
img[0:512] = bs
kernel = open('dbos_sa.com', 'rb').read()
img[512:512 + len(kernel)] = kernel

# FAT1 / FAT2 头部：介质 F0 + 两个 0xFF
for f in range(2):
    off = (RESERVED + f * FATSZ) * 512
    img[off:off + 3] = b'\xF0\xFF\xFF'

open('DBOS-SA-BOOT.IMG', 'wb').write(bytes(img))
print('DBOS-SA-BOOT.IMG written (blank FAT12)')

# 放几个示例文件，方便文件管理器有东西看
samples = [
    ('work/samples/README.TXT', '::README.TXT'),
    ('work/samples/NOTES.TXT', '::NOTES.TXT'),
    ('work/samples/LANG.CFG', '::LANG.CFG'),
    ('work/samples/BIG.TXT', '::BIG.TXT'),
    ('work/samples/WORD.TXT', '::WORD.TXT'),
    ('work/samples/SLIDE.DPS', '::SLIDE.DPS'),
]
if all(os.path.exists(a) for a, _ in samples):
    for src, dst in samples:
        sh(f'mcopy -i DBOS-SA-BOOT.IMG -o {src} {dst}')
    sh('mmd -i DBOS-SA-BOOT.IMG ::DEMO')
    sh('mcopy -i DBOS-SA-BOOT.IMG -o work/samples/HELLO.TXT ::DEMO/HELLO.TXT')
    sh('mdir -i DBOS-SA-BOOT.IMG ::')
else:
    print('(跳过示例文件)')


# 安装盘标志（安装器据此进入 Setup）
open('work/samples/INSTALL.FLG','wb').write(b'DBOS2000' + b'\0'*504)
sh('mcopy -i DBOS-SA-BOOT.IMG -o work/samples/INSTALL.FLG ::INSTALL.FLG')

img = open('DBOS-SA-BOOT.IMG', 'rb').read()
print('final size', len(img))

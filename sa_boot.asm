; =====================================================================
;  sa_boot.asm - DBOS SA 引导扇区（带合法 FAT12 BPB）
;  LBA0 = 本扇区；LBA1 起连续存放内核（在 reserved 区里，不占数据区）
;  只用 BIOS：int 13h / int 10h
;
;  95n4b：内核按批读入，每批不跨 64KB 物理边界，也不再受单次 64 扇区
;         限制。RESERVED 由构建脚本按内核大小算，所以内核可以长到
;         reserved 区装得下的任意长度（1.44MB 盘上留 256 扇区 = 128KB）。
; =====================================================================
    BITS 16
    ORG 7C00h

%ifndef NSECT
%define NSECT 34
%endif
%ifndef RESERVED
%define RESERVED 64
%endif

KSEG    equ 1000h           ; 内核加载段（物理 0x10000）
KOFF    equ 0               ; 内核自 64KB 边界起连续装载（避开 DMA 边界）
KIP     equ 0100h           ; 内核代码入口偏移（内核 org 0，前 256 字节为 PSP 区）
SSTACK  equ 9000h           ; 栈段挪到 0x90000，给内核留出到 0x8FFFF 的空间

    jmp short start
    nop
    db 'DBOSSA10'           ; OEM
    dw 512                  ; 每扇区字节数
    db 1                    ; 每簇扇区数
    dw RESERVED             ; 保留扇区（1 引导 + 内核）
    db 2                    ; FAT 份数
    dw 224                  ; 根目录项数
    dw 2880                 ; 总扇区数
    db 0F0h                 ; 介质描述
    dw 9                    ; 每份 FAT 扇区数
    dw 18                   ; 每道扇区数
    dw 2                    ; 磁头数
    dd 0                    ; 隐藏扇区
    dd 0                    ; 总扇区数(32位)
    db 0                    ; 驱动器号
    db 0                    ; 保留
    db 29h                  ; 扩展引导签名
    dd 20261224             ; 卷序列号
    db 'DBOS SA    '
    db 'FAT12   '

start:                      ; ← 偏移 62
    cli
    xor ax, ax
    mov ss, ax
    mov sp, 7C00h
    sti
    mov ds, ax
    mov es, ax
    mov [bootdrv], dl

    xor ah, ah
    mov dl, [bootdrv]
    int 13h                 ; 复位软盘

    ; ---- 先试 int13 扩展读（AH=41 检查 / AH=42 读）----
    xor ax, ax
    mov ds, ax
    mov si, ebuf            ; AH=41h 会把 16 字节结果写回 DS:SI
    mov ah, 41h
    mov bx, 55AAh
    mov dl, [bootdrv]
    int 13h
    jc .chs
    cmp bx, 0AA55h
    jne .chs
    test cl, 1
    jz .chs

    ; ---- 扩展读：每批 32 扇区(16KB)，偏移固定步进 0x4000，
    ;      永远不跨 64KB 物理边界；溢出时段 +0x1000，偏移回到 0x100 ----
    mov ax, KSEG
    mov [curseg], ax
    mov di, KOFF            ; 段内偏移恒为 0（物理按 0x200 对齐推进）
    mov si, 1               ; 下一批的 LBA
    mov cx, NSECT           ; 剩余扇区
.ed_batch:
    ; 本批扇区数 = min(32, 剩余, 段内到 64KB 边界的扇区数)
    mov ax, 0FFFFh
    sub ax, di              ; di=0 时给 127，一样会被 32 截断
    shr ax, 9
    jz .ed_newseg           ; 连一整个扇区都放不下，换下一段
    cmp ax, 32
    jbe .ed_c1
    mov ax, 32
.ed_c1:
    cmp ax, cx
    jbe .ed_go
    mov ax, cx
.ed_go:
    push ax                 ; BIOS 中断不保证保留 DS
    xor ax, ax
    mov ds, ax
    pop ax
    mov [dap_cnt], ax
    mov [dap_off], di
    mov bx, [curseg]
    mov [dap_seg], bx
    mov [dap_lba], si
    push cx
    push si
    push di
    push ax                 ; 本批扇区数
    mov ax, bx
    mov ah, 42h
    mov dl, [bootdrv]
    mov si, dap
    int 13h
    pop ax
    pop di
    pop si
    pop cx
    jc .err
    ; 推进：LBA += n, 目标 += n*512
    add si, ax
    mov bx, ax
    shl bx, 9
    add di, bx
    jnc .ed_next
    mov bx, [curseg]
    add bx, 1000h
    mov [curseg], bx
.ed_next:
    sub cx, ax
    jnz .ed_batch
    jmp .loaded
.ed_newseg:
    xor di, di
    mov bx, [curseg]
    add bx, 1000h
    mov [curseg], bx
    jmp .ed_batch

    ; ---- CHS 回退：一次一扇区 ----
.chs:
    xor ah, ah
    mov dl, [bootdrv]
    int 13h
    mov ax, KSEG
    mov [curseg], ax
    mov si, 1
    mov cx, NSECT
.chs1:
    push cx
    push si
    mov ax, si
    xor dx, dx
    mov bx, 18
    div bx                  ; AX=道号, DX=道内扇区号-1
    inc dx
    mov cl, dl              ; CL=扇区号
    mov dl, al
    and dl, 1               ; DH=磁头
    mov dh, dl
    shr al, 1               ; AL=柱面
    mov ch, al
    mov dl, [bootdrv]
    push ax
    xor ax, ax
    mov ds, ax
    pop ax
    mov es, [curseg]
    mov bx, KOFF            ; 偏移恒为 0，只推进段号：永不跨 64KB 边界
    mov ax, 0201h
    int 13h
    pop si
    pop cx
    jc .err
    inc si
    add word [curseg], 20h  ; +0x20 段 = +512 字节，物理地址连续
    loop .chs1

.loaded:
    ; 假 PSP
    mov ax, KSEG
    mov ds, ax
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, 128
    cld
    rep stosw
    mov byte [80h], 0

    mov ax, SSTACK
    mov ss, ax
    mov sp, 0FFFEh
    mov ax, KSEG
    mov ds, ax
    mov es, ax
    mov byte [500h], dl
    jmp KSEG:KIP

.err:
    mov [errc], ah
    mov ax, 0B800h
    mov es, ax
    xor di, di
    mov si, msg
    mov ah, 4Eh
.pe:
    lodsb
    test al, al
    jz .hexp
    stosw
    jmp .pe
.hexp:
    mov al, [errc]
    shr al, 4
    call .hex
    mov al, [errc]
    and al, 0Fh
    call .hex
    jmp .hang
.hex:
    add al, 48
    cmp al, 58
    jb .put
    add al, 7
.put:
    stosw
    ret
.hang:
    cli
    hlt
    jmp .hang

dap:
    db 16
    db 0
dap_cnt:  dw 0
dap_off:  dw KOFF
dap_seg:  dw KSEG
dap_lba:  dq 1

ebuf    times 16 db 0
curseg  dw KSEG
bootdrv db 0
errc    db 0
msg     db 'DBOS disk err 0x', 0

    times 510-($-$$) db 0
    dw 0AA55h

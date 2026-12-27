; =====================================================================
;  dbos_dr1.asm - DBOS DR2  (DouBao Operating System)
;  STANDALONE build: boots from its own sector, uses BIOS only, no DOS.
;  16-bit real mode, VGA mode 13h (320x200, 256 colours).
;  assemble:  nasm -f bin -o DBOS.COM dbos_dr1.asm
;
;  New in DR2:
;    - Title-bar buttons: minimize, fullscreen/restore, close
;  DR1:
;    - Built-in Chinese (16x16) glyphs, bilingual EN/ZH strings
;    - Language switch icon on the desktop (click to toggle)
;    - command line switch:  /ZH  start in Chinese interface
;  0.0.2: File Manager, PS/2 mouse, /NOM, /NOCOLOR
;
;  Keys:  LEFT / RIGHT  - select desktop icon
;         ENTER         - open the selected icon
;         ESC           - close window / exit DBOS
; =====================================================================
    BITS 16
    ORG 0
    times 0x100 db 0        ; PSP 区：loader 从 64KB 边界装载，代码入口仍在 0x100

%define VRAM  0A000h
%define SCRW  320
%define SCRH  200
%define PW    1024
%define PH    768
%define SC    3
%define OX    32
%define OY    84
%define FBSEG 4000h

start:
    push cs
    pop ds
    push cs
    pop es

    ; defaults
    mov byte [mouse_want], 1
    mov byte [color_want], 1
    mov byte [lang], 0
    call parse_args

    ; ---- enter VESA 1024x768x8 (linear frame buffer) ----
    call vesa_init

    ; ---- 记录引导盘号 + 探测 int13 扩展读 ----
    mov al, [500h]
    mov [bootdrv], al
    mov byte [ext13], 0
    mov ah, 41h
    mov bx, 55AAh
    mov dl, [bootdrv]
    int 13h
    jc .noext
    cmp bx, 0AA55h
    jne .noext
    test cl, 1
    jz .noext
    mov byte [ext13], 1
.noext:

    ; ---- 读 LANG.CFG：语言 + 激活状态；未激活立刻上锁 ----
    call load_lang
    call lock_if_unact

    ; ---- load palette (colour or mono) ----
    push cs
    pop es
    mov ax, 1012h
    mov bx, 0
    mov cx, 16
    mov dx, pal
    cmp byte [color_want], 0
    jne .setpal
    mov dx, pal_mono
.setpal:
    int 10h
    call setpal_dac
    call gses

    ; ---- 开机画面：两段式加载（无倒计时、不可跳过） ----
    call boot_splash

    ; ---- 分流：硬盘启动 -> 登录；安装盘 -> i386 风格安装器 ----
    cmp byte [bootdrv], 80h
    jb .not_hd_boot
    call usercfg_load
    cmp byte [uc_ok], 0
    je .boot_desk
    call login_screen
    jmp .boot_desk
.not_hd_boot:
    call have_install_flag
    test al, al
    jz .boot_desk
    call inst_run
.boot_desk:

%ifdef NETTEST
    ; ---- 网络自检（仅 -D NETTEST 编译时存在，输出到 0xE9）----
    call nic_probe
    mov al, 'K'
    out 0E9h, al
    mov al, [nic_ok]
    add al, '0'
    out 0E9h, al
    cmp byte [nic_ok], 0
    je nt_done
    call nic_init
    mov al, 'C'
    out 0E9h, al
    mov al, [nic_cr]
    call nt_hex
    mov al, 'R'
    out 0E9h, al
    mov dx, [nic_io]
    add dx, 30h
    in eax, dx
    call nt_dw
    mov al, 'X'
    out 0E9h, al
    mov dx, [nic_io]
    add dx, 44h
    in eax, dx
    call nt_dw
    mov al, 'b'
    out 0E9h, al
    mov dx, [nic_io]
    add dx, 38h
    in eax, dx
    call nt_dw
    call arp_probe
    mov al, 'A'
    out 0E9h, al
    mov al, [nic_arp]
    add al, '0'
    out 0E9h, al
    mov al, 'B'
    out 0E9h, al
    mov dx, [nic_io]
    add dx, 3Ah
    in ax, dx
    movzx eax, ax
    call nt_dw
    mov al, 'P'
    out 0E9h, al
    mov dx, [nic_io]
    add dx, 38h
    in eax, dx
    push ax
    mov al, '='
    out 0E9h, al
    pop ax
    mov ax, [nic_capr]
    call nt_dw
    mov al, 0Ah
    out 0E9h, al
nt_done:
%endif

    ; ---- init PS/2 mouse if requested ----
    mov byte [mouse_on], 0
    cmp byte [mouse_want], 0
    je .nouse
    call mouse_init
.nouse:
    mov word [mx], 150
    mov word [my], 100
    mov byte [mode], 0
    mov word [sel], 0
    mov byte [exit_flag], 0
    mov byte [click_pending], 0
    mov byte [cursor_visible], 0

; ---------------------------------------------------------------------
;  main event loop
; ---------------------------------------------------------------------
    ; 已激活直接进桌面；未激活进 Setup（只有激活一项）
    cmp byte [act_state], 0
    jne main_loop
    call enter_setup

main_loop:
    call draw_current

.wait:
    ; 每秒刷新：时钟窗口整屏重画，其他模式只刷任务栏
    call get_time
    mov al, [sec_now]
    cmp al, [sec_last]
    je .noctick
    mov [sec_last], al
    cmp byte [mode], 2
    je .full_tick
    call draw_taskclock
    jmp .noctick
.full_tick:
    jmp main_loop
.noctick:
    cmp byte [mouse_on], 0
    je .nopoll
    call mouse_poll_all
.nopoll:
    cmp byte [click_pending], 0
    jne .doclick
    cmp byte [mouse_moved], 0
    je .no_move
    mov byte [mouse_moved], 0
    jmp main_loop
.no_move:
    mov ah, 01h
    int 16h
    jz .wait
    mov ah, 00h
    int 16h
    call handle_key
    cmp byte [exit_flag], 0
    jne .exit
    jmp main_loop
.doclick:
    mov byte [click_pending], 0
    call handle_click
    cmp byte [exit_flag], 0
    jne .exit
    jmp main_loop

.exit:
    mov ax, 0003h
    int 10h
    push cs
    pop es
    mov ax, 1012h
    mov bx, 0
    mov cx, 16
    mov dx, defpal
    int 10h
    cli
    mov al, 0FEh
    out 64h, al          ; 键盘控制器：脉冲复位 CPU
.halt:
    hlt
    jmp .halt

; =====================================================================
;  command line switches
; =====================================================================
parse_args:
    mov si, 0x81
.scan:
    mov al, [si]
    cmp al, 0Dh
    je .done
    cmp al, 0
    je .done
    cmp al, ' '
    je .next
    cmp al, '/'
    jne .skipword
    mov di, tbuf
    mov byte [di], '/'
    inc di
    mov bx, 15
    inc si
.tok:
    mov al, [si]
    cmp al, ' '
    je .tokdone
    cmp al, 0Dh
    je .tokdone
    cmp al, 0
    je .tokdone
    inc si
    cmp al, 'a'
    jb .up
    cmp al, 'z'
    ja .up
    sub al, 32
.up:
    mov [di], al
    inc di
    dec bx
    jnz .tok
.tokskip:
    mov al, [si]
    cmp al, ' '
    je .tokdone
    cmp al, 0Dh
    je .tokdone
    cmp al, 0
    je .tokdone
    inc si
    jmp .tokskip
.tokdone:
    mov byte [di], 0
    call check_switch
    jmp .scan
.skipword:
.sw:
    mov al, [si]
    cmp al, ' '
    je .scan
    cmp al, 0Dh
    je .done
    cmp al, 0
    je .done
    inc si
    jmp .sw
.next:
    inc si
    jmp .scan
.done:
    ret

check_switch:
    mov si, tbuf
    mov di, s_sw_nom
    call str_eq
    test al, al
    jz .c2
    mov byte [mouse_want], 0
.c2:
    mov si, tbuf
    mov di, s_sw_nocolor
    call str_eq
    test al, al
    jz .c3
    mov byte [color_want], 0
.c3:
    mov si, tbuf
    mov di, s_sw_zh
    call str_eq
    test al, al
    jz .c4
    mov byte [lang], 1
.c4:
    ret

; str_eq: AL = 1 if strings equal
str_eq:
.l:
    mov al, [si]
    mov ah, [di]
    cmp al, ah
    jne .no
    test al, al
    jz .yes
    inc si
    inc di
    jmp .l
.yes:
    mov al, 1
    ret
.no:
    xor al, al
    ret

; =====================================================================
;  PS/2 mouse (i8042) polling driver
; =====================================================================
i8042_wait_in:
    push cx
    mov cx, 0FFFFh
.w:
    in al, 64h
    test al, 02h
    jz .ok
    loop .w
    pop cx
    stc
    ret
.ok:
    pop cx
    clc
    ret

i8042_wcmd:
    push ax
    call i8042_wait_in
    jc .fail
    pop ax
    out 64h, al
    clc
    ret
.fail:
    pop ax
    stc
    ret

i8042_wdata:
    push ax
    call i8042_wait_in
    jc .fail
    pop ax
    out 60h, al
    clc
    ret
.fail:
    pop ax
    stc
    ret

i8042_read:
    push cx
    mov cx, 0FFFFh
.w:
    in al, 64h
    test al, 01h
    jnz .ok
    loop .w
    pop cx
    stc
    ret
.ok:
    in al, 60h
    pop cx
    clc
    ret

mouse_cmd:
    push ax
    mov al, 0D4h
    call i8042_wcmd
    jc .fail
    pop ax
    call i8042_wdata
    jc .fail
    mov cx, 4
.ack:
    call i8042_read
    jc .fail
    cmp al, 0FAh
    je .ok
    loop .ack
    jmp .fail
.ok:
    clc
    ret
.fail:
    stc
    ret

mouse_flush:
    in al, 64h
    test al, 01h
    jz .done
    test al, 20h
    jz .done
    in al, 60h
    jmp mouse_flush
.done:
    ret

; ---------------------------------------------------------------------
;  95n4 激活锁
; ---------------------------------------------------------------------
lock_if_unact:
    cmp byte [act_state], 0
    jne .lu_ok
    mov byte [mouse_want], 0
    mov byte [color_want], 0
    mov byte [lang], 0
    mov word [desk_tab+12], ic_setup
    mov byte [lbl_tab+6], 34
.lu_ok:
    ret

unlock_all:
    mov word [desk_tab+12], ic_cpl
    mov byte [lbl_tab+6], 30
    mov byte [mouse_want], 1
    mov byte [color_want], 1
    push cs
    pop es
    mov ax, 1012h
    mov bx, 0
    mov cx, 16
    mov dx, pal
    int 10h
    call mouse_init
    ret

; 开机画面：10 秒倒计时，任意键跳过（每秒整屏重绘一帧）
rtc_sec:                    ; -> AL = 当前 RTC 秒（二进制）
    push ds                 ; int 1Ah 不保证保留段寄存器
    push si
    push di
    mov ah, 2
    int 1Ah
    mov al, dh
    call k_bcd
    pop di
    pop si
    pop ds
    ret

sp_now:                     ; -> AL = 开机后经过的秒数
    call rtc_sec
    sub al, [sp_t0]
    jnc .sn_ok
    add al, 60
.sn_ok:
    ret

; =====================================================================
;  VESA 1024x768x8 + unreal-mode 4GB 段（ES/GS = LFB）
; =====================================================================
vesa_init:
    push cs
    pop es
    mov ax, 4F01h
    mov cx, 0105h               ; 1024x768x8bpp
    mov di, vbe_info
    int 10h
    cmp ax, 004Fh
    jne .fb
    mov ax, 4F02h
    mov bx, 0105h               ; banked 模式（A000:0000 窗口）
    int 10h
    cmp ax, 004Fh
    jne .fb
    mov byte [cur_bank], 0FFh
    mov word [srow_y], 0FFFFh
    xor dx, dx
    call set_bank
    ret
.fb:
    mov ax, 0013h
    int 10h
    call vga_fix13
    ret

; DX = bank 号
setpal_dac:
    pusha
    push ds
    push cs
    pop ds
    mov dx, 3C8h
    xor al, al
    out dx, al
    inc dx
    mov si, pal
    mov cx, 48
.spd:
    lodsb
    out dx, al
    loop .spd
    pop ds
    popa
    ret

set_bank:
    pusha
    push ds
    push es
    mov ax, 4F05h
    xor bx, bx
    int 10h
    pop es
    pop ds
    popa
    ret

; EAX = 物理 y, EBX = 物理 x  ->  EDI = A000 内偏移（必要时切 bank）
set_row:
    push ecx
    push ebp
    push eax
    mov ebp, eax
    shr ebp, 6
    mov [cur_bank], bp
    push bx
    push ax
    mov dx, bp
    call set_bank
    pop ax
    pop bx
.sb_same:
    pop eax
    pop ebp
    pop ecx
    mov edi, eax
    and edi, 63
    shl edi, 10
    add edi, ebx
    mov ax, 0A000h
    mov es, ax
    ret

set_seg_lfb:
    ret

gses:
    ret

gdt_start:
    pusha
    mov ax, 0003h
    int 10h
    mov ax, 0600h
    mov bh, 17h
    xor cx, cx
    mov dx, 184Fh
    int 10h
    xor dx, dx
    mov ah, 02h
    xor bh, bh
    int 10h
    mov word [tcur], 0
    mov byte [tattr], 17h
    popa
    ret

%define HD_SYS_SECS 128

; ========== 文本屏幕层 (80x25, 仿 Win2000 安装程序) ==========
tm_init:
    pusha
    mov ax, 0003h
    int 10h
    mov ah, 01h
    mov cx, 2000h
    int 10h
    xor cx, cx
    xor dx, dx
    mov si, 80
    mov di, 25
    mov al, ' '
    mov ah, 1Fh
    call sc_fill
    popa
    ret

sc_calc:                        ; DX=row CX=col -> DI
    push ax
    push dx
    mov ax, dx
    mov dx, 80
    mul dx
    add ax, cx
    shl ax, 1
    mov di, ax
    pop dx
    pop ax
    ret

sc_put:                         ; AL=ch AH=attr CX=col DX=row
    push ax
    push di
    push es
    push bx
    mov bx, 0B800h
    mov es, bx
    pop bx
    call sc_calc
    mov [es:di], al
    mov [es:di+1], ah
    pop es
    pop di
    pop ax
    ret

sc_str:                         ; SI=str CX=col DX=row BL=attr (0x01 切黄) -> CX 前进
    push ax
    push di
    push es
    mov ax, 0B800h
    mov es, ax
.s1:
    mov al, [si]
    test al, al
    jz .s9
    cmp al, 1
    jne .s2
    xor bl, 01h
    inc si
    jmp .s1
.s2:
    call sc_calc
    mov [es:di], al
    mov [es:di+1], bl
    inc si
    inc cx
    jmp .s1
.s9:
    pop es
    pop di
    pop ax
    ret

sc_fill:                        ; CX=col DX=row SI=w DI=h AL=ch AH=attr
    pusha
    push es
    mov bx, 0B800h
    mov es, bx
    mov [cf_c], al
    mov [cf_a], ah
    mov [cf_x], cx
    mov [cf_y], dx
    mov [cf_w], si
    mov [cf_h], di
.cf_r:
    cmp word [cf_h], 0
    jle .cf_done
    mov ax, [cf_y]
    mov dx, 80
    mul dx
    add ax, [cf_x]
    shl ax, 1
    mov di, ax
    mov cx, [cf_w]
    mov al, [cf_c]
    mov ah, [cf_a]
.cf_c2:
    test cx, cx
    jz .cf_rn
    mov [es:di], al
    mov [es:di+1], ah
    add di, 2
    dec cx
    jmp .cf_c2
.cf_rn:
    inc word [cf_y]
    dec word [cf_h]
    jmp .cf_r
.cf_done:
    pop es
    popa
    ret

sc_lines:                       ; SI=str CX=col DX=row BL=attr (0x0A 换行回起始列)
    pusha
    mov [sc_lx], cx
.sl1:
    mov al, [si]
    test al, al
    jz .sl9
    cmp al, 0Ah
    jne .sl2
    inc si
    inc dx
    mov cx, [sc_lx]
    jmp .sl1
.sl2:
    cmp al, 1
    jne .sl3
    xor bl, 01h
    inc si
    jmp .sl1
.sl3:
    mov ah, bl
    call sc_put
    inc si
    inc cx
    jmp .sl1
.sl9:
    popa
    ret

tm_body:
    xor cx, cx
    mov dx, 2
    mov si, 80
    mov di, 22
    mov al, ' '
    mov ah, 1Fh
    call sc_fill
    ret

tm_head:
    xor cx, cx
    xor dx, dx
    mov si, 80
    mov di, 1
    mov al, ' '
    mov ah, 1Fh
    call sc_fill
    mov cx, 0
    mov dx, 0
    mov bl, 1Eh
    mov si, s_th1
    call sc_lines
    mov cx, 4
    mov dx, 0
    mov bl, 1Fh
    mov si, s_th2
    call sc_lines
    xor cx, cx
    mov dx, 1
    mov si, 80
    mov di, 1
    mov al, 0C4h
    mov ah, 17h
    call sc_fill
    ret

tm_hint:                        ; SI=hint
    push si
    xor cx, cx
    mov dx, 24
    mov si, 80
    mov di, 1
    mov al, ' '
    mov ah, 70h
    call sc_fill
    pop si
    mov cx, 0
    mov dx, 24
    mov bl, 70h
    call sc_lines
    ret

pct_str:                        ; 由 pb_pct 生成 pct_buf
    pusha
    mov al, [pb_pct]
    xor ah, ah
    mov bl, 10
    div bl
    add al, '0'
    add ah, '0'
    mov [pct_buf], al
    mov [pct_buf+1], ah
    mov byte [pct_buf+2], '%'
    mov byte [pct_buf+3], 0
    cmp byte [pb_pct], 10
    jae .p9
    mov al, [pct_buf+1]
    mov [pct_buf], al
    mov byte [pct_buf+1], '%'
    mov byte [pct_buf+2], 0
.p9:
    popa
    ret

pb_draw:                        ; CX=x DX=y AL=pct SI=title
    pusha
    mov [pbx0], cx
    mov [pby0], dx
    mov [pb_pct], al
    mov [pb_tp], si
    mov si, 46
    mov di, 5
    mov al, ' '
    mov ah, 1Fh
    call sc_fill
    ; 上下边
    mov cx, [pbx0]
    inc cx
    mov dx, [pby0]
    mov si, 44
    mov di, 1
    mov al, 0CDh
    mov ah, 1Fh
    call sc_fill
    mov cx, [pbx0]
    inc cx
    mov dx, [pby0]
    add dx, 4
    mov si, 44
    mov di, 1
    mov al, 0CDh
    mov ah, 1Fh
    call sc_fill
    ; 左右竖边
    mov cx, [pbx0]
    mov dx, [pby0]
    inc dx
    mov si, 1
    mov di, 3
    mov al, 0BAh
    mov ah, 1Fh
    call sc_fill
    mov cx, [pbx0]
    add cx, 45
    mov dx, [pby0]
    inc dx
    mov si, 1
    mov di, 3
    mov al, 0BAh
    mov ah, 1Fh
    call sc_fill
    ; 四角
    mov cx, [pbx0]
    mov dx, [pby0]
    mov al, 0C9h
    mov ah, 1Fh
    call sc_put
    mov cx, [pbx0]
    add cx, 45
    mov dx, [pby0]
    mov al, 0BBh
    mov ah, 1Fh
    call sc_put
    mov cx, [pbx0]
    mov dx, [pby0]
    add dx, 4
    mov al, 0C8h
    mov ah, 1Fh
    call sc_put
    mov cx, [pbx0]
    add cx, 45
    mov dx, [pby0]
    add dx, 4
    mov al, 0BCh
    mov ah, 1Fh
    call sc_put
    ; 标题
    mov cx, [pbx0]
    add cx, 2
    mov dx, [pby0]
    inc dx
    mov bl, 1Fh
    mov si, [pb_tp]
    call sc_lines
    ; 百分比
    call pct_str
    mov cx, [pbx0]
    add cx, 22
    mov dx, [pby0]
    add dx, 2
    mov bl, 1Bh
    mov si, pct_buf
    call sc_lines
    ; 槽
    mov cx, [pbx0]
    add cx, 3
    mov dx, [pby0]
    add dx, 3
    mov si, 40
    mov di, 1
    mov al, 0B1h
    mov ah, 17h
    call sc_fill
    ; 填充
    movzx ax, byte [pb_pct]
    mov bx, 40
    mul bx
    mov bx, 100
    div bx
    mov si, ax
    test si, si
    jz .pb_end
    mov cx, [pbx0]
    add cx, 3
    mov dx, [pby0]
    add dx, 3
    mov di, 1
    mov al, 0DBh
    mov ah, 6Eh
    call sc_fill
.pb_end:
    popa
    ret

; ========== 各页面 ==========
pg_welcome:
    call tm_body
    call tm_head
    mov cx, 2
    mov dx, 3
    mov bl, 1Fh
    mov si, s_w1
    call sc_lines
    mov si, s_hint1
    call tm_hint
    ret

pg_part:
    call tm_body
    call tm_head
    mov cx, 2
    mov dx, 3
    mov bl, 1Fh
    mov si, s_p1
    call sc_lines
    ; 列表边框
    mov cx, 2
    mov dx, 14
    mov si, 76
    mov di, 1
    mov al, 0C4h
    mov ah, 1Fh
    call sc_fill
    mov cx, 2
    mov dx, 18
    mov si, 76
    mov di, 1
    mov al, 0C4h
    mov ah, 1Fh
    call sc_fill
    mov cx, 2
    mov dx, 15
    mov si, 76
    mov di, 3
    mov al, ' '
    mov ah, 1Fh
    call sc_fill
    ; 顶边文字
    mov cx, 5
    mov dx, 14
    mov bl, 1Fh
    mov si, s_pd0
    call sc_lines
    ; C: 行（选中，白底）
    mov cx, 2
    mov dx, 15
    mov si, 76
    mov di, 1
    mov al, ' '
    mov ah, 70h
    call sc_fill
    mov cx, 4
    mov dx, 15
    mov bl, 70h
    mov si, s_pc0
    call sc_lines
    ; 未划分空间
    mov cx, 4
    mov dx, 16
    mov bl, 17h
    mov si, s_pc1
    call sc_lines
    mov si, s_hint2
    call tm_hint
    ret

pg_fmtq:
    call tm_body
    call tm_head
    mov cx, 2
    mov dx, 3
    mov bl, 1Fh
    mov si, s_f1
    call sc_lines
    mov si, s_hint3
    call tm_hint
    ret

do_format:
    call tm_body
    call tm_head
    mov cx, 14
    mov dx, 3
    mov bl, 1Fh
    mov si, s_fm1
    call sc_lines
    mov cx, 2
    mov dx, 5
    mov si, s_fm2
    call sc_lines
    mov cx, 2
    mov dx, 7
    mov si, s_fm3
    call sc_lines
    mov si, s_hint4
    call tm_hint
    ; 清零 128 扇区
    mov word [ir_lba], 0
.df_l:
    push ds
    push es
    push cs
    pop ds
    push cs
    pop es
    mov di, hdbuf
    mov cx, 256
    xor ax, ax
    rep stosw
    pop es
    pop ds
    mov ax, [ir_lba]
    call hd_write1
    inc word [ir_lba]
    ; 每 2 扇区更新
    test byte [ir_lba], 1
    jnz .df_nx
    mov ax, [ir_lba]
    mov bx, 100
    mul bx
    mov bx, 128
    div bx
    mov cx, 17
    mov dx, 9
    mov si, s_pbt1
    call pb_draw
    mov cx, 1
    xor dx, dx
    mov ah, 86h
    int 15h
.df_nx:
    cmp word [ir_lba], 128
    jb .df_l
    mov al, 100
    mov cx, 17
    mov dx, 9
    mov si, s_pbt1
    call pb_draw
    ret

pg_copy:
    call tm_body
    call tm_head
    mov cx, 1
    mov dx, 3
    mov bl, 1Fh
    mov si, s_cp1
    call sc_lines
    mov cx, 1
    mov dx, 4
    mov si, s_cp2
    call sc_lines
    mov cx, 2
    mov dx, 6
    mov si, s_fm2
    call sc_lines
    mov cx, 2
    mov dx, 8
    mov si, s_cp4
    call sc_lines
    ; 右下角文件名条
    mov cx, 60
    mov dx, 23
    mov si, 20
    mov di, 1
    mov al, ' '
    mov ah, 70h
    call sc_fill
    mov cx, 61
    mov dx, 23
    mov bl, 70h
    mov si, s_copying
    call sc_lines
    mov si, s_hint7
    call tm_hint
    ; 克隆 128 扇区
    mov word [ir_lba], 0
.cp_l:
    mov ax, [ir_lba]
    call disk_read
    call cpy_sb_hb
    mov ax, [ir_lba]
    call hd_write1
    inc word [ir_lba]
    test byte [ir_lba], 1
    jnz .cp_nx
    mov ax, [ir_lba]
    mov bx, 100
    mul bx
    mov bx, 128
    div bx
    mov cx, 17
    mov dx, 11
    mov si, s_pbt2
    call pb_draw
    mov cx, 1
    xor dx, dx
    mov ah, 86h
    int 15h
.cp_nx:
    cmp word [ir_lba], 128
    jb .cp_l
    mov al, 100
    mov cx, 17
    mov dx, 11
    mov si, s_pbt2
    call pb_draw
    ret

pg_user:
    call tm_body
    call tm_head
    mov cx, 2
    mov dx, 4
    mov bl, 1Fh
    mov si, s_u1
    call sc_lines
    mov cx, 2
    mov dx, 6
    mov si, s_u2
    call sc_lines
    mov cx, 4
    mov dx, 10
    mov bl, 1Eh
    mov si, s_u3
    call sc_lines
    mov cx, 20
    mov dx, 10
    mov si, 40
    mov di, 1
    mov al, '_'
    mov ah, 17h
    call sc_fill
    mov cx, 4
    mov dx, 13
    mov bl, 1Eh
    mov si, s_u4
    call sc_lines
    mov cx, 20
    mov dx, 13
    mov si, 40
    mov di, 1
    mov al, '_'
    mov ah, 17h
    call sc_fill
    mov si, s_hint5
    call tm_hint
    ; 用户名
    mov cx, 20
    mov dx, 10
    mov bx, 20
    mov di, usr_buf
    mov cx, 15
    xor al, al
    call tin2
    ; 密码
    mov cx, 20
    mov dx, 13
    mov bx, 20
    mov di, pwd_buf
    mov cx, 15
    mov al, 1
    call tin2
    ret

pg_done:
    call tm_body
    call tm_head
    mov cx, 2
    mov dx, 4
    mov bl, 1Fh
    mov si, s_dn1
    call sc_lines
    mov si, s_hint6
    call tm_hint
    ret

tin2:                           ; DI=buf CX=max AL=mask DX=row BX=col
    pusha
    mov [ti_buf], di
    mov [ti_max], cx
    mov [ti_mask], al
    mov [ti_row], dx
    mov [ti_col], bx
    mov byte [ti_len], 0
.t2l:
    xor ax, ax
    int 16h
    cmp al, 0Dh
    je .t2_ent
    cmp al, 08h
    je .t2_bs
    test al, al
    jz .t2l
    cmp al, 20h
    jb .t2l
    movzx cx, byte [ti_len]
    cmp cx, [ti_max]
    jae .t2l
    mov di, [ti_buf]
    add di, cx
    mov [di], al
    inc byte [ti_len]
    cmp byte [ti_mask], 0
    je .t2k
    mov al, '*'
.t2k:
    mov [ti_ch], al
    movzx bx, byte [ti_len]
    dec bx
    add bx, [ti_col]
    mov cx, bx
    mov dx, [ti_row]
    mov al, [ti_ch]
    mov ah, 1Eh
    call sc_put
    jmp .t2l
.t2_bs:
    cmp byte [ti_len], 0
    je .t2l
    dec byte [ti_len]
    movzx bx, byte [ti_len]
    add bx, [ti_col]
    mov cx, bx
    mov dx, [ti_row]
    mov al, ' '
    mov ah, 17h
    call sc_put
    jmp .t2l
.t2_ent:
    movzx bx, byte [ti_len]
    mov di, [ti_buf]
    add di, bx
    mov byte [di], 0
    popa
    ret

; ---------- 硬盘 I/O ----------
hd_probe:
    pusha
    mov byte [hd_ok], 0
    mov ah, 08h
    mov dl, 80h
    int 13h
    jc .hp_no
    mov [hd_heads], dh
    inc byte [hd_heads]
    mov al, cl
    and al, 3Fh
    mov [hd_spt], al
    mov byte [hd_ok], 1
.hp_no:
    popa
    ret

hd_write1:                      ; AX=LBA, 从 hdbuf 写 1 扇区
    pusha
    mov [hd_lba], ax
    mov word [hdap_cnt], 1
    mov word [hdap_off], hdbuf
    mov ax, ds
    mov [hdap_seg], ax
    mov ax, [hd_lba]
    mov [hdap_lba], ax
    mov word [hdap_lba+2], 0
    mov word [hdap_lba+4], 0
    mov word [hdap_lba+6], 0
    mov si, hdap
    mov dl, 80h
    mov ah, 43h
    int 13h
    jnc .hw_ok
    mov ax, [hd_lba]
    xor dx, dx
    mov bl, [hd_spt]
    movzx bx, bl
    test bx, bx
    jz .hw_ok
    div bx
    inc dl
    mov cl, dl
    xor dx, dx
    mov bl, [hd_heads]
    movzx bx, bl
    test bx, bx
    jz .hw_ok
    div bx
    mov ch, al
    mov dh, ah
    mov dl, 80h
    mov bx, hdbuf
    mov ax, 0301h
    int 13h
.hw_ok:
    popa
    ret

hd_read1:                       ; AX=LBA, 读 1 扇区到 hdbuf
    pusha
    mov [hd_lba], ax
    mov word [hdap_cnt], 1
    mov word [hdap_off], hdbuf
    mov ax, ds
    mov [hdap_seg], ax
    mov ax, [hd_lba]
    mov [hdap_lba], ax
    mov word [hdap_lba+2], 0
    mov word [hdap_lba+4], 0
    mov word [hdap_lba+6], 0
    mov si, hdap
    mov dl, 80h
    mov ah, 42h
    int 13h
    jnc .hr_ok
    mov ax, [hd_lba]
    xor dx, dx
    mov bl, [hd_spt]
    movzx bx, bl
    test bx, bx
    jz .hr_ok
    div bx
    inc dl
    mov cl, dl
    xor dx, dx
    mov bl, [hd_heads]
    movzx bx, bl
    test bx, bx
    jz .hr_ok
    div bx
    mov ch, al
    mov dh, ah
    mov dl, 80h
    mov bx, hdbuf
    mov ax, 0201h
    int 13h
.hr_ok:
    popa
    ret

cpy_sb_hb:
    pusha
    push ds
    push es
    push cs
    pop ds
    push cs
    pop es
    mov si, secbuf
    mov di, hdbuf
    mov cx, 256
    cld
    rep movsw
    pop es
    pop ds
    popa
    ret

find_root:                      ; DI=8.3 名 -> fr_found/fr_res，secbuf=根目录扇区
    pusha
    push es
    push cs
    pop es
    mov [fr_name], di
    mov ax, 114
    mov [fr_lba], ax
    mov cx, 14
.fr_loop:
    mov ax, [fr_lba]
    call disk_read
    mov si, secbuf
    mov bx, 16
.fr_ent:
    mov al, [si]
    test al, al
    jz .fr_none
    cmp al, 0E5h
    je .fr_next
    cmp al, 2Eh
    je .fr_next
    push si
    mov di, [fr_name]
    mov cx, 11
    cld
    repe cmpsb
    pop si
    jne .fr_next
    mov ax, [si+26]
    mov [fr_res], ax
    mov byte [fr_found], 1
    jmp .fr_out
.fr_next:
    add si, 32
    dec bx
    jnz .fr_ent
    inc word [fr_lba]
    loop .fr_loop
.fr_none:
    mov byte [fr_found], 0
.fr_out:
    pop es
    popa
    ret

; ---------- 安装器主流程 ----------
inst_run:
    call tm_init
    call pg_welcome
.iw0:
    xor ax, ax
    int 16h
    cmp ah, 1Ch
    je .wp
    cmp ah, 13h
    je .wp
    cmp ah, 3Dh
    je .quit
    jmp .iw0
.wp:
    call pg_part
.iw1:
    xor ax, ax
    int 16h
    cmp ah, 1Ch
    je .wq
    cmp ah, 20h
    je .iw1
    cmp ah, 3Dh
    je .quit
    jmp .iw1
.wq:
    call pg_fmtq
.iw2:
    xor ax, ax
    int 16h
    cmp ah, 21h
    je .df
    cmp ah, 01h
    je .wp
    cmp ah, 3Dh
    je .quit
    jmp .iw2
.df:
    call do_format
    call pg_copy
    call pg_user
    call mk_usercfg
    mov ax, 128
    call hd_write1
    call pg_done
.iw3:
    xor ax, ax
    int 16h
    jmp .rb
.quit:
    mov ax, 0003h
    int 10h
    int 19h
.rb:
    mov ax, 0003h
    int 10h
    int 19h

; 构造 USER.CFG（32 字节，异或 5Ah）
mk_usercfg:
    pusha
    push ds
    push es
    push cs
    pop ds
    push cs
    pop es
    mov di, hdbuf
    mov cx, 512
    xor al, al
    cld
    rep stosb
    mov si, usr_buf
    mov di, hdbuf
    mov cx, 16
.mu1:
    mov al, [si]
    cmp al, 0
    je .mu2
    xor al, 5Ah
    mov [di], al
    inc si
    inc di
    loop .mu1
.mu2:
    mov si, pwd_buf
    mov di, hdbuf
    add di, 16
    mov cx, 16
.mu3:
    mov al, [si]
    cmp al, 0
    je .mu4
    xor al, 5Ah
    mov [di], al
    inc si
    inc di
    loop .mu3
.mu4:
    pop es
    pop ds
    popa
    ret

; 读 USER.CFG（固定簇 2 所在扇区 128）
usercfg_load:                   ; AL=1 成功
    pusha
    mov ax, 128
    call hd_read1
    mov al, [hdbuf]
    xor al, 5Ah
    cmp al, 'D'
    jne .uc_no
    push ds
    push es
    push cs
    pop ds
    push cs
    pop es
    mov si, hdbuf
    mov di, login_usr
    mov cx, 16
.uc_d1:
    cmp byte [si], 0
    je .uc_e1
    mov al, [si]
    xor al, 5Ah
    mov [di], al
    inc si
    inc di
    loop .uc_d1
.uc_e1:
    mov byte [di], 0
    mov si, hdbuf
    add si, 16
    mov di, login_pwd
    mov cx, 16
.uc_d2:
    cmp byte [si], 0
    je .uc_e2
    mov al, [si]
    xor al, 5Ah
    mov [di], al
    inc si
    inc di
    loop .uc_d2
.uc_e2:
    mov byte [di], 0
    mov byte [login_usr+16], 0
    mov byte [login_pwd+16], 0
    pop es
    pop ds
    mov byte [uc_ok], 1
    jmp .uc_out
.uc_no:
    mov byte [uc_ok], 0
.uc_out:
    popa
    ret

; ---------- 登录界面（图形）----------
login_screen:
    mov byte [in_len1], 0
    mov byte [in_len2], 0
    mov byte [lg_stage], 0
    mov byte [in_usr], 0
    mov byte [in_pwd], 0
    mov byte [lg_fail], 0
.lg_loop:
    call lg_draw
.lg_key:
    xor ax, ax
    int 16h
    cmp al, 0Dh
    je .lg_enter
    cmp al, 08h
    jne .lg_add
    ; 退格
    cmp byte [lg_stage], 0
    jne .lg_bs2
    cmp byte [in_len1], 0
    je .lg_key
    dec byte [in_len1]
    movzx bx, byte [in_len1]
    mov byte [in_usr+bx], 0
    jmp .lg_loop
.lg_bs2:
    cmp byte [in_len2], 0
    je .lg_key
    dec byte [in_len2]
    movzx bx, byte [in_len2]
    mov byte [in_pwd+bx], 0
    jmp .lg_loop
.lg_add:
    cmp al, 0
    je .lg_key
    cmp al, 20h
    jb .lg_key
    cmp byte [lg_stage], 0
    jne .lg_a2
    cmp byte [in_len1], 15
    jae .lg_key
    movzx bx, byte [in_len1]
    mov [in_usr+bx], al
    inc byte [in_len1]
    movzx bx, byte [in_len1]
    mov byte [in_usr+bx], 0
    jmp .lg_loop
.lg_a2:
    cmp byte [in_len2], 15
    jae .lg_key
    movzx bx, byte [in_len2]
    mov [in_pwd+bx], al
    inc byte [in_len2]
    movzx bx, byte [in_len2]
    mov byte [in_pwd+bx], 0
    jmp .lg_loop
.lg_enter:
    cmp byte [lg_stage], 0
    jne .lg_check
    mov byte [lg_stage], 1
    jmp .lg_loop
.lg_check:
    ; 比较用户名与密码
    mov si, in_usr
    mov di, login_usr
    call str_eq2
    test al, al
    jz .lg_bad
    mov si, in_pwd
    mov di, login_pwd
    call str_eq2
    test al, al
    jz .lg_bad
    ret
.lg_bad:
    mov byte [lg_fail], 1
    mov byte [in_len1], 0
    mov byte [in_len2], 0
    mov byte [in_usr], 0
    mov byte [in_pwd], 0
    mov byte [lg_stage], 0
    jmp .lg_loop

; SI,DI 以 0 结尾比较，AL=1 相等
str_eq2:                        ; SI,DI -> AL=1 相等
    push si
    push di
    push cx
    mov cx, 17
.se1:
    mov al, [si]
    mov ah, [di]
    cmp al, ah
    jne .se_no
    test al, al
    jz .se_yes
    inc si
    inc di
    loop .se1
.se_no:
    xor al, al
    pop cx
    pop di
    pop si
    ret
.se_yes:
    mov al, 1
    pop cx
    pop di
    pop si
    ret

lg_draw:
    pusha
    ; 背景
    xor ax, ax
    xor bx, bx
    mov cx, 320
    mov dx, 200
    xor si, si
    call fr_paint
    ; 面板
    mov ax, 56
    mov bx, 46
    mov cx, 208
    mov dx, 108
    mov si, 4
    call fr_paint
    ; 标题条
    mov ax, 56
    mov bx, 46
    mov cx, 208
    mov dx, 15
    mov si, 2
    call fr_paint
    ; 标题
    mov word [tx], 62
    mov word [ty], 49
    mov byte [tcolor], 15
    mov word [text_ptr], s_login_t
    call draw_text
    ; Username:
    mov word [tx], 64
    mov word [ty], 66
    mov byte [tcolor], 5
    mov word [text_ptr], s_l_user
    call draw_text
    ; 输入框
    mov ax, 64
    mov bx, 76
    mov cx, 190
    mov dx, 12
    mov si, 3
    call fr_paint
    mov word [tx], 66
    mov word [ty], 78
    mov byte [tcolor], 2
    mov word [text_ptr], in_usr
    call draw_text
    ; Password:
    mov word [tx], 64
    mov word [ty], 96
    mov byte [tcolor], 5
    mov word [text_ptr], s_l_pass
    call draw_text
    mov ax, 64
    mov bx, 106
    mov cx, 190
    mov dx, 12
    mov si, 3
    call fr_paint
    ; 星号
    mov byte [pwd_star], 0
    call mk_stars
    mov word [tx], 66
    mov word [ty], 108
    mov byte [tcolor], 2
    mov word [text_ptr], pwd_star
    call draw_text
    ; 提示
    mov word [tx], 64
    mov word [ty], 128
    mov byte [tcolor], 5
    mov word [text_ptr], s_l_hint
    call draw_text
    cmp byte [lg_fail], 0
    je .ld_ok
    mov word [tx], 64
    mov word [ty], 138
    mov byte [tcolor], 10
    mov word [text_ptr], s_l_bad
    call draw_text
.ld_dbg:
.ld_ok:
    call flush_screen
    popa
    ret

mk_stars:
    pusha
    mov di, pwd_star
    movzx cx, byte [in_len2]
    mov al, '*'
.ms1:
    test cx, cx
    jz .ms2
    mov [di], al
    inc di
    dec cx
    jmp .ms1
.ms2:
    mov byte [di], 0
    popa
    ret

; 判断 A: 上是否存在 INSTALL.FLG（安装盘标志）→ AL=1
have_install_flag:
    pusha
    mov di, s_inst83
    call find_root
    mov al, [fr_found]
    mov [hif_res], al
    popa
    mov al, [hif_res]
    ret

boot_splash:
    ; 开机画面文字：硬盘启动 -> Starting...；安装盘 -> DBOS is Loading Files...
    mov byte [sp_mode], 0
    cmp byte [bootdrv], 80h
    jb .bs_mode
    mov byte [sp_mode], 1
.bs_mode:
    mov byte [sp_round], 1
    mov word [sp_goal], 2
    call splash_frame
    mov byte [sp_round], 2
    mov word [sp_goal], 10
    call splash_frame
    mov byte [sp_round], 1
    mov word [sp_goal], 10
    ret

splash_frame:
    call rtc_sec
    mov [sp_last], al
    mov word [sp_cnt], 0
.sf_loop:
    call splash_draw
.sf_wait:
    call rtc_sec
    mov cl, al                  ; CL = 当前秒（保存，后面不能被增量覆盖）
    cmp al, [sp_last]
    je .sf_wait
    mov bl, cl
    sub bl, [sp_last]
    jnc .sf_d1
    add bl, 60
.sf_d1:
    mov [sp_last], cl           ; 存回“当前秒”，不是增量
    movzx ax, bl
    add [sp_cnt], ax
    mov ax, [sp_cnt]
    cmp ax, [sp_goal]
    jb .sf_loop
    ret

splash_draw:
    ; 背板
    xor ax, ax
    xor bx, bx
    mov cx, 320
    mov dx, 200
    xor si, si
    call fr_paint
    ; logo 四块
    mov ax, 132
    mov bx, 40
    mov cx, 26
    mov dx, 26
    mov si, 9
    call fr_paint
    mov ax, 162
    mov bx, 40
    mov cx, 26
    mov dx, 26
    mov si, 10
    call fr_paint
    mov ax, 132
    mov bx, 70
    mov cx, 26
    mov dx, 26
    mov si, 7
    call fr_paint
    mov ax, 162
    mov bx, 70
    mov cx, 26
    mov dx, 26
    mov si, 11
    call fr_paint

    ; 标题
    mov word [tx], 96
    mov word [ty], 108
    mov byte [tcolor], 3
    mov word [text_ptr], s_splash_t
    call draw_text

    ; 加载文字（硬盘启动显示 Starting...，安装盘显示 DBOS is Loading Files...）
    mov word [ty], 132
    mov byte [tcolor], 15
    cmp byte [sp_mode], 0
    je .sd_loadtxt
    mov word [tx], 116
    mov word [text_ptr], s_starting
    jmp .sd_dotxt
.sd_loadtxt:
    mov word [tx], 62
    mov word [text_ptr], s_loading
.sd_dotxt:
    call draw_text

    ; 进度条底
    mov word [rx], 40
    mov word [ry], 156
    mov word [rw], 240
    mov word [rh], 5
    mov byte [rc], 5
    call fill_rect

    ; 进度 = sp_cnt / sp_goal
    mov ax, [sp_cnt]
    mov bx, 240
    mul bx
    mov bx, [sp_goal]
    test bx, bx
    jz .sd_done
    div bx
    test ax, ax
    jz .sd_done
    cmp ax, 240
    jbe .sd_w
    mov ax, 240
.sd_w:
    mov [rw], ax
    mov word [rx], 40
    mov word [ry], 156
    mov word [rh], 5
    mov byte [rc], 15
    call fill_rect
.sd_done:
    ; 轮次副标题
    mov word [tx], 110
    mov word [ty], 172
    mov byte [tcolor], 8
    cmp byte [sp_round], 1
    jne .sd_r2
    mov word [text_ptr], s_load_1
    jmp .sd_pr
.sd_r2:
    mov word [text_ptr], s_load_2
.sd_pr:
    call draw_text
    call flush_screen
    ret

mouse_init:
    mov al, 0A8h          ; enable auxiliary (mouse) port
    call i8042_wcmd
    jc .fail
    mov al, 0F6h
    call mouse_cmd
    jc .fail
    mov al, 0F4h
    call mouse_cmd
    jc .fail
    mov cx, 0FFFFh
.dly:
    loop .dly
    call mouse_flush
    mov byte [mp_idx], 0
    mov byte [mouse_on], 1
    clc
    ret
.fail:
    mov byte [mouse_on], 0
    stc
    ret

mouse_poll_all:
    cmp byte [mouse_on], 0
    je .done
    in al, 64h
    test al, 01h
    jz .done
    test al, 20h
    jz .done
    in al, 60h
    mov bl, [mp_idx]
    cmp bl, 0
    jne .store
    test al, 08h
    jz mouse_poll_all
.store:
    mov [mp_buf + bx], al
    inc byte [mp_idx]
    cmp byte [mp_idx], 3
    jb mouse_poll_all
    mov byte [mp_idx], 0
    call mouse_packet
    jmp mouse_poll_all
.done:
    ret

mouse_packet:
    mov bl, [mp_buf]
    ; dx
    mov al, [mp_buf + 1]
    xor ah, ah
    test bl, 10h
    jz .xp
    mov ah, 0FFh
.xp:
    add [mx], ax
    cmp word [mx], 0
    jge .x1
    mov word [mx], 0
.x1:
    cmp word [mx], 309
    jle .x2
    mov word [mx], 309
.x2:
    ; dy (positive = up)
    mov al, [mp_buf + 2]
    xor ah, ah
    test bl, 20h
    jz .yp
    mov ah, 0FFh
.yp:
    sub [my], ax
    cmp word [my], 0
    jge .y1
    mov word [my], 0
.y1:
    cmp word [my], 185
    jle .y2
    mov word [my], 185
.y2:
    mov byte [mouse_moved], 1
    mov al, bl
    and al, 07h
    mov dl, [mp_btn]
    mov [mp_btn], al
    test al, 01h
    jz .noedge
    test dl, 01h
    jnz .noedge
    mov byte [click_pending], 1
    mov ax, [mx]
    mov [click_x], ax
    mov ax, [my]
    mov [click_y], ax
.noedge:
    ; ---- 窗口拖动 ----
    cmp byte [grab_on], 0
    jne .drg_move
    test al, 01h
    jz .drg_done
    call drag_hit
    test al, al
    jz .drg_done
    mov byte [grab_on], 1
    mov ax, [mx]
    sub ax, [wx]
    mov [grab_dx], ax
    mov ax, [my]
    sub ax, [wy]
    mov [grab_dy], ax
    jmp .drg_done
.drg_move:
    test al, 01h
    jnz .drg_upd
    mov byte [grab_on], 0
    jmp .drg_done
.drg_upd:
    mov ax, [mx]
    sub ax, [grab_dx]
    jns .dx1
    xor ax, ax
.dx1:
    cmp ax, 300
    jle .dx2
    mov ax, 300
.dx2:
    mov [wx], ax
    mov ax, [my]
    sub ax, [grab_dy]
    jns .dy1
    xor ax, ax
.dy1:
    cmp ax, 180
    jle .dy2
    mov ax, 180
.dy2:
    mov [wy], ax
    mov byte [mouse_moved], 1
.drg_done:
    ret

; AL=1 若鼠标在窗口标题栏（可拖动区）
drag_hit:
    cmp byte [mode], 0
    je .dh_no
    mov ax, [my]
    cmp ax, [wy]
    jb .dh_no
    mov bx, [wy]
    add bx, 13
    cmp ax, bx
    jae .dh_no
    mov ax, [mx]
    cmp ax, [wx]
    jb .dh_no
    mov bx, [wx]
    add bx, [ww]
    sub bx, 45
    cmp ax, bx
    jae .dh_no
    mov al, 1
    ret
.dh_no:
    xor al, al
    ret

; save pixels under cursor and draw arrow
mouse_show:
    cmp byte [mouse_on], 0
    je .ret
    pusha
    push es
    mov di, FBSEG
    mov es, di
    movzx eax, word [my]
    and eax, 0FFh
    imul eax, eax, 320
    movzx ebx, word [mx]
    and ebx, 0FFh
    add ax, bx
    mov di, ax
    mov byte [crow], 0
.row:
    movzx bx, byte [crow]
    imul bx, bx, 10
    mov cx, 10
.col:
    mov al, [cursor_art+bx]
    cmp al, '.'
    je .sk
    cmp al, 'W'
    je .wh
    mov al, 0
    jmp .put
.wh:
    mov al, 15
.put:
    mov [es:di], al
.sk:
    inc di
    inc bx
    loop .col
    add di, 310
    inc byte [crow]
    cmp byte [crow], 14
    jb .row
    mov byte [cursor_visible], 1
    pop es
    popa
.ret:
    ret

; restore pixels under cursor
mouse_hide:
    mov byte [cursor_visible], 0
    ret


;  draw_current - full screen redraw + mouse cursor
; =====================================================================
draw_current:
    call gses
    call mouse_hide
    call draw_all
    mov al, [mode]
    cmp al, 1
    je .d_about
    cmp al, 2
    je .d_clock
    cmp al, 3
    je .d_files
    cmp al, 4
    je .d_view
    cmp al, 5
    je .d_lang
    cmp al, 7
    je .d_setup
    cmp al, 8
    je .d_act
    cmp al, 6
    je .d_cpl
    cmp al, 9
    je .d_drv
    cmp al, 10
    je .d_web
    cmp al, 11
    je .d_word
    cmp al, 12
    je .d_ppt
    cmp al, 13
    je .d_pc
    cmp al, 14
    je .d_bin
    cmp al, 15
    je .d_game
    jmp .fin
.d_about:
    call draw_window
    call draw_about_text
    jmp .fin
.d_clock:
    call draw_window
    call draw_clock_text
    jmp .fin
.d_files:
    call draw_files
    jmp .fin
.d_view:
    call draw_view
    jmp .fin
.d_lang:
    call draw_window
    call draw_lang_text
    jmp .fin
.d_setup:
    call draw_window
    call draw_setup_text
    jmp .fin
.d_act:
    call draw_window
    call draw_act_text
    jmp .fin
.d_cpl:
    call draw_window
    call draw_cpl_text
    jmp .fin
.d_drv:
    call draw_window
    call draw_drv_text
    jmp .fin
.d_web:
    call draw_web
    jmp .fin
.d_word:
    call draw_word
    jmp .fin
.d_ppt:
    call draw_ppt
    jmp .fin
.d_pc:
    call draw_pc
    jmp .fin
.d_bin:
    call draw_bin
    jmp .fin
.d_game:
    call draw_game
.fin:
    call draw_start_menu
    call mouse_show
    call flush_screen
    ret

; =====================================================================
;  desktop
; =====================================================================
draw_all:
    call gses
    mov word [rx], 0
    mov word [ry], 0
    mov word [rw], SCRW
    mov word [rh], SCRH
    mov byte [rc], 1
    call fill_rect

    call draw_dots

    ; ---- 任务栏 ----
    mov word [rx], 0
    mov word [ry], 184
    mov word [rw], SCRW
    mov word [rh], 16
    mov byte [rc], 2
    call fill_rect

    ; ---- 开始按钮 ----
    mov word [rx], 1
    mov word [ry], 184
    mov word [rw], 46
    mov word [rh], 16
    mov byte [rc], 6
    call fill_rect
    mov si, ic_logo
    mov cx, 3
    mov dx, 184
    call draw_icon16
    mov word [tx], 22
    mov word [ty], 188
    mov byte [tcolor], 3
    mov word [text_ptr], s_start
    call draw_text

    ; ---- 任务栏时钟 ----
    call draw_taskclock

    ; ---- 提示行 ----
    mov word [tx], 74
    mov word [ty], 188
    cmp byte [lang], 0
    je .hinty
    mov word [tx], 84
    mov word [ty], 184
.hinty:
    mov byte [tcolor], 3
    mov bl, 2
    call set_text
    call draw_text

    xor bx, bx
.iconloop:
    push bx
    call draw_one_icon
    pop bx
    inc bx
    cmp bx, 10
    jb .iconloop

    cmp byte [act_state], 0
    jne .no_wm
    mov word [tx], 190
    mov word [ty], 172
    mov byte [tcolor], 15
    mov word [text_ptr], s_unact
    call draw_text
.no_wm:
    ret

draw_taskclock:
    mov word [rx], 250
    mov word [ry], 185
    mov word [rw], 70
    mov word [rh], 14
    mov byte [rc], 2
    call fill_rect
    call get_time
    mov word [tx], 252
    mov word [ty], 188
    mov byte [tcolor], 11
    mov word [text_ptr], timestr
    call draw_text
    ret

draw_dots:
    push bx
    push cx
    mov bx, 4
.dy:
    mov cx, 8
.dx:
    mov [ry], bx
    mov [rx], cx
    mov word [rw], 1
    mov word [rh], 1
    mov byte [rc], 9
    call fill_rect
    add cx, 16
    cmp cx, 320
    jb .dx
    add bx, 12
    cmp bx, 186
    jb .dy
    pop cx
    pop bx
    ret

draw_one_icon:
    push bx
    mov ax, bx
    xor dx, dx
    mov cx, 5
    div cx
    mov [ic_tmpc], dx
    mov cx, 54
    mul cx
    add ax, 6
    mov [icrow], ax
    mov ax, [ic_tmpc]
    mov cx, 58
    mul cx
    add ax, 24
    mov [icx], ax

    mov ax, [sel]
    cmp bx, ax
    jne .nohi
    mov ax, [icx]
    sub ax, 2
    mov [rx], ax
    mov ax, [icrow]
    mov [ry], ax
    mov word [rw], 58
    mov word [rh], 50
    mov byte [rc], 6
    call fill_rect
.nohi:
    pop bx
    mov ax, bx
    shl ax, 1
    mov si, desk_tab
    add si, ax
    mov si, [si]
    mov cx, [icx]
    add cx, 21
    mov dx, [icrow]
    add dx, 6
    mov [ixx], cx
    mov [iyy], dx
    call draw_icon16
    mov si, lbl_tab
    add si, bx
    mov bl, [si]
    call set_text

.label:
    mov si, [text_ptr]
    xor cx, cx
.l1:
    cmp byte [si], 0
    je .l2
    lodsb
    cmp al, 0x80
    jb .asc
    add cx, 8
    jmp .l1
.asc:
    add cx, 4
    jmp .l1
.l2:
    mov ax, [icx]
    add ax, 29
    sub ax, cx
    mov [tx], ax
    mov ax, [icrow]
    add ax, 30
    mov [ty], ax
    mov byte [tcolor], 15
    call draw_text
    ret

; =====================================================================
;  window frame
; =====================================================================
draw_window:
    mov ax, [wx]
    add ax, 3
    mov [rx], ax
    mov ax, [wy]
    add ax, 3
    mov [ry], ax
    mov ax, [ww]
    mov [rw], ax
    mov ax, [wh]
    mov [rh], ax
    mov byte [rc], 0
    call fill_rect

    mov ax, [wx]
    dec ax
    mov [rx], ax
    mov ax, [wy]
    dec ax
    mov [ry], ax
    mov ax, [ww]
    add ax, 2
    mov [rw], ax
    mov ax, [wh]
    add ax, 2
    mov [rh], ax
    mov byte [rc], 5
    call fill_rect

    mov ax, [wx]
    mov [rx], ax
    mov ax, [wy]
    mov [ry], ax
    mov ax, [ww]
    mov [rw], ax
    mov ax, [wh]
    mov [rh], ax
    mov byte [rc], 4
    call fill_rect

    mov ax, [wx]
    mov [rx], ax
    mov ax, [wy]
    mov [ry], ax
    mov ax, [ww]
    mov [rw], ax
    mov word [rh], 13
    mov byte [rc], 2
    call fill_rect

    mov ax, [wx]
    add ax, 5
    mov [tx], ax
    mov ax, [wy]
    add ax, 3
    mov [ty], ax
    mov byte [tcolor], 3
    mov bl, [wtitle]
    call set_text
    call draw_text

    ; ---- three title-bar buttons: minimize / fullscreen / close ----
    ; button vertical band: y = wy+2 .. wy+10
    mov ax, [wx]
    add ax, [ww]
    sub ax, 39
    mov [bx_min], ax
    add ax, 13
    mov [bx_max], ax
    add ax, 13
    mov [bx_close], ax

    ; minimize button background
    mov ax, [bx_min]
    mov [rx], ax
    mov ax, [wy]
    add ax, 2
    mov [ry], ax
    mov word [rw], 11
    mov word [rh], 9
    mov byte [rc], 4
    call fill_rect
    ; minimize icon: horizontal line
    mov ax, [bx_min]
    add ax, 2
    mov [rx], ax
    mov ax, [wy]
    add ax, 8
    mov [ry], ax
    mov word [rw], 7
    mov word [rh], 1
    mov byte [rc], 15
    call fill_rect

    ; fullscreen / restore button background
    mov ax, [bx_max]
    mov [rx], ax
    mov ax, [wy]
    add ax, 2
    mov [ry], ax
    mov word [rw], 11
    mov word [rh], 9
    mov byte [rc], 4
    call fill_rect
    ; icon frame position
    mov ax, [bx_max]
    add ax, 2
    mov [frx], ax
    mov ax, [wy]
    add ax, 3
    mov [fry], ax
    cmp byte [win_full], 0
    je .fs1
    ; restore: outer frame + inner bottom-right frame
    mov word [frw], 7
    mov word [frh], 7
    call frame_rect
    add word [frx], 3
    add word [fry], 3
    mov word [frw], 5
    mov word [frh], 5
    call frame_rect
    jmp .fsd
.fs1:
    mov word [frw], 7
    mov word [frh], 7
    call frame_rect
.fsd:

    ; close button background
    mov ax, [bx_close]
    mov [rx], ax
    mov ax, [wy]
    add ax, 2
    mov [ry], ax
    mov word [rw], 11
    mov word [rh], 9
    mov byte [rc], 4
    call fill_rect
    mov ax, [bx_close]
    add ax, 2
    mov [tx], ax
    mov ax, [wy]
    add ax, 3
    mov [ty], ax
    mov byte [tcolor], 5
    mov word [text_ptr], s_x
    call draw_text
    ret

; frame_rect: 1px border using frx/fry/frw/frh, color rc
frame_rect:
    push ax
    ; top edge
    mov ax, [frx]
    mov [rx], ax
    mov ax, [fry]
    mov [ry], ax
    mov ax, [frw]
    mov [rw], ax
    mov word [rh], 1
    call fill_rect
    ; bottom edge
    mov ax, [fry]
    add ax, [frh]
    dec ax
    mov [ry], ax
    mov word [rh], 1
    call fill_rect
    ; left edge
    mov ax, [frx]
    mov [rx], ax
    mov ax, [fry]
    mov [ry], ax
    mov word [rw], 1
    mov ax, [frh]
    mov [rh], ax
    call fill_rect
    ; right edge
    mov ax, [frx]
    add ax, [frw]
    dec ax
    mov [rx], ax
    mov word [rw], 1
    call fill_rect
    pop ax
    ret

; =====================================================================
;  About panel
; =====================================================================
draw_about_text:
    mov word [tx], 58
    mov word [ty], 71
    mov byte [tcolor], 2
    mov bl, 9
    call set_text
    call draw_text
    mov word [tx], 58
    mov word [ty], 84
    mov byte [tcolor], 5
    mov bl, 10
    call set_text
    call draw_text
    mov word [tx], 58
    mov word [ty], 100
    mov byte [tcolor], 5
    mov bl, 11
    call set_text
    call draw_text
    mov word [tx], 58
    mov word [ty], 111
    mov byte [tcolor], 5
    mov bl, 12
    call set_text
    call draw_text
    mov word [tx], 58
    mov word [ty], 126
    mov byte [tcolor], 12
    mov bl, 13
    call set_text
    call draw_text
    ret

; =====================================================================
;  Clock panel
; =====================================================================
draw_clock_text:
    mov word [tx], 97
    mov word [ty], 75
    mov byte [tcolor], 5
    mov bl, 15
    call set_text
    call draw_text
    call get_time
    call show_time
    ret

get_time:
    mov ah, 02h
    int 1Ah
    ; RTC 返回 BCD，转二进制
    mov al, ch
    call k_bcd
    mov ch, al
    mov al, cl
    call k_bcd
    mov cl, al
    mov al, dh
    call k_bcd
    mov dh, al
    push dx
    mov al, ch
    mov di, timestr
    call fmt2
    mov byte [di], ':'
    inc di
    mov al, cl
    call fmt2
    mov byte [di], ':'
    inc di
    pop dx
    mov al, dh
    mov [sec_now], al
    call fmt2
    mov byte [di], 0
    ret

bcd2bin:
    push cx
    mov cl, al
    shr al, 1
    shr al, 1
    shr al, 1
    shr al, 1
    mov ch, al
    mov al, ch
    mov ah, 10
    mul ah
    and cl, 0Fh
    add al, cl
    pop cx
    ret

fmt2:
    xor ah, ah
    mov bl, 10
    div bl
    add al, '0'
    add ah, '0'
    mov [di], al
    mov [di+1], ah
    add di, 2
    ret

show_time:
    mov word [rx], 128
    mov word [ry], 87
    mov word [rw], 70
    mov word [rh], 12
    mov byte [rc], 4
    call fill_rect
    mov word [tx], 128
    mov word [ty], 89
    mov byte [tcolor], 2
    mov word [text_ptr], timestr
    call draw_text
    ret

; =====================================================================
;  start menu
; =====================================================================
draw_setup_text:
    cmp byte [act_state], 0
    jne .sp_all
    mov word [rx], 58
    mov word [ry], 104
    mov word [rw], 204
    mov word [rh], 17
    mov byte [rc], 6
    call fill_rect
    mov word [tx], 66
    mov word [ty], 106
    mov byte [tcolor], 3
    mov word [text_ptr], s_sp_l3
    call draw_text
    mov word [tx], 168
    mov byte [tcolor], 3
    mov word [text_ptr], s_val_noact
    call draw_text
    mov word [tx], 66
    mov word [ty], 134
    mov byte [tcolor], 5
    mov word [text_ptr], s_sp_hint
    call draw_text
    ret
.sp_all:
    mov byte [sp_i], 0
.sp_row:
    mov al, [sp_i]
    xor ah, ah
    mov dx, 18
    mul dx
    add ax, 68
    mov [sp_y], ax

    mov al, [sp_i]
    cmp al, [sp_sel]
    jne .sp_nohi
    mov ax, [sp_y]
    sub ax, 2
    mov [ry], ax
    mov word [rx], 58
    mov word [rw], 204
    mov word [rh], 17
    mov byte [rc], 6
    call fill_rect
.sp_nohi:
    ; 标签
    mov ax, [sp_y]
    mov [ty], ax
    mov word [tx], 66
    mov al, [sp_i]
    cmp al, [sp_sel]
    jne .sp_dim
    mov byte [tcolor], 3
    jmp .sp_lbl
.sp_dim:
    mov byte [tcolor], 5
.sp_lbl:
    mov al, [sp_i]
    xor ah, ah
    mov si, sp_lbl_tab
    add si, ax
    add si, ax
    mov si, [si]
    mov [text_ptr], si
    call draw_text

    ; 值
    mov word [tx], 168
    mov al, [sp_i]
    cmp al, [sp_sel]
    jne .sp_vdim
    mov byte [tcolor], 3
    jmp .sp_val
.sp_vdim:
    mov byte [tcolor], 5
.sp_val:
    mov al, [sp_i]
    cmp al, 0
    jne .sp_c1
    cmp byte [lang], 0
    jne .sp_zh
    mov word [text_ptr], s_val_en
    jmp .sp_draw
.sp_zh:
    mov word [text_ptr], s_val_zh
    jmp .sp_draw
.sp_c1:
    cmp al, 1
    jne .sp_c2
    cmp byte [color_want], 0
    je .sp_mono
    mov word [text_ptr], s_val_on
    jmp .sp_draw
.sp_mono:
    mov word [text_ptr], s_val_mono
    jmp .sp_draw
.sp_c2:
    cmp al, 2
    jne .sp_c3
    cmp byte [mouse_want], 0
    je .sp_moff
    mov word [text_ptr], s_val_on
    jmp .sp_draw
.sp_moff:
    mov word [text_ptr], s_val_off
    jmp .sp_draw
.sp_c3:
    cmp byte [act_state], 0
    je .sp_na
    cmp byte [act_type], 2
    jne .sp_perm
    call build_rem
    mov word [text_ptr], s_rem
    jmp .sp_draw
.sp_perm:
    mov word [text_ptr], s_val_act
    jmp .sp_draw
.sp_na:
    mov word [text_ptr], s_val_noact
.sp_draw:
    call draw_text

    inc byte [sp_i]
    cmp byte [sp_i], 4
    jb .sp_row
    ret

draw_act_text:
    ; 状态
    mov word [tx], 58
    mov word [ty], 76
    mov byte [tcolor], 5
    mov word [text_ptr], s_act_stat
    call draw_text
    mov word [tx], 130
    cmp byte [act_state], 0
    jne .a_on
    mov word [text_ptr], s_val_noact
    mov byte [tcolor], 10
    jmp .a_p
.a_on:
    cmp byte [act_type], 2
    jne .a_perm
    call build_rem
    mov word [text_ptr], s_rem
    mov byte [tcolor], 11
    jmp .a_p
.a_perm:
    mov word [text_ptr], s_val_act
    mov byte [tcolor], 8
.a_p:
    call draw_text

    ; 输入行
    mov word [tx], 58
    mov word [ty], 96
    mov byte [tcolor], 5
    mov word [text_ptr], s_act_key
    call draw_text
    mov word [rx], 56
    mov word [ry], 107
    mov word [rw], 208
    mov word [rh], 12
    mov byte [rc], 3
    call fill_rect
    mov word [tx], 60
    mov word [ty], 109
    mov byte [tcolor], 2
    mov word [text_ptr], keybuf
    call draw_text

    ; 提示与结果
    mov word [tx], 58
    mov word [ty], 126
    mov byte [tcolor], 5
    mov word [text_ptr], s_act_hint
    call draw_text
    mov word [tx], 58
    mov word [ty], 140
    mov byte [tcolor], 10
    mov si, [act_msg]
    test si, si
    jz .a_end
    mov [text_ptr], si
    call draw_text
.a_end:
    ret

draw_start_menu:
    cmp byte [sm_open], 0
    jne .go
    ret
.go:
    ; 阴影
    mov word [rx], 4
    mov word [ry], 69
    mov word [rw], 114
    mov word [rh], 116
    mov byte [rc], 0
    call fill_rect
    ; 主体
    mov word [rx], 1
    mov word [ry], 66
    mov word [rw], 114
    mov word [rh], 116
    mov byte [rc], 4
    call fill_rect
    ; 边框
    mov word [rx], 1
    mov word [ry], 66
    mov word [rw], 114
    mov word [rh], 1
    mov byte [rc], 5
    call fill_rect
    mov word [rx], 1
    mov word [ry], 181
    mov word [rw], 114
    mov word [rh], 1
    mov byte [rc], 5
    call fill_rect
    mov word [rx], 1
    mov word [ry], 66
    mov word [rw], 1
    mov word [rh], 116
    mov byte [rc], 5
    call fill_rect
    mov word [rx], 114
    mov word [ry], 66
    mov word [rw], 1
    mov word [rh], 116
    mov byte [rc], 5
    call fill_rect

    ; 5 行菜单
    mov byte [sm_i], 0
.row:
    mov al, [sm_i]
    xor ah, ah
    mov dx, 18
    mul dx
    add ax, 68
    mov [sm_y], ax

    mov al, [sm_i]
    cmp al, [sm_sel]
    jne .norm
    mov ax, [sm_y]
    mov [ry], ax
    mov word [rx], 3
    mov word [rw], 110
    mov word [rh], 17
    mov byte [rc], 6
    call fill_rect

.norm:
    mov ax, [sm_y]
    add ax, 5
    cmp byte [lang], 0
    je .sm_ty
    mov ax, [sm_y]
    inc ax
.sm_ty:
    mov [ty], ax
    mov word [tx], 10
    mov al, [sm_i]
    cmp al, [sm_sel]
    jne .dim
    mov byte [tcolor], 3
    jmp .txt
.dim:
    mov byte [tcolor], 5
.txt:
    mov al, [sm_i]
    xor ah, ah
    mov si, sm_lbl_tab
    add si, ax
    mov bl, [si]
    call set_text
    call draw_text

    inc byte [sm_i]
    cmp byte [sm_i], 6
    jb .row
    ret

enter_setup:
    mov word [wx], 52
    mov word [wy], 42
    mov word [ww], 216
    mov word [wh], 122
    cmp byte [act_state], 0
    jne .es_cut
    mov word [wy], 94
    mov word [wh], 58
.es_cut:
    mov byte [sp_sel], 0
    mov byte [win_full], 0
    mov word [wtitle], 28
    mov byte [sp_sel], 0
    mov byte [mode], 7
    ret

enter_act:
    mov word [wx], 45
    mov word [wy], 58
    mov word [ww], 230
    mov word [wh], 100
    mov byte [win_full], 0
    mov word [wtitle], 29
    mov byte [key_len], 0
    mov byte [keybuf], 0
    mov word [act_msg], 0
    mov byte [mode], 8
    ret

sp_action:                  ; AL = 选中行
    cmp byte [act_state], 0
    jne .sa_open
    jmp enter_act
.sa_open:
    cmp al, 0
    jne .a1
    xor byte [lang], 1
    call save_lang
    ret
.a1:
    cmp al, 1
    jne .a2
    xor byte [color_want], 1
    push cs
    pop es
    mov ax, 1012h
    mov bx, 0
    mov cx, 16
    mov dx, pal
    cmp byte [color_want], 0
    jne .pal
    mov dx, pal_mono
.pal:
    int 10h
    ret
.a2:
    cmp al, 2
    jne .a3
    xor byte [mouse_want], 1
    cmp byte [mouse_want], 0
    je .moff
    call mouse_init
    ret
.moff:
    mov byte [mouse_on], 0
    ret
.a3:
    jmp enter_act

kcmp4:                      ; SI,DI 比较 4 字节, ZF 有效
    push si
    push di
    push cx
    push es
    push cs
    pop es
    mov cx, 4
    cld
    repe cmpsb
    pop es
    pop cx
    pop di
    pop si
    ret

k_bcd:                      ; AL = BCD -> AL = 二进制
    push bx
    push cx
    mov ah, al
    and al, 0Fh
    mov bl, al
    mov al, ah
    shr al, 1
    shr al, 1
    shr al, 1
    shr al, 1
    mov cx, 10
    mul cl
    add al, bl
    pop cx
    pop bx
    ret

now_days:                   ; -> AX = 年*365 + 年内日
    push bx
    push cx
    push dx
    push si
    push di
    mov ah, 4
    int 1Ah
    mov [nd_m], dh
    mov [nd_d], dl
    mov al, ch
    call k_bcd
    mov si, ax
    mov al, cl
    call k_bcd
    mov di, ax
    mov ax, si
    mov bx, 100
    mul bx
    add ax, di
    mov di, ax              ; DI = 年
    mov al, [nd_m]
    call k_bcd
    mov bx, ax
    dec bx
    mov al, [nd_d]
    call k_bcd
    xor ah, ah
    mov cx, ax              ; CX = 日
    shl bx, 1
    add bx, mdays
    mov ax, [bx]
    add ax, cx              ; AX = 年内日
    mov bx, ax
    mov ax, di
    push bx
    mov bx, 365
    mul bx
    pop bx
    add ax, bx
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    ret

build_rem:                  ; 生成 "LIMITED nnD" 到 s_rem
    push ax
    push bx
    push cx
    push dx
    push di
    call now_days
    mov bx, [act_day]
    sub ax, bx
    jnc .ok
    xor ax, ax
.ok:
    cmp ax, 180
    jb .u
    mov ax, 180
.u:
    mov cx, 180
    sub cx, ax              ; CX = 剩余天数
    mov di, s_rem + 5
    mov ax, cx
    xor dx, dx
    mov bx, 100
    div bx
    add al, '0'
    mov [di], al
    mov ax, dx
    xor dx, dx
    mov bx, 10
    div bx
    add al, '0'
    mov [di+1], al
    mov al, dl
    add al, '0'
    mov [di+2], al
    mov byte [di+3], 'D'
    mov byte [di+4], 0
    pop di
    pop dx
    pop cx
    pop bx
    pop ax
    ret

act_check:
    mov word [act_msg], s_act_bad
    cmp byte [key_len], 8
    jne .done
    mov si, keybuf
    mov di, s_kpre
    call kcmp4
    jne .done
    mov si, keybuf+4
    mov di, s_k1
    call kcmp4
    je .perm
    mov si, keybuf+4
    mov di, s_k3
    call kcmp4
    je .perm
    mov si, keybuf+4
    mov di, s_k2
    call kcmp4
    jne .done
    ; 限时 180 天
    mov byte [act_type], 2
    call now_days
    mov [act_day], ax
    mov byte [act_state], 1
    call unlock_all
    call save_lang
    mov word [act_msg], s_act_180
    cmp byte [save_ok], 0
    jne .done2
    mov word [act_msg], s_act_ro
.done2:
    ret
.perm:
    mov byte [act_type], 1
    mov byte [act_state], 1
    call unlock_all
    call save_lang
    mov word [act_msg], s_act_ok
    cmp byte [save_ok], 0
    jne .done
    mov word [act_msg], s_act_ro
.done:
    ret

sm_activate:                ; AL = 菜单项
    mov byte [sm_open], 0
    cmp al, 5
    je .rb
    cmp al, 0
    je enter_files
    cmp al, 1
    je enter_clock
    cmp al, 2
    je enter_cpl
    cmp al, 3
    je enter_setup
    jmp enter_about
.rb:
    mov byte [exit_flag], 1
    ret

; =====================================================================
;  File Manager
; =====================================================================
enter_files:
    push cs
    pop es
    mov word [wx], 20
    mov word [wy], 26
    mov word [ww], 280
    mov word [wh], 152
    mov byte [win_full], 0
    mov word [wtitle], 16
    mov si, s_drv_a
    mov di, curpath
.cp:
    lodsb
    stosb
    test al, al
    jnz .cp
    mov byte [rm_active], 0
    mov byte [status_is_msg], 0
    call fm_reload_reset
    mov byte [mode], 3
    ret

enter_about:
    mov word [wx], 50
    mov word [wy], 52
    mov word [ww], 220
    mov word [wh], 92
    mov byte [win_full], 0
    mov word [wtitle], 8
    mov byte [mode], 1
    ret

enter_clock:
    mov word [wx], 85
    mov word [wy], 54
    mov word [ww], 150
    mov word [wh], 94
    mov byte [win_full], 0
    mov word [wtitle], 14
    call get_time
    mov al, [sec_now]
    mov [sec_last], al
    mov byte [mode], 2
    ret

enter_web:
    mov word [wx], 10
    mov word [wy], 20
    mov word [ww], 300
    mov word [wh], 160
    mov byte [win_full], 0
    mov word [wtitle], 33
    mov byte [web_len], 0
    mov byte [web_addr], 0
    mov byte [mode], 10
    jmp web_home

copy_page:                  ; SI = cstr -> viewbuf, 设 view_n
    push cs
    pop es
    push cs
    pop ds
    mov di, viewbuf
    xor bx, bx
.cp:
    lodsb
    test al, al
    jz .cpd
    stosb
    inc bx
    jmp .cp
.cpd:
    mov [view_n], bx
    mov word [web_lines], 1
    mov si, viewbuf
    mov cx, bx
.cl:
    jcxz .cld
    lodsb
    cmp al, 13
    jne .cln
    inc word [web_lines]
.cln:
    dec cx
    jmp .cl
.cld:
    mov word [view_off], 0
    ret

web_home:
    mov si, s_page_home
    call copy_page
    ret
web_about:
    mov si, s_page_about
    call copy_page
    ret
web_help:
    mov si, s_page_help
    call copy_page
    ret
web_feat:
    mov si, s_page_feat
    call copy_page
    ret
web_down:
    mov si, s_page_down
    call copy_page
    ret
web_hist:
    mov si, s_page_hist
    call copy_page
    ret
web_net:
    mov si, s_page_net
    call copy_page
    ret
web_nofile:
    mov si, s_page_nofile
    call copy_page
    ret

web_pref:                   ; SI=str, DI=prefix, CX=len -> ZF
    push si
    push di
    push cx
    push es
    push cs
    pop es
    cld
    repe cmpsb
    pop es
    pop cx
    pop di
    pop si
    ret

web_to83:                   ; web_addr -> web83 (11 字节, 大写, 空格填充)
    push es
    push cs
    pop es
    push si
    push di
    push cx
    mov di, web83
    mov cx, 11
    mov al, 32
    cld
    rep stosb
    mov si, web_addr
    mov di, web83
.wt:
    lodsb
    test al, al
    jz .wtd
    cmp al, ':'
    jne .wnc
    mov di, web83
    push si
    mov cx, 11
    mov al, 32
    cld
    rep stosb
    pop si
    mov di, web83
    jmp .wt
.wnc:
    cmp al, '\'
    jne .wnd
    jmp .wt
.wnd:
    cmp al, '.'
    jne .wnu
    mov di, web83 + 8
    jmp .wt
.wnu:
    cmp al, 'a'
    jb .wputs
    cmp al, 'z'
    ja .wputs
    sub al, 32
.wputs:
    stosb
    jmp .wt
.wtd:
    pop cx
    pop di
    pop si
    pop es
    ret

web_load_file:              ; 用 web83 在根目录找文件, 读入 viewbuf
    push cs
    pop es
    call fat_init
    mov ax, [bpb_rootlba]
    mov [lba_tmp], ax
    mov ax, [bpb_rootent]
    shr ax, 4
    mov [tmp_c], ax
.wl:
    mov ax, [lba_tmp]
    call disk_read
    push cs
    pop es
    mov si, secbuf
    mov bx, 16
.we:
    mov al, [si]
    test al, al
    jz .wfail
    mov di, web83
    push si
    mov cx, 11
    cld
    repe cmpsb
    pop si
    je .wfound
    add si, 32
    dec bx
    jnz .we
    inc word [lba_tmp]
    dec word [tmp_c]
    jnz .wl
.wfail:
    jmp web_nofile
.wfound:
    mov ax, [si+26]
    mov [tmp_cl], ax
    mov word [view_n], 0
.wrd:
    mov ax, [tmp_cl]
    cmp ax, 2
    jb .wrdone
    cmp ax, 0FF8h
    jae .wrdone
    mov bx, [view_n]
    cmp bx, 3584
    jae .wrdone
    sub ax, 2
    xor dx, dx
    mov dl, [bpb_spc]
    mul dx
    add ax, [bpb_datalba]
    call disk_read
    push cs
    pop es
    mov si, secbuf
    mov di, viewbuf
    add di, [view_n]
    mov cx, 512
    cld
    rep movsb
    add word [view_n], 512
    mov ax, [tmp_cl]
    call fat_next
    mov [tmp_cl], ax
    jmp .wrd
.wrdone:
    mov bx, [view_n]
.wrz:
    cmp bx, 0
    je .wrzd
    cmp byte [viewbuf+bx-1], 0
    jne .wrzd
    dec bx
    jmp .wrz
.wrzd:
    mov [view_n], bx
    ret

web_go:
    cmp byte [web_len], 0
    je web_home
    mov si, web_addr
    mov di, s_dbosp
    mov cx, 5
    call web_pref
    jne .g2
    mov si, web_addr + 5
    mov di, s_featw
    mov cx, 4
    call web_pref
    je web_feat
    mov si, web_addr + 5
    mov di, s_downw
    mov cx, 4
    call web_pref
    je web_down
    mov si, web_addr + 5
    mov di, s_histw
    mov cx, 4
    call web_pref
    je web_hist
    mov si, web_addr + 5
    mov di, s_aboutw
    mov cx, 5
    call web_pref
    je web_about
    mov si, web_addr + 5
    mov di, s_helpw
    mov cx, 4
    call web_pref
    je web_help
    jmp web_home
.g2:
    mov si, web_addr
    mov di, s_httpw
    mov cx, 4
    call web_pref
    je web_net
    mov si, web_addr
    mov di, s_www
    mov cx, 4
    call web_pref
    je web_net
    call web_to83
    jmp web_load_file

draw_web:
    mov word [wx], 10
    mov word [wy], 20
    mov word [ww], 300
    mov word [wh], 160
    mov word [wtitle], 33
    call draw_window
    mov word [rx], 12
    mov word [ry], 33
    mov word [rw], 296
    mov word [rh], 12
    mov byte [rc], 3
    call fill_rect
    mov word [tx], 15
    mov word [ty], 35
    mov byte [tcolor], 2
    mov si, web_addr
    cmp byte [web_len], 0
    jne .u1
    mov si, s_dboshome
.u1:
    mov [text_ptr], si
    call draw_text
    mov word [vw_pos], 0
    mov word [vw_line], 0
    mov word [vw_col], 0
    mov cx, [view_off]
.sk:
    test cx, cx
    jz .wl
    mov ax, [vw_pos]
    cmp ax, [view_n]
    jae .wdone
    mov bx, ax
    cmp byte [viewbuf+bx], 13
    jne .skn
    dec cx
.skn:
    inc word [vw_pos]
    jmp .sk
.wl:
    mov ax, [vw_line]
    cmp ax, 13
    jae .wdone
    mov ax, [vw_pos]
    cmp ax, [view_n]
    jae .wdone
    mov bx, ax
    mov al, [viewbuf+bx]
    inc word [vw_pos]
    cmp al, 13
    je .wl
    cmp al, 10
    je .wnl
    cmp al, 9
    jne .wnt
    mov al, 32
.wnt:
    cmp al, 32
    jae .wc
    mov al, '.'
    jmp .wdr
.wc:
    cmp al, 126
    jbe .wdr
    mov al, '.'
.wdr:
    mov [charbuf], al
    mov byte [charbuf+1], 0
    mov ax, [vw_col]
    mov dx, ax
    shl dx, 1
    shl dx, 1
    shl dx, 1
    add dx, 16
    mov [tx], dx
    mov ax, [vw_line]
    mov dx, 9
    mul dx
    add ax, 46
    mov [ty], ax
    mov byte [tcolor], 2
    mov word [text_ptr], charbuf
    call draw_text
    inc word [vw_col]
    cmp word [vw_col], 36
    jb .wl
.wnl:
    mov word [vw_col], 0
    inc word [vw_line]
    jmp .wl
.wdone:
    ; URL 栏右侧行号  09/24
    push cs
    pop es
    mov di, scroll_buf
    mov ax, [view_off]
    inc ax
    call k_dec3
    mov al, '/'
    stosb
    mov ax, [web_lines]
    call k_dec3
    mov byte [di], 0
    mov word [tx], 262
    mov ax, [wy]
    add ax, 15
    mov [ty], ax
    mov byte [tcolor], 5
    mov si, scroll_buf
    mov [text_ptr], si
    call draw_text
    ret

k_dec3:                     ; AX -> 2 位十进制, ES:DI
    push dx
    push cx
    mov cx, 10
    xor dx, dx
    div cx
    add al, '0'
    stosb
    mov al, dl
    add al, '0'
    stosb
    pop cx
    pop dx
    ret

enter_cpl:
    mov word [wx], 60
    mov word [wy], 50
    mov word [ww], 206
    mov word [wh], 90
    mov byte [win_full], 0
    mov word [wtitle], 32
    mov byte [cpl_sel], 0
    mov byte [mode], 6
    ret


; ---------------- 网卡探测（DBOS 95s） ----------------
pci_rd:                     ; EAX = 配置地址 -> EAX = 数据
    push edx
    mov dx, 0CF8h
    out dx, eax
    mov dx, 0CFCh
    in eax, dx
    pop edx
    ret

pci_wr:                     ; EAX = 配置地址，EBX = 数据
    push eax
    push ebx
    push edx
    mov dx, 0CF8h
    out dx, eax
    mov dx, 0CFCh
    mov eax, ebx
    out dx, eax
    pop edx
    pop ebx
    pop eax
    ret

pci_enable_bm:              ; SI = 设备号，开启 I/O + MEM + Bus Master
    push eax
    push ebx
    push edx
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    or eax, 4
    call pci_rd
    and eax, 0FFF0h
    or eax, 7
    mov ebx, eax
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    or eax, 4
    call pci_wr
    pop edx
    pop ebx
    pop eax
    ret

pci_find_rtl:               ; CF=0 找到，nic_io 有效
    push bx
    push cx
    push dx
    push si
    xor si, si
.pf_loop:
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    call pci_rd
    cmp ax, 0FFFFh
    je .pf_next
    cmp ax, 10ECh
    jne .pf_next
    mov ebx, eax
    shr ebx, 16
    cmp bx, 8139h
    je .pf_hit
.pf_next:
    inc si
    cmp si, 32
    jb .pf_loop
    stc
    jmp .pf_out
.pf_hit:
    call pci_enable_bm
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    or eax, 10h
    call pci_rd
    and ax, 0FFFCh
    mov [nic_io], ax
    clc
.pf_out:
    pop si
    pop dx
    pop cx
    pop bx
    ret

pci_find_pcnet:             ; CF=0 找到（AMD PCNET 1022:2000）
    push bx
    push cx
    push dx
    push si
    xor si, si
.pn_loop:
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    call pci_rd
    cmp ax, 0FFFFh
    je .pn_next
    cmp ax, 1022h
    jne .pn_next
    mov ebx, eax
    shr ebx, 16
    cmp bx, 2000h
    je .pn_hit
.pn_next:
    inc si
    cmp si, 32
    jb .pn_loop
    stc
    jmp .pn_out
.pn_hit:
    call pci_enable_bm
    mov eax, 80000000h
    mov edx, esi
    shl edx, 11
    or eax, edx
    or eax, 10h
    call pci_rd
    and ax, 0FFFCh
    mov [nic_io], ax
    clc
.pn_out:
    pop si
    pop dx
    pop cx
    pop bx
    ret

ne2k_try:                   ; 扫描常见 IO 基址找 DP8390
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    mov si, ne2k_ios
.n2_addr:
    mov ax, [si]
    test ax, ax
    jz .n2_no
    mov [nic_io], ax
    mov dx, ax
    mov al, 21h
    out dx, al
    push cx
    mov cx, 32
.n2_dly:
    in al, 80h
    loop .n2_dly
    pop cx
    mov dx, [nic_io]
    in al, dx
    cmp al, 21h
    jne .n2_next2
    push si
    mov si, 1
    mov di, nic_mac
    mov cx, 6
.n2_rd:
    mov dx, [nic_io]
    mov bx, si
    add dx, bx
    in al, dx
    mov [di], al
    inc di
    inc si
    loop .n2_rd
    pop si
    mov al, [nic_mac]
    cmp al, 0FFh
    je .n2_next
    cmp al, 0
    je .n2_next
    mov al, [nic_mac+1]
    cmp al, 0FFh
    je .n2_next
    clc
    jmp .n2_out
.n2_next:
    add si, 2
    jmp .n2_addr
.n2_next2:
    add si, 2
    jmp .n2_addr
.n2_no:
    stc
.n2_out:
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

mac_from_io:                ; 从 [nic_io] 读 6 字节 MAC
    push ax
    push dx
    push si
    push di
    xor si, si
    mov di, nic_mac
    mov cx, 6
.mi_rd:
    mov dx, [nic_io]
    mov bx, si
    add dx, bx
    in al, dx
    mov [di], al
    inc di
    inc si
    loop .mi_rd
    pop di
    pop si
    pop dx
    pop ax
    ret

hex_out:                    ; AL -> ES:DI 两个十六进制字符
    push ax
    shr al, 1
    shr al, 1
    shr al, 1
    shr al, 1
    call .hd
    pop ax
    and al, 0Fh
    call .hd
    ret
.hd:
    cmp al, 10
    jb .hd2
    add al, 'A' - 10
    jmp .hd3
.hd2:
    add al, '0'
.hd3:
    stosb
    ret

build_nic:                  ; SI = 名字 -> nic_str = 名字 + MAC
    push cs
    pop es
    mov di, nic_str
.bn_cp:
    lodsb
    test al, al
    jz .bn_cpd
    stosb
    jmp .bn_cp
.bn_cpd:
    mov byte [di], 0
    ret
.bn_dummy:
    mov si, nic_mac
    mov cx, 6
.bn_h:
    lodsb
    call hex_out
    dec cx
    jz .bn_hd
    mov al, ':'
    stosb
    jmp .bn_h
.bn_hd:
    mov byte [di], 0
    ret

build_mac:                  ; nic_mac -> mac_str (17 字符)
    push cs
    pop es
    mov di, mac_str
    mov si, nic_mac
    mov cx, 6
.bm_h:
    lodsb
    call hex_out
    dec cx
    jz .bm_hd
    mov al, ':'
    stosb
    jmp .bm_h
.bm_hd:
    mov byte [di], 0
    ret

nic_probe:
    mov byte [nic_ok], 0
    push cs
    pop es
    call pci_find_rtl
    jc .np_ne2k
    call mac_from_io
    mov si, s_nic_rtl
    mov byte [nic_ok], 1
    call build_nic
    call build_mac
    call nic_init
    call arp_probe
    ret
.np_ne2k:
    call pci_find_pcnet
    jc .np_ne2k2
    mov si, s_nic_pcnet
    mov byte [nic_ok], 1
    call build_nic
    call build_mac
    ret
.np_ne2k2:
    call ne2k_try
    jc .np_none
    mov si, s_nic_ne2k
    mov byte [nic_ok], 1
    call build_nic
    call build_mac
    ret
.np_none:
    push cs
    pop es
    mov word [mac_str], 0
    mov si, s_nic_none
    mov di, nic_str
.nn_cp:
    lodsb
    stosb
    test al, al
    jnz .nn_cp
    ret


; ================= RTL8139 收发 + ARP（95n step1） =================
nic_init:                   ; 复位网卡并把 tx 描述符指针归零
    mov byte [tx_idx], 0                   ; 复位并启动 RTL8139（RE|TE）
    push ax
    push cx
    push dx
    mov dx, [nic_io]
    add dx, 37h             ; CR = RST
    mov al, 10h
    out dx, al
    mov cx, 2000
.ni_w:
    in al, dx
    test al, 10h
    jz .ni_d
    loop .ni_w
.ni_d:
    mov dx, [nic_io]
    add dx, 5Bh             ; HltClk = 'R' 开时钟（复位会清成停振，收不到包）
    mov al, 52h
    out dx, al
    mov dx, [nic_io]
    add dx, 50h             ; Cfg9346 = 0x00 解锁
    xor al, al
    out dx, al
    mov dx, [nic_io]
    add dx, 52h             ; CONFIG1
    xor al, al
    out dx, al
    mov dx, [nic_io]
    add dx, 30h             ; RBSTART = 0x00080000（32 位，别写成 0x800）
    mov eax, 00080000h
    out dx, eax
    mov dx, [nic_io]
    add dx, 3Ch             ; IMR = 0（16 位写）
    xor ax, ax
    out dx, ax
    mov dx, [nic_io]
    add dx, 44h             ; RCR = 0x0F (AAP|APM|AM|AB)，32 位写
    mov eax, 0000000Fh
    out dx, eax
    mov dx, [nic_io]
    add dx, 40h             ; TCR = 0x03000700，32 位写
    mov eax, 03000700h
    out dx, eax
    mov dx, [nic_io]
    add dx, 37h             ; CR = RE|TE
    mov al, 0Ch
    out dx, al
    ; 注意：不要写回 Cfg9346=0xC0，那会把接收时钟又关掉（QEMU 会丢包）
    mov word [nic_capr], 0
    mov dx, [nic_io]
    add dx, 37h
    in al, dx
    mov [nic_cr], al
    pop dx
    pop cx
    pop ax
    ret

nic_delay2:                 ; 空转 + hlt 让出 CPU（QEMU 只有主循环跑了才会送包进来）
    push ax
    push cx
    push bx
    mov bx, 3
.dl2o:
    pushf
    sti
    hlt                     ; 等一个硬件中断，主循环借此把网络包递进来
    popf
    mov cx, 0
.dl2:
    loop .dl2
    dec bx
    jnz .dl2o
    pop bx
    pop cx
    pop ax
    ret

nt_dw:                      ; EAX -> 8 个十六进制字符（高到低，调试用）
    push eax
    push ecx
    mov ecx, 4
.dw_l:
    rol eax, 8
    push eax
    call nt_hex
    pop eax
    loop .dw_l
    pop ecx
    pop eax
    ret

nt_hex:                     ; AL -> 端口 0E9 两个十六进制字符（调试用）
    push ax
    push cx
    mov cl, al
    shr al, 1
    shr al, 1
    shr al, 1
    shr al, 1
    cmp al, 10
    jb .h1
    add al, 'A' - 10
    jmp .h2
.h1:
    add al, '0'
.h2:
    out 0E9h, al
    mov al, cl
    and al, 0Fh
    cmp al, 10
    jb .h3
    add al, 'A' - 10
    jmp .h4
.h3:
    add al, '0'
.h4:
    out 0E9h, al
    pop cx
    pop ax
    ret

nic_send:                   ; CX = 帧长，数据在 8200:0000
    push ax
    push bx
    push dx
    push cx
    push si
    ; 1) 四个 TSAD 全部指向 0x00082000
    xor si, si
.ns_addr:
    mov bx, si
    shl bx, 1
    shl bx, 1
    mov dx, [nic_io]
    add dx, bx
    add dx, 20h
    mov eax, 00082000h
    out dx, eax
    inc si
    cmp si, 4
    jb .ns_addr
    ; 2) 写目标描述符（OWN=0）→ QEMU 的 currTxDesc 与 tx_idx 同步，立即发送
    mov al, [tx_idx]
    xor ah, ah
    mov bx, ax
    shl bx, 1
    shl bx, 1
    mov dx, [nic_io]
    add dx, bx
    add dx, 10h
    movzx eax, cx
    out dx, eax
    ; 3) 锁住其余三个（OWN=1），下次只会发我们指定的那个
    xor si, si
.ns_lock:
    cmp si, bx
    je .ns_lk2
    push bx
    mov bx, si
    shl bx, 1
    shl bx, 1
    mov dx, [nic_io]
    add dx, bx
    add dx, 10h
    mov eax, 2000h
    out dx, eax
    pop bx
.ns_lk2:
    inc si
    cmp si, 4
    jb .ns_lock
    ; 4) 轮转
    inc byte [tx_idx]
    and byte [tx_idx], 3
    mov dx, [nic_io]
    add dx, 20h
    in eax, dx
    mov [diag_buf+4], eax
    pop si
    pop cx
    pop dx
    pop bx
    pop ax
    ret

; nic_poll: 扫接收环，找 ARP reply
; 注意：切 DS=0x8000 访问环时，所有内核变量必须先读进寄存器
nic_poll:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push ds
    push es
    push cs
    pop es                  ; ES = 内核段（写 nic_arp / arp_mac 用）
%ifdef NETTEST
    mov al, 'S'
    out 0E9h, al
%endif
.np_again:
    mov dx, [nic_io]
    add dx, 3Ah             ; CBR = 0x3A（0x38 才是 CAPR）
    in ax, dx
    mov bx, ax              ; BX = CBR（低 16 位够用，环 8K）
%ifdef NETTEST
    push ax
    mov al, 'c'
    out 0E9h, al
    movzx eax, bx
    call nt_dw
    mov al, 'p'
    out 0E9h, al
    movzx eax, word [nic_capr]
    call nt_dw
    pop ax
%endif
    cmp bx, [nic_capr]
    je .np_end
    mov di, [nic_capr]      ; 先在内核段取偏移
    mov si, di
    push ds
    push si
    mov ax, 8000h
    mov ds, ax              ; DS:SI -> 接收环
    pop si
%ifdef NETTEST
    mov bx, 0
.np_dmp:
    mov al, [si+bx]
    call nt_hex
    inc bx
    cmp bx, 24
    jb .np_dmp
%endif
    mov cx, [si+2]          ; 帧长度（含 status/len）
%ifdef NETTEST
    mov al, 'q'
    out 0E9h, al
    movzx eax, cx
    call nt_dw
%endif
%ifdef NETTEST
    mov al, 'e'
    out 0E9h, al
    mov ax, [si+4+12]
    movzx eax, ax
    call nt_dw
%endif
    mov ax, [si+4+12]       ; ethertype
    cmp ax, 0608h           ; 内存 08 06 -> 小端读成 0x0608
    je .np_arp
    cmp ax, 0008h           ; 0x0800 IPv4
    jne .np_step
    cmp byte [si+4+14+9], 1 ; proto = ICMP
    jne .np_step
    cmp byte [si+4+14+20], 0 ; type 0 = echo reply
    jne .np_step
    mov byte [es:ping_ok], 1
    jmp .np_step
.np_arp:
    mov ax, [si+4+14+6]     ; ARP oper
    cmp ax, 0200h           ; 0x0002 = reply
    jne .np_step
    push si
    add si, 4+14+8          ; ARP sender MAC
    mov di, arp_mac
    mov cx, 6
    cld
    rep movsb
    pop si
    mov byte [es:nic_arp], 1 ; DS 还指着 0x8000，必须用 ES 段覆盖写内核变量
.np_step:
    mov ax, [si+2]
    add ax, 4
    add ax, 3
    and ax, 0FFFCh
    pop ds                  ; 回内核段
    mov di, [nic_capr]
    add di, ax
    mov [nic_capr], di
    jmp .np_again
.np_end:
    mov ax, [nic_capr]
    sub ax, 16
    mov dx, [nic_io]
    add dx, 38h
    out dx, ax              ; CAPR = capr - 16（16 位写）
    pop es
    pop ds
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

build_arp:                  ; 42 字节 ARP 请求 -> 8200:0，补到 60
    push ax
    push cx
    push si
    push di
    push es
    mov ax, 8200h
    mov es, ax
    xor di, di
    mov cx, 6
    mov al, 0FFh
    cld
    rep stosb               ; 目标 MAC 广播
    mov si, nic_mac
    mov cx, 6
    rep movsb               ; 源 MAC
    mov al, 08h
    stosb
    mov al, 06h
    stosb                   ; type 0x0806
    mov ax, 0100h
    stosw                   ; htype 1
    mov ax, 0008h
    stosw                   ; ptype 0x0800
    mov al, 6
    stosb
    mov al, 4
    stosb                   ; hlen, plen
    mov ax, 0100h
    stosw                   ; oper 1 request
    mov si, nic_mac
    mov cx, 6
    rep movsb               ; sha
    mov al, 10
    stosb
    xor al, al
    stosb
    mov al, 2
    stosb
    mov al, 15
    stosb                   ; spa 10.0.2.15
    xor ax, ax
    stosw
    stosw
    stosw                   ; tha 0
    mov al, 10
    stosb
    xor al, al
    stosb
    mov al, 2
    stosb
    stosb                   ; tpa 10.0.2.2
    mov cx, 18              ; 补到 60 字节
    xor al, al
    rep stosb
    pop es
    pop di
    pop si
    pop cx
    pop ax
    ret

arp_probe:                  ; 发 3 次 ARP，等到回复就停
    mov byte [nic_arp], 0
    mov bx, 3
.ap_again:
    call build_arp
    push bx
    push ds
    mov ax, 8200h
    mov ds, ax
    mov bl, [0]
    mov bh, [1]
    pop ds
    mov [diag_buf], bx
    pop bx
    push bx
    push ds
    mov ax, 8200h
    mov ds, ax
    mov bl, [12]
    mov bh, [13]
    pop ds
    mov [diag_buf+2], bx
    pop bx
    mov cx, 60
    call nic_send
    mov si, 40
.ap_wait:
    call nic_delay2         ; 先等，QEMU/slirp 需要主循环跑一下才把包送进环
    call nic_poll
    cmp byte [nic_arp], 1
    je .ap_ok
    dec si
    jnz .ap_wait
    dec bx
    jnz .ap_again
.ap_ok:
    ret

; cksum: ES:SI 起 CX 字节（偶数）-> AX 反码和
cksum:
    push bx
    push cx
    push si
    xor bx, bx
.cs_lp:
    mov ax, [es:si]
    add bx, ax
    adc bx, 0
    add si, 2
    sub cx, 2
    jnz .cs_lp
    mov ax, bx
    not ax
    pop si
    pop cx
    pop bx
    ret

build_ping:                 ; 组 ICMP echo -> 8200:0，返回 CX = 60
    push ax
    push cx
    push dx
    push si
    push di
    push es
    mov ax, 8200h
    mov es, ax
    xor di, di
    ; 以太头：目标 = ARP 学到的网关 MAC，没学到就广播
    mov al, [arp_mac]
    or al, [arp_mac+1]
    or al, [arp_mac+2]
    or al, [arp_mac+3]
    or al, [arp_mac+4]
    or al, [arp_mac+5]
    jnz .bp_ucast
    mov cx, 6
    mov al, 0FFh
    cld
    rep stosb
    jmp .bp_src
.bp_ucast:
    mov si, arp_mac
    mov cx, 6
    cld
    rep movsb
.bp_src:
    mov si, nic_mac
    mov cx, 6
    rep movsb
    mov al, 08h
    stosb
    xor al, al
    stosb                   ; type 0x0800
    ; IP 头 20 字节
    mov al, 45h
    stosb
    xor al, al
    stosb                   ; ver/ihl, tos
    mov ax, 0020h
    stosw                   ; 总长 32
    mov ax, 0001h
    stosw                   ; id
    xor ax, ax
    stosw                   ; flags/frag
    mov al, 40h
    stosb                   ; ttl 64
    mov al, 01h
    stosb                   ; proto ICMP
    xor ax, ax
    stosw                   ; cksum 占位
    mov ax, 000Ah
    stosw
    mov ax, 0F02h
    stosw                   ; src 10.0.2.15
    mov ax, 000Ah
    stosw
    mov ax, 0202h
    stosw                   ; dst 10.0.2.2
    ; ICMP 12 字节
    mov al, 08h
    stosb
    xor al, al
    stosb                   ; type 8 code 0
    xor ax, ax
    stosw                   ; cksum 占位
    mov ax, 4244h
    stosw                   ; id 'DB'
    mov ax, 0100h
    stosw                   ; seq 1
    mov al, 'D'
    stosb
    mov al, 'B'
    stosb
    mov al, 'O'
    stosb
    mov al, 'S'
    stosb
    ; IP 校验和
    mov si, 14
    mov cx, 20
    call cksum
    mov [es:24], ax
    ; ICMP 校验和
    mov si, 34
    mov cx, 12
    call cksum
    mov [es:36], ax
    ; 补到 60 字节
    mov cx, 14
    xor al, al
    rep stosb
    pop es
    pop di
    pop si
    pop dx
    pop cx
    pop ax
    mov cx, 60
    ret

ping_probe:                 ; 发一次 echo request，等 echo reply
    mov byte [ping_ok], 0
    cmp byte [nic_ok], 0
    je .pp_ret
    call build_ping
    call nic_send
    mov bx, 20
.pp_wait:
    call nic_delay2
    call nic_poll
    cmp byte [ping_ok], 1
    je .pp_ret
    dec bx
    jnz .pp_wait
.pp_ret:
    ret

enter_drv:
    mov word [wx], 30
    mov word [wy], 14
    mov word [ww], 270
    mov word [wh], 170
    mov byte [win_full], 0
    mov word [wtitle], 31
    mov byte [mode], 9
    call nic_probe         ; 内部已做 nic_init + arp_probe，别再重复初始化
    cmp byte [nic_ok], 0
    je .ed_ret
    call ping_probe        ; 第 10 行：ICMP echo 能不能回
.ed_ret:
    ret

draw_cpl_text:
    mov byte [cpl_i], 0
.c_row:
    mov al, [cpl_i]
    xor ah, ah
    mov dx, 20
    mul dx
    add ax, 72
    mov [cpl_y], ax
    mov al, [cpl_i]
    cmp al, [cpl_sel]
    jne .c_nohi
    mov ax, [cpl_y]
    sub ax, 3
    mov [ry], ax
    mov word [rx], 66
    mov word [rw], 194
    mov word [rh], 17
    mov byte [rc], 6
    call fill_rect
.c_nohi:
    mov ax, [cpl_y]
    mov [ty], ax
    mov word [tx], 70
    mov al, [cpl_i]
    cmp al, [cpl_sel]
    jne .c_dim
    mov byte [tcolor], 3
    jmp .c_lbl
.c_dim:
    mov byte [tcolor], 5
.c_lbl:
    mov al, [cpl_i]
    xor ah, ah
    mov si, cpl_lbl_tab
    add si, ax
    add si, ax
    mov si, [si]
    mov [text_ptr], si
    call draw_text
    mov word [tx], 150
    mov al, [cpl_i]
    cmp al, [cpl_sel]
    jne .c_vdim
    mov byte [tcolor], 3
    jmp .c_val
.c_vdim:
    mov byte [tcolor], 5
.c_val:
    mov al, [cpl_i]
    test al, al
    jnz .c_r1
    cmp byte [color_want], 0
    je .c_mono
    mov word [text_ptr], s_val_color
    jmp .c_draw
.c_mono:
    mov word [text_ptr], s_val_mono
    jmp .c_draw
.c_r1:
    cmp al, 1
    jne .c_r2
    cmp byte [lang], 0
    jne .c_zh
    mov word [text_ptr], s_val_en
    jmp .c_draw
.c_zh:
    mov word [text_ptr], s_val_zh
    jmp .c_draw
.c_r2:
    mov word [text_ptr], s_val_enter
.c_draw:
    call draw_text
    inc byte [cpl_i]
    cmp byte [cpl_i], 3
    jb .c_row
    ret

draw_drv_text:
    mov byte [cpl_i], 0
.d_row:
    mov al, [cpl_i]
    xor ah, ah
    mov dx, 13
    mul dx
    add ax, 50
    mov [ty], ax
    mov word [tx], 46
    mov byte [tcolor], 2
    mov al, [cpl_i]
    xor ah, ah
    mov si, drv_tab
    add si, ax
    add si, ax
    mov si, [si]
    mov [text_ptr], si
    call draw_text
    cmp byte [cpl_i], 6
    jne .d_try7
    mov word [tx], 150
    mov byte [tcolor], 9
    mov si, nic_str
    mov [text_ptr], si
    call draw_text
    jmp .d_next
.d_try7:
    cmp byte [cpl_i], 7
    jne .d_try8
    mov word [tx], 158
    mov byte [tcolor], 9
    mov si, mac_str
    mov [text_ptr], si
    call draw_text
    jmp .d_next
.d_try8:
    cmp byte [cpl_i], 8
    jne .d_try9
    mov word [tx], 158
    mov byte [tcolor], 10
    mov si, s_arp_na
    cmp byte [nic_ok], 0
    je .d_arp_go
    mov si, s_arp_no
    cmp byte [nic_arp], 0
    je .d_arp_go
    mov si, s_arp_ok
    mov byte [tcolor], 8
.d_arp_go:
    mov [text_ptr], si
    call draw_text
    jmp .d_next
.d_try9:
    cmp byte [cpl_i], 9
    jne .d_next
    mov word [tx], 158
    mov byte [tcolor], 10
    mov si, s_ping_na
    cmp byte [nic_ok], 0
    je .d_ping_go
    mov si, s_ping_no
    cmp byte [ping_ok], 0
    je .d_ping_go
    mov si, s_ping_ok
    mov byte [tcolor], 8
.d_ping_go:
    mov [text_ptr], si
    call draw_text
.d_next:
    inc byte [cpl_i]
    cmp byte [cpl_i], 10
    jb .d_row
    ret

cpl_action:                 ; AL = 行号
    cmp al, 0
    jne .q1
    xor byte [color_want], 1
    push cs
    pop es
    mov ax, 1012h
    mov bx, 0
    mov cx, 16
    mov dx, pal
    cmp byte [color_want], 0
    jne .qp
    mov dx, pal_mono
.qp:
    int 10h
    ret
.q1:
    cmp al, 1
    jne .q2
    xor byte [lang], 1
    call save_lang
    ret
.q2:
    jmp enter_drv

enter_lang:
    mov word [wx], 70
    mov word [wy], 58
    mov word [ww], 180
    mov word [wh], 84
    mov byte [win_full], 0
    mov word [wtitle], 22
    mov byte [mode], 5
    ret

draw_lang_text:
    mov word [tx], 78
    mov word [ty], 76
    mov byte [tcolor], 5
    mov bl, 23
    call set_text
    call draw_text
    mov word [ty], 96
    cmp byte [lang], 0
    jne .zl
    mov bl, 25
    mov word [tx], 132
    jmp .lname
.zl:
    mov bl, 26
    mov word [tx], 144
.lname:
    call set_text
    mov byte [tcolor], 2
    call draw_text
    mov word [tx], 78
    mov word [ty], 116
    mov byte [tcolor], 12
    mov bl, 24
    call set_text
    call draw_text
    ret

fm_reload_reset:
    mov byte [status_is_msg], 0
    mov byte [rm_active], 0
    call fm_reload
    mov word [ent_sel], 0
    mov word [ent_top], 0
    ret

; =====================================================================
;  FAT12 只读层：只用 int 13h 直接读扇区，不调用任何 DOS 服务
; =====================================================================
lba_dap:                    ; 扩展读/写用的 DAP
    db 16
    db 0
    dw 1
    dw secbuf
    dw 1000h
    dq 0

setup_dap:                  ; AX = LBA
    mov [lba_dap+8], ax
    mov word [lba_dap+10], 0
    ret

disk_read:                  ; AX = LBA -> secbuf
    push bx
    push cx
    push dx
    push si
    mov [lba_tmp], ax
    cmp byte [ext13], 0
    je .chs
    call setup_dap
    mov si, lba_dap
    mov dl, [bootdrv]
    mov ah, 42h
    int 13h
    jnc .done
    mov [errc], ah
    xor ah, ah
    mov dl, [bootdrv]
    int 13h
.chs:
    mov si, 4
.try:
    mov ax, [lba_tmp]
    xor dx, dx
    div word [bpb_spt]      ; AX = 磁道号, DX = 道内扇区(0..17)
    mov cl, dl
    inc cl                  ; CL = 扇区号 1..18
    xor dx, dx
    mov dl, [bpb_heads]
    div dl                  ; AL = 柱面, AH = 磁头
    mov ch, al
    mov dh, ah
    mov dl, [bootdrv]
    mov bx, secbuf
    mov ax, 0201h
    int 13h
    jnc .done
    xor ah, ah
    mov dl, [bootdrv]
    int 13h                 ; 复位再试
    dec si
    jnz .try
.done:
    pop si
    pop dx
    pop cx
    pop bx
    ret

disk_write:                 ; AX = LBA，把 secbuf 写回盘
    push bx
    push cx
    push dx
    push si
    mov [lba_tmp], ax
    cmp byte [ext13], 0
    je .chs
    call setup_dap
    mov si, lba_dap
    mov dl, [bootdrv]
    mov ax, 4300h
    int 13h
    jnc .done
    xor ah, ah
    mov dl, [bootdrv]
    int 13h
.chs:
    mov si, 4
.try:
    mov ax, [lba_tmp]
    xor dx, dx
    div word [bpb_spt]
    mov cl, dl
    inc cl
    xor dx, dx
    mov dl, [bpb_heads]
    div dl
    mov ch, al
    mov dh, ah
    mov dl, [bootdrv]
    mov bx, secbuf
    mov ax, 0301h
    int 13h
    jnc .done
    xor ah, ah
    mov dl, [bootdrv]
    int 13h
    dec si
    jnz .try
    mov byte [save_ok], 0       ; 写失败（典型：只读介质）
.done:
    pop si
    pop dx
    pop cx
    pop bx
    ret

fat_set:                    ; AX = 簇号, DX = 新值（两份 FAT 都写）
    push bx
    push cx
    push dx
    push si
    mov [fat_cl], ax
    mov [fat_val], dx
    mov bx, ax
    shr ax, 1
    add ax, bx
    xor dx, dx
    mov cx, 512
    div cx
    mov [fat_off], dx
    mov [fat_sec], ax
    xor si, si
.f:
    mov ax, si
    mul word [bpb_fatsz]
    add ax, [fat_sec]
    add ax, [bpb_res]
    mov [fat_lba], ax
    call disk_read
    mov bx, [fat_off]
    mov ax, [fat_val]
    test word [fat_cl], 1
    jnz .odd
    mov dx, [secbuf+bx]
    and dx, 0F000h
    or ax, dx
    mov [secbuf+bx], ax
    jmp .wr
.odd:
    push cx
    mov cl, 4
    shl ax, cl
    pop cx
    mov dx, [secbuf+bx]
    and dx, 000Fh
    or ax, dx
    mov [secbuf+bx], ax
.wr:
    mov ax, [fat_lba]
    call disk_write
    inc si
    mov al, [bpb_fats]
    xor ah, ah
    cmp si, ax
    jb .f
    pop si
    pop dx
    pop cx
    pop bx
    ret

fat_free_chain:             ; AX = 首簇，整条链清零
    mov word [tmp_n], 0
.l:
    cmp ax, 2
    jb .d
    cmp ax, 0FF8h
    jae .d
    mov [tmp_cl], ax
    call fat_next
    mov [fc_next], ax
    mov ax, [tmp_cl]
    xor dx, dx
    call fat_set
    mov ax, [fc_next]
    inc word [tmp_n]
    cmp word [tmp_n], 2000
    jae .d
    jmp .l
.d:
    ret

fat_init:                   ; 读引导扇区里的 BPB
    xor ax, ax
    call disk_read
    mov ax, [secbuf+24]
    mov [bpb_spt], ax
    mov al, [secbuf+26]
    mov [bpb_heads], al
    mov ax, [secbuf+14]
    mov [bpb_res], ax
    mov al, [secbuf+16]
    mov [bpb_fats], al
    mov ax, [secbuf+17]
    mov [bpb_rootent], ax
    mov ax, [secbuf+22]
    mov [bpb_fatsz], ax
    mov al, [secbuf+13]
    mov [bpb_spc], al
    mov al, [bpb_fats]
    xor ah, ah
    mul word [bpb_fatsz]
    add ax, [bpb_res]
    mov [bpb_rootlba], ax
    mov bx, [bpb_rootent]
    shr bx, 1
    shr bx, 1
    shr bx, 1
    shr bx, 1
    add ax, bx
    mov [bpb_datalba], ax
    ret

fat_next:                   ; AX = 簇号 -> AX = 下一簇
    push bx
    push cx
    push dx
    push si
    mov [fat_cl], ax        ; 奇偶看簇号，不看偏移
    mov bx, ax
    shr ax, 1
    add ax, bx              ; 偏移 = 簇 + 簇/2
    xor dx, dx
    mov cx, 512
    div cx
    mov [fat_off], dx
    add ax, [bpb_res]       ; FAT1 所在 LBA
    call disk_read
    mov bx, [fat_off]
    mov ax, [secbuf+bx]
    test byte [fat_cl], 1
    jz .even
    shr ax, 1
    shr ax, 1
    shr ax, 1
    shr ax, 1
    and ax, 0FFFh
    jmp .done
.even:
    and ax, 0FFFh
.done:
    pop si
    pop dx
    pop cx
    pop bx
    ret

scan_dir_sector:            ; 解析 secbuf 里的 16 个目录项 -> ents
    push cs
    pop es
    mov si, secbuf
    mov cx, 16
.nextent:
    mov [entp], si
    mov al, [si]
    test al, al
    jz .enddir
    cmp al, 0E5h
    je .skip
    mov al, [si+11]
    cmp al, 0Fh
    je .skip                ; 长文件名条目
    test al, 8
    jnz .skip               ; 卷标
    cmp byte [si], '.'
    je .skip                ; . 和 ..
    mov ax, [ent_count]
    cmp ax, 128
    jae .skip
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    mov di, bx
    mov ax, 8
.n8:
    mov dl, [si]            ; 注意：不能用 [bp]，那是 SS 段
    inc si
    cmp dl, ' '
    je .ext
    mov [di], dl
    inc di
    dec ax
    jnz .n8
.ext:
    mov si, [entp]
    mov dl, [si+8]
    cmp dl, ' '
    je .nodot
    mov byte [di], '.'
    inc di
    add si, 8
    mov ax, 3
.n3:
    mov dl, [si]
    inc si
    cmp dl, ' '
    je .nodot
    mov [di], dl
    inc di
    dec ax
    jnz .n3
.nodot:
    mov byte [di], 0
    mov si, [entp]
    mov al, [si+11]
    mov [bx+13], al
    mov ax, [si+26]
    mov [bx+14], ax
    mov di, [ent_count]     ; 记下条目所在扇区与扇区内偏移，写回时要用
    add di, di
    mov ax, [lba_tmp]
    mov [ent_lba+di], ax
    mov ax, [entp]
    sub ax, secbuf
    mov [ent_ofs+di], ax
    inc word [ent_count]
.skip:
    mov si, [entp]
    add si, 32
    dec cx
    jnz .nextent
    ret
.enddir:
    mov byte [dir_end], 1
    ret

fat_load_dir:               ; 载入 cur_cluster（0 = 根目录）
    mov word [ent_count], 0
    mov byte [dir_end], 0
    cmp word [cur_cluster], 0
    jne .sub
    mov ax, [bpb_rootlba]
    mov cx, [bpb_rootent]
    shr cx, 1
    shr cx, 1
    shr cx, 1
    shr cx, 1               ; 根目录占几个扇区
    mov [tmp_c], cx
.rloop:
    call disk_read
    call scan_dir_sector
    cmp byte [dir_end], 0
    jne .done
    inc word [lba_tmp]
    mov ax, [lba_tmp]
    dec word [tmp_c]
    jnz .rloop
    jmp .done
.sub:
    mov ax, [cur_cluster]
    mov word [tmp_n], 0
.sloop:
    mov [tmp_cl], ax
    sub ax, 2
    xor dx, dx
    mov dl, [bpb_spc]
    mul dx
    add ax, [bpb_datalba]
    call disk_read
    call scan_dir_sector
    cmp byte [dir_end], 0
    jne .done
    mov ax, [tmp_cl]
    call fat_next
    cmp ax, 2
    jb .done
    cmp ax, 0FF8h
    jae .done
    inc word [tmp_n]
    cmp word [tmp_n], 2000
    jae .done
    jmp .sloop
.done:
    ret

fstr_eq:                    ; SI,DI 比较，相等 ZF=1
    push ax
    push si
    push di
.l:
    mov al, [si]
    mov ah, [di]
    cmp al, ah
    jne .ne
    test al, al
    jz .eq
    inc si
    inc di
    jmp .l
.eq:
    pop di
    pop si
    pop ax
    xor ax, ax
    cmp ax, 0
    ret
.ne:
    pop di
    pop si
    pop ax
    mov ax, 1
    cmp ax, 0
    ret

find_seg:                   ; segbuf 在 ents 里找目录 -> AX = 首簇
    xor bx, bx
.loop:
    cmp bx, [ent_count]
    jae .notfound
    push si
    mov si, bx
    shl si, 1
    shl si, 1
    shl si, 1
    shl si, 1
    add si, ents
    mov di, segbuf
    call fstr_eq
    pop si
    je .found
    inc bx
    jmp .loop
.found:
    mov ax, bx
    shl ax, 1
    shl ax, 1
    shl ax, 1
    shl ax, 1
    add ax, ents
    mov bx, ax
    mov ax, [bx+14]
    clc
    ret
.notfound:
    stc
    ret

load_lang:                  ; 开机从 LANG.CFG 读语言
    push cs
    pop es
    call fat_init
    mov ax, [bpb_rootlba]
    mov cx, [bpb_rootent]
    shr cx, 1
    shr cx, 1
    shr cx, 1
    shr cx, 1
    mov [tmp_c], cx
.lp:
    call disk_read
    mov si, secbuf
    mov bx, 16
.en:
    mov al, [si]
    test al, al
    jz .out
    mov di, s_langcfg
    push si
    mov cx, 11
    cld
    repe cmpsb
    pop si
    je .found
    add si, 32
    dec bx
    jnz .en
    inc word [lba_tmp]
    mov ax, [lba_tmp]
    dec word [tmp_c]
    jnz .lp
.out:
    ret
.found:
    mov ax, [si+26]
    mov [cfg_size], ax
    cmp ax, 2
    jb .out
    sub ax, 2
    add ax, [bpb_datalba]
    call disk_read
    cmp byte [secbuf], '1'
    jne .lz
    mov byte [lang], 1
.lz:
    cmp word [cfg_size], 4
    jb .out
    mov al, [secbuf+1]
    cmp al, '1'
    jne .l2
    mov byte [act_type], 1
    mov byte [act_state], 1
    ret
.l2:
    cmp al, '2'
    jne .out
    mov ax, [secbuf+2]
    mov [act_day], ax
    call now_days
    mov bx, [act_day]
    sub ax, bx
    jc .out
    cmp ax, 180
    jae .out
    mov byte [act_type], 2
    mov byte [act_state], 1
    ret

save_lang:                  ; 把当前语言写进 LANG.CFG
    mov byte [save_ok], 1
    push cs
    pop es
    call fat_init
    mov ax, [bpb_rootlba]
    mov cx, [bpb_rootent]
    shr cx, 1
    shr cx, 1
    shr cx, 1
    shr cx, 1
    mov [tmp_c], cx
.lp:
    call disk_read
    mov si, secbuf
    mov bx, 16
.en:
    mov al, [si]
    test al, al
    jz .out
    mov di, s_langcfg
    push si
    mov cx, 11
    cld
    repe cmpsb
    pop si
    je .found
    add si, 32
    dec bx
    jnz .en
    inc word [lba_tmp]
    mov ax, [lba_tmp]
    dec word [tmp_c]
    jnz .lp
.out:
    ret
.found:
    mov ax, [si+26]
    cmp ax, 4
    jb .out
    push ax
    sub ax, 2
    add ax, [bpb_datalba]
    call disk_read
    pop ax
    mov al, '0'
    cmp byte [lang], 0
    je .l1
    mov al, '1'
.l1:
    mov [secbuf], al
    mov al, '0'
    cmp byte [act_type], 1
    jne .l2
    mov al, '1'
.l2:
    cmp byte [act_type], 2
    jne .l3
    mov al, '2'
.l3:
    mov [secbuf+1], al
    mov ax, [act_day]
    mov [secbuf+2], ax
.wr:
    mov ax, [lba_tmp]
    call disk_write
    ret

fm_reload:                  ; 按 curpath 重新灌目录列表
    push cs
    pop es
    call fat_init
    mov word [cur_cluster], 0
    mov byte [dir_end], 0
    call fat_load_dir
    mov si, curpath
.sk:
    mov al, [si]
    test al, al
    jz .sort
    inc si
    cmp al, ':'
    jne .sk
.seg:
    mov al, [si]
    test al, al
    jz .sort
    cmp al, '\'
    jne .notbs
    inc si
    jmp .seg
.notbs:
    mov di, segbuf
.cp:
    lodsb
    test al, al
    jz .cpd
    cmp al, '\'
    je .cpd
    mov [di], al
    inc di
    jmp .cp
.cpd:
    mov byte [di], 0
    call find_seg
    jc .sort
    mov [cur_cluster], ax
    mov byte [dir_end], 0
    call fat_load_dir
    jmp .seg
.sort:
    call fm_sort
    ret

fm_sort:                    ; 目录在前，其余按名字冒泡排序
    mov ax, [ent_count]
    cmp ax, 2
    jb .dn
    dec ax
    mov [srt_n], ax
.outer:
    cmp word [srt_n], 0
    je .dn
    mov word [srt_i], 0
.inner:
    mov ax, [srt_i]
    cmp ax, [srt_n]
    jae .outerdone
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    mov si, bx
    add si, 16
    mov di, bx
    call cmp_ent            ; AL=1 -> 后一个更小，交换
    test al, al
    jz .noswap
    mov si, bx
    mov di, tswap
    mov cx, 8
    cld
    rep movsw
    mov si, bx
    add si, 16
    mov di, bx
    mov cx, 8
    cld
    rep movsw
    mov si, tswap
    mov di, bx
    add di, 16
    mov cx, 8
    cld
    rep movsw
    mov ax, [srt_i]         ; 位置表跟着一起换
    add ax, ax
    mov bx, ax
    mov ax, [ent_lba+bx]
    xchg ax, [ent_lba+bx+2]
    mov [ent_lba+bx], ax
    mov ax, [ent_ofs+bx]
    xchg ax, [ent_ofs+bx+2]
    mov [ent_ofs+bx], ax
.noswap:
    inc word [srt_i]
    jmp .inner
.outerdone:
    dec word [srt_n]
    jmp .outer
.dn:
    ret

cmp_ent:
    push bx
    mov al, [si+13]
    test al, 10h
    jz .f1
    xor al, al
    jmp .c1
.f1:
    mov al, 1
.c1:
    mov bl, [di+13]
    test bl, 10h
    jz .f2
    xor bl, bl
    jmp .c2
.f2:
    mov bl, 1
.c2:
    cmp al, bl
    jb .less
    ja .greater
    push si
    push di
    mov cx, 13
.nloop:
    mov al, [si]
    mov bl, [di]
    cmp al, bl
    jb .less_p
    ja .greater_p
    inc si
    inc di
    dec cx
    jnz .nloop
    pop di
    pop si
.greater:
    pop bx
    xor al, al
    ret
.less_p:
    pop di
    pop si
.less:
    pop bx
    mov al, 1
    ret
.greater_p:
    pop di
    pop si
    jmp .greater

draw_files:
    mov word [wx], 20
    mov word [wy], 26
    mov word [ww], 280
    mov word [wh], 152
    mov word [wtitle], 16
    call draw_window

    mov word [tx], 26
    mov word [ty], 42
    mov byte [tcolor], 2
    mov word [text_ptr], s_fm_toolbar
    call draw_text

    mov word [rx], 24
    mov word [ry], 55
    mov word [rw], 272
    mov word [rh], 1
    mov byte [rc], 5
    call fill_rect

    mov word [tx], 26
    mov word [ty], 59
    mov byte [tcolor], 2
    mov word [text_ptr], curpath
    call draw_text

    mov ax, [ent_count]
    mov di, cntbuf
    call utoa
    mov bl, 17
    call set_text
    mov si, [text_ptr]
    call strcat_di
    mov ax, di              ; 计数右对齐：两种语言都是 ASCII，按 8px/字符算
    sub ax, cntbuf
    shl ax, 1
    shl ax, 1
    shl ax, 1
    mov dx, 292
    sub dx, ax
    mov [tx], dx
    mov word [ty], 59
    mov byte [tcolor], 5
    mov word [text_ptr], cntbuf
    call draw_text

    mov word [row_i], 0
.rows:
    mov ax, [row_i]
    cmp ax, 10
    jae .rows_done
    add ax, [ent_top]
    cmp ax, [ent_count]
    jae .rows_done
    mov [row_g], ax
    mov ax, [row_i]
    mov dx, 11
    mul dx
    add ax, 70
    mov [row_y], ax

    mov ax, [row_g]
    cmp ax, [ent_sel]
    jne .nohi
    mov word [rx], 24
    mov ax, [row_y]
    dec ax
    mov [ry], ax
    mov word [rw], 272
    mov word [rh], 10
    mov byte [rc], 6
    call fill_rect
    mov byte [row_tc], 3
    jmp .drav
.nohi:
    mov byte [row_tc], 5
.drav:
    mov ax, [row_g]
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    mov [row_ptr], bx

    mov al, 3
    test byte [bx+13], 10h
    jz .ic_col
    mov al, 7
.ic_col:
    mov [rc], al
    mov word [rx], 28
    mov ax, [row_y]
    mov [ry], ax
    mov word [rw], 6
    mov word [rh], 6
    call fill_rect

    push cs
    pop es
    mov si, [row_ptr]
    mov di, dispbuf
.cpnm:
    lodsb
    test al, al
    jz .cpd
    stosb
    jmp .cpnm
.cpd:
    mov bx, [row_ptr]
    test byte [bx+13], 10h
    jz .nobs
    mov al, '\'
    stosb
.nobs:
    xor al, al
    stosb

    mov word [tx], 38
    mov ax, [row_y]
    mov [ty], ax
    mov al, [row_tc]
    mov [tcolor], al
    mov word [text_ptr], dispbuf
    call draw_text

    inc word [row_i]
    jmp .rows
.rows_done:
    cmp byte [rm_active], 0
    jne .st_rename
    cmp byte [status_is_msg], 0
    jne .st_msg
    mov word [tx], 26
    mov word [ty], 164
    mov byte [tcolor], 5
    mov bl, 21
    call set_text
    call draw_text
    ret
.st_msg:
    mov word [tx], 26
    mov word [ty], 164
    mov byte [tcolor], 2
    mov word [text_ptr], status_msg
    call draw_text
    ret
.st_rename:
    mov word [rx], 24
    mov word [ry], 163
    mov word [rw], 272
    mov word [rh], 11
    mov byte [rc], 11
    call fill_rect
    push cs
    pop es
    mov si, s_newprompt
    mov di, rm_line
.cp1:
    lodsb
    stosb
    test al, al
    jnz .cp1
    dec di
    mov si, rm_buf
.cp2:
    lodsb
    test al, al
    jz .cp2d
    stosb
    jmp .cp2
.cp2d:
    mov al, '_'
    stosb
    xor al, al
    stosb
    mov word [tx], 26
    mov word [ty], 164
    mov byte [tcolor], 0
    mov word [text_ptr], rm_line
    call draw_text
    ret

utoa:
    mov bx, 10
    xor cx, cx
.divloop:
    xor dx, dx
    div bx
    push dx
    inc cx
    test ax, ax
    jnz .divloop
.popp:
    pop dx
    add dl, '0'
    mov [di], dl
    inc di
    loop .popp
    mov byte [di], 0
    ret

strcat_di:
    push cs
    pop es
    lodsb
    stosb
    test al, al
    jnz strcat_di
    dec di
    ret

append_path:
    push cs
    pop es
    push si
    mov si, curpath
.cp:
    lodsb
    test al, al
    jz .d
    stosb
    jmp .cp
.d:
    pop si
.cp2:
    lodsb
    stosb
    test al, al
    jnz .cp2
    ret

copy_str:
    push cs
    pop es
    lodsb
    stosb
    test al, al
    jnz copy_str
    ret

fm_open:
    push cs
    pop es
    mov ax, [ent_count]
    test ax, ax
    jz .ret
    mov ax, [ent_sel]
    cmp ax, [ent_count]
    jae .ret
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    test byte [bx+13], 10h
    jz .is_file
    mov si, curpath
    mov di, pathbuf
.cp:
    lodsb
    test al, al
    jz .cpd
    stosb
    jmp .cp
.cpd:
    mov si, bx
    mov cx, 13
.nm:
    lodsb
    test al, al
    jz .nmd
    stosb
    loop .nm
.nmd:
    mov al, '\'
    stosb
    xor al, al
    stosb
    mov si, pathbuf
    mov di, curpath
.cp2:
    lodsb
    stosb
    test al, al
    jnz .cp2
    call fm_reload_reset
    ret
.is_file:
    call fm_view
.ret:
    ret

fm_up:
    mov di, curpath
    xor bx, bx
.len:
    cmp byte [di+bx], 0
    je .gl
    inc bx
    jmp .len
.gl:
    cmp bx, 3
    jbe .ret
    dec bx
    mov byte [di+bx], 0
.scan:
    dec bx
    cmp byte [di+bx], '\'
    je .found
    jmp .scan
.found:
    mov byte [di+bx+1], 0
    call fm_reload_reset
.ret:
    ret

fm_rename_start:
    push cs
    pop es
    mov ax, [ent_count]
    test ax, ax
    jz .ret
    mov ax, [ent_sel]
    cmp ax, [ent_count]
    jae .ret
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    mov si, bx
    mov di, rm_old
    mov cx, 13
    cld
    rep movsb
    mov byte [rm_buf], 0
    mov byte [rm_len], 0
    mov byte [rm_active], 1
    mov byte [status_is_msg], 0
.ret:
    ret

fm_rename_cancel:
    mov byte [rm_active], 0
    mov byte [status_is_msg], 0
    ret

fm_rename_commit:
    push cs
    pop es
    mov byte [rm_active], 0
    cmp byte [rm_len], 0
    jne .go
    ret
.go:
    mov bx, [ent_sel]
    cmp bx, [ent_count]
    jae .out
    add bx, bx
    mov ax, [ent_lba+bx]
    call disk_read
    push bx
    mov si, [ent_ofs+bx]
    add si, secbuf
    mov di, s_langcfg
    mov cx, 11
    cld
    repe cmpsb
    pop bx
    je .out                 ; 语言配置受保护
    mov di, [ent_ofs+bx]
    add di, secbuf
    mov al, [di+8]          ; 先记住原扩展名，用户只打主名时保留
    mov [tmp_ext], al
    mov al, [di+9]
    mov [tmp_ext+1], al
    mov al, [di+10]
    mov [tmp_ext+2], al
    mov byte [rm_hasext], 0
    push di
    mov cx, 11              ; 先把 11 字节名字区填空格
.fill:
    mov byte [di], ' '
    inc di
    loop .fill
    pop di
    mov si, rm_buf
    mov cx, 8               ; 主名最多 8 个字符
.n8:
    mov al, [si]
    test al, al
    jz .done
    cmp al, '.'
    jne .cont
    inc si                  ; 跳过点号本身
    jmp .ext
.cont:
    inc si
    cmp al, 'a'
    jb .put
    cmp al, 'z'
    ja .put
    sub al, 32
.put:
    mov [di], al
    inc di
    dec cx
    jnz .n8
.skp:
    mov al, [si]            ; 主名满了，找扩展名
    test al, al
    jz .done
    inc si
    cmp al, '.'
    jne .skp
.ext:
    mov byte [rm_hasext], 1
    mov di, [ent_ofs+bx]
    add di, secbuf
    add di, 8
    mov cx, 3
.n3:
    mov al, [si]
    test al, al
    jz .done
    inc si
    cmp al, 'a'
    jb .put3
    cmp al, 'z'
    ja .put3
    sub al, 32
.put3:
    mov [di], al
    inc di
    dec cx
    jnz .n3
.done:
    mov bx, [ent_sel]
    add bx, bx
    cmp byte [rm_hasext], 0
    jne .nofix
    mov di, [ent_ofs+bx]
    add di, secbuf
    mov al, [tmp_ext]
    mov [di+8], al
    mov al, [tmp_ext+1]
    mov [di+9], al
    mov al, [tmp_ext+2]
    mov [di+10], al
.nofix:
    mov ax, [ent_lba+bx]
    call disk_write
    call fm_reload_reset
.out:
    ret

fm_delete:                  ; 删除当前选中的文件
    push cs
    pop es
    mov bx, [ent_sel]
    cmp bx, [ent_count]
    jae .out
    add bx, bx
    mov ax, [ent_lba+bx]
    call disk_read
    mov di, [ent_ofs+bx]
    test byte [secbuf+di+11], 10h
    jnz .out                ; 目录先不删
    push si
    push di
    mov si, di
    add si, secbuf
    mov di, s_langcfg
    mov cx, 11
    cld
    repe cmpsb
    pop di
    pop si
    jne .fm_dodel
    mov si, s_protected
    mov di, status_msg
    call copy_str
    mov byte [status_is_msg], 1
    ret
.fm_dodel:
    ; 先整项拷进回收站（保留簇链，才能恢复）
    cmp byte [rec_n], 8
    jae .fm_norec
    mov bx, [ent_sel]
    add bx, bx
    mov ax, [ent_lba+bx]
    call disk_read
    push cs
    pop es
    mov si, [ent_ofs+bx]
    add si, secbuf
    mov al, [rec_n]
    xor ah, ah
    shl ax, 5
    add ax, rec_tab
    mov di, ax
    push si
    push di
    mov cx, 32
    cld
    rep movsb
    pop di
    pop si
    inc byte [rec_n]
.fm_norec:
    mov bx, [ent_sel]
    add bx, bx
    mov ax, [ent_lba+bx]
    call disk_read
    mov di, [ent_ofs+bx]
    mov byte [secbuf+di], 0E5h
    mov ax, [ent_lba+bx]
    call disk_write
    call fm_reload_reset
.out:
    ret

fm_view:
    push cs
    pop es
    mov ax, [ent_sel]
    mov bx, ax
    shl bx, 1
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, ents
    mov si, bx
    mov di, view_name
    mov cx, 13
    cld
    rep movsb
    mov ax, [bx+14]         ; 首簇
    mov word [view_n], 0
    mov [tmp_cl], ax
.fl:
    mov ax, [tmp_cl]
    cmp ax, 2
    jb .fdone
    cmp ax, 0FF8h
    jae .fdone
    mov bx, [view_n]
    cmp bx, 3584
    jae .fdone
    sub ax, 2
    xor dx, dx
    mov dl, [bpb_spc]
    mul dx
    add ax, [bpb_datalba]
    call disk_read
    push cs
    pop es
    push cs
    pop ds
    mov si, secbuf
    mov di, viewbuf
    add di, [view_n]
    mov cx, 512
    cld
    rep movsb
    add word [view_n], 512
    mov ax, [tmp_cl]
    call fat_next
    mov [tmp_cl], ax
    jmp .fl
.fdone:
    mov bx, [view_n]        ; 去掉扇区尾部补的 0
.tz:
    cmp bx, 0
    je .tzd
    cmp byte [viewbuf+bx-1], 0
    jne .tzd
    dec bx
    jmp .tz
.tzd:
    mov [view_n], bx
    mov si, s_view_prefix
    mov di, viewtitle
    call copy_str
    dec di
    mov si, view_name
    call copy_str
    mov word [wx], 20
    mov word [wy], 26
    mov word [ww], 280
    mov word [wh], 152
    mov byte [mode], 4
    ret

draw_view:
    mov word [wx], 20
    mov word [wy], 26
    mov word [ww], 280
    mov word [wh], 152
    mov word [wtitle], 27
    call draw_window
    mov word [vw_pos], 0
    mov word [vw_line], 0
    mov word [vw_col], 0
.vloop:
    mov ax, [vw_line]
    cmp ax, 12
    jae .endtext
    mov ax, [vw_pos]
    cmp ax, [view_n]
    jae .endtext
    mov bx, ax
    mov al, [viewbuf + bx]
    inc word [vw_pos]
    cmp al, 13
    je .vloop
    cmp al, 10
    je .nl
    cmp al, 9
    jne .notab
    mov al, ' '
.notab:
    cmp al, 32
    jae .chkok
    mov al, '.'
    jmp .draw
.chkok:
    cmp al, 126
    jbe .draw
    mov al, '.'
.draw:
    mov [charbuf], al
    mov byte [charbuf+1], 0
    mov ax, [vw_col]
    mov dx, ax
    shl dx, 1
    shl dx, 1
    shl dx, 1
    add dx, 26
    mov [tx], dx
    mov ax, [vw_line]
    mov dx, 9
    mul dx
    add ax, 46
    mov [ty], ax
    mov byte [tcolor], 5
    mov word [text_ptr], charbuf
    call draw_text
    inc word [vw_col]
    cmp word [vw_col], 33
    jb .vloop
.nl:
    cmp word [vw_col], 0
    je .vloop
    mov word [vw_col], 0
    inc word [vw_line]
    jmp .vloop
.endtext:
    mov word [tx], 26
    mov word [ty], 164
    mov byte [tcolor], 12
    mov word [text_ptr], s_view_hint
    call draw_text
    ret

; =====================================================================
;  keyboard handling
; =====================================================================

; =====================================================================
;  DBOS Office 1.0  —  Word (mode 11) / PowerPoint (mode 12)
;  Word: 纯文本编辑，F2 存回 WORD.TXT（写 FAT12 簇链 + 目录项长度）
;  PPT : 读 SLIDE.DPS，按 0x0C 分页，左右翻页
; =====================================================================


; ---- load_83: SI = 11 字节 8.3 名 -> viewbuf/view_n, 成功 CF=0 ----
load_83:
    push es
    push cs
    pop es
    mov byte [dbg], 'A'
    push si
    call fat_init
    mov ax, [bpb_rootlba]
    mov [lba_tmp], ax
    mov ax, [bpb_rootent]
    shr ax, 4
    mov [tmp_c], ax
.lp:
    mov ax, [lba_tmp]
    call disk_read
    push cs
    pop es
    mov byte [dbg], 'R'
    mov di, secbuf
    mov bx, 16
.en:
    cmp byte [di], 0
    je .fail
    push si
    push di
    mov cx, 11
    cld
    repe cmpsb
    pop di
    pop si
    je .got
    add di, 32
    dec bx
    jnz .en
    inc word [lba_tmp]
    dec word [tmp_c]
    jnz .lp
.fail:
    mov byte [dbg], 'X'
    pop si
    pop es
    stc
    ret
.got:
    mov ax, [di+26]
    mov [tmp_cl], ax
    nop
    mov word [view_n], 0
.rd:
    mov ax, [tmp_cl]
    cmp ax, 2
    jb .rdd
    cmp ax, 0FF8h
    jae .rdd
    mov bx, [view_n]
    cmp bx, 3584
    jae .rdd
    sub ax, 2
    xor dx, dx
    mov dl, [bpb_spc]
    mul dx
    add ax, [bpb_datalba]
    call disk_read
    push cs
    pop ds
    push cs
    pop es
    mov si, secbuf
    mov di, viewbuf
    add di, [view_n]
    mov cx, 512
    cld
    rep movsb
    add word [view_n], 512
    mov ax, [tmp_cl]
    call fat_next
    mov [tmp_cl], ax
    jmp .rd
.rdd:
    mov bx, [view_n]
.tz:
    test bx, bx
    je .tzd
    cmp byte [viewbuf+bx-1], 0
    jne .tzd
    dec bx
    jmp .tz
.tzd:
    mov [view_n], bx
    pop si
    pop es
    clc
    ret

; ---- save_83: SI = 11 字节名；viewbuf/view_n 写回盘 ----
save_83:
    push es
    push cs
    pop es
    push si
    call fat_init
    mov ax, [bpb_rootlba]
    mov [lba_tmp], ax
    mov ax, [bpb_rootent]
    shr ax, 4
    mov [tmp_c], ax
.lp:
    mov ax, [lba_tmp]
    call disk_read
    push cs
    pop es
    mov di, secbuf
    mov bx, 16
.en:
    cmp byte [di], 0
    je .fail
    push si
    push di
    mov cx, 11
    cld
    repe cmpsb
    pop di
    pop si
    je .got
    add di, 32
    dec bx
    jnz .en
    inc word [lba_tmp]
    dec word [tmp_c]
    jnz .lp
.fail:
    pop si
    pop es
    stc
    ret
.got:
    mov ax, [lba_tmp]
    mov [dir_lba], ax
    mov ax, di
    sub ax, secbuf
    mov [dir_off], ax
    mov ax, [di+26]
    mov [tmp_cl], ax
    mov word [wr_pos], 0
.wl:
    mov ax, [tmp_cl]
    cmp ax, 2
    jb .wdone
    cmp ax, 0FF8h
    jae .wdone
    push cs
    pop es
    push cs
    pop ds
    mov bx, [wr_pos]
    mov si, viewbuf
    add si, bx
    mov di, secbuf
    mov cx, 512
.cp:
    mov ax, bx
    cmp ax, [view_n]
    jb .cpy
    xor al, al
    mov [di], al
    inc di
    inc bx
    dec cx
    jnz .cp
    jmp .cpe
.cpy:
    mov al, [si]
    mov [di], al
    inc si
    inc di
    inc bx
    dec cx
    jnz .cp
.cpe:
    mov [wr_pos], bx
    mov ax, [tmp_cl]
    sub ax, 2
    xor dx, dx
    mov dl, [bpb_spc]
    mul dx
    add ax, [bpb_datalba]
    call disk_write
    mov ax, [tmp_cl]
    call fat_next
    mov [tmp_cl], ax
    jmp .wl
.wdone:
    mov ax, [dir_lba]
    call disk_read
    mov di, [dir_off]
    mov ax, [view_n]
    mov [secbuf+di+28], ax
    mov word [secbuf+di+30], 0
    mov ax, [dir_lba]
    call disk_write
    pop si
    pop es
    clc
    ret

; ---------------------------------------------------------------------
;  Word
; ---------------------------------------------------------------------
enter_word:
    cmp byte [act_state], 0
    je .ew_ret
    mov si, s_word83
    call load_83
    ; 没有 WORD.TXT 就当空文档
    jc .ew_zero
    jmp .ew_open
.ew_zero:
    mov word [view_n], 0
.ew_open:
    mov word [wd_cur], 0
    mov word [wd_top], 0
    mov word [wd_msg], 0
    mov word [wx], 10
    mov word [wy], 22
    mov word [ww], 300
    mov word [wh], 160
    mov byte [mode], 11
    ret
.ew_ret:
    ret

draw_word:
    mov word [wx], 10
    mov word [wy], 22
    mov word [ww], 300
    mov word [wh], 160
    mov word [wtitle], 36
    call draw_window

    mov word [rx], 14
    mov word [ry], 34
    mov word [rw], 292
    mov word [rh], 124
    mov byte [rc], 15
    call fill_rect

    call word_render

    mov word [tx], 14
    mov word [ty], 164
    cmp word [wd_msg], 0
    je .dw_h
    mov byte [tcolor], 10
    mov si, [wd_msg]
    mov [text_ptr], si
    call draw_text
    jmp .dw_e
.dw_h:
    mov byte [tcolor], 0
    mov word [text_ptr], s_word_hint
    call draw_text
.dw_e:
    ret

; 渲染可见的 13 行 x 37 列，同时定位光标
word_render:
    mov si, [wd_top]
    xor cx, cx
    xor dx, dx
    mov word [wd_hit], 0
    mov ax, 14
    mov [wd_cx], ax
    mov ax, 36
    mov [wd_cy], ax
.wr_l:
    cmp cx, 13
    jae .wr_done
    ; 先判断光标是否就在这里
    ; 保存当前位置作为"下一个字符"的落点
    mov ax, dx
    shl ax, 3
    add ax, 14
    mov [wd_nx], ax
    mov ax, cx
    shl ax, 1
    mov bx, ax
    shl ax, 2
    add ax, bx
    shl ax, 1
    add ax, cx
    add ax, 36
    mov [wd_ny], ax
    cmp si, [wd_cur]
    jne .wr_nc
    mov ax, [wd_nx]
    mov [wd_cx], ax
    mov ax, [wd_ny]
    mov [wd_cy], ax
    mov word [wd_hit], 1
.wr_nc:
    cmp si, [view_n]
    jae .wr_done
    mov bx, si
    mov al, [viewbuf+bx]
    inc si
    cmp al, 13
    je .wr_nl
    cmp al, 10
    je .wr_nl
    cmp al, 32
    jb .wr_l
    cmp al, 126
    jbe .wr_d
    mov al, '.'
.wr_d:
    mov [charbuf], al
    mov byte [charbuf+1], 0
    push cx
    push dx
    push si
    mov ax, dx
    shl ax, 3
    add ax, 14
    mov [tx], ax
    mov ax, cx
    mov bx, 9
    mul bx
    add ax, 36
    mov [ty], ax
    mov byte [tcolor], 0
    mov word [text_ptr], charbuf
    call draw_text
    pop si
    pop dx
    pop cx
    inc dx
    cmp dx, 37
    jb .wr_l
.wr_nl:
    xor dx, dx
    inc cx
    mov [wd_nlb], al
    cmp si, [view_n]
    jae .wr_l
    mov bx, si
    mov al, [viewbuf+bx]
    cmp al, [wd_nlb]
    je .wr_l
    cmp al, 10
    je .wr_eat
    cmp al, 13
    jne .wr_l
.wr_eat:
    inc si
    jmp .wr_l
.wr_done:
    cmp word [wd_hit], 0
    jne .wr_spot
    mov ax, [wd_nx]
    mov [wd_cx], ax
    mov ax, [wd_ny]
    mov [wd_cy], ax
.wr_spot:
    mov ax, [wd_cx]
    mov [rx], ax
    mov ax, [wd_cy]
    mov [ry], ax
    mov word [rw], 2
    mov word [rh], 9
    mov byte [rc], 12
    call fill_rect
    ret

; 光标上移/下移：跳到上一个/下一个行首
k_word:
    cmp ah, 3Ch                 ; F2 保存
    je .kw_save
    cmp ah, 3Dh                 ; F3 重新载入
    je .kw_reload
    cmp al, 27
    je .kw_esc
    cmp al, 8
    je .kw_bs
    cmp al, 13
    je .kw_cr
    cmp ah, 4Bh
    je .kw_left
    cmp ah, 4Dh
    je .kw_right
    cmp ah, 48h
    je .kw_up
    cmp ah, 50h
    je .kw_down
    cmp al, 32
    jb .kw_done
    cmp al, 126
    ja .kw_done
    mov ah, al
    ; 插入字符
    mov bx, [view_n]
    cmp bx, 4096-1
    jae .kw_done
    mov cx, bx
    sub cx, [wd_cur]            ; 要搬的字节数
    jbe .kw_put
    mov si, viewbuf
    add si, bx                  ; si = 末尾
    mov di, si
    inc di
    push cx
    cld
    std
    rep movsb                   ; 从末尾往前搬
    cld
    pop cx
.kw_put:
    mov bx, [wd_cur]
    mov [viewbuf+bx], ah
    inc word [view_n]
    inc word [wd_cur]
    mov word [wd_msg], 0
    jmp .kw_redraw
.kw_bs:
    cmp word [wd_cur], 0
    je .kw_done
    dec word [wd_cur]
    mov bx, [wd_cur]
    mov cx, [view_n]
    sub cx, bx
    dec cx
    jbe .kw_shr
    mov si, viewbuf
    add si, bx
    inc si
    mov di, si
    dec di
    push cx
    cld
    rep movsb
    pop cx
.kw_shr:
    dec word [view_n]
    mov word [wd_msg], 0
    jmp .kw_redraw
.kw_cr:
    mov ah, 13
    jmp .kw_putc
.kw_putc:
    mov bx, [view_n]
    cmp bx, 4096-1
    jae .kw_done
    mov cx, bx
    sub cx, [wd_cur]
    jbe .kw_p2
    mov si, viewbuf
    add si, bx
    mov di, si
    inc di
    push cx
    cld
    std
    rep movsb
    cld
    pop cx
.kw_p2:
    mov bx, [wd_cur]
    mov [viewbuf+bx], ah
    inc word [view_n]
    inc word [wd_cur]
    mov word [wd_msg], 0
    jmp .kw_redraw
.kw_left:
    cmp word [wd_cur], 0
    je .kw_done
    dec word [wd_cur]
    jmp .kw_redraw
.kw_right:
    mov ax, [wd_cur]
    cmp ax, [view_n]
    jae .kw_done
    inc word [wd_cur]
    jmp .kw_redraw
.kw_up:
    mov bx, [wd_cur]
    cmp bx, 0
    je .kw_done
    dec bx
.kw_u1:
    test bx, bx
    je .kw_u2
    cmp byte [viewbuf+bx], 13
    je .kw_u2
    dec bx
    jmp .kw_u1
.kw_u2:
    mov [wd_cur], bx
    jmp .kw_fix
.kw_down:
    mov bx, [wd_cur]
.kw_d1:
    cmp bx, [view_n]
    jae .kw_done
    cmp byte [viewbuf+bx], 13
    je .kw_d2
    inc bx
    jmp .kw_d1
.kw_d2:
    inc bx
    mov [wd_cur], bx
    jmp .kw_fix
.kw_fix:
    ; 让光标所在行保持可见：算出光标在第几行，超出就滚
    mov bx, [wd_cur]
    mov si, [wd_top]
    xor cx, cx
.kg_l:
    cmp si, bx
    jae .kg_d
    cmp si, [view_n]
    jae .kg_d
    cmp byte [viewbuf+si], 13
    jne .kg_n
    inc cx
.kg_n:
    inc si
    jmp .kg_l
.kg_d:
    cmp cx, 12
    jbe .kw_redraw
    ; 滚到"光标行 - 11 行"的行首
    mov bx, [wd_cur]
    mov si, 0
    xor dx, dx
.kg2:
    cmp si, bx
    jae .kg2d
    cmp byte [viewbuf+si], 13
    jne .kg2n
    inc dx
.kg2n:
    inc si
    jmp .kg2
.kg2d:
    cmp dx, 11
    jbe .kg2s
    ; 再扫一遍，取第 (dx-11) 个 CR 之后
    mov ax, dx
    sub ax, 11
    mov [tmp_c], ax
    mov si, 0
.kg3:
    cmp si, bx
    jae .kg3d
    cmp byte [viewbuf+si], 13
    jne .kg3n
    dec word [tmp_c]
    je .kg3d2
.kg3n:
    inc si
    jmp .kg3
.kg3d2:
    inc si
    jmp .kg3d3
.kg3d:
    xor si, si
.kg3d3:
    mov [wd_top], si
.kg2s:
    jmp .kw_redraw
.kw_save:
    mov si, s_word83
    call save_83
    jc .kw_sf
    mov word [wd_msg], s_msg_saved
    jmp .kw_redraw
.kw_sf:
    mov word [wd_msg], s_msg_nofile
    jmp .kw_redraw
.kw_reload:
    mov si, s_word83
    call load_83
    jc .kw_done
    mov word [wd_cur], 0
    mov word [wd_top], 0
    mov word [wd_msg], 0
    jmp .kw_redraw
.kw_esc:
    mov byte [mode], 0
    ret
.kw_redraw:
    call draw_current
    ret
.kw_done:
    ret

; ---------------------------------------------------------------------
;  PowerPoint
; ---------------------------------------------------------------------
enter_ppt:
    cmp byte [act_state], 0
    je .ep_ret
    mov si, s_slide83
    call load_83
    jc .ep_zero
    jmp .ep_ok
.ep_zero:
    mov word [view_n], 0
.ep_ok:
    mov word [pp_page], 0
    ; 数页数
    mov si, 0
    mov cx, 1
.pp_c:
    cmp si, [view_n]
    jae .pp_cd
    cmp byte [viewbuf+si], 12
    jne .pp_cn
    inc cx
.pp_cn:
    inc si
    jmp .pp_c
.pp_cd:
    mov [pp_pages], cx
    mov byte [mode], 12
    ret
.ep_ret:
    ret

; 取第 AX 页的起始偏移 -> SI，结束偏移 -> DX
pp_span:
    push bx
    push cx
    xor si, si
    xor bx, bx
    test ax, ax
    je .ps_s
.ps_n:
    cmp si, [view_n]
    jae .ps_s
    cmp byte [viewbuf+si], 12
    jne .ps_n2
    inc bx
    cmp bx, ax
    je .ps_go
.ps_n2:
    inc si
    jmp .ps_n
.ps_go:
    inc si
.ps_s:
    mov dx, [view_n]
    mov bx, si
.ps_e:
    cmp bx, [view_n]
    jae .ps_ed
    cmp byte [viewbuf+bx], 12
    je .ps_ed
    inc bx
    jmp .ps_e
.ps_ed:
    xchg bx, dx                 ; DX = 结束, BX = 起点
    pop cx
    pop bx
    ret

draw_ppt:
    mov ax, [pp_page]
    call pp_span                 ; SI = 起点, DX = 结束
    mov [pp_s], si
    mov [pp_e], dx

    ; 背景
    mov word [rx], 0
    mov word [ry], 0
    mov word [rw], 320
    mov word [rh], 184
    mov byte [rc], 1
    call fill_rect

    ; 顶部色带
    mov word [rx], 0
    mov word [ry], 0
    mov word [rw], 320
    mov word [rh], 16
    mov byte [rc], 4
    call fill_rect
    mov word [tx], 10
    mov word [ty], 4
    mov byte [tcolor], 15
    mov word [text_ptr], s_ppt_t
    call draw_text

    ; 页内容：第一行当标题（颜色 14），其余正文（颜色 15）
    mov si, [pp_s]
    xor cx, cx                   ; 行号
    xor dx, dx                   ; 列号
.pp_l:
    cmp si, [pp_e]
    jae .pp_done
    cmp cx, 9
    jae .pp_done
    mov bx, si
    mov al, [viewbuf+bx]
    inc si
    cmp al, 13
    je .pp_nl
    cmp al, 10
    je .pp_nl
    cmp al, 32
    jb .pp_l
    cmp al, 126
    jbe .pp_d
    mov al, '.'
.pp_d:
    mov [charbuf], al
    mov byte [charbuf+1], 0
    push cx
    push dx
    push si
    cmp cx, 0
    jne .pp_body
    ; 标题左对齐
    mov ax, dx
    shl ax, 3
    add ax, 40
    mov [tx], ax
    mov word [ty], 40
    mov byte [tcolor], 14
    jmp .pp_draw
.pp_body:
    mov ax, dx
    shl ax, 3
    add ax, 40
    mov [tx], ax
    mov ax, cx
    mov bx, 16
    mul bx
    add ax, 60
    mov [ty], ax
    mov byte [tcolor], 15
.pp_draw:
    mov word [text_ptr], charbuf
    call draw_text
    pop si
    pop dx
    pop cx
    inc dx
    jmp .pp_l
.pp_nl:
    xor dx, dx
    inc cx
    mov [pp_nlb], al
    cmp si, [pp_e]
    jae .pp_l
    mov bx, si
    mov al, [viewbuf+bx]
    cmp al, [pp_nlb]
    je .pp_l
    cmp al, 10
    je .pp_eat
    cmp al, 13
    jne .pp_l
.pp_eat:
    inc si
    jmp .pp_l
.pp_done:
    ; 标题居中时是按列算的，重画一行保证对齐 —— 上面已按 16px 宽算好
    ; 底部状态
    mov word [rx], 0
    mov word [ry], 184
    mov word [rw], 320
    mov word [rh], 16
    mov byte [rc], 2
    call fill_rect
    mov word [tx], 8
    mov word [ty], 188
    mov byte [tcolor], 11
    mov word [tx], 8
    mov word [ty], 188
    mov byte [tcolor], 11
    mov ax, [pp_page]
    inc ax
    xor dx, dx
    mov bx, 10
    div bx
    add al, '0'
    mov [decbuf], al
    mov al, dl
    add al, '0'
    mov [decbuf+1], al
    mov byte [decbuf+2], ' '
    mov byte [decbuf+3], '/'
    mov byte [decbuf+4], ' '
    mov ax, [pp_pages]
    xor dx, dx
    mov bx, 10
    div bx
    add al, '0'
    mov [decbuf+5], al
    mov al, dl
    add al, '0'
    mov [decbuf+6], al
    mov byte [decbuf+7], 0
    mov word [text_ptr], decbuf
    call draw_text

    mov word [tx], 120
    mov word [ty], 188
    mov byte [tcolor], 3
    mov word [text_ptr], s_ppt_hint
    call draw_text
    ret

k_ppt:
    cmp al, 27
    je .kp_esc
    cmp ah, 4Bh                 ; ←
    je .kp_prev
    cmp ah, 4Dh                 ; →
    je .kp_next
    cmp al, 32
    je .kp_next
    cmp ah, 49h                 ; PgUp
    je .kp_prev
    cmp ah, 51h                 ; PgDn
    je .kp_next
    ret
.kp_prev:
    cmp word [pp_page], 0
    je .kp_r
    dec word [pp_page]
    jmp .kp_r
.kp_next:
    mov ax, [pp_page]
    inc ax
    cmp ax, [pp_pages]
    jae .kp_r
    mov [pp_page], ax
.kp_r:
    call draw_current
    ret
.kp_esc:
    mov byte [mode], 0
    ret

; =====================================================================
;  My Computer (mode 13) / Recycle Bin (mode 14) / Snake (mode 15)
; =====================================================================

dap_cd:
    db 16, 0
    dw 1
    dw 0
    dw 2000h
    dq 16

probe_drv:                  ; 探测软驱 A: 与光驱 D:
    mov byte [drv_flags], 0
    push cs
    pop es
    push cs
    pop ds
    xor ah, ah
    mov dl, 0
    int 13h
    mov word [secbuf+510], 0
    mov ax, 0201h
    mov cx, 1
    xor dx, dx
    mov bx, secbuf
    mov dl, 0
    int 13h
    jc .pd_noa
    cmp byte [secbuf+54], 'F'     ; 引导扇区里有 FAT 字样才算真软驱
    jne .pd_noa
    cmp byte [secbuf+55], 'A'
    jne .pd_noa
    cmp byte [secbuf+56], 'T'
    jne .pd_noa
    or byte [drv_flags], 1
.pd_noa:
    xor ah, ah
    xor dl, dl
    int 13h
    ; 光驱：读 LBA16，校验 ISO9660 "CD001"
    mov si, dap_cd
    mov ah, 42h
    mov dl, 0E0h
    int 13h
    jc .pd_nod
    push 2000h
    pop es
    cmp byte [es:1], 'C'
    jne .pd_nod
    cmp byte [es:2], 'D'
    jne .pd_nod
    cmp byte [es:3], '0'
    jne .pd_nod
    cmp byte [es:4], '0'
    jne .pd_nod
    cmp byte [es:5], '1'
    jne .pd_nod
    or byte [drv_flags], 2
.pd_nod:
    xor ah, ah
    xor dl, dl
    int 13h
    push cs
    pop es
    push cs
    pop ds
    ret

enter_pc:
    call probe_drv
    mov word [wx], 40
    mov word [wy], 56
    mov word [ww], 240
    mov word [wh], 112
    mov word [wtitle], 41
    mov byte [mode], 13
    ret

draw_pc:
    mov word [wx], 40
    mov word [wy], 56
    mov word [ww], 240
    mov word [wh], 112
    mov word [wtitle], 41
    call draw_window

    mov ax, [wx]
    add ax, 14
    mov [tx], ax
    mov ax, [wy]
    add ax, 24
    mov [ty], ax
    mov byte [tcolor], 0
    mov word [text_ptr], s_disk_c
    call draw_text

    test byte [drv_flags], 1
    jz .dp_noa
    mov ax, [ty]
    add ax, 14
    mov [ty], ax
    mov word [text_ptr], s_disk_a
    call draw_text
.dp_noa:
    test byte [drv_flags], 2
    jz .dp_nod
    mov ax, [ty]
    add ax, 14
    mov [ty], ax
    mov word [text_ptr], s_disk_d
    call draw_text
.dp_nod:
    mov ax, [wx]
    add ax, 14
    mov [tx], ax
    mov ax, [wy]
    add ax, [wh]
    sub ax, 14
    mov [ty], ax
    mov byte [tcolor], 8
    mov word [text_ptr], s_pc_hint
    call draw_text
    ret

k_pc:
    cmp al, 27
    je .kp_out
    cmp al, 13
    jne .kp_ret
.kp_out:
    mov byte [mode], 0
.kp_ret:
    ret

; ---------------- Recycle Bin ----------------
enter_bin:
    mov byte [rec_sel], 0
    mov word [rec_msg], 0
    mov word [wx], 40
    mov word [wy], 46
    mov word [ww], 250
    mov word [wh], 128
    mov word [wtitle], 42
    mov byte [mode], 14
    ret

; SI = 32 字节目录项 -> binbuf (8.3 名，最多 12 字符 + 0)
bin_name:
    push es
    push cx
    push di
    push si
    push cs
    pop es
    mov di, binbuf
    mov cx, 8
.bn1:
    lodsb
    cmp al, ' '
    je .bn1s
    stosb
.bn1s:
    loop .bn1
    mov al, [si]
    cmp al, ' '
    je .bn_end
    mov al, '.'
    stosb
    mov cx, 3
.bn2:
    lodsb
    cmp al, ' '
    je .bn2s
    stosb
.bn2s:
    loop .bn2
.bn_end:
    mov byte [di], 0
    pop si
    pop di
    pop cx
    pop es
    ret

draw_bin:
    mov word [wx], 40
    mov word [wy], 46
    mov word [ww], 250
    mov word [wh], 128
    mov word [wtitle], 42
    call draw_window

    mov ax, [wx]
    add ax, 14
    mov [tx], ax
    mov ax, [wy]
    add ax, 24
    mov [ty], ax
    mov byte [tcolor], 0

    cmp byte [rec_n], 0
    jne .db_list
    mov word [text_ptr], s_bin_empty
    call draw_text
    jmp .db_hint
.db_list:
    mov cl, [rec_n]
    mov ch, 0
    xor bx, bx
.db_l:
    cmp bx, cx
    jae .db_hint
    push cx
    push bx
    mov ax, bx
    shl ax, 5
    add ax, rec_tab
    mov si, ax
    call bin_name
    cmp bl, [rec_sel]
    jne .db_plain
    mov byte [tcolor], 11
    jmp .db_p
.db_plain:
    mov byte [tcolor], 0
.db_p:
    mov word [text_ptr], binbuf
    call draw_text
    mov ax, [ty]
    add ax, 12
    mov [ty], ax
    pop bx
    pop cx
    inc bx
    jmp .db_l
.db_hint:
    mov ax, [wx]
    add ax, 14
    mov [tx], ax
    mov ax, [wy]
    add ax, [wh]
    sub ax, 14
    mov [ty], ax
    mov byte [tcolor], 8
    cmp word [rec_msg], 0
    je .db_h0
    mov byte [tcolor], 10
    mov si, [rec_msg]
    mov [text_ptr], si
    call draw_text
    jmp .db_e
.db_h0:
    mov word [text_ptr], s_bin_hint
    call draw_text
.db_e:
    ret

k_bin:
    cmp ah, 48h
    je .kb_up
    cmp ah, 50h
    je .kb_dn
    cmp al, 27
    je .kb_out
    mov al, [key_u]
    cmp al, 'R'
    jne .kb_ret
    call bin_restore
.kb_ret:
    ret
.kb_up:
    cmp byte [rec_sel], 0
    je .kb_ret
    dec byte [rec_sel]
    mov word [rec_msg], 0
    ret
.kb_dn:
    mov al, [rec_sel]
    inc al
    cmp al, [rec_n]
    jae .kb_ret
    mov [rec_sel], al
    mov word [rec_msg], 0
    ret
.kb_out:
    mov byte [mode], 0
    ret

bin_restore:                ; 把选中项写回根目录空槽
    push cs
    pop es
    cmp byte [rec_n], 0
    je .br_fail
    mov al, [rec_sel]
    cmp al, [rec_n]
    jb .br_ok
    mov al, [rec_n]
    dec al
    mov [rec_sel], al
.br_ok:
    call fat_init
    mov ax, [bpb_rootlba]
    mov [lba_tmp], ax
    mov ax, [bpb_rootent]
    shr ax, 4
    mov [tmp_c], ax
.br_lp:
    mov ax, [lba_tmp]
    call disk_read
    push cs
    pop es
    mov di, secbuf
    mov bx, 16
.br_en:
    mov al, [di]
    cmp al, 0E5h
    je .br_use
    test al, al
    jz .br_use
    add di, 32
    dec bx
    jnz .br_en
    inc word [lba_tmp]
    dec word [tmp_c]
    jnz .br_lp
    mov word [rec_msg], s_bin_full
    ret
.br_use:
    push di
    mov al, [rec_sel]
    xor ah, ah
    shl ax, 5
    add ax, rec_tab
    mov si, ax
    mov cx, 32
    cld
    rep movsb
    pop di
    mov ax, [lba_tmp]
    call disk_write
    ; 从表里删掉这一条：把最后一条搬过来
    mov al, [rec_n]
    dec al
    xor ah, ah
    shl ax, 5
    add ax, rec_tab
    mov si, ax
    mov al, [rec_sel]
    xor ah, ah
    shl ax, 5
    add ax, rec_tab
    mov di, ax
    mov cx, 32
    cld
    rep movsb
    dec byte [rec_n]
    mov word [rec_msg], s_bin_ok
    cmp byte [rec_sel], 0
    je .br_e
    dec byte [rec_sel]
.br_e:
    call fm_reload_reset
    ret
.br_fail:
    ret

; ---------------- Snake ----------------
enter_game:
    push cs
    pop ds
    push cs
    pop es
    mov byte [mode], 15
    call guess_reset
    ret

guess_reset:
    call get_time
    mov al, [sec_now]
    mov ah, 0
    add al, [g_newcnt]
    inc byte [g_newcnt]
    xor ah, ah
    mov bl, 99
    div bl
    mov dl, ah
    inc dl
    mov [g_num], dl
    mov byte [g_in], 0
    mov byte [g_tries], 0
    mov byte [g_state], 0     ; 0 输入中 1 猜对了
    mov word [g_msg], 0
    ret

draw_game:
    ; 背景
    mov word [rx], 0
    mov word [ry], 0
    mov word [rw], 320
    mov word [rh], 182
    mov byte [rc], 0
    call fill_rect
    mov word [tx], 40
    mov word [ty], 14
    mov byte [tcolor], 11
    mov word [text_ptr], s_ng_title
    call draw_text
    mov word [tx], 30
    mov word [ty], 36
    mov byte [tcolor], 3
    mov word [text_ptr], s_ng_rule
    call draw_text

    ; 输入行
    mov word [tx], 40
    mov word [ty], 76
    mov byte [tcolor], 14
    mov word [text_ptr], s_ng_prompt
    call draw_text
    mov word [tx], 40
    mov word [ty], 96
    mov byte [tcolor], 15
    mov al, [g_in]
    xor ah, ah
    cmp al, 0
    jne .dg_num
    mov word [text_ptr], s_ng_dash
    call draw_text
    jmp .dg_msg
.dg_num:
    xor dx, dx
    mov bx, 10
    div bx
    add al, '0'
    add dl, '0'
    mov [binbuf], al
    mov [binbuf+1], dl
    mov al, [g_in]
    xor ah, ah
    xor dx, dx
    mov bx, 10
    div bx
    test al, al
    jz .dg_one
    mov word [text_ptr], binbuf
    jmp .dg_pd
.dg_one:
    mov al, [binbuf+1]
    mov [binbuf], al
    mov byte [binbuf+1], 0
    mov word [text_ptr], binbuf
.dg_pd:
    call draw_text
.dg_msg:
    mov word [tx], 40
    mov word [ty], 120
    cmp byte [g_state], 0
    je .dg_m0
    mov byte [tcolor], 10
    jmp .dg_m1
.dg_m0:
    mov byte [tcolor], 12
.dg_m1:
    cmp word [g_msg], 0
    je .dg_m2
    mov si, [g_msg]
    mov [text_ptr], si
    call draw_text
.dg_m2:
    ; 尝试次数
    mov word [tx], 40
    mov word [ty], 144
    mov byte [tcolor], 8
    mov word [text_ptr], s_ng_tries
    call draw_text
    mov al, [g_tries]
    xor ah, ah
    xor dx, dx
    mov bx, 10
    div bx
    add al, '0'
    add dl, '0'
    mov [binbuf], al
    mov [binbuf+1], dl
    mov byte [binbuf+2], 0
    mov word [tx], 100
    mov word [ty], 144
    mov byte [tcolor], 11
    mov word [text_ptr], binbuf
    call draw_text
    mov word [tx], 40
    mov word [ty], 168
    mov byte [tcolor], 7
    mov word [text_ptr], s_ng_hint
    call draw_text
    ret

k_game:
    cmp al, 27
    je .kg_out
    cmp al, 13
    je .kg_enter
    cmp ah, 1Ch
    je .kg_enter
    cmp al, 8
    je .kg_bs
    cmp byte [g_state], 0
    jne .kg_ret
    cmp al, '0'
    jb .kg_ret
    cmp al, '9'
    ja .kg_ret
    sub al, '0'
    mov bl, [g_in]
    mov al, bl
    mov ah, 0
    mov cx, 10
    mul cx
    mov bl, [key_a]
    sub bl, '0'
    mov bh, 0
    add ax, bx
    cmp ax, 99
    ja .kg_ret
    mov [g_in], al
.kg_ret:
    ret
.kg_bs:
    mov al, [g_in]
    xor ah, ah
    mov bl, 10
    div bl
    mov [g_in], al
    ret
.kg_out:
    mov byte [mode], 0
    ret
.kg_enter:
    cmp byte [g_state], 0
    je .kg_go
    ; 已猜对：重开
    call guess_reset
    ret
.kg_go:
    mov al, [g_in]
    cmp al, 0
    je .kg_ret
    inc byte [g_tries]
    cmp al, [g_num]
    jb .kg_low
    ja .kg_high
    mov byte [g_state], 1
    mov word [g_msg], s_ng_win
    ret
.kg_low:
    mov word [g_msg], s_ng_low
    ret
.kg_high:
    mov word [g_msg], s_ng_high
    ret

handle_key:
    mov [key_a], al
    mov [key_s], ah
    mov al, [key_a]
    cmp al, 'a'
    jb .ku
    cmp al, 'z'
    ja .ku
    sub al, 32
.ku:
    mov [key_u], al

    mov ah, [key_s]
    cmp ah, 43h             ; F9：任何界面直接开驱动窗口（调试/验收用）
    jne .k_no_f9
    call enter_drv
    ret
.k_no_f9:
    cmp byte [sm_open], 0
    je .k_no_menu
    mov al, [key_a]
    cmp al, 27
    je .k_sm_close
    mov ah, [key_s]
    cmp ah, 48h
    je .k_sm_up
    cmp ah, 50h
    je .k_sm_down
    cmp al, 0Dh
    je .k_sm_enter
    ret
.k_sm_up:
    cmp byte [sm_sel], 0
    je .k_sm_red
    dec byte [sm_sel]
    jmp .k_sm_red
.k_sm_down:
    cmp byte [sm_sel], 5
    jae .k_sm_red
    inc byte [sm_sel]
.k_sm_red:
    ret
.k_sm_enter:
    mov al, [sm_sel]
    call sm_activate
    ret
.k_sm_close:
    mov byte [sm_open], 0
    ret
.k_toggle_menu:
    xor byte [sm_open], 1
    mov byte [sm_sel], 0
    ret
.k_no_menu:
    mov ah, [key_s]
    cmp ah, 44h                 ; F10
    jne .k_f10_done
    cmp byte [act_state], 0
    jne .k_toggle_menu
    ret
.k_f10_done:

    mov al, [mode]
    cmp al, 11
    je .k_word_go
    cmp al, 12
    je .k_ppt_go
    cmp al, 13
    je .k_pc_go
    cmp al, 14
    je .k_bin_go
    cmp al, 15
    je .k_game_go
    cmp al, 0
    je .k_desktop
    cmp al, 1
    je .k_esc_close
    cmp al, 2
    je .k_esc_close
    cmp al, 4
    je .k_view_close
    cmp al, 5
    je .k_lang
    cmp al, 7
    je .k_setup
    cmp al, 8
    je .k_act
    cmp al, 6
    je .k_cpl
    cmp al, 9
    je .k_drv
    cmp al, 10
    je .k_web

    ; ---------- file manager mode ----------
    cmp byte [rm_active], 0
    jne .k_rename
    mov al, [key_a]
    cmp al, 27
    je .k_files_exit
    mov ah, [key_s]
    cmp ah, 48h
    je .f_up
    cmp ah, 50h
    je .f_down
    cmp ah, 1Ch
    je .f_enter
    cmp al, 0Dh
    je .f_enter
    cmp al, 8
    je .f_back
    cmp ah, 0Eh
    je .f_back
    mov al, [key_u]
    cmp al, 'R'
    je .f_ren
    cmp al, 'D'
    je .f_del
    cmp al, 'A'
    je .f_drva
    cmp al, 'C'
    je .f_drvc
    ret
.k_esc_close:
    mov al, [key_a]
    cmp al, 27
    jne .k_noop
    mov byte [mode], 0
.k_noop:
    ret
.k_cpl:
    mov al, [key_a]
    cmp al, 27
    je .k_back_desk
    mov ah, [key_s]
    cmp ah, 48h
    je .k_cp_up
    cmp ah, 50h
    je .k_cp_dn
    cmp al, 0Dh
    jne .k_cp_ret
    mov al, [cpl_sel]
    call cpl_action
.k_cp_ret:
    ret
.k_cp_up:
    cmp byte [cpl_sel], 0
    je .k_cp_ret
    dec byte [cpl_sel]
    ret
.k_cp_dn:
    cmp byte [cpl_sel], 2
    jae .k_cp_ret
    inc byte [cpl_sel]
    ret

.k_web:
    mov ah, [key_s]
    cmp ah, 48h
    je .k_web_up
    cmp ah, 50h
    je .k_web_dn
    mov al, [key_a]
    cmp al, 27
    je .k_back_desk
    cmp al, 0Dh
    je .k_web_go
    cmp al, 8
    je .k_web_bs
    cmp al, 32
    jb .k_web_ret
    cmp al, 126
    ja .k_web_ret
    cmp byte [web_len], 30
    jae .k_web_ret
    mov bl, [web_len]
    xor bh, bh
    mov [web_addr+bx], al
    inc byte [web_len]
    inc bx
    mov byte [web_addr+bx], 0
.k_web_ret:
    ret
.k_web_go:
    call web_go
    ret
.k_web_up:
    cmp word [view_off], 0
    je .k_web_ret
    dec word [view_off]
    ret
.k_web_dn:
    mov ax, [web_lines]
    sub ax, 13
    jbe .k_web_ret
    mov bx, [view_off]
    inc bx
    cmp bx, ax
    ja .k_web_ret
    mov [view_off], bx
    ret
.k_web_bs:
    cmp byte [web_len], 0
    je .k_web_ret
    dec byte [web_len]
    mov bl, [web_len]
    xor bh, bh
    mov byte [web_addr+bx], 0
    ret

.k_drv:
    mov al, [key_a]
    cmp al, 27
    jne .k_drv_ret
    jmp enter_cpl
.k_drv_ret:
    ret

.k_setup:
    mov al, [key_a]
    cmp al, 27
    je .k_back_desk
    mov ah, [key_s]
    cmp ah, 48h
    je .k_sp_up
    cmp ah, 50h
    je .k_sp_dn
    cmp al, 0Dh
    jne .k_setup_ret
    mov al, [sp_sel]
    call sp_action
.k_setup_ret:
    ret
.k_sp_up:
    cmp byte [act_state], 0
    je .k_setup_ret
    cmp byte [sp_sel], 0
    je .k_setup_ret
    dec byte [sp_sel]
    ret
.k_sp_dn:
    cmp byte [act_state], 0
    je .k_setup_ret
    cmp byte [sp_sel], 3
    jae .k_setup_ret
    inc byte [sp_sel]
    ret
.k_back_desk:
    mov byte [mode], 0
    ret

.k_act:
    mov al, [key_a]
    cmp al, 27
    je .k_act_back
    cmp al, 0Dh
    je .k_act_go
    cmp al, 8
    je .k_act_bs
    cmp al, 32
    jb .k_act_ret
    cmp al, 126
    ja .k_act_ret
    cmp byte [key_len], 15
    jae .k_act_ret
    cmp al, 'a'
    jb .k_act_put
    cmp al, 'z'
    ja .k_act_put
    sub al, 32
.k_act_put:
    mov bl, [key_len]
    xor bh, bh
    mov [keybuf+bx], al
    inc byte [key_len]
    inc bx
    mov byte [keybuf+bx], 0
.k_act_ret:
    ret
.k_act_bs:
    cmp byte [key_len], 0
    je .k_act_ret
    dec byte [key_len]
    mov bl, [key_len]
    xor bh, bh
    mov byte [keybuf+bx], 0
    ret
.k_act_go:
    call act_check
    ret
.k_act_back:
    jmp enter_setup

.k_lang:
    mov al, [key_a]
    mov ah, [key_s]
    cmp al, 27
    je .k_lang_close
    cmp al, 0Dh
    je .k_lang_toggle
    cmp ah, 1Ch
    je .k_lang_toggle
    ret
.k_lang_close:
    mov byte [mode], 0
    ret
.k_lang_toggle:
    xor byte [lang], 1
    call save_lang
    ret

.k_files_exit:
    mov byte [mode], 0
    ret
.f_up:
    cmp word [ent_sel], 0
    je .kret
    dec word [ent_sel]
    mov ax, [ent_sel]
    cmp ax, [ent_top]
    jae .f_up2
    mov [ent_top], ax
.f_up2:
    mov byte [status_is_msg], 0
    ret
.f_down:
    mov ax, [ent_sel]
    inc ax
    cmp ax, [ent_count]
    jae .kret
    mov [ent_sel], ax
    mov bx, [ent_top]
    add bx, 10
    cmp ax, bx
    jb .f_dn2
    sub ax, 9
    mov [ent_top], ax
.f_dn2:
    mov byte [status_is_msg], 0
    ret
.f_enter:
    call fm_open
    ret
.f_back:
    call fm_up
    ret
.f_ren:
    call fm_rename_start
    ret
.f_del:
    call fm_delete
    ret
.f_drva:
    mov si, s_drv_a
    jmp .f_setdrv
.f_drvc:
    mov si, s_drv_c
.f_setdrv:
    mov di, curpath
.cp:
    lodsb
    stosb
    test al, al
    jnz .cp
    call fm_reload_reset
    ret

.k_rename:
    mov al, [key_a]
    mov ah, [key_s]
    cmp al, 27
    je .rn_cancel
    cmp al, 13
    je .rn_commit
    cmp ah, 1Ch
    je .rn_commit
    cmp al, 8
    je .rn_bksp
    cmp ah, 0Eh
    je .rn_bksp
    mov al, [key_u]
    cmp al, 'A'
    jb .rn_num
    cmp al, 'Z'
    jbe .rn_accept
.rn_num:
    cmp al, '0'
    jb .rn_punct
    cmp al, '9'
    jbe .rn_accept
.rn_punct:
    cmp al, '.'
    je .rn_accept
    cmp al, '_'
    je .rn_accept
    cmp al, '-'
    je .rn_accept
    cmp al, '$'
    je .rn_accept
    cmp al, '~'
    je .rn_accept
    ret
.rn_accept:
    cmp byte [rm_len], 12
    jae .kret
    mov bl, [rm_len]
    xor bh, bh
    mov [rm_buf + bx], al
    inc byte [rm_len]
    inc bx
    mov byte [rm_buf + bx], 0
    ret
.rn_bksp:
    cmp byte [rm_len], 0
    je .kret
    dec byte [rm_len]
    mov bl, [rm_len]
    xor bh, bh
    mov byte [rm_buf + bx], 0
    ret
.rn_cancel:
    call fm_rename_cancel
    ret
.rn_commit:
    call fm_rename_commit
    ret

.kret:
    ret

; ---------- other modes ----------
.k_pc_go:
    mov al, [key_a]
    mov ah, [key_s]
    call k_pc
    ret
.k_bin_go:
    mov al, [key_a]
    mov ah, [key_s]
    call k_bin
    ret
.k_game_go:
    mov al, [key_a]
    mov ah, [key_s]
    call k_game
    ret
.k_word_go:
    mov al, [key_a]
    mov ah, [key_s]
    call k_word
    ret
.k_ppt_go:
    mov al, [key_a]
    mov ah, [key_s]
    call k_ppt
    ret
.k_desktop:
    mov al, [key_a]
    cmp al, 27
    je .k_exit
    mov ah, [key_s]
    cmp ah, 4Bh
    je .d_left
    cmp ah, 4Dh
    je .d_right
    cmp ah, 48h
    je .d_up
    cmp ah, 50h
    je .d_down
    cmp al, 0Dh
    je .d_enter
    cmp ah, 1Ch
    je .d_enter
    ret
.k_exit:
    mov byte [exit_flag], 1
    ret
.d_left:
    cmp word [sel], 0
    je .kret
    dec word [sel]
    ret
.d_right:
    cmp word [sel], 9
    jae .kret
    inc word [sel]
    ret
.d_up:
    cmp word [sel], 5
    jb .kret
    sub word [sel], 5
    ret
.d_down:
    cmp word [sel], 5
    jae .kret
    add word [sel], 5
    ret
.d_enter:
    mov bx, [sel]
    jmp activate_icon
.k_close_any:
    mov byte [mode], 0
    ret
.k_view_close:
    mov byte [mode], 3
    ret

; =====================================================================
;  mouse click handling
; =====================================================================
activate_icon:
    cmp bx, 0
    je enter_files
    cmp bx, 1
    je enter_pc
    cmp bx, 2
    je enter_bin
    cmp bx, 3
    je enter_word
    cmp bx, 4
    je enter_ppt
    cmp bx, 5
    je enter_game
    cmp bx, 6
    jne .ai_4
    cmp byte [act_state], 0
    je enter_setup
    jmp enter_cpl
.ai_4:
    cmp bx, 7
    je enter_clock
    cmp bx, 8
    je enter_web
    mov byte [exit_flag], 1
    ret

handle_click:
    mov ax, [click_x]
    mov [hkx], ax
    mov ax, [click_y]
    mov [hky], ax

    ; ---- 菜单开着：先处理菜单点击 ----
    cmp byte [sm_open], 0
    je .ck_start
    cmp word [hky], 66
    jl .ck_menu_close
    cmp word [hky], 182
    jg .ck_menu_close
    cmp word [hkx], 115
    jg .ck_menu_close
    mov ax, [hky]
    sub ax, 68
    cmp ax, 0
    jge .ck_mod
    xor ax, ax
.ck_mod:
    xor dx, dx
    mov bx, 18
    div bx
    cmp ax, 5
    jbe .ck_hit
    mov ax, 5
.ck_hit:
    mov [sm_sel], al
    call sm_activate
    ret
.ck_menu_close:
    mov byte [sm_open], 0
    ret

.ck_start:
    cmp word [hky], 183
    jl .ck_body
    cmp word [hkx], 48
    jg .ck_body
    cmp byte [act_state], 0
    je .ck_body
    xor byte [sm_open], 1
    mov byte [sm_sel], 0
    ret
.ck_body:

    cmp byte [mode], 0
    je .desktop
    ; y band check
    mov ax, [wy]
    add ax, 2
    cmp [hky], ax
    jl .not_close
    mov ax, [wy]
    add ax, 11
    cmp [hky], ax
    jg .not_close
    ; x band: three buttons at the right edge
    mov ax, [wx]
    add ax, [ww]
    mov [R], ax
    mov bx, [hkx]
    sub bx, [R]
    cmp bx, -13
    jge .close_win
    cmp bx, -26
    jge .fs_btn
    cmp bx, -39
    jge .min_btn
    jmp .not_close
.not_close:
    cmp byte [mode], 3
    je .files_click
    cmp byte [mode], 4
    je .view_click
    cmp byte [mode], 5
    je .lang_click
    cmp byte [mode], 7
    je .setup_click
    cmp byte [mode], 8
    je .act_click
    cmp byte [mode], 6
    je .cpl_click
    cmp byte [mode], 9
    je .drv_click
    cmp byte [mode], 10
    je .web_click
    cmp byte [mode], 11
    je .word_click
    cmp byte [mode], 12
    je .ppt_click
    cmp byte [mode], 13
    je .pcclick_ret
    cmp byte [mode], 14
    je .binclick_ret
    cmp byte [mode], 15
    je .pcclick_ret
    mov byte [mode], 0
    ret
.pcclick_ret:
    ret
.binclick_ret:
    ret

.word_click:                ; Word：点正文区把光标挪到那一行
    mov ax, [hky]
    sub ax, 36
    jc .wc_out
    xor dx, dx
    mov bx, 9
    div bx
    cmp ax, 12
    ja .wc_out
    ; 光标 = wd_top 起第 ax 行的行首
    mov cx, ax
    mov si, [wd_top]
.wc_l:
    test cx, cx
    je .wc_set
    cmp si, [view_n]
    jae .wc_set
    cmp byte [viewbuf+si], 13
    jne .wc_n
    dec cx
.wc_n:
    inc si
    jmp .wc_l
.wc_set:
    mov [wd_cur], si
    call draw_current
    ret
.wc_out:
    ret

.ppt_click:                 ; PowerPoint：点左半上一页，右半下一页
    mov al, [key_a]
    mov ax, [hkx]
    cmp ax, 160
    jb .pc_prev
    call .pc_nx
    ret
.pc_prev:
    cmp word [pp_page], 0
    je .pc_r
    dec word [pp_page]
.pc_r:
    call draw_current
    ret
.pc_nx:
    mov ax, [pp_page]
    inc ax
    cmp ax, [pp_pages]
    jae .pc_r
    mov [pp_page], ax
    call draw_current
    ret

.web_click:
    ret

.cpl_click:                 ; 控制面板：点行即选中并执行
    mov ax, [hky]
    sub ax, [wy]
    sub ax, 19
    cmp ax, 0
    jl .cpl_out
    xor dx, dx
    mov bx, 20
    div bx
    cmp ax, 2
    jbe .cpl_hit
    mov ax, 2
.cpl_hit:
    mov [cpl_sel], al
    call cpl_action
    ret
.cpl_out:
    ret

.drv_click:                 ; 驱动窗口：点任意处回控制面板
    jmp enter_cpl

.setup_click:               ; Setup：点哪一行就选中并执行
    cmp byte [act_state], 0
    jne .s7_go
    jmp enter_act
.s7_go:
    mov ax, [hky]
    sub ax, [wy]
    sub ax, 20
    cmp ax, 0
    jl .s7_out
    xor dx, dx
    mov bx, 18
    div bx
    cmp ax, 3
    jbe .s7_hit
    mov ax, 3
.s7_hit:
    mov [sp_sel], al
    call sp_action
    ret
.s7_out:
    ret

.act_click:                 ; 激活窗口：窗口内不用鼠标，点外面回 Setup
    mov ax, [hky]
    sub ax, [wy]
    cmp ax, 8
    jl .s8_back
    cmp ax, [wh]
    jg .s8_back
    mov ax, [hkx]
    sub ax, [wx]
    cmp ax, 0
    jl .s8_back
    cmp ax, [ww]
    jg .s8_back
    ret
.s8_back:
    jmp enter_setup
.lang_click:
    xor byte [lang], 1
    call save_lang
    ret
.view_click:
    mov byte [mode], 3
    ret
.fs_btn:
    call toggle_full
    ret
.min_btn:
.close_win:
    cmp byte [mode], 4
    je .view_click
    mov byte [mode], 0
    ret

.files_click:
    mov ax, [hky]
    sub ax, [wy]
    cmp ax, 15
    jl .f_rows
    cmp ax, 28
    jg .f_rows
    mov bx, [hkx]
    sub bx, [wx]
    cmp bx, 6
    jl .f_rows
    cmp bx, 38
    jl .f_btn_a
    cmp bx, 46
    jl .f_rows
    cmp bx, 78
    jl .f_btn_c
    cmp bx, 86
    jl .f_rows
    cmp bx, 118
    jl .f_btn_up
    cmp bx, 126
    jl .f_rows
    cmp bx, 166
    jl .f_btn_ren
    jmp .f_rows
.f_btn_a:
    mov si, s_drv_a
    jmp .f_btn_drv
.f_btn_c:
    mov si, s_drv_c
.f_btn_drv:
    mov di, curpath
.cp:
    lodsb
    stosb
    test al, al
    jnz .cp
    call fm_reload_reset
    ret
.f_btn_up:
    call fm_up
    ret
.f_btn_ren:
    call fm_rename_start
    ret
.f_rows:
    mov ax, [hky]
    sub ax, [wy]
    sub ax, 44
    cmp ax, 0
    jl .cret
    cmp ax, 110
    jge .cret
    xor dx, dx
    mov bx, 11
    div bx
    cmp ax, 10
    jae .cret
    add ax, [ent_top]
    cmp ax, [ent_count]
    jae .cret
    cmp ax, [ent_sel]
    jne .f_sel
    call fm_open
    ret
.f_sel:
    mov [ent_sel], ax
    mov byte [status_is_msg], 0
.cret:
    ret

.desktop:
    xor bx, bx
.dl:
    mov ax, bx
    cmp ax, 5
    jb .dlr0
    sub ax, 5
    mov dx, 60
    jmp .dlrc
.dlr0:
    xor dx, dx
.dlrc:
    push dx
    push ax
    mov dx, 56
    mul dx
    add ax, 32
    mov [icx], ax
    pop ax
    pop dx
    mov [icrow], dx
    mov ax, [hkx]
    sub ax, [icx]
    cmp ax, -28
    jl .dn
    cmp ax, 28
    jg .dn
    mov ax, [hky]
    sub ax, [icrow]
    cmp ax, 8
    jl .dn
    cmp ax, 60
    jg .dn
    cmp bx, [sel]
    jne .dsel
    jmp activate_icon
.dsel:
    mov [sel], bx
    ret
.dn:
    inc bx
    cmp bx, 10
    jb .dl
    ret

; toggle_full: save geometry -> fullscreen, or restore
toggle_full:
    cmp byte [win_full], 0
    jne .restore
    mov ax, [wx]
    mov [sv_x], ax
    mov ax, [wy]
    mov [sv_y], ax
    mov ax, [ww]
    mov [sv_w], ax
    mov ax, [wh]
    mov [sv_h], ax
    mov word [wx], 0
    mov word [wy], 0
    mov word [ww], 320
    mov word [wh], 200
    mov byte [win_full], 1
    ret
.restore:
    mov ax, [sv_x]
    mov [wx], ax
    mov ax, [sv_y]
    mov [wy], ax
    mov ax, [sv_w]
    mov [ww], ax
    mov ax, [sv_h]
    mov [wh], ax
    mov byte [win_full], 0
    ret

; =====================================================================
;  drawing primitives
; =====================================================================
draw_icon16:                ; SI=数据, CX=x, DX=y（0 跳过）
    pusha
    push fs
    push es
    push cs
    pop fs
    mov di, ibuf
    mov cx, 256
.icp:
    mov al, [si]
    mov [fs:di], al
    inc si
    inc di
    loop .icp
    pop fs
    mov di, FBSEG
    mov es, di
    movzx eax, word [iyy]
    and eax, 0FFFFh
    imul eax, eax, 320
    movzx ebx, word [ixx]
    and ebx, 0FFFFh
    add ax, bx
    mov di, ax
    mov byte [crow], 0
.row:
    movzx bx, byte [crow]
    shl bx, 4
    mov cx, 16
.col:
    mov al, [ibuf+bx]
    test al, al
    jz .sk
    mov [es:di], al
.sk:
    inc di
    inc bx
    loop .col
    add di, 304
    inc byte [crow]
    cmp byte [crow], 16
    jb .row
    pop es
    popa
    ret


; fr_paint: AX=x BX=y CX=w DX=h SI=color（寄存器传参，避免变量错位）
fr_paint:
    pusha
    push es
    mov di, FBSEG
    mov es, di
    imul bx, bx, 320
    add bx, ax
    mov di, bx
    mov [frc], si
    mov bh, dl
    mov al, [frc]
    cld
.fp1:
    push cx
    push di
    rep stosb
    pop di
    add di, 320
    pop cx
    dec bh
    jnz .fp1
    pop es
    popa
    ret

fill_rect:
    push ax
    push bx
    push cx
    push dx
    push si
    push di
    push es
    mov di, FBSEG
    mov es, di
    movzx eax, word [ry]
    cmp eax, 200
    jae .frd
    movzx ebx, word [rx]
    cmp ebx, 320
    jae .frd
    movzx ecx, word [rh]
    test ecx, ecx
    jz .frd
    mov edx, 200
    sub edx, eax
    cmp ecx, edx
    jbe .fh_ok
    mov ecx, edx
.fh_ok:
    movzx edx, word [rw]
    test edx, edx
    jz .frd
    mov esi, 320
    sub esi, ebx
    cmp edx, esi
    jbe .fw_ok
    mov edx, esi
.fw_ok:
    imul eax, eax, 320
    add eax, ebx
    mov di, ax
    mov al, [rc]
.fdr:
    push cx
    push di
    mov cx, dx
    cld
    rep stosb
    pop di
    add di, 320
    pop cx
    loop .fdr
.frd:
    pop es
    pop di
    pop si
    pop dx
    pop cx
    pop bx
    pop ax
    ret

; =====================================================================
;  flush_screen: 把 320x200 逻辑缓冲放大 3 倍输出到 1024x768 banked VBE
; =====================================================================
flush_screen:
    pusha
    push ds
    push es
    mov ax, 0A000h
    mov es, ax
    mov ax, FBSEG
    mov ds, ax
    mov word [fl_bank], 0
.fb1:
    mov dx, [fl_bank]
    call set_bank
    mov word [fl_row], 0
.fb2:
    mov ax, [fl_bank]
    shl ax, 6
    add ax, [fl_row]
    mov [fl_y], ax
    movzx edi, word [fl_row]
    shl edi, 10
    add edi, OX
    mov ax, [fl_y]
    cmp ax, OY
    jb .fb_black
    sub ax, OY
    cmp ax, 600
    jae .fb_black
    xor dx, dx
    mov bx, 3
    div bx
    imul ax, ax, 320
    mov si, ax
    cld
    mov cx, OX
    xor al, al
    rep stosb
    mov cx, 320
.fb3:
    mov al, [si]
    inc si
    mov [es:di], al
    mov [es:di+1], al
    mov [es:di+2], al
    add di, 3
    loop .fb3
    mov cx, 32
    xor al, al
    rep stosb
    jmp .fb_next
.fb_black:
    cld
    mov cx, 1024
    xor al, al
    rep stosb
.fb_next:
    inc word [fl_row]
    cmp word [fl_row], 64
    jb .fb2
    inc word [fl_bank]
    cmp word [fl_bank], 12
    jb .fb1
    pop es
    pop ds
    popa
    ret

; set_text: bl = ltab entry number; fills text_ptr per current lang
; =====================================================================
;  vga_fix13: 强制把 VGA 编程成标准 320x200x256（mode 13h 真实寄存器值）
;  有些固件把 CRTC 时序或显示起点设歪，画面就会错位、露出上一帧旧像素。
;  这里不看 BIOS，直接写 MISC/SEQ/CRTC/GDC/ATC，起点清 0，再刷整块显存。
; =====================================================================
vga_fix13:
    pusha
    push es

    mov dx, 3C2h                ; misc: 25MHz，彩色
    mov al, 63h
    out dx, al

    mov dx, 3C4h                ; sequencer
    mov ax, 0100h               ; SR0=1 同步复位
    out dx, ax
    mov ax, 0101h               ; SR1=1 8-dot
    out dx, ax
    mov ax, 0F02h               ; SR2=0F
    out dx, ax
    mov ax, 0003h               ; SR3=0
    out dx, ax
    mov ax, 0E04h               ; SR4=0E 链式
    out dx, ax
    mov ax, 0300h               ; SR0=3 解除复位
    out dx, ax

    mov si, vga_crtc_tab        ; CRTC
    xor cx, cx
.cr:
    mov dx, 3D4h
    mov al, cl
    out dx, al
    inc dx
    mov al, [si]
    out dx, al
    inc si
    inc cx
    cmp cx, 25
    jb .cr

    mov si, vga_gdc_tab         ; 图形控制器
    xor cx, cx
.gd:
    mov dx, 3CEh
    mov al, cl
    out dx, al
    inc dx
    mov al, [si]
    out dx, al
    inc si
    inc cx
    cmp cx, 9
    jb .gd

    mov si, vga_atc_tab         ; 属性控制器
    xor cx, cx
.at:
    mov dx, 3DAh
    in al, dx                   ; 复位触发器
    mov dx, 3C0h
    mov al, cl
    out dx, al
    inc dx
    mov al, [si]
    out dx, al
    inc si
    inc cx
    cmp cx, 21
    jb .at
    mov dx, 3DAh
    in al, dx
    mov dx, 3C0h
    mov al, 20h                 ; 打开视频输出
    out dx, al

    mov ax, VRAM                ; 清整块 64KB 显存
    mov es, ax
    xor di, di
    xor ax, ax
    mov cx, 16384
    cld
    rep stosd

    pop es
    popa
    ret

vga_crtc_tab:
    db 5Fh,4Fh,50h,82h,54h,80h,0BFh,1Fh,00h,41h,00h,00h,00h,00h,00h,00h
    db 9Ch,8Eh,8Fh,28h,40h,96h,0B9h,0A3h,0FFh
vga_gdc_tab:
    db 00h,00h,00h,00h,00h,40h,05h,0Fh,0FFh
vga_atc_tab:
    db 00h,01h,02h,03h,04h,05h,06h,07h,08h,09h,0Ah,0Bh,0Ch,0Dh,0Eh,0Fh
    db 41h,00h,0Fh,00h,00h

set_text:
    push bx
    push ax
    xor bh, bh
    shl bx, 1
    shl bx, 1
    add bx, ltab
    cmp byte [lang], 0
    jne .zh
    mov ax, [bx]
    jmp .st
.zh:
    mov ax, [bx+2]
.st:
    mov [text_ptr], ax
    pop ax
    pop bx
    ret

draw_text:
    pusha
    push es
    mov di, FBSEG
    mov es, di
    mov si, [text_ptr]
    movzx eax, word [ty]
    imul eax, eax, 320
    movzx ebx, word [tx]
    add ax, bx
    mov [tbase], ax
.nextc:
    lodsb
    or al, al
    jz .done
    cmp al, 0x80
    jb .ascii
    mov [chs], al
    mov [sis], si
    call draw_cjk
    mov si, [sis]
    add word [tbase], 16
    jmp .nextc
.ascii:
    push si
    push ds
    push fs
    xor bx, bx
    mov bl, al
    shl bx, 1
    shl bx, 1
    shl bx, 1
    add bx, 0FA6Eh
    mov ax, 0F000h
    mov ds, ax
    mov si, bx
    push cs
    pop fs
    mov di, glyph
    mov cx, 8
.cp8:
    mov al, [si]
    mov [fs:di], al
    inc si
    inc di
    loop .cp8
    pop fs
    pop ds
    pop si
    mov word [crow], 0
    mov ax, [tbase]
    mov [tcur], ax
.rowloop:
    movzx bx, byte [crow]
    mov al, [glyph+bx]
    mov ah, 80h
    mov di, [tcur]
    mov dl, [tcolor]
    mov cx, 8
.colloop:
    test al, ah
    jz .noc
    mov [es:di], dl
.noc:
    inc di
    shr ah, 1
    loop .colloop
    add word [tcur], 320
    inc byte [crow]
    cmp byte [crow], 8
    jb .rowloop
    add word [tbase], 8
    jmp .nextc
.done:
    pop es
    popa
    ret

; draw one 16x16 CJK glyph
draw_cjk:
    pusha
    push es
    mov di, FBSEG
    mov es, di
    mov al, [chs]
    sub al, 0x80
    xor ah, ah
    mov bl, 32
    mul bl
    add ax, cjk_font
    mov si, ax
    push cs
    pop fs
    mov di, gbuf
    mov cx, 32
.cpc:
    mov al, [si]
    mov [fs:di], al
    inc si
    inc di
    loop .cpc
    mov word [crow], 0
    mov ax, [tbase]
    mov [tcur], ax
.cy:
    movzx bx, byte [crow]
    shl bx, 1
    mov al, [gbuf+bx]
    mov [gb1], al
    mov al, [gbuf+bx+1]
    mov [gb2], al
    mov bh, [gb1]
    mov bl, [gb2]
    mov di, [tcur]
    mov dl, [tcolor]
    mov cx, 8
.cb1:
    shl bh, 1
    jnc .cn1
    mov [es:di], dl
.cn1:
    inc di
    loop .cb1
    mov cx, 8
.cb2:
    shl bl, 1
    jnc .cn2
    mov [es:di], dl
.cn2:
    inc di
    loop .cb2
    add word [tcur], 320
    inc byte [crow]
    cmp byte [crow], 16
    jb .cy
    pop es
    popa
    ret

e_title:        db 'DBOS 2000b', 0
e_host:         db 'BIOS', 0
e_hints:        db 'ENTER:OPEN  ESC', 0
e_lbl_files:    db 'Files', 0
e_lbl_about:    db 'About', 0
e_lbl_clock:    db 'Clock', 0
e_lbl_lang:     db 'Language', 0
e_lbl_exit:     db 'Exit', 0
e_about_title:  db 'About DBOS', 0
e_about_1:      db 'DBOS 2000b', 0
e_about_2:      db 'DouBao Operating System', 0
e_about_3:      db 'Standalone: no DOS, BIOS only.', 0
e_about_4:      db 'PC + Bin + Game + Office', 0
e_about_5:      db 'Press ESC to close.', 0
e_clock_title:  db 'Clock', 0
e_clock_label:  db 'System time:', 0
e_files_title:  db 'File Manager', 0
e_fm_hint:      db 'Enter:open Bksp:up R:ren D:del', 0
e_items:        db ' item(s)', 0
e_ren_ok:       db 'Renamed OK', 0
e_ren_fail:     db 'Rename failed', 0
e_ren_empty:    db 'Name is empty', 0
e_lang_title:   db 'Language', 0
e_lang_cur:     db 'Current language:', 0
e_lang_click:   db 'Click to switch', 0
e_lang_en:      db 'English', 0
e_lang_zh:      db 'Chinese', 0

; ---- Chinese strings (cjk codes 0x80|id) ----
z_title:        db 'DBOS 2000b', 0
z_host:         db 'BIOS', 0
z_hints:        db 0x94,0x95,32,0x96,0x97,32,0x86,0x87, 0
z_lbl_files:    db 0x80,0x81, 0
z_lbl_about:    db 0x82,0x83, 0
z_lbl_clock:    db 0x84,0x85, 0
z_lbl_lang:     db 0x88,0x89, 0
z_lbl_exit:     db 0x86,0x87, 0
z_about_title:  db 0x82,0x83,' ','D','B','O','S', 0
z_about_1:      db 'DBOS 2000b', 0
z_about_2:      db 0xA2,0xA3,0xA4,0xA5,0x8C,0x8D, 0
z_about_3:      db 0xBB,0xBC,0x83,'D','B','D','O','S', 0
z_about_4:      db 0x80,0x81,20,0xAB,0xAC,20,0xAD,0xAE, 0
z_about_5:      db 0xAF,0xB0,0x91,0x82,0xB1, 0
z_clock_title:  db 0x84,0x85, 0
z_clock_label:  db 0x8C,0x8D,0x84,0x85,':', 0
z_files_title: db 0x80,0x81,0x8A,0x8B, 0
z_items:        db ' item(s)', 0
z_ren_ok:       db 0x98,0x99,0x9A,0x9B, 0
z_ren_fail:     db 0x99,0x9A,0x9B,0x9C,0x9D, 0
z_ren_empty:    db 0x9B,0x9E,0x9F,0xA0, 0
z_fm_hint:      db 0x94,0x95,':',0x96,0x97,' ',0x86,0xB9,':',0xA6,0xBA,32,'R:ren D:del',0
z_lang_title:   db 0x88,0x89, 0
z_lang_cur:     db 0xB2,0xB3,0x88,0x89,':', 0
z_lang_click:   db 0xB4,0xB5,0xB6,0xB7, 0
z_lang_en:      db 'English', 0
z_lang_zh:      db 0xB8,0x80, 0

; bilingual table: each entry = dw en_ptr, zh_ptr
ltab:
    dw e_title,        z_title          ; 0
    dw e_host,         z_host           ; 1
    dw e_hints,        z_hints          ; 2
    dw e_lbl_files,    z_lbl_files      ; 3
    dw e_lbl_about,    z_lbl_about      ; 4
    dw e_lbl_clock,    z_lbl_clock      ; 5
    dw e_lbl_lang,     z_lbl_lang       ; 6
    dw e_lbl_exit,     z_lbl_exit       ; 7
    dw e_about_title,  z_about_title    ; 8
    dw e_about_1,      z_about_1        ; 9
    dw e_about_2,      z_about_2        ; 10
    dw e_about_3,      z_about_3        ; 11
    dw e_about_4,      z_about_4        ; 12
    dw e_about_5,      z_about_5        ; 13
    dw e_clock_title,  z_clock_title    ; 14
    dw e_clock_label,  z_clock_label    ; 15
    dw e_files_title,  z_files_title    ; 16
    dw e_items,        z_items          ; 17
    dw e_ren_ok,       z_ren_ok         ; 18
    dw e_ren_fail,     z_ren_fail       ; 19
    dw e_ren_empty,    z_ren_empty      ; 20
    dw e_fm_hint,      z_fm_hint        ; 21
    dw e_lang_title,   z_lang_title     ; 22
    dw e_lang_cur,     z_lang_cur       ; 23
    dw e_lang_click,   z_lang_click     ; 24
    dw e_lang_en,      z_lang_en        ; 25
    dw e_lang_zh,      z_lang_zh        ; 26
    dw viewtitle,      viewtitle        ; 27 查看窗口标题在运行时拼好
    dw e_setup_t,      e_setup_t        ; 28
    dw e_act_t,        e_act_t          ; 29
    dw e_cpl_s,        z_cpl_s          ; 30
    dw e_drv_t,        z_drv_t          ; 31
    dw e_cplw_t,       z_cpl_t          ; 32
    dw e_web_t,        z_web_t          ; 33
    dw s_lbl_setup,    s_lbl_setup      ; 34
    dw s_lbl_setup,    s_lbl_setup      ; 35
    dw s_lbl_word,     s_lbl_word       ; 36
    dw s_lbl_ppt,      s_lbl_ppt        ; 37
    dw s_lbl_pc,       s_lbl_pc         ; 38
    dw s_lbl_bin,      s_lbl_bin        ; 39
    dw s_lbl_game,     s_lbl_game       ; 40
    dw s_pc_t,         s_pc_t           ; 41
    dw s_bin_t,        s_bin_t          ; 42
    dw s_game_t,       s_game_t         ; 43

cjk_font:
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x80, 0x01, 0x80, 0x7F, 0xFE, 0x18, 0x18, 0x08, 0x10, 0x0C, 0x30, 0x04, 0x20, 0x06, 0x60, 0x02, 0xC0, 0x01, 0x80, 0x01, 0x80, 0x06, 0xE0, 0x1C, 0x38  ; 文
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x09, 0x20, 0x19, 0x20, 0x13, 0x20, 0x33, 0xFE, 0x32, 0x20, 0x74, 0x20, 0x50, 0x20, 0x10, 0x20, 0x17, 0xFE, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20  ; 件
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x0C, 0x30, 0x04, 0x20, 0x04, 0x00, 0x1F, 0xF8, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80, 0x1F, 0xF8, 0x01, 0x80, 0x01, 0x80, 0x03, 0x40, 0x02, 0x60, 0x04, 0x30  ; 关
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3F, 0xFC, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x7F, 0xFE, 0x01, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x00, 0x80, 0x01, 0x80  ; 于
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0xF8, 0x10, 0x88, 0x18, 0x8B, 0xFC, 0x88, 0x10, 0x88, 0x10, 0xF9, 0x10, 0x89, 0x90, 0x88, 0x90, 0x88, 0x50, 0x88, 0x10, 0xF8, 0x10, 0x80, 0x10  ; 时
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x10, 0x30, 0x30, 0x3E, 0x30, 0x60, 0x30, 0x41, 0xFE, 0x01, 0x32, 0x3D, 0x32, 0x11, 0x32, 0x11, 0x32, 0x7F, 0xFE, 0x11, 0x32, 0x10, 0x30, 0x10, 0x30, 0x1E, 0x30  ; 钟
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x63, 0xFC, 0x33, 0x04, 0x1B, 0x04, 0x03, 0xFC, 0x03, 0x04, 0x03, 0xFC, 0x73, 0x26, 0x13, 0x2C, 0x13, 0x18, 0x13, 0x18, 0x13, 0xEC, 0x1F, 0x06, 0x7C, 0x00  ; 退
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x31, 0x8C, 0x31, 0x8C, 0x31, 0x8C, 0x31, 0x8C, 0x31, 0x8C, 0x3F, 0xFC, 0x01, 0x80, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84  ; 出
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x23, 0xFE, 0x10, 0x40, 0x18, 0x40, 0x03, 0xFC, 0x00, 0x8C, 0x70, 0x8C, 0x10, 0x8C, 0x17, 0xFE, 0x10, 0x00, 0x13, 0xFC, 0x13, 0x04, 0x17, 0x04, 0x1B, 0x04  ; 语
  db 0x00, 0x00, 0x00, 0x00, 0x0F, 0xF0, 0x00, 0x00, 0x7F, 0xFE, 0x00, 0x00, 0x00, 0x00, 0x1F, 0xF8, 0x00, 0x00, 0x1F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x1F, 0xF8, 0x10, 0x08, 0x10, 0x08, 0x1F, 0xF8  ; 言
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x40, 0x30, 0x40, 0x3F, 0xFE, 0x49, 0x90, 0x01, 0x80, 0x7F, 0xFE, 0x40, 0x02, 0x4F, 0xF2, 0x08, 0x10, 0x0F, 0xF0, 0x08, 0x00, 0x08, 0x00, 0x0F, 0xF8, 0x08, 0x08  ; 管
  db 0x00, 0x00, 0x00, 0x00, 0x7D, 0xFE, 0x11, 0x22, 0x11, 0x22, 0x11, 0xFE, 0x11, 0x22, 0x79, 0x22, 0x11, 0x22, 0x11, 0xFE, 0x10, 0x20, 0x10, 0x20, 0x13, 0xFE, 0x38, 0x20, 0x40, 0x20, 0x07, 0xFE  ; 理
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFC, 0x23, 0xC0, 0x06, 0x00, 0x3C, 0x20, 0x18, 0x40, 0x0D, 0x80, 0x07, 0x10, 0x06, 0x08, 0x7F, 0xFC, 0x01, 0x82, 0x09, 0x90, 0x19, 0x98, 0x31, 0x8C  ; 系
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x18, 0x20, 0x10, 0x20, 0x31, 0xFE, 0x24, 0x40, 0x6C, 0xC8, 0x79, 0x84, 0x13, 0xFE, 0x30, 0x82, 0x7C, 0x90, 0x60, 0x90, 0x00, 0x90, 0x1D, 0x92, 0x73, 0x12  ; 统
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0xFE, 0x10, 0x06, 0x00, 0x06, 0x60, 0x06, 0x67, 0xE6, 0x64, 0x26, 0x64, 0x26, 0x67, 0xE6, 0x64, 0x26, 0x64, 0x26, 0x64, 0x26, 0x67, 0xE6, 0x60, 0x06  ; 间
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80, 0x7F, 0xFE, 0x02, 0x00, 0x02, 0x00, 0x02, 0x00, 0x07, 0xF8, 0x06, 0x08, 0x04, 0x08, 0x04, 0x08, 0x0C, 0x08, 0x08, 0x08, 0x18, 0x18  ; 方
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x03, 0x00, 0x3F, 0xFE, 0x20, 0x06, 0x20, 0x06, 0x20, 0x06, 0x27, 0xE6, 0x24, 0x26, 0x24, 0x26, 0x24, 0x26, 0x27, 0xE6, 0x24, 0x06, 0x24, 0x06  ; 向
  db 0x00, 0x00, 0x00, 0x00, 0x20, 0x10, 0x23, 0xFC, 0x39, 0x90, 0x41, 0x10, 0x41, 0x7E, 0x42, 0x10, 0x7F, 0xFC, 0x10, 0x90, 0x10, 0xFE, 0x7F, 0x10, 0x13, 0x10, 0x13, 0x7E, 0x11, 0x10, 0x1B, 0x90  ; 键
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x41, 0x20, 0x21, 0x20, 0x13, 0xFE, 0x06, 0x20, 0x00, 0x20, 0x07, 0xFE, 0x70, 0x90, 0x10, 0x90, 0x11, 0x90, 0x11, 0x12, 0x13, 0x12, 0x16, 0x1E, 0x38, 0x00  ; 选
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x13, 0xFC, 0x10, 0x84, 0x10, 0x88, 0x7C, 0x50, 0x10, 0x70, 0x11, 0xDC, 0x13, 0x06, 0x1C, 0x20, 0x71, 0xFC, 0x10, 0x20, 0x10, 0x20, 0x13, 0xFE, 0x10, 0x20  ; 择
  db 0x00, 0x00, 0x00, 0x00, 0x7F, 0xFE, 0x60, 0x06, 0x60, 0x06, 0x60, 0x06, 0x67, 0xE6, 0x64, 0x26, 0x64, 0x26, 0x64, 0x26, 0x64, 0x26, 0x67, 0xE6, 0x60, 0x06, 0x60, 0x06, 0x60, 0x06, 0x7F, 0xFE  ; 回
  db 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x06, 0x00, 0x7F, 0xFE, 0x0C, 0x00, 0x08, 0x80, 0x18, 0x80, 0x10, 0x80, 0x3F, 0xFC, 0x00, 0x80, 0x00, 0x80, 0x7F, 0xFE, 0x00, 0x80, 0x00, 0x80  ; 车
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, 0x11, 0xFE, 0x10, 0x18, 0x7E, 0x18, 0x10, 0x18, 0x10, 0x18, 0x10, 0x18, 0x1E, 0x18, 0x78, 0x18, 0x50, 0x18, 0x10, 0x18, 0x10, 0x18, 0x10, 0x18  ; 打
  db 0x00, 0x00, 0x00, 0x00, 0x7F, 0xFE, 0x04, 0x30, 0x04, 0x30, 0x04, 0x30, 0x04, 0x30, 0x04, 0x30, 0x7F, 0xFE, 0x0C, 0x30, 0x0C, 0x30, 0x08, 0x30, 0x08, 0x30, 0x18, 0x30, 0x30, 0x30, 0x60, 0x30  ; 开
  db 0x00, 0x00, 0x00, 0x00, 0xFF, 0xF0, 0x00, 0x10, 0x00, 0x10, 0x60, 0x10, 0x60, 0x10, 0x60, 0x10, 0x7F, 0xF0, 0x60, 0x10, 0x60, 0x00, 0x60, 0x00, 0x60, 0x04, 0x60, 0x04, 0x60, 0x0C, 0x3F, 0xF8  ; 已
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x18, 0x3F, 0xE0, 0x01, 0x80, 0x7F, 0xFE, 0x01, 0x80, 0x1F, 0xF8, 0x11, 0x8C, 0x1F, 0xFC, 0x11, 0x8C, 0x11, 0x8C, 0x1F, 0xFC, 0x01, 0x80, 0x3F, 0xFC, 0x01, 0x80  ; 重
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x03, 0xC0, 0x06, 0x60, 0x0C, 0x30, 0x18, 0x18, 0x77, 0xEE, 0x40, 0x02, 0x3E, 0x7C, 0x22, 0x44, 0x22, 0x44, 0x22, 0x44, 0x22, 0x44, 0x3E, 0x44, 0x20, 0x5C  ; 命
  db 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x06, 0x00, 0x0F, 0xF0, 0x18, 0x20, 0x38, 0x20, 0x6C, 0x40, 0x46, 0xC0, 0x03, 0x80, 0x03, 0x00, 0x07, 0xFC, 0x1C, 0x04, 0x74, 0x04, 0x04, 0x04, 0x04, 0x04  ; 名
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x19, 0x80, 0x11, 0x80, 0x1F, 0xFC, 0x31, 0x80, 0x61, 0x80, 0x41, 0x00, 0x01, 0x80, 0x7F, 0xFE, 0x01, 0x80, 0x03, 0xC0, 0x06, 0x40, 0x04, 0x20, 0x18, 0x18  ; 失
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFC, 0x40, 0x84, 0x80, 0x94, 0xFC, 0x94, 0x88, 0x95, 0x88, 0x95, 0x88, 0x95, 0x90, 0x94, 0x90, 0x94, 0x50, 0xB4, 0x60, 0x20, 0x20, 0x28, 0x70, 0x4C, 0xD8  ; 败
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x3C, 0x80, 0x58, 0x80, 0x18, 0xFE, 0x19, 0x30, 0x7F, 0x10, 0x1A, 0x10, 0x18, 0x94, 0x3C, 0x94, 0x3E, 0x92, 0x59, 0x92, 0x59, 0x12, 0x1B, 0x12, 0x18, 0x10  ; 称
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x11, 0x00, 0x09, 0x00, 0x01, 0x00, 0x7F, 0xFC, 0x03, 0x04, 0x02, 0x04, 0x02, 0x04, 0x06, 0xC4, 0x04, 0x64, 0x0C, 0x24, 0x08, 0x04, 0x18, 0x04, 0x30, 0x0C  ; 为
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x80, 0x7F, 0xFE, 0x46, 0x42, 0x46, 0x42, 0x04, 0x40, 0x0C, 0x42, 0x38, 0x7C, 0x20, 0x00, 0x00, 0x00, 0x1F, 0xFC, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80  ; 空
  db 0x00, 0x00, 0x00, 0x00, 0x03, 0xFE, 0x7C, 0x20, 0x10, 0x60, 0x11, 0xFC, 0x11, 0x04, 0x11, 0x24, 0x11, 0x24, 0x11, 0x24, 0x11, 0x24, 0x1D, 0x24, 0x71, 0x24, 0x00, 0x50, 0x00, 0xCC, 0x03, 0x86  ; 项
  db 0x00, 0x00, 0x00, 0x00, 0x7F, 0xFE, 0x00, 0x00, 0x00, 0x00, 0x1F, 0xF8, 0x10, 0x08, 0x10, 0x08, 0x10, 0x08, 0x10, 0x08, 0x1F, 0xF8, 0x00, 0x10, 0x04, 0x30, 0x04, 0x20, 0x04, 0x00, 0x7F, 0xFE  ; 豆
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x08, 0x00, 0x1F, 0xFC, 0x10, 0x04, 0x30, 0x04, 0x7F, 0xC4, 0x40, 0xC4, 0x00, 0xC4, 0x00, 0xC4, 0x1F, 0xC4, 0x10, 0x0C, 0x10, 0x38, 0x10, 0x02, 0x10, 0x02  ; 包
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x11, 0xF8, 0x11, 0x08, 0x79, 0xF8, 0x30, 0x00, 0x13, 0xDE, 0x12, 0x52, 0x12, 0x52, 0x3B, 0xDE, 0x70, 0x20, 0x70, 0x20, 0x17, 0xFE, 0x10, 0xF0, 0x11, 0xA8  ; 操
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x80, 0x08, 0x80, 0x11, 0xFE, 0x11, 0x40, 0x32, 0x40, 0x76, 0x40, 0x54, 0x7E, 0x10, 0x40, 0x10, 0x40, 0x10, 0x40, 0x10, 0x7E, 0x10, 0x40, 0x10, 0x40  ; 作
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x0F, 0xE0, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00, 0x08, 0x00  ; 上
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x08, 0x40, 0x10, 0x40, 0x7E, 0x7E, 0x42, 0x82, 0x42, 0x82, 0x43, 0x82, 0x62, 0x42, 0x7E, 0x62, 0x42, 0x36, 0x42, 0x16, 0x42, 0x04, 0x62, 0x04, 0x7E, 0x04  ; 的
  db 0x00, 0x00, 0x00, 0x00, 0x7F, 0xFE, 0x60, 0x06, 0x42, 0x06, 0x47, 0xF6, 0x4E, 0x26, 0x53, 0xC6, 0x43, 0xC6, 0x7E, 0x7E, 0x53, 0x06, 0x40, 0xC6, 0x46, 0x06, 0x41, 0xE6, 0x40, 0x06, 0x7F, 0xFE  ; 图
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x7F, 0x8C, 0x13, 0x18, 0x13, 0x30, 0x13, 0x20, 0x13, 0x02, 0x13, 0x04, 0x7F, 0x88, 0x13, 0x30, 0x13, 0x20, 0x33, 0x02, 0x23, 0x06, 0x23, 0x0C, 0x23, 0x18  ; 形
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0xFF, 0xFC, 0x03, 0x00, 0x7F, 0xF8, 0x00, 0x00, 0xFF, 0xFC, 0x80, 0x04, 0xBF, 0xF4, 0x00, 0x00, 0x1F, 0xC0, 0x10, 0x40, 0x10, 0x40, 0x30, 0x44  ; 壳
  db 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x3C, 0x7C, 0x30, 0x04, 0x20, 0x04, 0x3E, 0x7C, 0x20, 0x04, 0x3F, 0xFC, 0x00, 0x00, 0x11, 0x48, 0x17, 0x28, 0x11, 0x08, 0x1D, 0x48, 0x15, 0x28, 0x11, 0x08  ; 鼠
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x00, 0x11, 0xFC, 0x10, 0x00, 0x7E, 0x00, 0x10, 0x00, 0x39, 0xFE, 0x3C, 0x20, 0x34, 0x20, 0x50, 0xA4, 0x51, 0xA4, 0x11, 0x26, 0x11, 0x22, 0x12, 0x22  ; 标
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x0F, 0x84, 0x7C, 0x0C, 0x08, 0x98, 0x25, 0xA0, 0x25, 0x00, 0x04, 0x04, 0x04, 0x08, 0x7F, 0xB0, 0x0E, 0x20, 0x1F, 0x02, 0x15, 0x06, 0x24, 0x8C, 0x44, 0x18  ; 彩
  db 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x0F, 0xE0, 0x18, 0x40, 0x30, 0xC0, 0x7F, 0xFC, 0x71, 0x84, 0x10, 0x84, 0x10, 0x84, 0x11, 0x84, 0x1F, 0xFC, 0x10, 0x04, 0x10, 0x00, 0x10, 0x02, 0x10, 0x02  ; 色
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x08, 0x1C, 0x0B, 0xF0, 0x1A, 0x20, 0x10, 0x20, 0x30, 0x20, 0x70, 0x20, 0x50, 0x20, 0x17, 0xFE, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20  ; 任
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x3F, 0xFC, 0x0C, 0x30, 0x04, 0x20, 0x7F, 0xFE, 0x00, 0x00, 0x1F, 0xF8, 0x10, 0x08, 0x1F, 0xF8, 0x10, 0x08, 0x1F, 0xF8, 0x01, 0x00, 0x14, 0x88, 0x24, 0x04  ; 意
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0xFE, 0x10, 0x06, 0x00, 0x46, 0x60, 0x46, 0x60, 0x46, 0x6F, 0xF6, 0x60, 0xC6, 0x61, 0xC6, 0x63, 0x46, 0x66, 0x46, 0x6C, 0x46, 0x60, 0x46, 0x61, 0xC6  ; 闭
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x21, 0x8C, 0x11, 0x88, 0x19, 0x88, 0x09, 0x90, 0x01, 0x80, 0x3F, 0xFC, 0x00, 0x04, 0x00, 0x04, 0x00, 0x04, 0x1F, 0xFC, 0x00, 0x04, 0x00, 0x04, 0x00, 0x04  ; 当
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x10, 0x08, 0x10, 0x0C, 0x30, 0x7F, 0xFE, 0x00, 0x00, 0x00, 0x00, 0x3F, 0x24, 0x21, 0x24, 0x3F, 0x24, 0x21, 0x24, 0x21, 0x24, 0x3F, 0x24, 0x21, 0x24, 0x21, 0x04  ; 前
  db 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x02, 0x00, 0x03, 0xFC, 0x03, 0x00, 0x02, 0x00, 0x3F, 0xF0, 0x20, 0x10, 0x20, 0x10, 0x20, 0x10, 0x20, 0x10, 0x3F, 0xF0, 0x00, 0x00, 0x20, 0x98, 0x44, 0x88  ; 点
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x80, 0x01, 0x80, 0x01, 0x80, 0x3F, 0xFC, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80, 0x7F, 0xFE, 0x01, 0x80, 0x01, 0x80, 0x31, 0x8C, 0x31, 0x8C, 0x31, 0x8C, 0x31, 0x8C  ; 击
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x30, 0x00, 0x33, 0xFE, 0x30, 0x42, 0x32, 0x42, 0x7C, 0x42, 0x70, 0x42, 0x30, 0x42, 0x30, 0x42, 0x32, 0x42, 0x32, 0xC2, 0x1E, 0x86, 0x01, 0x86, 0x01, 0x04  ; 切
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x10, 0x80, 0x11, 0xF8, 0x13, 0x18, 0x7F, 0xFC, 0x13, 0x24, 0x13, 0x24, 0x13, 0x24, 0x1B, 0x24, 0x7B, 0x24, 0x77, 0xFE, 0x10, 0x60, 0x10, 0xD0, 0x11, 0x88  ; 换
  db 0x00, 0x00, 0x00, 0x00, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80, 0x3F, 0xFC, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84, 0x21, 0x84, 0x3F, 0xFC, 0x21, 0x84, 0x01, 0x80, 0x01, 0x80, 0x01, 0x80  ; 中
  db 0x00, 0x00, 0x00, 0x00, 0x10, 0x40, 0x10, 0x40, 0x10, 0xFC, 0x11, 0x8C, 0x7F, 0xC8, 0x12, 0x58, 0x18, 0x30, 0x3C, 0x70, 0x34, 0xCC, 0x37, 0x86, 0x51, 0xFC, 0x51, 0x04, 0x11, 0x04, 0x11, 0x04  ; 格
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x13, 0xF8, 0x10, 0x88, 0x20, 0x88, 0x24, 0x98, 0x4C, 0x90, 0x78, 0x9E, 0x10, 0xC4, 0x30, 0xC4, 0x7D, 0xE4, 0x61, 0x28, 0x01, 0x38, 0x1F, 0x18, 0x72, 0x2C  ; 级
  db 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x33, 0xFC, 0x18, 0x00, 0x00, 0x00, 0x60, 0x00, 0x37, 0xFE, 0x00, 0xC0, 0x00, 0x80, 0x70, 0x88, 0x11, 0x0C, 0x11, 0x1C, 0x17, 0xFE, 0x10, 0x02, 0x7C, 0x00  ; 运
  db 0x00, 0x00, 0x00, 0x00, 0x08, 0x00, 0x19, 0xFE, 0x30, 0x00, 0x60, 0x00, 0x4C, 0x00, 0x08, 0x00, 0x1B, 0xFE, 0x30, 0x08, 0x70, 0x08, 0x50, 0x08, 0x10, 0x08, 0x10, 0x08, 0x10, 0x08, 0x10, 0x08  ; 行

; ---- 16x16 icons (0 = transparent) ----
  db 0x18, 0x60, 0x1B, 0xFC, 0x1A, 0xF4, 0x3E, 0xF4, 0x3C, 0xB0, 0x19, 0xB6, 0x1F, 0x1C, 0x7C, 0x00, 0x3B, 0xFC, 0x1B, 0xFC, 0x18, 0x60, 0x18, 0x60, 0x3B, 0xFE, 0x33, 0xFE, 0x00, 0x00, 0x00, 0x00  ; 控
  db 0x00, 0x00, 0x14, 0x04, 0x34, 0x34, 0x3F, 0xB4, 0x3F, 0xB4, 0x24, 0x34, 0x3F, 0xB4, 0x3F, 0xB4, 0x04, 0x34, 0x3F, 0xB4, 0x34, 0xB4, 0x34, 0x84, 0x34, 0x84, 0x35, 0x9C, 0x04, 0x1C, 0x00, 0x00  ; 制
  db 0x00, 0x00, 0x3F, 0xFC, 0x3F, 0xFC, 0x01, 0x00, 0x3F, 0xFC, 0x3F, 0xFC, 0x36, 0x4C, 0x37, 0xCC, 0x36, 0x4C, 0x37, 0xCC, 0x36, 0x4C, 0x3F, 0xFC, 0x3F, 0xFC, 0x30, 0x0C, 0x00, 0x00, 0x00, 0x00  ; 面
  db 0x18, 0x00, 0x19, 0xFC, 0x19, 0xFC, 0x3F, 0x80, 0x3F, 0xF8, 0x19, 0xFC, 0x1D, 0xCC, 0x1D, 0xCC, 0x3F, 0xE8, 0x39, 0xB8, 0x39, 0x30, 0x1B, 0x78, 0x1B, 0xEE, 0x1A, 0x44, 0x00, 0x00, 0x00, 0x00  ; 板
  db 0x00, 0x00, 0x1F, 0xF8, 0x18, 0x18, 0x1F, 0xF8, 0x18, 0x18, 0x18, 0x18, 0x1F, 0xF8, 0x02, 0x40, 0x32, 0x4C, 0x1A, 0x58, 0x1A, 0x58, 0x02, 0x40, 0x7F, 0xFE, 0x7F, 0xFE, 0x00, 0x00, 0x00, 0x00  ; 显
  db 0x00, 0x00, 0x1F, 0xF8, 0x1F, 0xF8, 0x00, 0x00, 0x3F, 0xFC, 0x3F, 0xFC, 0x01, 0x80, 0x09, 0x90, 0x19, 0x98, 0x19, 0x98, 0x31, 0x8C, 0x71, 0x8C, 0x07, 0x88, 0x07, 0x00, 0x00, 0x00, 0x00, 0x00  ; 示
  db 0x1F, 0xF8, 0x1D, 0xB8, 0x1F, 0xF8, 0x19, 0x98, 0x1F, 0xF8, 0x01, 0x80, 0x1F, 0xF8, 0x01, 0x80, 0x3F, 0xFC, 0x00, 0x00, 0x1A, 0xD8, 0x32, 0x4C, 0x32, 0x6C, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00  ; 黑
  db 0x01, 0x80, 0x03, 0x80, 0x1F, 0xF8, 0x1F, 0xF8, 0x10, 0x08, 0x10, 0x08, 0x10, 0x08, 0x1F, 0xF8, 0x1F, 0xF8, 0x10, 0x08, 0x10, 0x08, 0x1F, 0xF8, 0x1F, 0xF8, 0x10, 0x08, 0x00, 0x00, 0x00, 0x00  ; 白
  db 0x3D, 0xFC, 0x05, 0xFC, 0x35, 0x8C, 0x25, 0xEC, 0x25, 0xB8, 0x2D, 0x98, 0x3F, 0x98, 0x07, 0xB8, 0x0F, 0xEC, 0x7F, 0xE4, 0x45, 0x80, 0x05, 0xFE, 0x1D, 0xFE, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00  ; 驱
  db 0x00, 0x20, 0x3F, 0x20, 0x00, 0x20, 0x00, 0xFC, 0x00, 0xFC, 0x3F, 0x24, 0x18, 0x64, 0x1A, 0x64, 0x13, 0x64, 0x33, 0x6C, 0x3F, 0x4C, 0x38, 0xCC, 0x01, 0xFC, 0x00, 0xB8, 0x00, 0x00, 0x00, 0x00  ; 动
  db 0x00, 0x00, 0x04, 0x00, 0x7F, 0xFC, 0x29, 0x8C, 0x09, 0x8C, 0x3F, 0xFC, 0x3E, 0x00, 0x18, 0x00, 0x1D, 0xFC, 0x3E, 0x20, 0x28, 0x20, 0x69, 0xFC, 0x08, 0x20, 0x0B, 0xFE, 0x08, 0x00, 0x00, 0x00  ; 程
  db 0x00, 0x80, 0x1F, 0xFC, 0x1F, 0xFC, 0x10, 0x00, 0x17, 0xF8, 0x10, 0x38, 0x13, 0xE0, 0x10, 0xE0, 0x37, 0xFC, 0x30, 0xCC, 0x30, 0xD8, 0x30, 0xC0, 0x23, 0xC0, 0x23, 0xC0, 0x00, 0x00, 0x00, 0x00  ; 序
  db 0x03, 0x04, 0x33, 0x04, 0x1A, 0x34, 0x17, 0xF4, 0x20, 0xB4, 0x35, 0xB4, 0x17, 0xB4, 0x03, 0xB4, 0x11, 0x34, 0x1B, 0xB4, 0x12, 0xB4, 0x36, 0xC4, 0x2C, 0x84, 0x00, 0x1C, 0x00, 0x00, 0x00, 0x00  ; 浏
  db 0x06, 0x60, 0x36, 0x40, 0x36, 0xFC, 0x36, 0xD0, 0x37, 0x98, 0x06, 0x10, 0x1F, 0xF8, 0x1F, 0xF8, 0x19, 0x98, 0x19, 0x98, 0x19, 0xD8, 0x07, 0xC4, 0x3E, 0xC4, 0x18, 0x7C, 0x00, 0x00, 0x00, 0x00  ; 览
ic_logo:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,10,10,10,10,10, 0, 0, 8, 8, 8, 8, 8, 0, 0
    db  0, 0,10,10,10,10,10, 0, 0, 8, 8, 8, 8, 8, 0, 0
    db  0, 0,10,10,10,10,10, 0, 0, 8, 8, 8, 8, 8, 0, 0
    db  0, 0,10,10,10,10,10, 0, 0, 8, 8, 8, 8, 8, 0, 0
    db  0, 0,10,10,10,10,10, 0, 0, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,13,13,13,13,13, 0, 0,11,11,11,11,11, 0, 0
    db  0, 0,13,13,13,13,13, 0, 0,11,11,11,11,11, 0, 0
    db  0, 0,13,13,13,13,13, 0, 0,11,11,11,11,11, 0, 0
    db  0, 0,13,13,13,13,13, 0, 0,11,11,11,11,11, 0, 0
    db  0, 0,13,13,13,13,13, 0, 0,11,11,11,11,11, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_files:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,11,11,11,11,11, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,11,11,11,11,11,11,11,11,11,11,11,11, 0, 0
    db  0, 0,11,11,11,11,11,11,11,11,11,11,11,11, 0, 0
    db  0, 0,15,15,15,15,15,15,15,15,15,15,15,15, 0, 0
    db  0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0

ic_pc:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0,15,15,15,15,15,15,15,15,15,15,15,15,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15,15,15,15,15,15,15,15,15,15,15,15,15, 0, 0
    db  0, 0, 0, 0, 0, 0,15,15, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0,15,15, 0, 0, 0, 0, 0, 0, 0, 0
    db  0,15,15,15,15,15,15,15,15,15,15,15,15,15, 0, 0
    db  0,15, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8,14,14, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15, 8,14,14, 8, 8, 8, 8, 8, 8, 8, 8,15, 0, 0
    db  0,15,15,15,15,15,15,15,15,15,15,15,15,15, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_bin:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0,15,15,15,15,15,15,15,15, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8,15, 8, 8, 8, 8, 8, 8, 8, 8,15, 8, 0, 0
    db  0, 0, 8, 8,15, 8, 8, 8, 8, 8, 8,15, 8, 8, 0, 0
    db  0, 0, 8, 8, 8,15, 8, 8, 8, 8,15, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0
    db  0, 0, 0, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_game:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0, 0
    db  0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0
    db  0, 0, 4, 4,14,14, 4, 4, 4, 4,11,11, 4, 4, 0, 0
    db  0, 0, 4, 4, 4,14, 4, 4, 4, 4,11, 4, 4, 4, 0, 0
    db  0, 0, 4, 4,14,14, 4, 4, 4, 4,11,11, 4, 4, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0
    db  0, 0, 0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_word:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,15,15,15,15,15,15,15,15,15,15,15, 0, 0, 0
    db  0, 0,15,15,15,15,15,15,15,15,15,15,15, 0, 0, 0
    db  0, 0,15,15, 1,15, 1,15, 1,15,15,15,15, 0, 0, 0
    db  0, 0,15,15, 1, 1, 1, 1, 1,15,15,15,15, 0, 0, 0
    db  0, 0,15,15, 1, 1, 1, 1, 1,15,15,15,15, 0, 0, 0
    db  0, 0,15,15, 1, 1, 1, 1, 1,15,15,15,15, 0, 0, 0
    db  0, 0,15,15, 1,15, 1,15, 1,15,15,15,15, 0, 0, 0
    db  0, 0,15,15,15,15,15,15,15,15,15,15,15, 0, 0, 0
    db  0, 0,15, 1, 1, 1, 1, 1, 1, 1, 1, 1,15, 0, 0, 0
    db  0, 0,15, 1, 1, 1, 1, 1, 1, 1, 1, 1,15, 0, 0, 0
    db  0, 0,15, 1, 1, 1, 1, 1, 1, 1, 1, 1,15, 0, 0, 0
    db  0, 0,15,15,15,15,15,15,15,15,15,15,15, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_ppt:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0,12,12,12,12,12,12,12,12,12,12,12, 0, 0, 0
    db  0, 0,12,15,15,15,15,15,15,15,15,15,12, 0, 0, 0
    db  0, 0,12,15, 4,15,15,15,15,15, 4,15,12, 0, 0, 0
    db  0, 0,12,15,15, 4,15,15,15, 4,15,15,12, 0, 0, 0
    db  0, 0,12,15,15,15, 4,15, 4,15,15,15,12, 0, 0, 0
    db  0, 0,12,15,15,15,15, 4,15,15,15,15,12, 0, 0, 0
    db  0, 0,12,15,15,15, 4,15, 4,15,15,15,12, 0, 0, 0
    db  0, 0,12,15,15, 4,15,15,15, 4,15,15,12, 0, 0, 0
    db  0, 0,12,15, 4,15,15,15,15,15, 4,15,12, 0, 0, 0
    db  0, 0,12,15,15,15,15,15,15,15,15,15,12, 0, 0, 0
    db  0, 0,12,12,12,12,12,12,12,12,12,12,12, 0, 0, 0
    db  0, 0, 0,12,12, 0, 0, 0, 0, 0,12,12, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_clock:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 3, 3, 3, 0, 3, 3, 3, 0, 0, 0, 0
    db  0, 0, 0, 0, 3, 3, 3, 3, 3, 3, 3, 3, 3, 0, 0, 0
    db  0, 0, 0, 3, 3, 3, 3, 3, 0, 3, 3, 3, 3, 3, 0, 0
    db  0, 0, 3, 3, 3, 3, 3, 3, 0, 3, 3, 3, 3, 3, 3, 0
    db  0, 0, 3, 3, 3, 3, 3, 3, 0, 3, 3, 3, 3, 3, 3, 0
    db  0, 0, 3, 3, 3, 3, 3, 3, 0, 3, 3, 3, 3, 3, 3, 0
    db  0, 0, 0, 3, 3, 3, 3, 3,10, 0, 3, 3, 3, 0, 0, 3
    db  0, 0, 3, 3, 3, 3, 3, 3, 3, 3, 0, 0, 3, 3, 3, 0
    db  0, 0, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 0
    db  0, 0, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 0
    db  0, 0, 0, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 0, 0
    db  0, 0, 0, 0, 3, 3, 3, 3, 0, 3, 3, 3, 3, 0, 0, 0
    db  0, 0, 0, 0, 0, 3, 3, 3, 0, 3, 3, 3, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0
ic_lang:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 3, 3, 3, 3, 3, 3, 3, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 3, 3, 3, 3, 3, 3, 3, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 6, 3, 6, 3, 6, 3, 3, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 6, 3, 6, 3, 6, 3, 3, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 3, 3, 3, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 3, 3, 3, 3, 3, 0,13,13,13,13,13,13,13,13, 0
    db  0, 0, 0, 0, 0, 0, 0,13,13,13,13,13,13,13,13, 0
    db  0, 0, 3, 3, 0, 0, 0,13,13, 3,13, 3,13, 3,13, 0
    db  0, 0, 0, 0, 0, 0, 0,13,13, 3,13, 3,13, 3,13, 0
    db  0, 0, 0, 0, 0, 0, 0,13,13, 3,13, 3,13, 3,13, 0
    db  0, 0, 0, 0, 0, 0, 0,13,13,13,13,13,13,13,13, 0
    db  0, 0, 0, 0, 0, 0, 0,13,13,13,13,13,13,13,13, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,13,13, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_web:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 3, 3, 3, 3, 3, 3, 6, 0, 0, 0, 0
    db  0, 0, 0, 6, 3, 3, 3, 6, 6, 3, 3, 3, 6, 0, 0, 0
    db  0, 0, 6, 3, 3, 3, 6, 3, 3, 6, 3, 3, 3, 6, 0, 0
    db  0, 0, 6, 3, 6, 6, 6, 6, 6, 6, 6, 6, 3, 6, 0, 0
    db  0, 6, 3, 3, 6, 3, 3, 6, 6, 3, 3, 6, 3, 3, 6, 0
    db  0, 6, 3, 6, 6, 3, 3, 6, 6, 3, 3, 6, 6, 3, 6, 0
    db  0, 6, 3, 6, 6, 3, 3, 6, 6, 3, 3, 6, 6, 3, 6, 0
    db  0, 6, 3, 3, 6, 3, 3, 6, 6, 3, 3, 6, 3, 3, 6, 0
    db  0, 0, 6, 3, 6, 6, 6, 6, 6, 6, 6, 6, 3, 6, 0, 0
    db  0, 0, 6, 3, 3, 3, 6, 3, 3, 6, 3, 3, 3, 6, 0, 0
    db  0, 0, 0, 6, 3, 3, 3, 6, 6, 3, 3, 3, 6, 0, 0, 0
    db  0, 0, 0, 0, 6, 3, 3, 3, 3, 3, 3, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_cpl:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 3, 2, 2, 2, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 3, 2, 2, 2, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 2, 2, 4, 0, 0
    db  0, 0, 4, 3, 3, 3, 3, 3, 3, 3, 3, 2, 2, 4, 0, 0
    db  0, 0, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_setup:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0
    db  0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 3, 3, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 3, 3, 7, 7, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 3, 3, 3, 3, 7, 7, 7, 7, 0, 0
    db  0, 0, 7, 7, 7, 7, 3, 3, 3, 3, 7, 7, 7, 7, 0, 0
    db  0, 0, 0, 7, 7, 7, 7, 7, 7, 7, 7, 7, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
ic_about:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 6, 0, 0, 0
    db  0, 0, 0, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 0, 0
    db  0, 0, 6, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 6, 0
    db  0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 0
    db  0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 6, 0
    db  0, 6, 6, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 6, 6
    db  0, 0, 6, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 6, 0
    db  0, 0, 6, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 6, 0
    db  0, 0, 6, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 6, 0
    db  0, 0, 0, 6, 6, 6, 6, 3, 3, 6, 6, 6, 6, 6, 0, 0
    db  0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 6, 6, 0, 0, 0
    db  0, 0, 0, 0, 0, 6, 6, 6, 6, 6, 6, 6, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0
ic_exit:
    db  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0,10, 0, 0, 0, 0, 0, 0, 0
    db  0, 0, 0, 0, 0,10,10, 3, 3,10,10,10, 0, 0, 0, 0
    db  0, 0, 0, 0,10,10,10, 3, 3,10,10,10,10, 0, 0, 0
    db  0, 0, 0,10,10,10,10, 3, 3, 3,10,10,10,10, 0, 0
    db  0, 0,10,10,10,10, 3, 3, 3, 3, 3,10,10,10,10, 0
    db  0, 0,10,10,10, 3,10, 3, 3,10,10, 3,10,10,10, 0
    db  0, 0,10,10, 3, 3,10, 3, 3,10,10, 3, 3,10,10, 0
    db  0,10,10,10, 3, 3,10,10,10,10,10, 3, 3,10,10,10
    db  0, 0,10,10,10,10,10,10,10,10,10,10,10,10,10, 0
    db  0, 0,10,10,10,10,10,10,10,10,10,10,10,10,10, 0
    db  0, 0,10,10,10,10,10,10,10,10,10,10,10,10,10, 0
    db  0, 0, 0,10,10,10,10,10,10,10,10,10,10,10, 0, 0
    db  0, 0, 0, 0,10,10,10,10,10,10,10,10,10, 0, 0, 0
    db  0, 0, 0, 0, 0,10,10,10,10,10,10,10, 0, 0, 0, 0
    db  0, 0, 0, 0, 0, 0, 0, 0,10, 0, 0, 0, 0, 0, 0, 0
icon_tab:   dw ic_logo, ic_files, ic_clock, ic_lang, ic_about, ic_exit
desk_tab:   dw ic_files, ic_pc, ic_bin, ic_word, ic_ppt, ic_game, ic_cpl, ic_clock, ic_web, ic_exit
lbl_tab:    db 3, 38, 39, 36, 37, 40, 30, 5, 33, 7

; ---- strings kept in English only ----
s_x:            db 'x', 0
s_start:        db 'Start', 0
s_unact:        db 'NOT ACTIVATED', 0
s_val_en:       db 'English', 0
s_val_zh:       db 'Chinese', 0
s_val_on:       db 'On', 0
s_val_off:      db 'Off', 0
s_val_mono:     db 'Mono', 0
s_val_act:      db 'ACTIVATED', 0
s_val_noact:    db 'NOT ACTIVE', 0
s_act_stat:     db 'Status:', 0
s_act_key:      db 'Product key:', 0
s_act_hint:     db 'Enter:check   ESC:back', 0
s_act_ok:       db 'Permanent activation OK', 0
s_act_180:     db 'Activated for 180 days', 0
s_kpre:        db 'DBOS', 0
s_k1:          db '1145', 0
s_k2:          db '1234', 0
s_k3:          db '7891', 0
s_rem:         db 'LEFT 000D', 0
mdays:         dw 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334
s_act_bad:      db 'Invalid key', 0
s_cpl_disp:     db 'Display', 0
s_cpl_lang:     db 'Language', 0
s_val_color:    db 'Color', 0
s_val_enter:    db 'Enter >', 0
e_cpl_t:        db 'Control', 0
e_cpl_s:        db 'Panel', 0
z_cpl_s:        db 0xBF,0xC0, 0
e_cplw_t:       db 'Control Panel', 0
z_cpl_t:        db 0xBD,0xBE,0xBF,0xC0, 0
e_drv_t:        db 'Drivers', 0
z_drv_t:        db 0xC5,0xC6,0xC7,0xC8, 0
s_d0:           db 'Display    : VGA 16 colour', 0
s_d1:           db 'Keyboard   : BIOS int 16h', 0
s_d2:           db 'Mouse      : PS/2 3-byte', 0
s_d3:           db 'Disk       : int 13h + LBA', 0
s_d4:           db 'FileSystem : FAT12 r/w', 0
s_d5:           db 'Font       : 8x13 + CJK16', 0
s_d6:           db 'Network    : ', 0
s_d7:           db '  MAC       : ', 0
s_d8:           db '  ARP      : ', 0
s_arp_ok:       db 'reply ok', 0
s_arp_no:       db 'no reply', 0
s_d9:           db '  PING     : ', 0
s_ping_ok:      db 'echo ok', 0
s_ping_no:      db 'timeout', 0
s_ping_na:      db 'no arp', 0
s_arp_na:       db 'n/a', 0
s_nic_rtl:      db 'RTL8139', 0
s_nic_ne2k:     db 'NE2000 ISA', 0
s_nic_pcnet:    db 'PCNET32', 0
s_nic_none:     db 'no NIC found', 0
e_web_t:        db 'Web', 0
z_web_t:        db 0xC9,0xCA, 0
s_dbosp:        db 'dbos:', 0
s_dboshome:     db 'dbos:home', 0
s_aboutw:       db 'about', 0
s_featw:        db 'feat', 0
s_downw:        db 'down', 0
s_histw:        db 'hist', 0
s_helpw:        db 'help', 0
s_httpw:        db 'http', 0
s_www:          db 'www.', 0
s_page_home:
    db 'DBOS 2000b  OFFICIAL SITE',13,10
    db '=======================',13,10
    db '16-bit standalone system.',13,10
    db 'No DOS, no Linux. Boot,',13,10
    db 'FAT12, GUI, font, icons,',13,10
    db 'browser and an office',13,10
    db 'suite are all own code',13,10
    db 'from the first byte.',13,10
    db '',13,10
    db 'VERSION 2000 BUILD 76800',13,10
    db '  kernel 34803 B',13,10
    db '  image  1 474 560 B',13,10
    db '',13,10
    db 'WHATS NEW IN 98',13,10
    db '  DBOS Word: text editor',13,10
    db '  that saves WORD.TXT',13,10
    db '  through real FAT12',13,10
    db '  cluster write-back.',13,10
    db '  DBOS PowerPoint: reads',13,10
    db '  SLIDE.DPS, arrows flip',13,10
    db '  the slides.',13,10
    db '',13,10
    db 'PAGES',13,10
    db '  dbos:feat  seven things',13,10
    db '  dbos:down  download, md5',13,10
    db '  dbos:hist  version list',13,10
    db '  dbos:help  keys',13,10
    db 0
s_page_feat:
    db 'SEVEN THINGS, ALL OWN CODE',13,10
    db '==========================',13,10
    db '1 BOOT  512 byte boot sect',13,10
    db '  int 13h AH=41h ext read',13,10
    db '  first, CHS as fallback.',13,10
    db '  Same image boots from',13,10
    db '  floppy, hdd and cdrom.',13,10
    db '',13,10
    db '2 FAT12 own BPB parsing,',13,10
    db '  root dir walk, read,',13,10
    db '  rename and write back.',13,10
    db '  LANG.CFG holds language',13,10
    db '  and activation in 4 B.',13,10
    db '',13,10
    db '3 GUI   16 colour VGA and',13,10
    db '  own window manager,',13,10
    db '  3 buttons on the title',13,10
    db '  bar, start menu 6 items.',13,10
    db '',13,10
    db '4 FONT  8x13 ASCII plus',13,10
    db '  16x16 CJK, 75 glyphs,',13,10
    db '  bilingual string table.',13,10
    db '',13,10
    db '5 NET   PCI config scan,',13,10
    db '  MAC read straight from',13,10
    db '  BAR0 io port.',13,10
    db '',13,10
    db '6 WEB   address bar plus a',13,10
    db '  13 line view area,',13,10
    db '  dbos: pages work offline,',13,10
    db '  http:// says no stack.',13,10
    db '',13,10
    db '7 OFFICE DBOS Word edits',13,10
    db '  WORD.TXT and writes it',13,10
    db '  back cluster by cluster,',13,10
    db '  PowerPoint flips pages',13,10
    db '  of SLIDE.DPS.',13,10
    db 0
s_page_down:
    db 'DOWNLOAD',13,10
    db '========',13,10
    db 'IMG  1 474 560 B  (1.44M)',13,10
    db '  3e131826c83d0d098961',13,10
    db '  43a57ebbde4e',13,10
    db '  floppy or hard disk,',13,10
    db '  settings are saved.',13,10
    db '',13,10
    db 'ISO  2 025 472 B',13,10
    db '  473d7fdfe85a9af6a248',13,10
    db '  ec617b490c0d',13,10
    db '  cdrom, 5 s to desktop,',13,10
    db '  changes are not saved.',13,10
    db '',13,10
    db 'ZIP  all of the above',13,10
    db '  96bac3dd02079b03cf6e',13,10
    db '  b1b569c0c907',13,10
    db '',13,10
    db 'ACTIVATION',13,10
    db '  DBOS1145  permanent',13,10
    db '  DBOS7891  permanent',13,10
    db '  DBOS1234  180 days',13,10
    db 0
s_page_hist:
    db 'VERSION HISTORY',13,10
    db '===============',13,10
    db '0.0.1  DBDOS floppy inst',13,10
    db 'DR1    Chinese glyphs,',13,10
    db '       default English',13,10
    db 'DR2    window 3 buttons,',13,10
    db '       snake game',13,10
    db 'SA 1.x own boot sector,',13,10
    db '       no DOS anymore',13,10
    db '3.1    icons, start menu,',13,10
    db '       bootable cdrom',13,10
    db '3.2.x  setup at boot,',13,10
    db '       activation codes',13,10
    db '95     control panel',13,10
    db '95s    NIC probe, browser',13,10
    db '95n    activation lock,',13,10
    db '       10 s boot splash',13,10
    db '98     DBOS Word and',13,10
    db '       DBOS PowerPoint',13,10
    db 0
s_page_about:
    db 'ABOUT DBOS 2000b',13,10
    db '=============',13,10
    db '16-bit standalone system.',13,10
    db 'No DOS. BIOS only.',13,10
    db '',13,10
    db 'Boot  : own boot sector',13,10
    db 'Disk  : own FAT12 driver (LBA)',13,10
    db 'GUI   : own window manager',13,10
    db 'Font  : 8x13 ASCII + 16x16 CJK',13,10
    db 'Icons : 16x16 palette art',13,10
    db '',13,10
    db 'DouBao Operating System',13,10
    db 0
s_page_help:
    db 'HELP',13,10
    db '====',13,10
    db 'Up/Down   move selection',13,10
    db 'Enter     open item',13,10
    db 'F10       start menu',13,10
    db 'ESC       go back',13,10
    db '',13,10
    db 'In the browser: type address,',13,10
    db 'Enter loads it, Backspace deletes',13,10
    db 'one character.',13,10
    db '',13,10
    db 'Files: 8.3 names in the root dir.',13,10
    db 'Try README.TXT or NOTES.TXT.',13,10
    db 0
s_page_net:
    db 'NO NETWORK',13,10
    db '==========',13,10
    db 'DBOS 95 has no NIC driver and no',13,10
    db 'TCP/IP stack yet, so real web',13,10
    db 'pages cannot be loaded.',13,10
    db '',13,10
    db 'Planned for DBOS 64:',13,10
    db '  - E1000 / RTL8139 driver',13,10
    db '  - ARP + IPv4 + TCP + DNS',13,10
    db '  - HTML to text renderer',13,10
    db '',13,10
    db 'Meanwhile try: dbos:help',13,10
    db 0
s_page_nofile:
    db 'FILE NOT FOUND',13,10
    db '==============',13,10
    db 'That name is not in the root',13,10
    db 'directory.',13,10
    db '',13,10
    db 'Use 8.3 names, for example:',13,10
    db '  README.TXT',13,10
    db '  NOTES.TXT',13,10
    db '',13,10
    db 'Backspace to edit, or type',13,10
    db 'dbos:help for instructions.',13,10
    db 0
cpl_lbl_tab:    dw s_cpl_disp, s_cpl_lang, e_drv_t
drv_tab:        dw s_d0, s_d1, s_d2, s_d3, s_d4, s_d5, s_d6, s_d7, s_d8, s_d9
s_act_ro:       db 'OK, but CD is read-only', 0
s_sp_l0:        db 'Language', 0
s_sp_l1:        db 'Color mode', 0
s_sp_l2:        db 'Mouse', 0
s_sp_l3:        db 'Activation', 0
s_lbl_setup:    db 'Setup', 0
s_lbl_word:     db 'Word', 0
s_lbl_ppt:      db 'PPT', 0
s_lbl_pc:       db 'PC', 0
s_lbl_bin:      db 'Bin', 0
s_lbl_game:     db 'Game', 0
s_pc_t:         db 'My Computer', 0
s_bin_t:        db 'Recycle Bin', 0
s_game_t:       db 'Game', 0
s_disk_c:       db 'Local Disk (C:)', 0
s_disk_a:       db '3.5 Floppy (A:)', 0
s_disk_d:       db 'CD-ROM (D:)', 0
s_pc_hint:      db 'ESC close', 0
s_bin_empty:    db 'Recycle Bin is empty', 0
s_bin_hint:     db 'UP/DN  R restore  ESC', 0
s_bin_ok:       db 'restored', 0
s_bin_full:     db 'bin full or no free slot', 0
s_protected:    db 'protected file', 0
s_game_go:      db 'GAME OVER - SPACE retry', 0
s_game_sc:      db 'Score: ', 0
s_dot:          db '*', 0
s_ng_title:     db 'DBOS Number Guess', 0
s_ng_rule:      db 'I picked 1-99. Type digits, ENTER.', 0
s_ng_prompt:    db 'Your guess:', 0
s_ng_dash:      db '_', 0
s_ng_low:       db 'Too LOW - try higher', 0
s_ng_high:      db 'Too HIGH - try lower', 0
s_ng_win:       db 'CORRECT! ENTER for new game', 0
s_ng_tries:     db 'Tries:', 0
s_ng_hint:      db 'ESC to desktop', 0
g_num:          db 42
g_in:           db 0
g_tries:        db 0
g_state:        db 0
g_newcnt:       db 0
g_msg:          dw 0
s_word83:       db 'WORD    TXT'
s_slide83:      db 'SLIDE   DPS'
s_word_hint:    db 'F2 save  F3 reload  ESC close', 0
s_msg_saved:    db 'saved to WORD.TXT', 0
s_msg_nofile:   db 'no WORD.TXT on disk', 0
s_ppt_t:        db 'DBOS PowerPoint', 0
s_ppt_hint:     db '<- -> flip   ESC', 0
s_ppt_pg:       db 0
s_sp_hint:      db 'ENTER: activate now', 0
s_splash_t:     db 'DBOS 2000b', 0
s_loading:      db 'DBOS is Loading Files...', 0
s_i0:      db ' DBOS 2000b Setup ', 0
s_i1:      db '=============================================', 0
s_i2:      db 'Welcome to Setup. This installs DBOS 2000b to drive C:.', 0
s_i3:      db '[1/5] Checking hard disk ... ', 0
s_nohd:    db 'NOT FOUND. Setup cannot continue.', 0
s_ok:      db 'OK', 0
s_i4:      db '[2/5] Formatting C: ... ', 0
s_i5:      db '[3/5] Copying system files ...', 0
s_i5b:     db '  ', 0
s_i6:      db '[4/5] Creating user account', 0
s_uname:   db 'Username: ', 0
s_upass:   db 'Password: ', 0
s_i7:      db '[5/5] Setup complete.', 0
s_i8:      db 'Press any key to restart...', 0
s_user83:  db 'USER    CFG', 0
s_inst83:  db 'INSTALL FLG', 0
s_login_t: db 'DBOS 2000b Login', 0
s_l_user:  db 'Username:', 0
s_l_pass:  db 'Password:', 0
s_l_hint:  db 'ENTER=next  BKSP=erase', 0
s_l_bad:   db 'Wrong name or password', 0
s_th1:      db 'DBOS', 0
s_th2:      db ' 2000 Setup', 0
s_w1:       db 'Welcome to Setup.',0Ah,0Ah
            db 'This portion of the Setup program prepares',0Ah
            db 'DBOS 2000b to run on your computer.',0Ah,0Ah
            db '  o  To set up DBOS 2000b now, press ',1,'ENTER',1,'.',0Ah,0Ah
            db '  o  To repair a DBOS 2000b installation, press ',1,'R',1,'.',0Ah,0Ah
            db '  o  To quit Setup without installing DBOS 2000b, press ',1,'F3',1,'.',0
s_hint1:    db 'ENTER=Continue   R=Repair   F3=Quit', 0
s_p1:       db 'The list below shows the existing partitions and',0Ah
            db 'unpartitioned space on this computer.',0Ah,0Ah,0Ah
            db 'Use the UP and DOWN ARROW keys to select an item.',0Ah,0Ah
            db '  o  To set up DBOS 2000b on the selected item, press ',1,'ENTER',1,'.',0Ah,0Ah
            db '  o  To delete the selected partition, press ',1,'D',1,'.',0
s_pd0:      db ' 32 MB Disk 0 at Id 0 on bus 0 on ide ', 0
s_pc0:      db 'C:  FAT32              31 MB (  31 MB free)', 0
s_pc1:      db 'Unpartitioned space     0 MB', 0
s_hint2:    db 'ENTER=Install   D=Delete Partition   F3=Quit', 0
s_f1:       db 'Setup will format the selected partition with',0Ah
            db 'the FAT file system and copy the DBOS 2000b',0Ah
            db 'system files to it.',0Ah,0Ah
            db 'CAUTION: Formatting this drive will delete all',0Ah
            db 'files on it.',0Ah,0Ah
            db '  o  To format this drive now, press ',1,'F',1,'.',0Ah,0Ah
            db '  o  To select a different partition, press ',1,'ESC',1,'.',0
s_hint3:    db 'F=Format   ESC=Cancel', 0
s_fm1:      db 'Please wait while Setup formats the partition', 0
s_fm2:      db ' 32 MB Disk 0 at Id 0 on bus 0 on ide', 0
s_fm3:      db '   C:  FAT32                     31 MB (  31 MB free)', 0
s_pbt1:     db 'Setup is formatting...', 0
s_cp1:      db 'Setup is copying files to the DBOS 2000b installation', 0
s_cp2:      db 'folder. Please wait. This may take several minutes.', 0
s_cp4:      db '   C:  FAT32                     31 MB', 0
s_pbt2:     db 'Setup is copying files...', 0
s_copying:  db 'Copying: DBOS.SYS', 0
s_u1:       db 'Please wait...', 0
s_u2:       db 'Setup is creating your user account.', 0
s_u3:       db 'User name:', 0
s_u4:       db 'Password :', 0
s_hint4:    db 'Please wait while Setup prepares the disk', 0
s_hint5:    db 'ENTER=Next   BACKSPACE=Delete', 0
s_hint6:    db 'ENTER=Restart', 0
s_hint7:    db 'Setup is copying files, please wait...', 0
s_dn1:      db 'Setup has completed installing DBOS 2000b.',0Ah,0Ah
            db 'Remove any floppy disks from your drives,',0Ah
            db 'then press ENTER to restart your computer.',0


s_load_1:       db 'Loading installer core', 0
s_load_2:       db 'Loading system files', 0
s_splash_s:     db 'DBDos Kernel  16-bit', 0
s_splash_k:     db 'Press any key to skip', 0
s_starting:     db 'Starting...', 0
sp_lbl_tab:     dw s_sp_l0, s_sp_l1, s_sp_l2, s_sp_l3
e_setup_t:      db 'Setup', 0
e_act_t:        db 'Activation', 0
s_langcfg:      db 'LANG    CFG'
s_fm_toolbar:   db 'A: FLOPPY   [RP/W]', 0
s_newprompt:    db 'New name: ', 0
s_cantopen:     db 'Cannot open file', 0
s_view_prefix:  db 'View: ', 0
s_view_hint:    db 'Press any key / click to close.', 0
s_drv_a:        db 'A:\', 0
s_drv_c:        db 'C:\', 0
s_sw_nom:       db '/NOM', 0
s_sw_nocolor:   db '/NOCOLOR', 0
s_sw_zh:        db '/ZH', 0

; PS/2 mouse arrow cursor, 10 x 14
cursor_art:
    db 'B.........'
    db 'BB........'
    db 'BWB.......'
    db 'BWWB......'
    db 'BWWWB.....'
    db 'BWWWWB....'
    db 'BWWWWWB...'
    db 'BWWWWWWB..'
    db 'BWWWWWWWB.'
    db 'BWWWWBBBB.'
    db 'BWBWWB....'
    db 'BB.BWWB...'
    db 'B...BWWB..'
    db '.....BBB..'

; custom 6-bit RGB palette, 16 entries (colour)
pal:
    db  0,  0,  0     ; 0 black
    db  0, 20, 28     ; 1 desktop teal
    db  0, 10, 34     ; 2 title navy
    db 60, 60, 60     ; 3 white
    db 52, 56, 60     ; 4 window light gray
    db 20, 24, 28     ; 5 dark gray (text)
    db 16, 38, 60     ; 6 highlight blue
    db 60, 36,  8     ; 7 orange
    db 12, 42, 20     ; 8 green
    db 20, 46, 50     ; 9 cyan dots
    db 56, 12, 12     ; 10 red
    db 60, 54, 10     ; 11 yellow
    db 36, 40, 44     ; 12 gray
    db 28, 44, 56     ; 13
    db 44, 30, 50     ; 14
    db 50, 46, 30     ; 15

; monochrome palette (for /NOCOLOR)
pal_mono:
    db  0,  0,  0
    db 10, 10, 10
    db  2,  2,  2
    db 63, 63, 63
    db 54, 54, 54
    db 18, 18, 18
    db 34, 34, 34
    db 58, 58, 58
    db 32, 32, 32
    db 22, 22, 22
    db 44, 44, 44
    db 60, 60, 60
    db 40, 40, 40
    db 28, 28, 28
    db 36, 36, 36
    db 48, 48, 48

; default VGA text palette (for leaving graphics mode)
defpal:
    db  0,  0,  0,   0,  0, 42,   0, 42,  0,   0, 42, 42
    db 42,  0,  0,  42,  0, 42,  42, 21,  0,  42, 42, 42
    db 21, 21, 21,  21, 21, 63,  21, 63, 21,  21, 63, 63
    db 63, 21, 21,  63, 21, 63,  63, 63, 21,  63, 63, 63

; ---------- variables ----------
mouse_want:  db 1
color_want:  db 1
mouse_on:    db 0
lang:        db 0
cursor_visible: db 0
mp_idx:      db 0
mp_buf:      db 0, 0, 0
mp_btn:      db 0
click_pending: db 0
mouse_moved: db 0
click_x:     dw 0
click_y:     dw 0
mx:          dw 150
my:          dw 100
cur_bg:      times 140 db 0
hkx:         dw 0
hky:         dw 0
icrow:       dw 0

mode:        db 0
sel:         dw 0
exit_flag:   db 0
key_a:       db 0
key_s:       db 0
key_u:       db 0

curpath:     times 32 db 0
pathbuf:     times 40 db 0
newbuf:      times 40 db 0
dta:         times 128 db 0
ents:        times 2048 db 0
ent_count:   dw 0
ent_sel:     dw 0
ent_top:     dw 0
tempent:     times 16 db 0
sort_i:      dw 0
sort_j:      dw 0
row_i:       dw 0
row_g:       dw 0
row_y:       dw 0
row_tc:      db 0
row_ptr:     dw 0
icx:         dw 0
dispbuf:     times 16 db 0
cntbuf:      times 24 db 0
decbuf:      times 8 db 0
status_msg:  times 40 db 0
status_is_msg: db 0
rm_active:   db 0
rm_len:      db 0
rm_buf:      times 16 db 0
rm_old:      times 16 db 0
rm_line:     times 40 db 0
view_name:   times 16 db 0
viewtitle:   times 24 db 0
view_handle: dw 0
view_n:      dw 0
vw_pos:      dw 0
vw_line:     dw 0
vw_col:      dw 0
charbuf:     db 0, 0
viewbuf:     times 4096 db 0
; ---- FAT12 层 ----
secbuf:      times 512 db 0
segbuf:      times 16 db 0
bootdrv:     db 0
ext13:       db 0
errc:        db 0
bpb_spt:     dw 18
bpb_heads:   db 2
bpb_res:     dw 40
bpb_fats:    db 2
bpb_rootent: dw 224
bpb_fatsz:   dw 9
bpb_spc:     db 1
bpb_rootlba: dw 0
bpb_datalba: dw 0
cur_cluster: dw 0
lba_tmp:     dw 0
fat_off:     dw 0
tmp_c:       dw 0
tmp_n:       dw 0
tmp_cl:      dw 0
dir_end:     db 0
sm_open:     db 0
sm_sel:      db 0
sm_i:        db 0
sm_y:        dw 0
sm_lbl_tab:  db 3, 5, 30, 28, 4, 7
sp_sel:      db 0
sp_i:        db 0
sp_y:        dw 0
sp_t0:       dw 0
sp_sec:      db 0
sp_last:     db 0
sp_cnt:      dw 0
sp_round:    db 0
sp_mode:     db 0
sp_goal:     dw 10
dbg:         db 0
drv_flags:   db 0
rec_n:       db 0
rec_sel:     db 0
rec_msg:     dw 0
rec_tab:     times 256 db 0
binbuf:      times 16 db 0
hx: db 6
hy: db 8
bx1: db 5
by1: db 8
bx2: db 4
by2: db 8
pb_x: dw 0
pb_y: dw 0
pb_c: db 0
sn_len:      db 3
gdir:        db 0
fx:          db 10
fy:          db 6
gover:       db 0
gscore:      db 0
sn_x:        times 64 db 0
sn_y:        times 64 db 0
wd_nlb:      db 0
pp_nlb:      db 0
wd_cur:      dw 0
wd_top:      dw 0
wd_cx:       dw 0
wd_cy:       dw 0
wd_nx:       dw 0
wd_ny:       dw 0
wd_hit:      dw 0
wd_msg:      dw 0
pp_page:     dw 0
pp_pages:    dw 0
pp_s:        dw 0
pp_e:        dw 0
dir_lba:     dw 0
dir_off:     dw 0
wr_pos:      dw 0
act_state:   db 0
act_type:    db 0
act_day:     dw 0
cfg_size:    dw 0
nd_m:        db 0
nd_d:        db 0
key_len:     db 0
keybuf:      times 18 db 0
act_msg:     dw 0
save_ok:     db 1
ne2k_ios:    dw 300h, 280h, 320h, 340h, 360h, 0
nic_str:     times 24 db 0
mac_str:     times 20 db 0
nic_mac:     times 6 db 0
nt_val:      dd 0
nic_io:      dw 0
nic_capr:    dw 0
ping_ok:     db 0
tx_idx:      db 0
nic_arp:     db 0
nic_cr:      db 0
nic_tsd:     dw 0
diag_buf:    times 12 db 0
arp_mac:     times 6 db 0
nic_ok:      db 0
view_off:    dw 0
web_lines:   dw 1
scroll_buf:  times 20 db 0
arp_buf:     times 12 db 0
web_len:     db 0
web_addr:    times 40 db 0
web83:       times 11 db 0
cpl_sel:     db 0
cpl_i:       db 0
cpl_y:       dw 0
ixx:         dw 0
iyy:         dw 0
ent_lba:     times 256 db 0
ent_ofs:     times 256 db 0
fat_cl:      dw 0
fat_val:     dw 0
fat_sec:     dw 0
fat_lba:     dw 0
fc_next:     dw 0
rm_hasext:   db 0
tmp_ext:     times 3 db 0
entp:        dw 0
srt_n:       dw 0
srt_i:       dw 0
tswap:       times 16 db 0
tbuf:        times 16 db 0

timestr: times 12 db 0
glyph:   times 8 db 0

sec_now:   db 0
sec_last:  db 0
chs:       db 0
sis:       dw 0
tbase32:   dd 0
lfb_base:  dd 0
cur_bank:  dw 0FFFFh
srow_y:    dw 0FFFFh
fwid:      dd 0
tbase:     dw 0
ic_tmpc:    dw 0
ic_tmp:     dw 0
cf_x:       dw 0
cf_y:       dw 0
cf_w:       dw 0
cf_h:       dw 0
cf_c:       db 0
cf_a:       db 0
pbx0:       dw 0
pby0:       dw 0
pb_pct:     db 0
pb_tp:      dw 0
pct_buf:    times 5 db 0
sc_lx:      dw 0
ti_buf:     dw 0
ti_max:     dw 0
ti_mask:    db 0
ti_len:     db 0
ti_row:     dw 0
ti_col:     dw 0
ti_ch:      db 0
tcur:      dw 0
fl_bank:   dw 0
fl_row:    dw 0
fl_y:      dw 0
tattr:     db 17h
tin_buf:   dw 0
tin_max:   dw 0
tin_mask:  db 0
hd_ok:     db 0
hd_heads:  db 0
hd_spt:    db 0
hd_lba:    dw 0
hdbuf:     times 512 db 0
hdap:      db 16, 0
hdap_cnt:  dw 1
hdap_off:  dw 0
hdap_seg:  dw 0
hdap_lba:  dq 0
usr_buf:   times 17 db 0
pwd_buf:   times 17 db 0
login_usr: times 17 db 0
login_pwd: times 17 db 0
in_usr:    times 17 db 0
in_pwd:    times 17 db 0
pwd_star:  times 18 db 0
in_len1:   db 0
in_len2:   db 0
lg_stage:  db 0
lg_fail:   db 0
uc_ok:     db 0
hif_res:   db 0
fr_name:   dw 0
fr_lba:    dw 0
fr_res:    dw 0
fr_found:  db 0
ir_lba:    dw 0

grab_on:   db 0
grab_dx:   dw 0
grab_dy:   dw 0
frc:       dw 0
tpy:       dd 0
tpy0:      dd 0
tpx:       dd 0
crow:      db 0
crep:      db 0
cbits:     db 0
rowi:      db 0
rrep:      dw 0
repi:      dw 0
gb1:       db 0
gb2v:      db 0
gbuf:      times 32 db 0
iptr:      dw 0
icnt:      dw 0
ibuf:      times 256 db 0
gb2:       db 0
vbe_info:  times 256 db 0

rx: dw 0
ry: dw 0
rw: dw 0
rh: dw 0
rc: db 0
tx: dw 0
ty: dw 0
tcolor: db 0
text_ptr: dw 0
wx: dw 0
wy: dw 0
ww: dw 0
wh: dw 0
wtitle: dw 0
win_full: db 0
sv_x: dw 0
sv_y: dw 0
sv_w: dw 0
sv_h: dw 0
bx_min: dw 0
bx_max: dw 0
bx_close: dw 0
frx: dw 0
fry: dw 0
frw: dw 0
frh: dw 0
R: dw 0
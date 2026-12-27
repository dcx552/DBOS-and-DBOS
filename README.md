# DBOS — 16 位独立图形操作系统

DBOS（DouBao OS）是一个**从零手写的 16 位实时模式操作系统**：自带引导扇区、内核、图形桌面、文件系统和仿 Windows 2000 的安装程序。不需要 DOS，不需要任何现成运行时，一张光盘就能把整台机器接管下来。

当前版本：**DBOS 2000b**（BUILD 76800b）

全部版本都在 [Releases](https://github.com/dcx552/DBOS-and-DBOS/releases) 里，按从老到新排列（DBDOS → 0.0.x → DR → SA → 3.x → 95 → 98 → 99 → 2000b）。

> **前身：DBDOS。** DBOS 最早是从 DBDOS 长出来的 —— 那时候它还是跑在 DOS 上面的一个程序。后来才自己接管引导扇区、自己写 FAT12，变成现在这个不用 DOS 的独立系统。DBDOS 的镜像会一起保留在本仓库的下载页里，DBDOS 这条线后面也会继续更新，两条线并行。

## 安装（推荐：用安装软盘）

1. 准备一块 32 MB 以上的空硬盘镜像当 C:，把 **`DBOS-2000B.IMG`（1.44MB 安装软盘）**挂到软驱
2. 从软盘启动，等开机画面 `DBOS is Loading Files...` 走完（约 12 秒，不可跳过）
3. 欢迎页 `ENTER` → 分区列表 `ENTER` → 格式化确认 `F`
4. 等“格式化”和“复制文件”两段进度条走完
5. 创建账户：用户名 → 回车 → 密码（显示 `*`）→ 回车
6. 完成页 `ENTER` 重启，改成从硬盘启动
7. 出现 `DBOS 2000b Login`，输入同一组账号密码进桌面

```bash
# 用安装软盘装（推荐）
qemu-system-i386 -m 32 -hda dbos.img -fda DBOS-2000B.IMG -boot a
# 装完从硬盘用
qemu-system-i386 -m 32 -hda dbos.img -boot c
```

光盘版 `DBOS-2000B.iso` 步骤一模一样，只是把安装介质从软盘换成光驱：

```bash
qemu-system-i386 -m 32 -hda dbos.img -cdrom DBOS-2000B.iso -boot d
```

激活码：`DBOS1145`、`DBOS7891`（永久），`DBOS1234`（180 天）。

![开机画面](docs/screenshots/01-boot-starting.png)

---

## 特性

| 分类 | 内容 |
| --- | --- |
| 引导 | 自写引导扇区，BIOS 直启；软盘 / 光盘（isolinux + memdisk）/ 硬盘三种方式 |
| 显示 | VESA VBE 1024×768×8bpp；320×200 逻辑帧缓冲 + 整屏缩放输出 |
| 输入 | PS/2 鼠标驱动、键盘扫描码解析 |
| 存储 | 自写 FAT12 读写，可直接浏览 / 改名 / 删除 C: 上的文件 |
| 桌面 | 严格网格图标（每行 5 个、两行对齐）、窗口拖动、开始菜单、任务栏时钟 |
| 应用 | 我的电脑（C: / A: / CD-ROM 自动探测）、文件管理器、回收站、猜数字、DBOS Word、DBOS PowerPoint |
| 安装 | 仿 Windows 2000 文本安装程序：欢迎页 → 分区列表 → 格式化 → 复制文件 → 创建账户 → 重启 → 登录 |
| 激活 | 未激活时中文、彩色、鼠标、开始菜单锁定，控制面板变成 Setup，只有一个激活入口 |

## 开机流程

- 安装盘启动（光盘 / 软盘）→ 两轮 `DBOS is Loading Files...`
- 硬盘启动（已安装）→ 两轮 `Starting...`

两轮都是第一次快、第二次慢，共约 12 秒，**没有倒计时、没有“按任意键跳过”**。

## 界面

![安装程序加载](docs/screenshots/02-install-loading.png)
![安装欢迎页](docs/screenshots/03-setup-welcome.png)
![格式化进度](docs/screenshots/04-setup-format.png)
![安装完成](docs/screenshots/05-setup-done.png)
![登录框](docs/screenshots/06-login.png)
![桌面](docs/screenshots/07-desktop.png)

## 版本与依赖

仓库里同时放了 DBOS 和它的前身 DBDOS，因为有些早期版本必须靠 DBDOS 才能跑起来：

| 版本 | 启动方式 | 是否需要 DBDOS |
| --- | --- | --- |
| DBDOS 系列（`DBDOS-BOOT.IMG`、`DBDOS-INST1.IMG`、`DBDOS-HDD-UTM.zip`） | 自带引导软盘 | 自身即宿主 |
| DBOS 0.0.1 / 0.0.2（`DBOS-0.0.1-INST.IMG`、`DBOS-0.0.2-INST.IMG`） | 安装盘 | **需要**，跑在 DBDOS 环境里 |
| DBOS DR1 / DR2 | .COM 程序，由安装盘内的 DBDOS 带起来 | **需要**，跑在 DBDOS / FreeDOS 上 |
| DBOS SA 1.1 / 1.2 | 自写引导扇区 + FAT12 | 不需要 |
| DBOS 3.1 ~ 3.2.4、95 系列、98、99、2000 / 2000a / 2000b | 自写引导扇区（软盘或光盘） | 不需要 |

脱离 DOS 是从 SA 1.1 开始的：DR1 / DR2 仍是 DBDOS 上的 .COM 程序，DBDOS 只作为历史版本保留，两条线继续并行维护。

## 构建

需要 NASM、mtools、genisoimage、isolinux、qemu-system-i386。

```bash
python3 build_sa.py        # 生成 DBOS-SA-BOOT.IMG（1.44MB 安装盘）
python3 build_iso.py 2000B # 生成 DBOS-2000B.iso（光盘安装盘）
```

## 历史版本

老版本都还在（95 / 95s / 95n1~n4b / 98 / 99 / 2000 / 2000a / 2000b / 3.x / DR1、DR2 / SA 1.1、1.2 / 0.0.1、0.0.2，以及 DBDOS 的引导盘和安装盘），
完整清单见发布页里的 `版本清单.txt`。

## 版本记录

- **2000b** — 任务栏只保留 Start；开机画面按启动介质区分文案；修复秒表把增量当秒数导致第二轮瞬间跳过
- **2000a** — 修复桌面图标被 8 位截断导致第 5 列画到左边；桌面改为严格网格
- **2000** — 安装器重做为仿 Windows 2000 文本安装程序；增加创建账户与图形登录框
- **99** — 桌面成型：我的电脑、回收站、猜数字、Word、PowerPoint、激活锁、中文、Ping
- **95n4** — 早期版本

## 许可

MIT License，见 [LICENSE](LICENSE)。

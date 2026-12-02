#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""校验 Theos 产出的 IPA 结构是否正确（TrollStore 能装 + 主程序对得上）。

用法:
    python3 tools/verify_ipa.py packages/xxx.ipa

注意：包里的 Info.plist 是二进制格式，不能用 grep / sed 去啃，
必须走 plistlib 解析 —— 上一版校验失败就是栽在这。

任何一项硬检查不过都以非 0 退出，让 GitHub Actions 直接红叉。
"""

import plistlib
import struct
import sys
import zipfile

ARM64_CPUTYPE = 0x0100000C
MACHO_64_LE = b"\xcf\xfa\xed\xfe"
MACHO_FAT = b"\xca\xfe\xba\xbe"


def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)


def main():
    if len(sys.argv) < 2:
        fail("用法: python3 tools/verify_ipa.py <ipa 文件>")

    ipa = sys.argv[1]
    print("IPA = %s" % ipa)

    try:
        z = zipfile.ZipFile(ipa)
    except Exception as e:
        fail("打不开 IPA: %s" % e)

    names = z.namelist()

    # Payload/XXX.app/ 这样的目录项
    apps = set()
    for n in names:
        if n.startswith("Payload/") and n.count("/") >= 1:
            parts = n.split("/")
            if len(parts) >= 2 and parts[1].endswith(".app"):
                apps.add(parts[1])
    apps = sorted(apps)

    if not apps:
        fail("包内没有 Payload/*.app，IPA 结构不对")
    if len(apps) > 1:
        fail("包内有多个 .app，TrollStore 会选错: %s" % apps)

    app = apps[0]
    base = "Payload/%s/" % app
    print("APP = %s" % app)

    # ---- Info.plist ----
    try:
        raw = z.read(base + "Info.plist")
    except KeyError:
        fail("包里没有 %sInfo.plist" % base)

    try:
        info = plistlib.loads(raw)
    except Exception as e:
        fail("Info.plist 解析失败（文件可能损坏）: %s" % e)

    print("Info.plist 格式: %s, %d 字节" % ("二进制" if raw[:8] == b"bplist00" else "XML", len(raw)))

    for key in ("CFBundleIdentifier", "CFBundleExecutable", "CFBundleDisplayName",
                "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
        val = info.get(key)
        print("  %-28s = %r" % (key, val))
        if isinstance(val, str) and "$(" in val:
            fail("%s 还是占位符 %r，Theos 没替换掉" % (key, val))

    # ---- 主程序 ----
    exe = info.get("CFBundleExecutable")
    if not exe:
        fail("Info.plist 里没有 CFBundleExecutable —— 装上去必 303")

    exe_path = base + exe
    if exe_path not in names:
        near = [n for n in names if n.startswith(base) and not n.endswith("/")]
        fail("CFBundleExecutable=%r 指向的文件不在包里，实际有: %s" % (exe, near))

    data = z.read(exe_path)
    if len(data) < 8192:
        fail("主程序只有 %d 字节，明显不对" % len(data))
    print("OK: 主程序 %s%s，%d 字节" % (base, exe, len(data)))

    magic = data[:4]
    if magic == MACHO_64_LE:
        cputype = struct.unpack("<I", data[4:8])[0]
        print("    Mach-O: 64 位, cputype=0x%x" % cputype)
        if cputype != ARM64_CPUTYPE:
            fail("主程序不是 arm64（cputype=0x%x）" % cputype)
    elif magic == MACHO_FAT:
        print("    Mach-O: FAT 通用二进制")
    else:
        print("    WARN: 不认识的 Mach-O magic %s" % magic.hex())

    # ldid 伪签的痕迹（TrollStore 用得到，没有也不致命）
    if b"__TEXT" in data and b"\xfa\xde\x0c\xc0" in data:
        print("OK: 已带 ldid 签名（0xfade0cc0 = CodeDirectory）")
    else:
        print("    WARN: 没找到 CodeDirectory，TrollStore 可能仍能装，但建议确认 CODESIGN_FLAGS")

    # ---- 关键开关（这些是我们自己加的，掉了就是回归）----
    fs = info.get("UIFileSharingEnabled")
    if fs is not True:
        print("    WARN: UIFileSharingEnabled != true，手机上没法用「文件」App 放 plist")
    else:
        print("OK: 已开文件共享，可以手动替换 MobileAsset plist")

    fam = info.get("UIDeviceFamily")
    print("    UIDeviceFamily = %r" % (fam,))

    # 提权入口：ObjC 字符串常量在 __TEXT 里可能是 UTF-16，两种编码都试
    needles = [b"root-helper", "root-helper".encode("utf-16-le")]
    if any(n in data for n in needles):
        print("OK: 提权入口 root-helper 已编进主程序")
    else:
        print("    WARN: 主程序里没搜到 root-helper 字样（可能被优化，通常不影响运行）")

    print("")
    print("===== 全部检查通过 =====")


if __name__ == "__main__":
    main()

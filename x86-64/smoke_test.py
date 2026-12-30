#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""QEMU 冒烟测试：启动刚构建的 ImmortalWrt x86-64 镜像，检查核心服务与第三方软件是否真的能正常运行。

流程：
  1. 启动 QEMU（有 KVM 用 KVM，否则 TCG），镜像为 GPT+EFI 时用 OVMF 引导；
  2. 通过串口登录（root 空密码），临时给 LAN 网卡加 10.0.2.15/24 并写入本次生成的 SSH 公钥；
  3. 通过 SSH 执行 smoke-probe.sh 采集信息（SSH 不通时回退到串口执行）；
  4. 解析结果输出 PASS/FAIL/WARN/INFO 报告，并写 GitHub Step Summary；有任何 FAIL 则退出码 1。
"""

import argparse
import base64
import json
import os
import re
import select
import shutil
import socket
import subprocess
import sys
import time
import uuid

PASS, FAIL, WARN, INFO = "PASS", "FAIL", "WARN", "INFO"
RESULTS = []


def log(msg=""):
    print(msg, flush=True)


def add(level, name, detail=""):
    RESULTS.append({"level": level, "name": name, "detail": detail})
    line = f"[{level}] {name}" + (f" — {detail}" if detail else "")
    log(line)


# --------------------------------------------------------------------------- #
# 串口控制台
# --------------------------------------------------------------------------- #
class SerialConsole:
    def __init__(self, sock_path, log_path):
        self.sock_path = sock_path
        self.log_path = log_path
        self.logf = open(log_path, "ab", buffering=0)
        self.buf = ""
        self.sock = None
        self.eof = False

    def connect(self, timeout=60):
        t0 = time.time()
        while time.time() - t0 < timeout:
            if os.path.exists(self.sock_path):
                try:
                    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                    s.connect(self.sock_path)
                    s.setblocking(False)
                    self.sock = s
                    return
                except OSError:
                    pass
            time.sleep(0.5)
        raise RuntimeError("串口 socket 未就绪: " + self.sock_path)

    def _pump(self, wait=0.3):
        if self.sock is None or self.eof:
            time.sleep(wait)
            return
        r, _, _ = select.select([self.sock], [], [], wait)
        if not r:
            return
        try:
            data = self.sock.recv(65536)
        except (BlockingIOError, InterruptedError):
            return
        except OSError:
            self.eof = True
            return
        if not data:
            self.eof = True
            return
        self.logf.write(data)
        self.buf += data.decode("utf-8", "replace")

    def send(self, text, pace=True):
        """发送串口数据；逐小片限速发送，避免 QEMU 16550 RX FIFO 溢出丢字符。"""
        if self.sock is None:
            raise RuntimeError("串口未连接")
        data = text.encode() if isinstance(text, str) else text
        if not pace or len(data) <= 4:
            self.sock.sendall(data)
            return
        for i in range(0, len(data), 4):
            self.sock.sendall(data[i:i + 4])
            time.sleep(0.003)

    def clear(self):
        self.buf = ""

    def tail(self, n=1500):
        return self.buf[-n:]

    def boot_and_login(self, timeout=1500):
        """等待进入 root shell，自动应答 askfirst / login / Password 提示。"""
        t0 = time.time()
        while time.time() - t0 < timeout:
            self._pump(0.5)
            tail = self.buf[-600:]
            if "Please press Enter" in tail:
                log("串口: 检测到 'Please press Enter'，发送回车激活控制台")
                self.send("\n")
                time.sleep(1.0)
                self.buf = ""
                continue
            if re.search(r"login:\s*$", tail):
                log("串口: 检测到 login 提示，发送用户名 root")
                self.send("root\n")
                time.sleep(1.0)
                self.buf = ""
                continue
            if re.search(r"[Pp]assword:\s*$", tail):
                log("串口: 检测到密码提示，发送空密码")
                self.send("\n")
                time.sleep(1.0)
                self.buf = ""
                continue
            lines = [l for l in tail.splitlines() if l.strip()]
            last = lines[-1].rstrip() if lines else ""
            if re.search(r"root@[^\r\n]*[#$]\s*$", last):
                log(f"串口: 已进入 shell（{last.strip()!r}），耗时 {time.time() - t0:.0f}s")
                self.buf = ""
                return True
        raise TimeoutError("等待串口登录超时（%ds）" % timeout)

    def wait_rcs_done(self, timeout=180):
        """等待 rcS 基本完成（内核主机名已设置且 quickstart 已启动）。

        控制台 shell 会比 rcS 提前出现，若此时立刻发送命令，内核模块加载等启动日志会淹没串口，
        UART 输入 FIFO 溢出丢字符（run16/run17 中长命令被截断、引号未闭合卡在续行提示符）。
        注意本固件 busybox 未编译 hostname applet，需读 /proc/sys/kernel/hostname。
        """
        t0 = time.time()
        while time.time() - t0 < timeout:
            self.buf = ""
            self.send("echo RCW$(cat /proc/sys/kernel/hostname)W\n")
            t_p = time.time()
            m = None
            while time.time() - t_p < 3:
                self._pump(0.2)
                m = re.search(r"RCW([A-Za-z0-9._-]*)W\r?\n", self.buf)
                if m and m.group(1) and m.group(1) not in ("(none)", "unknown"):
                    break
            host = m.group(1) if m else ""
            if m and host and host not in ("(none)", "unknown"):
                self.buf = ""
                # 官方 OpenWrt 构建可能未安装 quickstart：此时只要 /etc/init.d/quickstart 不存在也视为 rcS 就绪
                self.send("echo RCQ$({ pidof quickstart >/dev/null 2>&1 || [ ! -f /etc/init.d/quickstart ]; } && echo 1 || echo 0)Q\n")
                t_p = time.time()
                while time.time() - t_p < 4:
                    self._pump(0.2)
                    if re.search(r"RCQ[01]Q\r?\n", self.buf):
                        break
                if re.search(r"RCQ1Q\r?\n", self.buf):
                    log(f"串口: rcS 就绪（hostname={host}，启动服务已就绪），耗时 {time.time() - t0:.0f}s")
                    self.buf = ""
                    return True
            time.sleep(1.5)
        log("串口: 等待 rcS 就绪超时（继续执行，后续可能因启动日志干扰而重试）")
        self.buf = ""
        return False

    def send_lines_slow(self, lines, delay=0.15):
        """逐行慢速发送（send 内部已按 4 字节/3ms 限速，再加行间隔）。"""
        for ln in lines:
            self.send(ln + "\n")
            time.sleep(delay)

    def run_marked(self, cmd, begin="__SMOKE_BEGIN__", end="__SMOKE_END__", timeout=300):
        """在控制台执行命令（命令自身需先 echo begin 标记），返回 begin/end 独立行之间的输出。"""
        self.buf = ""
        self.send(cmd + "\n")
        rx_begin = re.compile(r"(?:\A|\n)" + re.escape(begin) + r"\r?(?:\n|\Z)")
        rx_end = re.compile(r"(?:\A|\n)" + re.escape(end) + r"\r?(?:\n|\Z)")
        t0 = time.time()
        while time.time() - t0 < timeout:
            self._pump(0.4)
            text = self.buf.replace("\r", "")
            m1 = rx_begin.search(text)
            if m1:
                m2 = rx_end.search(text, m1.end())
                if m2:
                    return text[m1.end():m2.start()]
        raise TimeoutError("串口等待标记 %s 超时（%ds）" % (end, timeout))


# --------------------------------------------------------------------------- #
# QEMU
# --------------------------------------------------------------------------- #
def has_efi_partition(img):
    """粗略检测镜像是否 GPT + EFI System Partition。"""
    try:
        with open(img, "rb") as f:
            head = f.read(4096)
        if head[512:520] != b"EFI PART":
            return False
        with open(img, "rb") as f:
            f.seek(1024)
            entries = f.read(128 * 16)
        esp = uuid.UUID("C12A7328-F81F-11D2-BA4B-00A0C93EC93B").bytes_le
        for i in range(16):
            e = entries[i * 128:(i + 1) * 128]
            if e[:16] == esp:
                return True
    except Exception:
        pass
    return False


def find_ovmf():
    for code, var in (
        ("/usr/share/OVMF/OVMF_CODE.fd", "/usr/share/OVMF/OVMF_VARS.fd"),
        ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd"),
        ("/usr/share/ovmf/OVMF_CODE.fd", "/usr/share/ovmf/OVMF_VARS.fd"),
        ("/usr/share/edk2/x64/OVMF_CODE.fd", "/usr/share/edk2/x64/OVMF_VARS.fd"),
    ):
        if os.path.exists(code) and os.path.exists(var):
            return code, var
    return None


def start_qemu(work, img):
    sock = os.path.join(work, "serial.sock")
    if os.path.exists(sock):
        os.unlink(sock)
    kvm = os.access("/dev/kvm", os.W_OK)
    if kvm:
        accel = ["-accel", "kvm", "-cpu", "host"]
    else:
        accel = ["-accel", "tcg,thread=multi", "-cpu", "max"]
    cmd = [
        "qemu-system-x86_64",
        "-name", "openwrt-smoke",
        "-machine", "pc",
        "-m", "2048",
        "-smp", "2",
        *accel,
        "-drive", f"file={img},format=raw,if=ide,index=0,media=disk",
        "-netdev", "user,id=n0,hostfwd=tcp:127.0.0.1:12222-10.0.2.15:22,hostfwd=tcp:127.0.0.1:18080-10.0.2.15:80",
        "-device", "e1000,netdev=n0",
        "-serial", f"unix:{sock},server=on,wait=off",
        "-monitor", "none", "-display", "none", "-vga", "none",
        "-no-reboot", "-rtc", "base=utc",
    ]
    firmware = "SeaBIOS"
    if has_efi_partition(img):
        ovmf = find_ovmf()
        if ovmf:
            code, var = ovmf
            vars_copy = os.path.join(work, "OVMF_VARS.fd")
            shutil.copyfile(var, vars_copy)
            cmd += [
                "-drive", f"if=pflash,format=raw,readonly=on,file={code}",
                "-drive", f"if=pflash,format=raw,file={vars_copy}",
            ]
            firmware = f"UEFI(OVMF: {os.path.basename(code)})"
        else:
            log("警告: 镜像为 EFI 格式但未找到 OVMF 固件，尝试用 SeaBIOS 引导")
    log(f"固件模式: {firmware} | 加速: {'KVM' if kvm else 'TCG(软件模拟，较慢)'}")
    log("QEMU 启动命令: " + " ".join(cmd))
    err = open(os.path.join(work, "qemu.err"), "wb")
    return subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=err), sock


# --------------------------------------------------------------------------- #
# SSH
# --------------------------------------------------------------------------- #
def ssh_run(key, probe_text, timeout=240):
    cmd = [
        "ssh", "-i", key, "-p", "12222",
        "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
        "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8", "-o", "BatchMode=yes",
        "-o", "PreferredAuthentications=publickey",
        "root@127.0.0.1", "sh -s",
    ]
    p = subprocess.run(cmd, input=probe_text.encode(), stdout=subprocess.PIPE,
                       stderr=subprocess.PIPE, timeout=timeout)
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def ssh_wait(key, timeout=180):
    t0 = time.time()
    last = ""
    while time.time() - t0 < timeout:
        try:
            rc, out, err = ssh_run(key, "echo __SSH_OK__\n", timeout=25)
        except subprocess.TimeoutExpired:
            last = "ssh 超时"
            time.sleep(3)
            continue
        if rc == 0 and "__SSH_OK__" in out:
            return True
        last = (err or out).strip()
        time.sleep(3)
    log(f"SSH 连接失败（等待 {timeout}s），最后错误: {last[:300]}")
    return False


# --------------------------------------------------------------------------- #
# 解析工具
# --------------------------------------------------------------------------- #
def split_sections(text):
    secs = {}
    cur = None
    for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        m = re.match(r"^###SECTION:([A-Za-z0-9_]+)\s*$", line.strip())
        if m:
            cur = m.group(1)
            secs.setdefault(cur, [])
        elif cur is not None:
            secs[cur].append(line)
    return {k: "\n".join(v).strip() for k, v in secs.items()}


def parse_menu_objects(secs):
    menus, cur_file, buf = {}, None, []

    def flush():
        nonlocal cur_file, buf
        if cur_file:
            try:
                menus[cur_file] = json.loads("\n".join(buf))
            except Exception:
                pass
        cur_file, buf = None, []

    for line in secs.get("menu_dump", "").splitlines():
        m = re.match(r"^###FILE:(.+)$", line.strip())
        if m:
            flush()
            cur_file = m.group(1).strip()
            buf = []
        elif cur_file is not None:
            buf.append(line)
    flush()
    return menus


def collect_view_paths(secs):
    paths = set()
    for obj in parse_menu_objects(secs).values():
        if not isinstance(obj, dict):
            continue
        for v in obj.values():
            act = v.get("action") if isinstance(v, dict) else None
            if isinstance(act, dict) and act.get("type") == "view" and isinstance(act.get("path"), str):
                paths.add(act["path"])
    return sorted(paths)


def view_check_cmd(paths):
    quoted = " ".join("'" + p.replace("'", "") + "'" for p in paths)
    return (
        "for p in " + quoted + '; do '
        'if [ -f "/www/luci-static/resources/view/$p.js" ] || [ -f "/www/luci-static/resources/view/$p" ]; '
        'then echo "VIEW_OK:$p"; else echo "VIEW_MISSING:$p"; fi; done'
    )


def parse_size(s):
    m = re.match(r"^([\d.]+)\s*([KMGTP]?)i?B?$", s.strip(), re.I)
    if not m:
        return None
    val = float(m.group(1))
    mult = {"": 1, "K": 1024, "M": 1024 ** 2, "G": 1024 ** 3, "T": 1024 ** 4, "P": 1024 ** 5}[m.group(2).upper()]
    return val * mult


def fmt_size(n):
    if n is None:
        return "?"
    for unit in ("B", "KiB", "MiB", "GiB", "TiB"):
        if n < 1024 or unit == "TiB":
            return f"{int(n)} B" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024.0


def parse_http_code(txt, key):
    m = re.search(r"(?<![A-Za-z_])" + re.escape(key) + r":(\d+)", txt)
    return int(m.group(1)) if m else None


def service_running(svcs, name):
    ent = svcs.get(name)
    if not isinstance(ent, dict):
        return None
    insts = ent.get("instances") or {}
    if not isinstance(insts, dict) or not insts:
        return False
    return any(isinstance(i, dict) and i.get("running") for i in insts.values())


def load_enabled_packages():
    """解析仓库 shell/apk-custom-packages.sh 中未被注释的 CUSTOM_PACKAGES 包名集合。"""
    here = os.path.dirname(os.path.abspath(__file__))
    cands = [
        os.path.join(os.getcwd(), "shell", "apk-custom-packages.sh"),
        os.path.join(here, "shell", "apk-custom-packages.sh"),
        os.path.join(os.path.dirname(here), "shell", "apk-custom-packages.sh"),
        os.path.join(os.getcwd(), "..", "shell", "apk-custom-packages.sh"),
    ]
    path = next((p for p in cands if os.path.exists(p)), None)
    pkgs = set()
    if path:
        try:
            for line in open(path, encoding="utf-8", errors="replace"):
                s = line.strip()
                if s.startswith("#") or not s.startswith("CUSTOM_PACKAGES="):
                    continue
                val = s.split("=", 1)[1].replace('"', "").replace("$CUSTOM_PACKAGES", "")
                pkgs.update(val.split())
        except Exception:
            pass
    return pkgs


# --------------------------------------------------------------------------- #
# 判定
# --------------------------------------------------------------------------- #
def analyze(sec, args):
    expect_gib = int(re.sub(r"[^0-9]", "", args.profile) or "1")

    # ---- 组件探测（镜像实际安装情况，用于按"已安装/已关闭"自适应判定）----
    comp_txt = sec.get("components", "")
    inits = set(re.findall(r"^INIT:(\S+)", comp_txt, re.M)) if "INIT:" in comp_txt else None

    def has_init(name):
        """镜像内是否存在该服务的 init 脚本；旧版探测日志无 components 段时按全部存在处理。"""
        return True if inits is None else name in inits

    enabled_pkgs = load_enabled_packages()

    def want(pkg):
        return True if inits is None else pkg in enabled_pkgs

    nginx_stack = has_init("nginx")

    # ---- 系统启动 ----
    sys_txt = sec.get("sys", "")
    m = re.search(r"Linux \S+ [^\n]+", sys_txt)
    if m:
        md = re.search(r"DISTRIB_DESCRIPTION=['\"]?([^'\"\n]+)", sys_txt)
        desc = md.group(1) if md else ""
        add(PASS, "系统启动成功", f"{m.group(0)[:70]} | {desc}".strip(" |"))
    else:
        add(FAIL, "系统启动成功", "未获取到 uname 输出")

    # ---- LAN 管理地址 ----
    # 固件 99-custom.sh 的设计：单网口（如 QEMU 虚拟机只有一张网卡）使用 DHCP，不设静态 IP；
    # 多网口才配置静态管理地址（UCI network.lan.ipaddr）。两种情况都属正常。
    net_txt = sec.get("uci_net", "")
    first = (net_txt.splitlines() or [""])[0].strip()
    m_lanip = re.search(r"br-lan:[^\n]*\n\s*inet (\d+\.\d+\.\d+\.\d+)", sec.get("addr", ""))
    cur_lan_ip = m_lanip.group(1) if m_lanip else ""
    dhcp_single = ("network.lan.proto='dhcp'" in net_txt) and ("Entry not found" in first)
    if first == args.expected_ip:
        add(PASS, "LAN 管理地址", f"network.lan.ipaddr = {first}")
    elif dhcp_single:
        add(PASS, "LAN 管理地址",
            f"单网口环境：network.lan.proto=dhcp（固件按网口数量自动选择，多网口才设置静态 {args.expected_ip}）；当前 br-lan={cur_lan_ip or '?'}")
    else:
        add(FAIL, "LAN 管理地址", f"实际 {first!r} ≠ 预期 {args.expected_ip!r}")

    # ---- 磁盘空间 ----
    # squashfs 镜像下 /overlay 只占 rootfs 分区里除去 squashfs 主体后的剩余空间
    # （固件包越多大，overlay 越小），因此 profile 分区大小要按 /proc/partitions
    # 里的 rootfs 分区容量判断；overlay 自身只看可用空间是否够装软件包。
    total = avail = None
    part_total = None
    disk_txt = sec.get("disk", "")
    in_parts = False
    for line in disk_txt.splitlines():
        if line.strip() == "--- /proc/partitions":
            in_parts = True
            continue
        if in_parts:
            mp = re.match(r"^\s*\d+\s+\d+\s+(\d+)\s+(\S+)$", line.strip())
            if mp and re.match(r"^(sd[a-z]+\d+|vd[a-z]+\d+|nvme\d+n\d+p\d+)$", mp.group(2)):
                psz = int(mp.group(1)) * 1024
                if part_total is None or psz > part_total:
                    part_total = psz
                continue
        tokens = line.split()
        if len(tokens) < 6:
            continue
        if tokens[-1] in ("/", "/overlay"):
            sz = parse_size(tokens[-5])
            av = parse_size(tokens[-3])
            if sz and (total is None or sz > total):
                total, avail = sz, av
    min_part = expect_gib * 0.85 * 1024 ** 3
    if total is None and part_total is None:
        add(FAIL, "软件包空间（overlay）", "无法解析 df/分区输出: " + disk_txt[:140].replace("\n", " / "))
    elif part_total is not None and part_total < min_part:
        add(FAIL, "软件包空间（overlay）",
            f"rootfs 分区 {fmt_size(part_total)} 小于 profile={args.profile} 的预期（应≥{fmt_size(min_part)}）；"
            f"overlay 总容量 {fmt_size(total)}")
    elif avail is not None and avail < 200 * 1024 ** 2:
        add(FAIL, "软件包空间（overlay）",
            f"rootfs 分区 {fmt_size(part_total) if part_total else '?'}，overlay 总容量 {fmt_size(total)}，可用仅 {fmt_size(avail)}")
    else:
        add(PASS, "软件包空间（overlay）",
            f"rootfs 分区 {fmt_size(part_total) if part_total else '?'}（profile={args.profile}），"
            f"overlay 总容量 {fmt_size(total)}，可用 {fmt_size(avail)}")

    # ---- 监听端口 ----
    ports = set()
    for line in sec.get("proctcp", "").splitlines():
        parts = line.split()
        if len(parts) >= 4 and parts[3] == "0A" and ":" in parts[1]:
            try:
                ports.add(int(parts[1].rsplit(":", 1)[1], 16))
            except ValueError:
                pass
    missing_ports = [p for p in (80, 443, 22) if p not in ports]
    if missing_ports:
        add(FAIL, "端口监听", f"未监听端口 {missing_ports}，已监听: {sorted(ports)}")
    else:
        add(PASS, "端口监听", "已监听: " + ", ".join(str(p) for p in sorted(ports) if p < 10000))

    # ---- procd 服务 ----
    svcs = {}
    svc_txt = sec.get("svc", "")
    try:
        svcs = json.loads(svc_txt[svc_txt.index("{"):svc_txt.rindex("}") + 1])
    except Exception as e:
        add(FAIL, "服务状态（ubus service list）", f"JSON 解析失败: {e}; 原始输出: {svc_txt[:120]}")
    if svcs:
        # 基础常驻服务必查；其余 Web/插件相关服务仅在镜像实际安装了 init 脚本时才要求运行
        # （nginx+uwsgi+quickstart 与 uhttpd 两套 Web 栈二选一）
        hard = ["dropbear", "dnsmasq"]
        for s in ("nginx", "uwsgi", "quickstart", "lucky",
                  "homelab-agent", "homelab-guardian"):
            if has_init(s):
                hard.append(s)
        if has_init("uhttpd") and not nginx_stack:
            hard.append("uhttpd")
        if args.with_docker == "yes":
            hard.append("dockerd")
        ok_running, bad_running, bad_missing = [], [], []
        for s in hard:
            st = service_running(svcs, s)
            if st is True:
                ok_running.append(s)
            elif st is False:
                bad_running.append(s)
            else:
                bad_missing.append(s)
        if bad_running or bad_missing:
            detail = []
            if bad_running:
                detail.append("已注册但未运行: " + ", ".join(bad_running))
            if bad_missing:
                detail.append("未注册: " + ", ".join(bad_missing))
            detail.append("正常运行: " + (", ".join(ok_running) or "无"))
            add(FAIL, "核心/第三方服务运行状态", "；".join(detail))
        else:
            add(PASS, "核心/第三方服务运行状态", "全部运行中: " + ", ".join(ok_running))

        soft = [s for s in ("openbox-panel", "ttyd", "rpcd", "quickfile") if has_init(s) or s == "rpcd"]
        soft_ok, soft_bad, soft_missing = [], [], []
        for s in soft:
            st = service_running(svcs, s)
            if st is True:
                soft_ok.append(s)
            elif st is None:
                soft_missing.append(s)
            else:
                soft_bad.append(s)
        if soft_bad or soft_missing:
            add(WARN, "其余服务运行状态",
                f"未运行: {', '.join(soft_bad) or '-'}；未注册: {', '.join(soft_missing) or '-'}；正常: {', '.join(soft_ok) or '-'}")
        else:
            add(PASS, "其余服务运行状态", "全部运行中: " + ", ".join(soft))

        # 上游默认关闭 / 按需启用的第三方服务：不要求开机常驻，只要程序存在、能在面板中开启即可
        ondemand = [
            ("bandix", "默认配置 traffic/connections/dns 全为关闭（上游设计），面板开启后才启动"),
            ("mosdns", "默认 enabled=0，在 MosDNS 面板启用后才启动"),
            ("watchdog", "默认 enable=0，在看门狗面板启用后才启动"),
            ("filebrowser", "默认未启用，在文件浏览器面板启用后才启动"),
            ("tasks", "taskd 任务调度器，无任务时不创建常驻实例（按需运行）"),
            ("openbox", "需先生成 /opt/open-box/etc/config.json，在 Openbox 面板配置后才启动内核"),
        ]
        od = []
        for name, why in ondemand:
            if not has_init(name):
                continue
            st = service_running(svcs, name)
            state = "运行中" if st is True else ("未运行" if st is False else "未注册")
            od.append(f"{name}={state}（{why}）")
        if od:
            add(INFO, "默认关闭/按需启用的第三方服务", "；".join(od))
        else:
            add(INFO, "默认关闭/按需启用的第三方服务", "未安装相关插件（已在 shell/apk-custom-packages.sh 中关闭）")

    # ---- 开机自启 ----
    init_states = {}
    for line in sec.get("initd", "").splitlines():
        parts = line.split()
        if len(parts) == 2:
            init_states[parts[0]] = parts[1]
    hard_enable = ["dropbear", "dnsmasq"]
    if args.with_docker == "yes":
        hard_enable += ["dockerd", "docker-data"]
    for s in ("bandix", "lucky", "mosdns", "openbox", "tasks", "homelab-cgroup",
              "homelab-agent", "homelab-guardian", "nginx", "uwsgi", "quickstart",
              "device-gateway"):
        if init_states.get(s) not in (None, "NOINIT"):
            hard_enable.append(s)
    if not nginx_stack and "uhttpd" not in hard_enable and init_states.get("uhttpd") not in (None, "NOINIT"):
        hard_enable.append("uhttpd")
    not_enabled = [s for s in hard_enable if init_states.get(s) != "ENABLED"]
    if not_enabled:
        add(FAIL, "开机自启（/etc/init.d/* enabled）",
            ", ".join(f"{s}={init_states.get(s, '?')}" for s in not_enabled))
    else:
        add(PASS, "开机自启（/etc/init.d/* enabled）", f"{len(hard_enable)} 项全部 ENABLED")
    soft_enable = [s for s in ["openbox-panel", "istore", "filebrowser", "ttyd", "watchdog"]
                   if init_states.get(s) not in (None, "NOINIT")]
    soft_not = [s for s in soft_enable if init_states.get(s) != "ENABLED"]
    if soft_not:
        add(WARN, "其余服务自启", ", ".join(f"{s}={init_states.get(s, '?')}" for s in soft_not))
    elif soft_enable:
        add(INFO, "其余服务自启", "全部 ENABLED: " + ", ".join(soft_enable))

    # ---- Web / LuCI（nginx+uwsgi 栈 或 默认 uhttpd 栈，均启用 443 与 80→443 跳转）----
    http_txt = sec.get("luci_http", "")
    ok_codes = (200, 301, 302, 303, 307, 308, 401, 403)
    redir_codes = (301, 302, 303, 307, 308)

    def _parse_redirect(txt, key):
        m = re.search(r"(?:^|\n)" + key + r":(\d+)\s*(\S*)", txt)
        if not m:
            return None, ""
        return int(m.group(1)), m.group(2)

    m_root = re.search(r"(?:^|\n)ROOT_HTTP:(\d+) SIZE:(\d+)", http_txt)
    root_code = int(m_root.group(1)) if m_root else None
    ip_txt = sec.get("luci_http_ip", "")
    m_lan = re.search(r"^LANIP=(\S+)\s*$", ip_txt, re.M)
    lanip = m_lan.group(1) if m_lan else ""

    # HTTP→HTTPS 重定向（127.0.0.1 与 LAN IP）
    rc, rurl = _parse_redirect(http_txt, "REDIRECT")
    rc_root, rurl_root = _parse_redirect(http_txt, "REDIRECT_ROOT")
    rc_ip, rurl_ip = _parse_redirect(ip_txt, "REDIRECT_IP")
    lan_redir_ok = (not lanip) or (rc_ip in redir_codes and rurl_ip.lower().startswith("https://"))
    if rc in redir_codes and rurl.lower().startswith("https://") and lan_redir_ok:
        detail = f"HTTP {rc} → {rurl}"
        if rc_root in redir_codes:
            detail += f"；根路径 HTTP {rc_root} → {rurl_root}"
        if lanip:
            detail += f"；LAN({lanip}) HTTP {rc_ip} → {rurl_ip}"
        add(PASS, "HTTP→HTTPS 重定向（80→443）", detail)
    else:
        add(FAIL, "HTTP→HTTPS 重定向（80→443）",
            f"127.0.0.1: HTTP {rc} → {rurl}；根路径 HTTP {rc_root} → {rurl_root}；"
            f"LAN({lanip or '无'}): HTTP {rc_ip} → {rurl_ip}")

    # HTTPS 页面（127.0.0.1 与 LAN IP）
    https_txt = sec.get("luci_https", "")
    m_hl = re.search(r"^HTTPS_LOCAL:(\d+)\s+(\d+)", https_txt, re.M)
    hl_code = int(m_hl.group(1)) if m_hl else None
    hl_size = int(m_hl.group(2)) if m_hl else 0
    m_h = re.search(r"^HTTPS:(\d+)\s+(\d+)", https_txt, re.M)
    h_code = int(m_h.group(1)) if m_h else None
    h_size = int(m_h.group(2)) if m_h else 0
    if hl_code in ok_codes and hl_size > 0:
        add(PASS, "Web 页面（https://127.0.0.1/cgi-bin/luci/）", f"HTTPS {hl_code}，{hl_size} 字节")
    else:
        add(FAIL, "Web 页面（https://127.0.0.1/cgi-bin/luci/）",
            f"HTTPS {hl_code}，{hl_size} 字节；{https_txt[:200]!r}")
    if lanip:
        if h_code in ok_codes and h_size > 0:
            add(PASS, f"Web 页面（https://{lanip}/cgi-bin/luci/）", f"HTTPS {h_code}，{h_size} 字节")
        else:
            add(FAIL, f"Web 页面（https://{lanip}/cgi-bin/luci/）", f"HTTPS {h_code}，{h_size} 字节")
    else:
        add(WARN, "Web 页面（LAN IP 访问）", "未获取到 br-lan IPv4 地址")
    if root_code in redir_codes:
        add(PASS, "Web 页面（http://127.0.0.1/）", f"HTTP {root_code}（重定向到 HTTPS）")
    elif root_code in ok_codes:
        add(PASS, "Web 页面（http://127.0.0.1/）", f"HTTP {root_code}")
    else:
        add(WARN, "Web 页面（http://127.0.0.1/）", f"HTTP {root_code}")

    # ---- LuCI 内嵌网页终端 ttyd 的 HTTPS（强制 HTTPS 后避免 iframe 混合内容被浏览器拦截）----
    if has_init("ttyd"):
        ttyd_txt = sec.get("ttyd_tls", "")
        m_ts = re.search(r"^TTYD_SSL:(\S*)", ttyd_txt, re.M)
        ttyd_ssl = m_ts.group(1) if m_ts else ""
        m_th = re.search(r"^TTYD_HTTPS:(\d+)\s+(\d+)", ttyd_txt, re.M)
        th_code = int(m_th.group(1)) if m_th else None
        th_size = int(m_th.group(2)) if m_th else 0
        if ttyd_ssl == "1" and th_code in ok_codes and th_size > 0:
            add(PASS, "ttyd HTTPS（7681，供 LuCI 内嵌终端使用）", f"ssl=1，HTTPS {th_code}，{th_size} 字节")
        else:
            add(FAIL, "ttyd HTTPS（7681，供 LuCI 内嵌终端使用）",
                f"ssl={ttyd_ssl!r}，HTTPS {th_code}，{th_size} 字节；{ttyd_txt[:200]!r}")
        m_thl = re.search(r"^TTYD_HTTPS_LAN:(\d+)\s+(\d+)", ttyd_txt, re.M)
        if lanip:
            thl_code = int(m_thl.group(1)) if m_thl else None
            thl_size = int(m_thl.group(2)) if m_thl else 0
            if thl_code in ok_codes and thl_size > 0:
                add(PASS, f"ttyd 局域网访问（https://{lanip}:7681/）", f"HTTPS {thl_code}，{thl_size} 字节")
            else:
                add(FAIL, f"ttyd 局域网访问（https://{lanip}:7681/）", f"HTTPS {thl_code}，{thl_size} 字节")

    # ---- 统一 LAN 证书（含 IP SAN、被系统信任）与 HomeLab 控制台 ----
    chl_txt = sec.get("cert_hl", "")
    m_lc = re.search(r"^LAN_CERT:(\S+)", chl_txt, re.M)
    m_sl = re.search(r"^STRICT_LUCI:(\d+)", chl_txt, re.M)
    m_st = re.search(r"^STRICT_TTYD:(\d+)", chl_txt, re.M)
    strict_luci = int(m_sl.group(1)) if m_sl else None
    strict_ttyd = int(m_st.group(1)) if m_st else None
    if m_lc and strict_luci in ok_codes and (not has_init("ttyd") or strict_ttyd in ok_codes):
        detail = f"证书已写入系统信任目录，严格校验 LuCI={strict_luci}"
        if has_init("ttyd"):
            detail += f"，ttyd={strict_ttyd}"
        add(PASS, "LAN 证书 SAN/信任（文件管理等 Go 后端 TLS 校验依赖）", detail)
    elif m_lc:
        add(FAIL, "LAN 证书 SAN/信任（文件管理等 Go 后端 TLS 校验依赖）",
            f"严格校验 LuCI={strict_luci}，ttyd={strict_ttyd}；{chl_txt[:200]!r}")
    else:
        add(WARN, "LAN 证书 SAN/信任", "未采集到 /etc/ssl/certs/lan-selfsigned.crt")

    if has_init("homelab-agent") and has_init("nginx"):
        m_hp = re.search(r"^HL_PAGE:(\d+)\s+(\d+)", chl_txt, re.M)
        hp_code = int(m_hp.group(1)) if m_hp else None
        hp_size = int(m_hp.group(2)) if m_hp else 0
        m_hloc = re.search(r"^HL_LOCATIONS:(\d+)", chl_txt, re.M)
        hloc = int(m_hloc.group(1)) if m_hloc else 0
        m_hdist = re.search(r"^HL_DIST:.*index\.html", chl_txt, re.M)
        m_hauth = re.search(r"^HL_AUTH:.*auth\.json", chl_txt, re.M)
        m_hh = re.search(r"^HL_HEALTH:(.*)$", chl_txt, re.M)
        health = m_hh.group(1).strip() if m_hh else ""
        hl_ok = (hp_code in ok_codes and hp_size > 0 and hloc > 0 and m_hdist and m_hauth
                 and re.search(r'"ok"\s*:\s*true', health))
        if hl_ok:
            add(PASS, "HomeLab 控制台（/hl 与 /api/v1/health）",
                f"/hl HTTPS {hp_code}（{hp_size} 字节），locations {hloc} 处代理，health {health[:80]}")
        else:
            add(FAIL, "HomeLab 控制台（/hl 与 /api/v1/health）",
                f"/hl={hp_code}/{hp_size}，dist={'ok' if m_hdist else 'missing'}，"
                f"auth={'ok' if m_hauth else 'missing'}，locations={hloc}，health={health[:100]!r}")
        m_hsite = re.search(r"^HL_SITE:.*site\.json", chl_txt, re.M)
        m_hb = re.search(r"^HL_BOOTSTRAP:.*homelab-bootstrap", chl_txt, re.M)
        m_hhost = re.search(r"^HL_HEALTH_LANHOST:(.*)$", chl_txt, re.M)
        host_health = m_hhost.group(1).strip() if m_hhost else ""
        if m_hsite and m_hb and re.search(r'"ok"\s*:\s*true', host_health):
            add(PASS, "HomeLab site.json / 局域网 Host 健康检查（192.168.100.1）",
                f"site.json 存在，bootstrap 已安装，host=192.168.100.1 health {host_health[:90]}")
        else:
            add(FAIL, "HomeLab site.json / 局域网 Host 健康检查（192.168.100.1）",
                f"site.json={'ok' if m_hsite else 'missing'}，bootstrap={'ok' if m_hb else 'missing'}，"
                f"host health={host_health[:120]!r}")
        m_hpw = re.search(r"^HL_INITPASS:(.*)$", chl_txt, re.M)
        m_hlogin = re.search(r"^HL_LOGIN:(.*)$", chl_txt, re.M)
        hpw = m_hpw.group(1).strip() if m_hpw else ""
        hlogin = m_hlogin.group(1).strip() if m_hlogin else ""
        if hpw == "password" and re.search(r'"ok"\s*:\s*true', hlogin):
            add(PASS, "HomeLab 默认初始密码（password）",
                f"initial-password.txt=password，/api/v1/auth/login 返回 {hlogin[:90]}")
        else:
            add(FAIL, "HomeLab 默认初始密码（password）",
                f"initial-password.txt={hpw!r}，login={hlogin[:140]!r}")

    # ---- 文件管理 quickfile：HTTPS 会话 Cookie 适配（sysauth_https -> sysauth_http）----
    qf_txt = sec.get("quickfile", "")
    if nginx_stack and "QF_INSTALLED:yes" in qf_txt:
        m_qp = re.search(r"^QF_PAGE:(\d+)", qf_txt, re.M)
        m_qapi = re.search(r"^QF_API:(\d+)", qf_txt, re.M)
        m_qtitle = re.search(r"^QF_PAGE_TITLE:(.*)$", qf_txt, re.M)
        m_qfix = re.search(r"^QF_COOKIE_FIX:(\d+)", qf_txt, re.M)
        m_qbody = re.search(r"^QF_API_BODY:(.*)$", qf_txt, re.M)
        m_qver = re.search(r"^QF_VERSION:(.*)$", qf_txt, re.M)
        m_qlogin = re.search(r"^QF_LOGIN:(\d+)", qf_txt, re.M)
        m_qsid = re.search(r"^QF_SID:([0-9a-f]{32})", qf_txt, re.M)
        m_qluci = re.search(r"^QF_LUCI_CHECK:(\d+)", qf_txt, re.M)
        qp = int(m_qp.group(1)) if m_qp else None
        qapi = int(m_qapi.group(1)) if m_qapi else None
        qtitle = m_qtitle.group(1).strip() if m_qtitle else ""
        qfix = int(m_qfix.group(1)) if m_qfix else 0
        qbody = m_qbody.group(1).strip() if m_qbody else ""
        qver = m_qver.group(1).strip() if m_qver else ""
        qlogin = int(m_qlogin.group(1)) if m_qlogin else None
        qsid_ok = bool(m_qsid)
        qluci = int(m_qluci.group(1)) if m_qluci else None
        if (qlogin in (200, 302, 303, 307, 308) and qsid_ok
                and qp in ok_codes and "Quick" in qtitle
                and qapi == 200 and (qbody.startswith("[") or qbody.startswith("{"))):
            add(PASS, "文件管理 quickfile 会话校验（sysauth_https Cookie 适配）",
                f"{qver}；cookie 映射 {qfix} 处；LuCI 登录 {qlogin}；"
                f"会话校验接口 {qluci}；页面 {qp}（{qtitle}），/api/list {qapi}，返回 {qbody[:60]}")
        else:
            add(FAIL, "文件管理 quickfile 会话校验（sysauth_https Cookie 适配）",
                f"{qver}；cookie 映射 {qfix} 处；LuCI 登录 {qlogin}（会话={'' if qsid_ok else '缺失'}），"
                f"会话校验接口 {qluci}；页面 {qp}（{qtitle!r}），/api/list {qapi}，body={qbody[:100]!r}")

    ubus_txt = sec.get("luci_ubus_login", "")
    if "ubus_rpc_session" in ubus_txt:
        add(PASS, "LuCI 登录接口（https://127.0.0.1/ubus，root 空密码）", "已获取会话 token")
    else:
        add(WARN, "LuCI 登录接口（https://127.0.0.1/ubus，root 空密码）", f"响应: {ubus_txt[:160]!r}")

    # ---- LuCI 菜单与视图 ----
    menus = parse_menu_objects(sec)
    # 重新解析一遍同时收集坏 JSON
    bad_json = []
    cur_file, buf = None, []

    def _flush():
        nonlocal cur_file, buf
        if cur_file:
            try:
                json.loads("\n".join(buf))
            except Exception as e:
                bad_json.append(f"{os.path.basename(cur_file)}: {e}")
        cur_file, buf = None, []

    for line in sec.get("menu_dump", "").splitlines():
        m = re.match(r"^###FILE:(.+)$", line.strip())
        if m:
            _flush()
            cur_file = m.group(1).strip()
            buf = []
        elif cur_file is not None:
            buf.append(line)
    _flush()
    if bad_json:
        add(FAIL, "LuCI 菜单 JSON 有效性", "; ".join(bad_json[:4]) + f"（共 {len(bad_json)} 个）")
    elif menus:
        add(PASS, "LuCI 菜单 JSON 有效性", f"{len(menus)} 个菜单文件均可解析")
    else:
        add(WARN, "LuCI 菜单 JSON 有效性", "未采集到 menu.d 内容")

    # 第三方 LuCI 菜单：仅对当前构建实际启用（且镜像内已安装对应服务/包）的应用做校验
    comp_menus = [
        ("luci-app-homelab.json", "homelab-agent", None),
        ("luci-app-lucky.json", "lucky", None),
        ("luci-app-watchdog.json", "watchdog", None),
        ("luci-app-bandix.json", "bandix", None),
        ("luci-app-mosdns.json", "mosdns", None),
        ("luci-app-openbox.json", "openbox", None),
        ("luci-app-bing-wallpaper.json", None, "luci-app-bing-wallpaper"),
        ("luci-app-obr.json", None, "luci-app-obr"),
        ("luci-app-device-gateway.json", "device-gateway", None),
    ]
    key_menus = []
    for mf, svc, pkg in comp_menus:
        if svc is not None:
            if has_init(svc):
                key_menus.append(mf)
        elif pkg is not None and want(pkg):
            key_menus.append(mf)
    have = {os.path.basename(f) for f in menus}
    miss_menu = [m for m in key_menus if m not in have]
    if not key_menus:
        add(INFO, "第三方 LuCI 应用菜单", "当前构建未启用第三方 LuCI 应用（shell/apk-custom-packages.sh 已全部注释），跳过校验")
    elif miss_menu:
        add(FAIL, "第三方 LuCI 应用菜单", "缺少: " + ", ".join(miss_menu))
    else:
        add(PASS, "第三方 LuCI 应用菜单", f"{len(key_menus)} 个应用菜单全部存在")

    views_txt = sec.get("views", "")
    view_missing = re.findall(r"^VIEW_MISSING:(.+)$", views_txt, re.M)
    key_view_paths = set()
    for f, obj in menus.items():
        if os.path.basename(f) in key_menus and isinstance(obj, dict):
            for v in obj.values():
                act = v.get("action") if isinstance(v, dict) else None
                if isinstance(act, dict) and act.get("type") == "view" and isinstance(act.get("path"), str):
                    key_view_paths.add(act["path"])
    miss_key = [p for p in view_missing if p in key_view_paths]
    miss_other = [p for p in view_missing if p not in key_view_paths]
    if miss_key:
        add(FAIL, "LuCI 视图文件", "第三方应用缺少视图: " + ", ".join(miss_key))
    elif view_missing:
        add(WARN, "LuCI 视图文件", f"非第三方菜单有缺失（共 {len(miss_other)}）: " + ", ".join(miss_other[:6]))
    elif "VIEW_OK:" in views_txt:
        add(PASS, "LuCI 视图文件", f"{views_txt.count('VIEW_OK:')} 个视图文件均存在")
    else:
        add(WARN, "LuCI 视图文件", "未采集到视图检查结果")

    # ---- 指定网关 device-gateway ----
    dg_txt = sec.get("device_gateway", "")
    if has_init("device-gateway"):
        def dgv(key):
            mm = re.search(r"^" + re.escape(key) + r":(.*)$", dg_txt, re.M)
            return mm.group(1).strip() if mm else ""

        dg_enabled = dgv("DG_ENABLED") == "yes"
        dg_config = dgv("DG_CONFIG")
        dg_sync = dgv("DG_SYNC") == "yes"
        dg_menu = dgv("DG_MENU") == "yes"
        dg_acl = dgv("DG_ACL") == "yes"
        dg_flock = dgv("DG_FLOCK") == "yes"
        dg_status = dgv("DG_STATUS")
        dg_check = dgv("DG_CHECK")
        dg_check_log = dgv("DG_CHECK_LOG")
        dg_rc = dgv("DG_RC")
        dg_menu_obj = menus.get("/usr/share/luci/menu.d/luci-app-device-gateway.json")
        dg_menu_ok = (isinstance(dg_menu_obj, dict)
                      and isinstance(dg_menu_obj.get("admin/network/device-gateway"), dict)
                      and dg_menu_obj["admin/network/device-gateway"].get("action", {}).get("path") == "device-gateway/rules")
        dg_view_ok = "VIEW_OK:device-gateway/rules" in views_txt
        dg_problems = []
        if not dg_enabled:
            dg_problems.append("init 未启用")
        if not dg_rc.strip():
            dg_problems.append("/etc/rc.d 缺少自启链接")
        if dg_config != "1":
            dg_problems.append(f"uci main.enabled={dg_config!r}")
        if not dg_sync:
            dg_problems.append("缺少 /usr/libexec/device-gateway-sync")
        if not dg_flock:
            dg_problems.append("缺少 flock 依赖")
        if not dg_menu:
            dg_problems.append("缺少 LuCI 菜单")
        if not dg_acl:
            dg_problems.append("缺少 rpcd ACL")
        if not dg_menu_ok:
            dg_problems.append("菜单内容异常")
        if not dg_view_ok:
            dg_problems.append("缺少视图 device-gateway/rules")
        if not dg_status:
            dg_problems.append("未生成 /tmp/device-gateway.status（同步未成功执行）")
        elif "错误" in dg_status:
            dg_problems.append(f"同步报错: {dg_status[:80]}")
        if dg_check != "0":
            dg_problems.append(f"device-gateway-sync --check rc={dg_check} {dg_check_log[:80]}")
        if dg_problems:
            add(FAIL, "指定网关 device-gateway 功能校验",
                "；".join(dg_problems) + f"；状态: {dg_status[:80]}")
        else:
            add(PASS, "指定网关 device-gateway 功能校验",
                f"init 自启（{dg_rc.strip()}），uci enabled=1，菜单/视图/ACL 齐全，"
                f"device-gateway-sync --check 通过，状态: {dg_status[:60]}")

    # ---- 关键可执行文件（按实际安装的组件校验）----
    bins_txt = sec.get("binaries", "")
    missing_bins = set(re.findall(r"^MISSING:(.+)$", bins_txt, re.M))
    req_bins = {}
    if args.with_docker == "yes":
        req_bins["containerd"] = ["/usr/bin/containerd"]
        req_bins["dockerd"] = ["/usr/bin/dockerd"]
    if has_init("homelab-agent"):
        req_bins["homelab-agent"] = ["/usr/local/bin/homelab-agent"]
    if has_init("bandix"):
        req_bins["bandix"] = ["/usr/bin/bandix"]
    if has_init("openbox"):
        req_bins["open-box CLI"] = ["/usr/bin/open-box"]
        req_bins["openbox-panel"] = ["/opt/open-box/bin/openbox-panel"]
        req_bins["sing-box"] = ["/opt/open-box/bin/sing-box"]
        req_bins["mihomo"] = ["/opt/open-box/bin/mihomo"]
    if has_init("tasks"):
        req_bins["taskd"] = ["/usr/libexec/taskd"]
    if has_init("mosdns"):
        req_bins["mosdns"] = ["/usr/sbin/mosdns", "/usr/bin/mosdns"]
    if has_init("device-gateway"):
        req_bins["device-gateway"] = ["/usr/libexec/device-gateway-sync"]
    if not nginx_stack:
        req_bins["uhttpd"] = ["/usr/sbin/uhttpd"]
        req_bins["px5g"] = ["/usr/sbin/px5g"]
    bin_missing = [k for k, paths in req_bins.items() if all(p in missing_bins for p in paths)]
    if bin_missing:
        add(FAIL, "关键程序文件", "缺失: " + ", ".join(bin_missing))
    else:
        add(PASS, "关键程序文件", f"{len(req_bins)} 项全部存在")
    store_installed = "/usr/lib/lua/luci/controller/store.lua" not in missing_bins
    add(INFO, "iStore 商店", "已安装 luci-app-store（store 控制器存在）" if store_installed else "未安装 luci-app-store")

    # ---- 第三方二进制能否执行 ----
    ver_txt = sec.get("ver", "")
    ver_lines = [l.strip() for l in ver_txt.splitlines() if l.strip()]
    if has_init("mosdns"):
        mos_line = next((l for l in ver_lines if l not in ("MOSDNS_ABSENT", "SINGBOX_ABSENT")), "")
        if re.match(r"^v?\d+\.\d+", mos_line):
            add(PASS, "mosdns 可执行", mos_line[:90])
        else:
            add(FAIL, "mosdns 可执行", f"`mosdns version` 输出异常: {ver_txt[:160]!r}")
    else:
        add(INFO, "mosdns 可执行", "未安装 mosdns（shell/apk-custom-packages.sh 中已关闭）")
    if has_init("openbox"):
        sb_line = next((l for l in ver_lines if "sing-box version" in l.lower()), "")
        if sb_line:
            add(PASS, "sing-box 可执行", sb_line[:90])
        else:
            add(FAIL, "sing-box 可执行", f"`sing-box version` 输出异常: {ver_txt[:160]!r}")
    else:
        add(INFO, "sing-box 可执行", "未安装 Open-Box / sing-box（shell/apk-custom-packages.sh 中已关闭）")

    # ---- cgroup v2（homelab-agent / homelab-guardian 的资源限制依赖）----
    cg = sec.get("cgroup", "")
    m_ctrl = re.search(r"CONTROLLERS:\s*(.*)", cg)
    m_sub = re.search(r"SUBTREE:\s*(.*)", cg)
    ctrl = m_ctrl.group(1).split() if m_ctrl else []
    sub = m_sub.group(1).split() if m_sub else []
    need_cg = ["cpu", "memory", "pids"]
    miss_cg = sorted(set([c for c in need_cg if c not in ctrl] + [c for c in need_cg if c not in sub]))
    if not has_init("homelab-cgroup"):
        add(INFO, "cgroup v2 控制器（homelab-agent/guardian 依赖）",
            f"未安装 HomeLab，跳过校验（controllers={' '.join(ctrl) or '空'}；subtree_control={' '.join(sub) or '空'}）")
    elif miss_cg:
        add(FAIL, "cgroup v2 控制器（homelab-agent/guardian 依赖）",
            f"controllers={' '.join(ctrl) or '空'}；subtree_control={' '.join(sub) or '空'}；缺少: {', '.join(miss_cg)}")
    else:
        add(PASS, "cgroup v2 控制器（homelab-agent/guardian 依赖）", "cpu/memory/pids 可用且已在 subtree_control 开启")

    # ---- Docker ----
    if args.with_docker != "yes":
        add(INFO, "Docker", "本次构建未启用 Docker，跳过相关检查")
    else:
        dv = sec.get("docker_ver", "")
        if "Docker version" in dv:
            add(PASS, "Docker 客户端/服务端二进制", next(l.strip() for l in dv.splitlines() if "Docker version" in l)[:80])
        else:
            add(FAIL, "Docker 客户端/服务端二进制", f"输出异常: {dv[:140]!r}")
        di = sec.get("docker_info", "")
        if "Server Version" in di:
            sv = re.search(r"Server Version:\s*(\S+)", di)
            drv = re.search(r"Storage Driver:\s*(\S+)", di)
            add(PASS, "Docker 守护进程（docker info）",
                f"Server {sv.group(1) if sv else '?'} / Storage {drv.group(1) if drv else '?'}")
        else:
            add(FAIL, "Docker 守护进程（docker info）", f"无法连接或输出异常: {di[:200]!r}")
        ds = sec.get("docker_storage", "")
        mnt_lines = [l for l in ds.splitlines()
                     if "/opt/docker" in l and any(fs in l for fs in ("ext4", "overlay", "f2fs", "tmpfs"))]
        if any("ext4" in l for l in mnt_lines):
            add(PASS, "Docker 数据目录 /opt/docker", "已挂载独立 ext4 文件系统（可正常使用 overlayfs 存储驱动）")
        elif mnt_lines:
            add(FAIL, "Docker 数据目录 /opt/docker",
                "未挂载独立 ext4（仍在 overlayfs/f2fs 上，嵌套 overlay 会导致容器无法运行）: " + mnt_lines[0][:100])
        else:
            add(WARN, "Docker 数据目录 /opt/docker", "未获取到挂载信息")

        dr = sec.get("docker_run", "")
        dr_err = re.search(r"(Error response from daemon|failed to mount|Cannot connect|error during connect|permission denied)", dr, re.I)
        dr_ver = re.search(r"^v?\d+\.\d+[\w.\-]*\s*$", dr, re.M)
        if dr_err:
            add(FAIL, "Docker 运行容器（import + run，离线）", f"输出异常: {dr[-260:]!r}")
        elif "SMOKE_DOCKER_OK" in dr:
            add(PASS, "Docker 运行容器（import + run，离线）", "容器内 busybox 输出 SMOKE_DOCKER_OK")
        elif dr_ver:
            add(PASS, "Docker 运行容器（import + run，离线）", f"容器内 mosdns 输出: {dr_ver.group(0).strip()[:90]}")
        else:
            add(FAIL, "Docker 运行容器（import + run，离线）", f"输出异常: {dr[-260:]!r}")
        dps = sec.get("docker_ps", "")
        add(INFO, "Docker 容器列表", (dps.splitlines()[1] if len(dps.splitlines()) > 1 else dps or "-")[:120])

    # ---- 日志 ----
    dmesg_err = sec.get("dmesg_err", "").strip()
    if dmesg_err:
        add(FAIL, "内核日志（dmesg）无崩溃/OOM", dmesg_err[:300].replace("\n", " | "))
    else:
        add(PASS, "内核日志（dmesg）无崩溃/OOM", "未发现 segfault/Oops/Call Trace/OOM")

    log_err = sec.get("logread_err", "").strip()
    if log_err:
        lines = [l for l in log_err.splitlines() if l.strip()]
        if nginx_stack:
            # nginx 栈下 uhttpd 已停用，其残留报错行降级为 INFO
            bad = [l for l in lines if not re.search(r"uhttpd", l, re.I)]
            uhttpd_only = [l for l in lines if re.search(r"uhttpd", l, re.I)]
        else:
            # uhttpd 栈下 uhttpd 是 Web 服务本体，其异常必须计入 FAIL
            bad = lines
            uhttpd_only = []
        if bad:
            add(FAIL, "系统日志无进程崩溃", " | ".join(bad)[:300])
        else:
            add(PASS, "系统日志无进程崩溃", "未发现 segfault/crash/OOM")
        if uhttpd_only:
            add(INFO, "uhttpd 日志（Web 由 nginx+uwsgi+quickstart 提供，uhttpd 已停用）", " | ".join(uhttpd_only)[:200])
    else:
        add(PASS, "系统日志无进程崩溃", "未发现 segfault/crash/OOM")

    warns = [l for l in sec.get("logread_warn", "").splitlines() if l.strip()]
    if warns:
        add(INFO, "系统日志中的 error/failed 级别提示",
            f"共 {len(warns)} 条，示例: " + " || ".join(l.strip()[:90] for l in warns[:3]))
    else:
        add(INFO, "系统日志中的 error/failed 级别提示", "无")


def write_report(work, boot_seconds, args):
    n_fail = sum(1 for r in RESULTS if r["level"] == FAIL)
    n_warn = sum(1 for r in RESULTS if r["level"] == WARN)
    n_pass = sum(1 for r in RESULTS if r["level"] == PASS)
    verdict = "✅ 全部通过（所有检查项 PASS）" if n_fail == 0 else f"❌ 有 {n_fail} 项失败"
    order = {FAIL: 0, WARN: 1, PASS: 2, INFO: 3}
    rows = sorted(RESULTS, key=lambda r: order[r["level"]])
    icon = {FAIL: "❌ FAIL", WARN: "⚠️ WARN", PASS: "✅ PASS", INFO: "ℹ️ INFO"}
    lines = [
        "## QEMU 冒烟测试结果",
        "",
        f"- 镜像: `{os.path.basename(args.image)}`",
        f"- 配置: LAN IP `{args.expected_ip}` / 分区 `{args.profile}` / Docker `{args.with_docker}`",
        f"- 启动到登录耗时: {boot_seconds:.0f}s" if boot_seconds else "- 启动到登录耗时: -",
        f"- 结论: **{verdict}**（PASS {n_pass} / WARN {n_warn} / FAIL {n_fail}）",
        "",
        "| 结果 | 检查项 | 详情 |",
        "|---|---|---|",
    ]
    for r in rows:
        detail = r["detail"].replace("|", "\\|").replace("\n", " ")
        lines.append(f"| {icon[r['level']]} | {r['name']} | {detail} |")
    md = "\n".join(lines) + "\n"
    with open(os.path.join(work, "smoke-report.md"), "w", encoding="utf-8") as f:
        f.write(md)
    step_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if step_summary:
        with open(step_summary, "a", encoding="utf-8") as f:
            f.write(md + "\n")
    return n_fail


# --------------------------------------------------------------------------- #
# 串口回退
# --------------------------------------------------------------------------- #
def run_probe_via_serial(con, probe_text):
    """串口回退：用 heredoc 把探测脚本写入镜像（不依赖 base64 等可选 applet）。"""
    con.buf = ""
    con.send("rm -f /tmp/smoke_probe.sh; cat > /tmp/smoke_probe.sh <<'PROBE_EOF'\n")
    time.sleep(0.2)
    for line in probe_text.splitlines():
        con.send(line + "\n")
        time.sleep(0.02)
    con.send("PROBE_EOF\n")
    time.sleep(0.5)
    con.send("chmod +x /tmp/smoke_probe.sh; echo __PROBE_UPLOADED__\n")
    t0 = time.time()
    while time.time() - t0 < 60:
        con._pump(0.3)
        if "__PROBE_UPLOADED__" in con.buf:
            break
    cmd = "echo __SMOKE_BEGIN__; sh /tmp/smoke_probe.sh 2>&1; echo __SMOKE_END__"
    return con.run_marked(cmd, timeout=300)


# --------------------------------------------------------------------------- #
# 主流程
# --------------------------------------------------------------------------- #
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--image", required=True)
    ap.add_argument("--expected-ip", default="192.168.100.1")
    ap.add_argument("--profile", default="20G")
    ap.add_argument("--with-docker", default="yes")
    ap.add_argument("--probe", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "smoke-probe.sh"))
    ap.add_argument("--serial-log", help="串口日志路径（默认 <work>/serial.log）")
    ap.add_argument("--analyze-file", help="仅分析已有的探测输出文件（离线调试）")
    args = ap.parse_args()

    work = os.path.abspath(args.work)
    os.makedirs(work, exist_ok=True)
    probe_text = open(args.probe, encoding="utf-8").read()
    serial_log = args.serial_log or os.path.join(work, "serial.log")

    if args.analyze_file:
        raw = open(args.analyze_file, encoding="utf-8", errors="replace").read()
        analyze(split_sections(raw), args)
        n_fail = write_report(work, 0, args)
        sys.exit(1 if n_fail else 0)

    qemu = None
    con = None
    boot_seconds = 0
    try:
        t0 = time.time()
        qemu, sock = start_qemu(work, os.path.abspath(args.image))
        con = SerialConsole(sock, serial_log)
        con.connect(60)
        con.boot_and_login(720)
        boot_seconds = time.time() - t0
        con.wait_rcs_done(180)

        # 生成临时密钥并写入镜像
        key = os.path.join(work, "smoke_id_ed25519")
        for p in (key, key + ".pub"):
            if os.path.exists(p):
                os.unlink(p)
        subprocess.run(["ssh-keygen", "-t", "ed25519", "-N", "", "-q", "-f", key], check=True)
        pub = open(key + ".pub", encoding="utf-8").read().strip()

        # 串口逐行短命令发送（每行 < 90 字符），公钥用 printf 分片写入（不换行），
        # 发送端已按 4 字节/3ms 限速，避免 UART FIFO 溢出丢字符。
        setup_lines = [
            "echo __SMOKE_NET_BEGIN__",
            'TARGET=""; [ -d /sys/class/net/br-lan ] && TARGET=br-lan',
            '[ -n "$TARGET" ] || TARGET=$(ls /sys/class/net | grep -v "^lo$" | head -1)',
            'echo "NET_TARGET=$TARGET"',
            'ip link set "$TARGET" up 2>/dev/null',
            'ip addr add 10.0.2.15/24 dev "$TARGET" 2>/dev/null',
            "mkdir -p /etc/dropbear /root/.ssh",
            "rm -f /tmp/ak.txt",
        ]
        key_lines = []
        for i in range(0, len(pub), 32):
            frag = pub[i:i + 32]
            redir = ">" if i == 0 else ">>"
            key_lines.append("printf '%%s' '%s' %s /tmp/ak.txt" % (frag, redir))
        setup_lines += key_lines
        setup_lines += [
            'echo "KEYLEN$(wc -c < /tmp/ak.txt)K"',
            "cp /tmp/ak.txt /etc/dropbear/authorized_keys",
            "cp /tmp/ak.txt /root/.ssh/authorized_keys",
            "chmod 600 /etc/dropbear/authorized_keys /root/.ssh/authorized_keys",
            "rm -f /tmp/ak.txt",
            "echo __SMOKE_NET_READY__",
        ]
        con.buf = ""
        con.send_lines_slow(setup_lines, delay=0.15)
        t_s = time.time()
        get_ready = False
        key_ok = False
        while time.time() - t_s < 90:
            con._pump(0.3)
            m = re.search(r"^KEYLEN(\d+)K\r?$", con.buf, re.M)
            if m:
                key_ok = (int(m.group(1)) == len(pub))
            if re.search(r"^__SMOKE_NET_READY__\r?$", con.buf, re.M):
                get_ready = True
                break
        if get_ready:
            log(f"串口: 已配置测试网络与 SSH 公钥（{time.time() - t_s:.0f}s，密钥长度校验={'通过' if key_ok else '失败'}）")
        else:
            log("串口: 配置网络未看到完成标记（继续尝试 SSH）")

        probe_out = ""
        mode = "ssh"
        if ssh_wait(key, timeout=180):
            rc, out, err = ssh_run(key, probe_text, timeout=300)
            if rc == 0 and "###SECTION:sys" in out:
                probe_out = out
            else:
                log(f"SSH 执行探测脚本失败 rc={rc}: {(err or out)[:300]}")
            if probe_out:
                paths = collect_view_paths(split_sections(probe_out))
                if paths:
                    rc2, out2, _ = ssh_run(key, view_check_cmd(paths) + "\n", timeout=90)
                    if rc2 == 0:
                        probe_out += "\n###SECTION:views\n" + out2
        if not probe_out:
            mode = "serial"
            log("SSH 不可用，回退到串口执行探测脚本")
            probe_out = run_probe_via_serial(con, probe_text)
            paths = collect_view_paths(split_sections(probe_out))
            if paths:
                cmd = "echo __SMOKE_VIEW_BEGIN__; " + view_check_cmd(paths) + "; echo __SMOKE_END__"
                vout = con.run_marked(cmd, begin="__SMOKE_VIEW_BEGIN__", end="__SMOKE_END__", timeout=180)
                probe_out += "\n###SECTION:views\n" + vout

        with open(os.path.join(work, "guest-probe.log"), "w", encoding="utf-8") as f:
            f.write(probe_out)
        add(INFO, "测试通道", f"通过 {mode.upper()} 执行探测脚本" + (f"，启动到登录 {boot_seconds:.0f}s" if boot_seconds else ""))
        analyze(split_sections(probe_out), args)
    except Exception as e:
        add(FAIL, "QEMU 冒烟测试执行", f"{type(e).__name__}: {e}")
        if con is not None:
            log("---- 串口最后 40 行 ----")
            log(con.tail(3000))
        qerr = os.path.join(work, "qemu.err")
        if os.path.exists(qerr):
            log("---- qemu stderr ----")
            log(open(qerr, encoding="utf-8", errors="replace").read()[-1500:])
    finally:
        if qemu is not None:
            qemu.terminate()
            try:
                qemu.wait(timeout=10)
            except subprocess.TimeoutExpired:
                qemu.kill()

    n_fail = write_report(work, boot_seconds, args)
    sys.exit(1 if n_fail else 0)


if __name__ == "__main__":
    main()

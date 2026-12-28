#!/bin/sh
# 在待测镜像内执行（通过 ssh 注入），只采集信息、不做判定。
# 输出按 "###SECTION:<name>" 分段，由 smoke_test.py 解析判定。

sec() { echo "###SECTION:$1"; }

# 等待关键服务与 Web 前端就绪（TCG 模拟下启动较慢，最多等 240 秒）
sec wait
i=0
while [ $i -lt 120 ]; do
  ok=1
  for svc in nginx uwsgi quickstart dropbear homelab-agent homelab-guardian lucky rpcd; do
    ubus call service list "{\"name\":\"$svc\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true' || ok=0
  done
  if [ -x /etc/init.d/dockerd ] && /etc/init.d/dockerd enabled 2>/dev/null; then
    ubus call service list '{"name":"dockerd"}' 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true' || ok=0
  fi
  # Web 前端（nginx+uwsgi）就绪：/cgi-bin/luci/ 必须返回非 000 的 HTTP 状态（HTTP 302 + HTTPS 均需可用）
  code=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://127.0.0.1/cgi-bin/luci/ 2>/dev/null)
  case "$code" in ""|000) ok=0 ;; esac
  code=$(curl -sk -o /dev/null -m 3 -w '%{http_code}' https://127.0.0.1/cgi-bin/luci/ 2>/dev/null)
  case "$code" in ""|000) ok=0 ;; esac
  [ "$ok" = "1" ] && break
  sleep 2
  i=$((i+1))
done
sleep 2
echo "SETTLE_WAIT_SECONDS=$((i*2 + 2))"

sec sys
uname -a 2>&1
cat /etc/openwrt_release 2>&1
cat /proc/uptime 2>&1

sec mem
free -m 2>&1 | head -6

sec disk
df -h / /overlay /tmp /opt/docker 2>&1

sec uci_net
uci get network.lan.ipaddr 2>&1
uci show network 2>&1 | head -80

sec addr
ip -4 addr show 2>&1

sec route
ip route show 2>&1

sec proctcp
cat /proc/net/tcp /proc/net/tcp6 2>&1 | head -80

sec svc
ubus call service list 2>&1

sec ps
ps w 2>&1

sec rc
ls /etc/rc.d/ 2>&1

sec initd
for s in dockerd docker-data bandix lucky mosdns openbox openbox-panel homelab-agent homelab-guardian homelab-cgroup tasks watchdog istore uhttpd nginx uwsgi quickstart dropbear dnsmasq filebrowser ttyd; do
  if [ -x "/etc/init.d/$s" ]; then
    if /etc/init.d/$s enabled 2>/dev/null; then echo "$s ENABLED"; else echo "$s DISABLED"; fi
  else
    echo "$s NOINIT"
  fi
done

# cgroup v2 状态（homelab-agent / homelab-guardian 依赖）
sec cgroup
mount 2>&1 | grep -i cgroup | head -5
echo "CONTROLLERS: $(cat /sys/fs/cgroup/cgroup.controllers 2>&1)"
echo "SUBTREE: $(cat /sys/fs/cgroup/cgroup.subtree_control 2>&1)"
echo "CGROUP_ROOT: $(ls /sys/fs/cgroup 2>&1 | tr '\n' ' ')"
echo "AGENT_DIR: $(ls /sys/fs/cgroup/homelab-agent 2>&1 | tr '\n' ' ')"
echo "GUARDIAN_DIR: $(ls /sys/fs/cgroup/homelab-guardian 2>&1 | tr '\n' ' ')"

# 第三方服务的配置文件/目录是否存在（判断是否属于"默认未启用/未初始化"）
sec svc_info
for f in /etc/config/mosdns /etc/config/filebrowser /etc/config/tasks /etc/config/homelab-agent /etc/config/homelab-guardian /etc/config/homelab-cgroup /etc/config/watchdog /etc/config/bandix /etc/config/dockerd /opt/open-box/etc/config.json /etc/config/openbox; do
  if [ -f "$f" ]; then echo "###CFG:$f"; head -30 "$f" 2>&1; else echo "NOFILE:$f"; fi
done
echo "--- /overlay/apps/hl-home"
ls -la /overlay/apps/hl-home 2>&1 | head -15
echo "--- docker-data / init scripts in rc.d"
ls -l /etc/rc.d 2>/dev/null | grep -iE 'uhttpd|docker-data|nginx|uwsgi|quickstart|homelab' | sed 's/.* \//\//'
echo "--- uhttpd references"
echo "UHTTPD_LOG: $(logread 2>/dev/null | grep -i uhttpd | head -6 | tr '\n' '|')"
grep -n -iE 'uhttpd' /etc/init.d/* /etc/uci-defaults/* /etc/rc.local 2>/dev/null | head -12
echo "--- /etc/config/uhttpd"
cat /etc/config/uhttpd 2>/dev/null | head -25

sec luci_http
curl -s -m 8 -o /tmp/smoke_root.html -w 'ROOT_HTTP:%{http_code} SIZE:%{size_download}\n' http://127.0.0.1/ 2>&1
head -c 200 /tmp/smoke_root.html 2>&1
echo
curl -s -m 8 -o /tmp/smoke_login.html -w 'HTTP:%{http_code} SIZE:%{size_download}\n' http://127.0.0.1/cgi-bin/luci/ 2>&1
head -c 200 /tmp/smoke_login.html 2>&1
echo
echo "REDIRECT:$(curl -s -m 8 -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1/cgi-bin/luci/ 2>&1)"
echo "REDIRECT_ROOT:$(curl -s -m 8 -o /dev/null -w '%{http_code} %{redirect_url}' http://127.0.0.1/ 2>&1)"

sec luci_http_ip
LANIP=$(ip -4 addr show br-lan 2>/dev/null | awk '/inet /{sub(/\/.*/,"",$2); print $2; exit}')
echo "LANIP=$LANIP"
if [ -n "$LANIP" ]; then
  curl -s -m 8 -o /dev/null -w 'HTTP:%{http_code}\n' "http://$LANIP/cgi-bin/luci/" 2>&1
  echo "REDIRECT_IP:$(curl -s -m 8 -o /dev/null -w '%{http_code} %{redirect_url}' "http://$LANIP/cgi-bin/luci/" 2>&1)"
fi

sec luci_https
echo "CERT:$(ls -l /etc/nginx/conf.d/_lan.crt /etc/nginx/conf.d/_lan.key 2>&1 | tr '\n' ' ')"
echo "HTTPS_LOCAL:$(curl -sk -m 8 -o /tmp/smoke_https.html -w '%{http_code} %{size_download}' https://127.0.0.1/cgi-bin/luci/ 2>&1)"
if [ -n "$LANIP" ]; then
  curl -sk -m 8 -o /dev/null -w 'HTTPS:%{http_code} %{size_download}\n' "https://$LANIP/cgi-bin/luci/" 2>&1
else
  echo "HTTPS:000 0"
fi

sec luci_ubus_login
curl -sk -m 10 -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"call","params":["00000000000000000000000000000000","session","login",{"username":"root","password":""}]}' \
  https://127.0.0.1/ubus 2>&1
echo

sec menu_list
ls /usr/share/luci/menu.d/ 2>&1

sec menu_dump
for f in /usr/share/luci/menu.d/*.json; do
  echo "###FILE:$f"
  cat "$f" 2>&1
  echo
done

sec binaries
for b in /usr/bin/dockerd /usr/bin/containerd /usr/bin/runc /usr/sbin/mosdns /usr/bin/mosdns /usr/bin/bandix /usr/local/bin/homelab-agent /usr/bin/open-box /opt/open-box/bin/openbox-panel /opt/open-box/bin/sing-box /opt/open-box/bin/mihomo /usr/libexec/taskd /usr/share/watchdog/watchdog /usr/libexec/istore /usr/lib/lua/luci/controller/store.lua /sbin/mkfs.ext4 /usr/sbin/mkfs.ext4; do
  if [ -e "$b" ]; then ls -l "$b" 2>&1 | awk '{print $1, $5, $NF}'; else echo "MISSING:$b"; fi
done

sec ver
MOSD_BIN=/usr/bin/mosdns
[ -x /usr/sbin/mosdns ] && MOSD_BIN=/usr/sbin/mosdns
"$MOSD_BIN" version 2>&1 | head -2
if [ -x /opt/open-box/bin/sing-box ]; then /opt/open-box/bin/sing-box version 2>&1 | head -3; fi

sec logread_err
logread 2>&1 | grep -iE 'segfault|crash|core dumped|out of memory|killed process' | head -20

sec logread_warn
logread 2>&1 | grep -iE 'error|failed|cannot|unable|denied' | head -50

sec logread_tail
logread 2>&1 | tail -80

sec dmesg_err
dmesg 2>&1 | grep -iE 'segfault|general protection|Oops|BUG:|Call Trace|out of memory|killed process|blocked for more than' | head -30

sec docker_wait
i=0
while [ $i -lt 60 ]; do
  docker info >/dev/null 2>&1 && break
  sleep 2
  i=$((i+1))
done
echo "DOCKER_WAIT_SECONDS=$((i*2))"

sec docker_ver
docker --version 2>&1
dockerd --version 2>&1

sec docker_storage
mount 2>&1 | grep -E ' /opt/docker | /overlay | / ' | head -10
df -h /opt/docker /overlay / 2>&1
ls -la /opt/docker 2>&1 | head -12
for c in mkfs.ext4 mke2fs losetup mount; do echo "CMD:$c=$(command -v $c 2>/dev/null)"; done

sec docker_info
docker info 2>&1 | head -70

sec docker_ps
docker ps -a 2>&1 | head -20

sec docker_run
rm -rf /tmp/smoke_dk /tmp/smoke_dk.tar
mkdir -p /tmp/smoke_dk/bin /tmp/smoke_dk/lib
if [ -x "$MOSD_BIN" ]; then cp "$MOSD_BIN" /tmp/smoke_dk/bin/mosdns 2>&1; fi
if [ -e /lib/ld-musl-x86_64.so.1 ]; then cp -L /lib/ld-musl-x86_64.so.1 /tmp/smoke_dk/lib/ 2>&1; fi
if [ -e /lib/libc.so ]; then cp -L /lib/libc.so /tmp/smoke_dk/lib/ 2>&1; fi
tar -C /tmp/smoke_dk -cf /tmp/smoke_dk.tar . 2>&1
docker import /tmp/smoke_dk.tar smoketest/mosdns:local 2>&1
docker run --rm --network none smoketest/mosdns:local /bin/mosdns version 2>&1

sec end
echo SMOKE_PROBE_DONE

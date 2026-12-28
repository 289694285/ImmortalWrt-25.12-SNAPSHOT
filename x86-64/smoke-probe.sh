#!/bin/sh
# 在待测镜像内执行（通过 ssh 注入），只采集信息、不做判定。
# 输出按 "###SECTION:<name>" 分段，由 smoke_test.py 解析判定。

sec() { echo "###SECTION:$1"; }

# 等待关键服务就绪（TCG 模拟下启动较慢，最多等 120 秒）
sec wait
i=0
while [ $i -lt 60 ]; do
  ok=1
  for svc in uhttpd dropbear bandix lucky mosdns openbox; do
    ubus call service list "{\"name\":\"$svc\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true' || ok=0
  done
  [ "$ok" = "1" ] && break
  sleep 2
  i=$((i+1))
done
echo "SETTLE_WAIT_SECONDS=$((i*2))"

sec sys
uname -a 2>&1
cat /etc/openwrt_release 2>&1
cat /proc/uptime 2>&1

sec mem
free -m 2>&1 | head -6

sec disk
df -h / /overlay /tmp 2>&1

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
for s in dockerd bandix lucky mosdns openbox openbox-panel homelab-agent homelab-guardian homelab-cgroup tasks watchdog istore uhttpd dropbear dnsmasq filebrowser ttyd; do
  if [ -x "/etc/init.d/$s" ]; then
    if /etc/init.d/$s enabled 2>/dev/null; then echo "$s ENABLED"; else echo "$s DISABLED"; fi
  else
    echo "$s NOINIT"
  fi
done

sec luci_http
curl -s -m 8 -o /tmp/smoke_login.html -w 'HTTP:%{http_code} SIZE:%{size_download}\n' http://127.0.0.1/cgi-bin/luci/ 2>&1
head -c 300 /tmp/smoke_login.html 2>&1
echo

sec luci_http_ip
curl -s -m 8 -o /dev/null -w 'HTTP:%{http_code}\n' http://192.168.100.1/cgi-bin/luci/ 2>&1

sec luci_https
curl -sk -m 8 -o /dev/null -w 'HTTPS:%{http_code}\n' https://192.168.100.1/cgi-bin/luci/ 2>&1

sec luci_ubus_login
curl -s -m 8 -H 'Content-Type: application/json' \
  -d '{"id":1,"method":"call","params":["00000000000000000000000000000000","session","login",{"username":"root","password":""}]}' \
  http://127.0.0.1/ubus 2>&1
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
for b in /usr/bin/dockerd /usr/bin/containerd /usr/bin/runc /usr/sbin/mosdns /usr/bin/mosdns /usr/bin/bandix /usr/local/bin/homelab-agent /usr/bin/open-box /opt/open-box/bin/openbox-panel /opt/open-box/bin/sing-box /opt/open-box/bin/mihomo /usr/libexec/taskd /usr/share/watchdog/watchdog /usr/libexec/istore /usr/lib/lua/luci/controller/store.lua; do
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

#!/bin/sh
# 在待测镜像内执行（通过 ssh 注入），只采集信息、不做判定。
# 输出按 "###SECTION:<name>" 分段，由 smoke_test.py 解析判定。

sec() { echo "###SECTION:$1"; }

# 等待关键服务与 Web 前端就绪（TCG 模拟下启动较慢，最多等 240 秒）
sec wait
i=0
while [ $i -lt 120 ]; do
  ok=1
  for svc in dropbear dnsmasq rpcd; do
    ubus call service list "{\"name\":\"$svc\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true' || ok=0
  done
  # 仅对镜像内实际存在且已启用的服务做等待（插件全关时为最小系统，无 nginx/lucky/homelab 等）
  for svc in nginx uwsgi quickstart lucky homelab-agent homelab-guardian uhttpd dockerd; do
    if [ -x "/etc/init.d/$svc" ] && /etc/init.d/$svc enabled 2>/dev/null; then
      ubus call service list "{\"name\":\"$svc\"}" 2>/dev/null | grep -qE '"running"[[:space:]]*:[[:space:]]*true' || ok=0
    fi
  done
  # Web 就绪：HTTP 与 HTTPS 的 /cgi-bin/luci/ 都必须返回非 000 的状态码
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
echo "--- /proc/partitions"
cat /proc/partitions 2>&1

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
for s in dockerd docker-data bandix lucky mosdns openbox openbox-panel homelab-agent homelab-guardian homelab-cgroup tasks watchdog istore uhttpd nginx uwsgi quickstart dropbear dnsmasq filebrowser ttyd device-gateway; do
  if [ -x "/etc/init.d/$s" ]; then
    if /etc/init.d/$s enabled 2>/dev/null; then echo "$s ENABLED"; else echo "$s DISABLED"; fi
  else
    echo "$s NOINIT"
  fi
done

# 组件探测：镜像内实际安装了哪些服务（供判定脚本按"已安装/已关闭"自适应）
sec components
for s in nginx uwsgi quickstart quickfile lucky homelab-agent homelab-guardian homelab-cgroup uhttpd dockerd docker-data mosdns bandix openbox openbox-panel watchdog filebrowser tasks istore ttyd device-gateway; do
  if [ -x "/etc/init.d/$s" ]; then echo "INIT:$s"; else echo "NOINIT:$s"; fi
done
for b in /usr/local/bin/homelab-agent /usr/sbin/mosdns /usr/bin/mosdns /usr/bin/bandix /usr/bin/open-box /opt/open-box/bin/openbox-panel /opt/open-box/bin/sing-box /opt/open-box/bin/mihomo /usr/libexec/taskd /usr/lib/lua/luci/controller/store.lua; do
  [ -e "$b" ] && echo "BIN:$b"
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

sec ttyd_tls
echo "TTYD_SSL:$(uci -q get ttyd.@ttyd[0].ssl 2>&1)"
echo "TTYD_CERT:$(uci -q get ttyd.@ttyd[0].ssl_cert 2>&1) KEY:$(uci -q get ttyd.@ttyd[0].ssl_key 2>&1)"
ls -l /etc/ttyd.crt /etc/ttyd.key 2>&1 | tr '\n' ' '
echo
echo "TTYD_HTTPS:$(curl -sk -m 8 -o /tmp/smoke_ttyd.html -w '%{http_code} %{size_download}' https://127.0.0.1:7681/ 2>&1)"
head -c 100 /tmp/smoke_ttyd.html 2>&1
echo
if [ -n "$LANIP" ]; then
  echo "TTYD_HTTPS_LAN:$(curl -sk -m 8 -o /dev/null -w '%{http_code} %{size_download}' "https://$LANIP:7681/" 2>&1)"
fi

sec cert_hl
echo "LAN_CERT:$(ls -l /etc/ssl/certs/lan-selfsigned.crt 2>&1)"
# 严格校验证书（不使用 -k）：验证证书含 127.0.0.1 IP SAN 且被当作可信根
echo "STRICT_LUCI:$(curl -s -m 8 -o /dev/null -w '%{http_code}' --cacert /etc/ssl/certs/lan-selfsigned.crt https://127.0.0.1/cgi-bin/luci/ 2>&1)"
echo "STRICT_TTYD:$(curl -s -m 8 -o /dev/null -w '%{http_code}' --cacert /etc/ssl/certs/lan-selfsigned.crt https://127.0.0.1:7681/ 2>&1)"
if [ -n "$LANIP" ]; then
  echo "STRICT_LANIP:$(curl -s -m 8 -o /dev/null -w '%{http_code}' --cacert /etc/ssl/certs/lan-selfsigned.crt "https://$LANIP/cgi-bin/luci/" 2>&1)"
fi
if [ -f /etc/init.d/homelab-agent ]; then
  echo "HL_HOMELAB:yes"
  echo "HL_DIST:$(ls -l /overlay/apps/hl-home/dist/index.html 2>&1)"
  echo "HL_AUTH:$(ls -l /overlay/apps/hl-home/auth.json 2>&1)"
  echo "HL_LOCATIONS:$(grep -c 'proxy_pass http://127.0.0.1:4180' /etc/nginx/conf.d/homelab-console.locations 2>&1)"
  echo "HL_CERTPATH:$(grep -o 'var httpsUrl = [^;]*' /www/luci-static/resources/view/homelab/console_hl2.js 2>&1 | head -n 1)"
  echo "HL_PAGE:$(curl -s -m 8 -o /tmp/smoke_hl.html -w '%{http_code} %{size_download}' --cacert /etc/ssl/certs/lan-selfsigned.crt https://127.0.0.1/hl 2>&1)"
  echo "HL_PAGE_TITLE:$(grep -o '<title>[^<]*</title>' /tmp/smoke_hl.html 2>/dev/null | head -n 1)"
  echo "HL_HEALTH:$(curl -s -m 8 --cacert /etc/ssl/certs/lan-selfsigned.crt https://127.0.0.1/api/v1/health 2>&1 | head -c 300)"
  echo "HL_SITE:$(ls -l /overlay/apps/hl-home/site.json 2>&1 | head -c 240)"
  echo "HL_BOOTSTRAP:$(ls -l /etc/init.d/homelab-bootstrap 2>&1 | head -c 200)"
  echo "HL_HEALTH_LANHOST:$(curl -s -m 8 --cacert /etc/ssl/certs/lan-selfsigned.crt --resolve 192.168.100.1:443:127.0.0.1 https://192.168.100.1/api/v1/health 2>&1 | head -c 300)"
  echo "HL_INITPASS:$(head -n 1 /overlay/apps/hl-home/initial-password.txt 2>&1)"
  echo "HL_LOGIN:$(curl -s -m 10 --cacert /etc/ssl/certs/lan-selfsigned.crt -H 'Content-Type: application/json' -H 'Origin: https://127.0.0.1' -H 'Referer: https://127.0.0.1/hl' -d '{"password":"password"}' https://127.0.0.1/api/v1/auth/login 2>&1 | head -c 300)"
else
  echo "HL_HOMELAB:no"
fi

sec quickfile
if [ -x /usr/bin/quickfile ] && [ -f /etc/nginx/conf.d/quickfile.locations ]; then
  echo "QF_INSTALLED:yes"
  echo "QF_VERSION:$(/usr/bin/quickfile -v 2>&1 | head -n 1)"
  echo "QF_COOKIE_FIX:$(grep -c 'sysauth_http=\$cookie_sysauth_https' /etc/nginx/conf.d/quickfile.locations 2>/dev/null)"
  # 通过真实 LuCI 网页登录（POST luci_username/luci_password）获取会话 Cookie：
  # dispatcher 会在 session 里写入 values.token，这是 LuCI 认可会话的必要条件；
  # 直接用 ubus session login 拿到的裸会话没有 token，quickfile 内部再拿它向
  # /cgi-bin/luci 校验时会得到 403，从而误报 401 "Invalid or expired session token."。
  QF_JAR=/tmp/smoke_luci_cookies.txt
  rm -f "$QF_JAR"
  echo "QF_LOGIN:$(curl -sk -m 10 -c "$QF_JAR" -o /dev/null -w '%{http_code}' \
    --data-urlencode 'luci_username=root' --data-urlencode 'luci_password=' \
    'https://127.0.0.1/cgi-bin/luci/' 2>&1)"
  QSID=$(awk 'NF>=7 && ($6=="sysauth_https" || $6=="sysauth_http"){v=$7} END{print v}' "$QF_JAR" 2>/dev/null)
  if [ -z "$QSID" ]; then
    rm -f "$QF_JAR"
    echo "QF_LOGIN_ALT:$(curl -sk -m 10 -c "$QF_JAR" -o /dev/null -w '%{http_code}' \
      --data-urlencode 'username=root' --data-urlencode 'password=' \
      'https://127.0.0.1/cgi-bin/luci/' 2>&1)"
    QSID=$(awk 'NF>=7 && ($6=="sysauth_https" || $6=="sysauth_http"){v=$7} END{print v}' "$QF_JAR" 2>/dev/null)
  fi
  echo "QF_SID:$QSID"
  # 诊断：quickfile 内部就是用 Cookie sysauth_http 向各 host 的 /cgi-bin/luci 发起 POST 校验
  echo "QF_LUCI_CHECK:$(curl -sk -m 8 -X POST -H "Cookie: sysauth_http=$QSID" -o /dev/null -w '%{http_code}' 'https://127.0.0.1/cgi-bin/luci' 2>&1)"
  # 模拟浏览器场景：HTTPS 下 LuCI 只下发 sysauth_https Cookie
  echo "QF_PAGE:$(curl -sk -m 8 -H "Cookie: sysauth_https=$QSID" -o /tmp/smoke_qf.html -w '%{http_code}' 'https://127.0.0.1/cgi-bin/luci/quickfile?host=https%3A%2F%2F127.0.0.1' 2>&1)"
  echo "QF_PAGE_TITLE:$(grep -o '<title>[^<]*</title>' /tmp/smoke_qf.html 2>/dev/null | head -n 1)"
  echo "QF_API:$(curl -sk -m 8 -H "Cookie: sysauth_https=$QSID" -o /tmp/smoke_qf_api.json -w '%{http_code}' 'https://127.0.0.1/cgi-bin/luci/quickfile/api/list?dir=%2F' 2>&1)"
  echo "QF_API_BODY:$(head -c 160 /tmp/smoke_qf_api.json 2>/dev/null | tr '\n' ' ')"
else
  echo "QF_INSTALLED:no"
fi

sec device_gateway
if [ -x /etc/init.d/device-gateway ]; then
  echo "DG_INSTALLED:yes"
  echo "DG_ENABLED:$(/etc/init.d/device-gateway enabled 2>/dev/null && echo yes || echo no)"
  echo "DG_CONFIG:$(uci -q get device-gateway.main.enabled 2>&1)"
  echo "DG_SYNC:$( [ -x /usr/libexec/device-gateway-sync ] && echo yes || echo no )"
  echo "DG_MENU:$( [ -f /usr/share/luci/menu.d/luci-app-device-gateway.json ] && echo yes || echo no )"
  echo "DG_ACL:$( [ -f /usr/share/rpcd/acl.d/luci-app-device-gateway.json ] && echo yes || echo no )"
  echo "DG_FLOCK:$(command -v flock >/dev/null 2>&1 && echo yes || echo no)"
  echo "DG_RC:$(ls /etc/rc.d 2>/dev/null | grep device-gateway | tr '\n' ' ')"
  echo "DG_STATUS:$(head -c 200 /tmp/device-gateway.status 2>/dev/null | tr '\n' ' ')"
  echo "DG_CHECK:$(/usr/libexec/device-gateway-sync --check >/tmp/smoke_dg_check.log 2>&1; echo $?)"
  echo "DG_CHECK_LOG:$(tail -c 200 /tmp/smoke_dg_check.log 2>/dev/null | tr '\n' ' ')"
else
  echo "DG_INSTALLED:no"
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
for b in /usr/bin/dockerd /usr/bin/containerd /usr/bin/runc /usr/sbin/mosdns /usr/bin/mosdns /usr/bin/bandix /usr/local/bin/homelab-agent /usr/bin/open-box /opt/open-box/bin/openbox-panel /opt/open-box/bin/sing-box /opt/open-box/bin/mihomo /usr/libexec/taskd /usr/share/watchdog/watchdog /usr/libexec/istore /usr/lib/lua/luci/controller/store.lua /sbin/mkfs.ext4 /usr/sbin/mkfs.ext4 /usr/sbin/uhttpd /usr/sbin/px5g /usr/libexec/device-gateway-sync; do
  if [ -e "$b" ]; then ls -l "$b" 2>&1 | awk '{print $1, $5, $NF}'; else echo "MISSING:$b"; fi
done

sec ver
MOSD_BIN=""
for p in /usr/sbin/mosdns /usr/bin/mosdns; do
  if [ -x "$p" ]; then MOSD_BIN="$p"; break; fi
done
if [ -n "$MOSD_BIN" ]; then
  "$MOSD_BIN" version 2>&1 | head -2
else
  echo "MOSDNS_ABSENT"
fi
if [ -x /opt/open-box/bin/sing-box ]; then
  /opt/open-box/bin/sing-box version 2>&1 | head -3
else
  echo "SINGBOX_ABSENT"
fi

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
RUN_KIND="none"
if [ -n "$MOSD_BIN" ] && [ -x "$MOSD_BIN" ]; then
  cp "$MOSD_BIN" /tmp/smoke_dk/bin/mosdns 2>&1
  RUN_KIND="mosdns"
elif [ -x /bin/busybox ]; then
  cp /bin/busybox /tmp/smoke_dk/bin/busybox 2>&1
  RUN_KIND="busybox"
fi
if [ -e /lib/ld-musl-x86_64.so.1 ]; then cp -L /lib/ld-musl-x86_64.so.1 /tmp/smoke_dk/lib/ 2>&1; fi
if [ -e /lib/libc.so ]; then cp -L /lib/libc.so /tmp/smoke_dk/lib/ 2>&1; fi
# 固件 busybox 为动态链接，依赖 libgcc_s.so.1（最小构建中同样需要随 rootfs 带入）
for _lg in /lib/libgcc_s.so.1 /usr/lib/libgcc_s.so.1 /lib/libgcc_s.so; do
  if [ -e "$_lg" ]; then cp -L "$_lg" /tmp/smoke_dk/lib/ 2>&1; fi
done
tar -C /tmp/smoke_dk -cf /tmp/smoke_dk.tar . 2>&1
docker import /tmp/smoke_dk.tar smoketest/probe:local 2>&1
if [ "$RUN_KIND" = "mosdns" ]; then
  docker run --rm --network none smoketest/probe:local /bin/mosdns version 2>&1
else
  docker run --rm --network none smoketest/probe:local /bin/busybox echo SMOKE_DOCKER_OK 2>&1
fi

sec end
echo SMOKE_PROBE_DONE

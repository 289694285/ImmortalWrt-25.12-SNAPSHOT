#!/bin/sh
# 99-custom.sh 就是immortalwrt固件首次启动时运行的脚本 位于固件内的/etc/uci-defaults/99-custom.sh
# Log file for debugging
LOGFILE="/etc/config/uci-defaults-log.txt"
echo "Starting 99-custom.sh at $(date)" >>$LOGFILE
# 设置默认防火墙规则，方便单网口虚拟机首次访问 WebUI 
# 因为本项目中 单网口模式是dhcp模式 直接就能上网并且访问web界面 避免新手每次都要修改/etc/config/network中的静态ip
# 当你刷机运行后 都调整好了 你完全可以在web页面自行关闭 wan口防火墙的入站数据
# 具体操作方法：网络——防火墙 在wan的入站数据 下拉选项里选择 拒绝 保存并应用即可。
uci set firewall.@zone[1].input='ACCEPT'

# 设置主机名映射，解决安卓原生 TV 无法联网的问题
uci add dhcp domain
uci set "dhcp.@domain[-1].name=time.android.com"
uci set "dhcp.@domain[-1].ip=203.107.6.88"

# 检查配置文件pppoe-settings是否存在 该文件由build.sh动态生成
SETTINGS_FILE="/etc/config/pppoe-settings"
if [ ! -f "$SETTINGS_FILE" ]; then
    echo "PPPoE settings file not found. Skipping." >>$LOGFILE
else
    # 读取pppoe信息($enable_pppoe、$pppoe_account、$pppoe_password)
    . "$SETTINGS_FILE"
fi

# 1. 先获取所有物理接口列表
ifnames=""
for iface in /sys/class/net/*; do
    iface_name=$(basename "$iface")
    if [ -e "$iface/device" ] && echo "$iface_name" | grep -Eq '^eth|^en'; then
        ifnames="$ifnames $iface_name"
    fi
done
ifnames=$(echo "$ifnames" | awk '{$1=$1};1')

count=$(echo "$ifnames" | wc -w)
echo "Detected physical interfaces: $ifnames" >>$LOGFILE
echo "Interface count: $count" >>$LOGFILE

# 2. 根据板子型号映射WAN和LAN接口
board_name=$(cat /tmp/sysinfo/board_name 2>/dev/null || echo "unknown")
echo "Board detected: $board_name" >>$LOGFILE

wan_ifname=""
lan_ifnames=""
# 此处特殊处理个别开发板网口顺序问题
case "$board_name" in
    "radxa,e20c"|"friendlyarm,nanopi-r5c")
        wan_ifname="eth1"
        lan_ifnames="eth0"
        echo "Using $board_name mapping: WAN=$wan_ifname LAN=$lan_ifnames" >>"$LOGFILE"
        ;;
    *)
        # 默认第一个接口为WAN，其余为LAN
        wan_ifname=$(echo "$ifnames" | awk '{print $1}')
        lan_ifnames=$(echo "$ifnames" | cut -d ' ' -f2-)
        echo "Using default mapping: WAN=$wan_ifname LAN=$lan_ifnames" >>"$LOGFILE"
        ;;
esac

# 3. 配置网络
if [ "$count" -eq 1 ]; then
    # 单网口设备，DHCP模式
    uci set network.lan.proto='dhcp'
    uci delete network.lan.ipaddr
    uci delete network.lan.netmask
    uci delete network.lan.gateway
    uci delete network.lan.dns
    uci commit network
elif [ "$count" -gt 1 ]; then
    # 多网口设备配置
    # 配置WAN
    uci set network.wan=interface
    uci set network.wan.device="$wan_ifname"
    uci set network.wan.proto='dhcp'

    # 配置WAN6
    uci set network.wan6=interface
    uci set network.wan6.device="$wan_ifname"
    uci set network.wan6.proto='dhcpv6'

    # 查找 br-lan 设备 section
    section=$(uci show network | awk -F '[.=]' '/\.@?device\[\d+\]\.name=.br-lan.$/ {print $2; exit}')
    if [ -z "$section" ]; then
        echo "error：cannot find device 'br-lan'." >>$LOGFILE
    else
        # 删除原有ports
        uci -q delete "network.$section.ports"
        # 添加LAN接口端口
        for port in $lan_ifnames; do
            uci add_list "network.$section.ports"="$port"
        done
        echo "Updated br-lan ports: $lan_ifnames" >>$LOGFILE
    fi

    # LAN口设置静态IP
    uci set network.lan.proto='static'
    # 多网口设备 支持修改为别的管理后台地址 在Github Action 的UI上自行输入即可 
    uci set network.lan.netmask='255.255.255.0'
    # 设置路由器管理后台地址
    IP_VALUE_FILE="/etc/config/custom_router_ip.txt"
    if [ -f "$IP_VALUE_FILE" ]; then
        CUSTOM_IP=$(cat "$IP_VALUE_FILE")
        # 用户在UI上设置的路由器后台管理地址
        uci set network.lan.ipaddr=$CUSTOM_IP
        echo "custom router ip is $CUSTOM_IP" >> $LOGFILE
    else
        uci set network.lan.ipaddr='192.168.100.1'
        echo "default router ip is 192.168.100.1" >> $LOGFILE
    fi

    # PPPoE设置
    echo "enable_pppoe value: $enable_pppoe" >>$LOGFILE
    if [ "$enable_pppoe" = "yes" ]; then
        echo "PPPoE enabled, configuring..." >>$LOGFILE
        uci set network.wan.proto='pppoe'
        uci set network.wan.username="$pppoe_account"
        uci set network.wan.password="$pppoe_password"
        uci set network.wan.peerdns='1'
        uci set network.wan.auto='1'
        uci set network.wan6.proto='none'
        echo "PPPoE config done." >>$LOGFILE
    else
        echo "PPPoE not enabled." >>$LOGFILE
    fi

    uci commit network
fi

# ============ Web 栈判定（提前，供统一证书与 ttyd 使用） ============
# - 若镜像包含 nginx 且存在 conf.d/*.locations（由 quickfile/quickstart/homelab 等插件带入），
#   由 nginx 提供 443（自签证书）+ 80 端口 302 跳转到 HTTPS，并停用 uhttpd；
# - 否则使用 ImmortalWrt 默认的 uhttpd 栈：保留 uhttpd，开启 443（自签证书）
#   与 redirect_https（80 自动跳转 HTTPS）。
NGINX_STACK=0
if [ -x /etc/init.d/nginx ] && ls /etc/nginx/conf.d/*.locations >/dev/null 2>&1; then
    NGINX_STACK=1
fi
echo "Web stack: nginx=$NGINX_STACK" >> "$LOGFILE"

# ============ 统一 HTTPS 自签证书（含 IP/DNS SAN，Web 与 ttyd 共用） ============
# nginx-util / 旧 uhttpd 默认生成的自签证书没有 subjectAltName，浏览器和基于 Go 的程序
# （例如 quickfile 文件管理后端校验 LuCI 会话）都会因缺少 IP SAN 报错：
#   x509: cannot validate certificate for 192.168.100.1 because it doesn't contain any IP SANs
# 这里在首次启动时统一生成一张包含 127.0.0.1 / LAN 管理 IP / 主机名 SAN 的 PEM 证书，
# Web 服务、LuCI 内嵌终端 ttyd 共用同一张证书，并写入系统信任目录。
CERT_HOST=$(uci -q get system.@system[0].hostname)
[ -n "$CERT_HOST" ] || CERT_HOST="OpenWrt"
CERT_LAN_IP=$(uci -q get network.lan.ipaddr)
CERT_LAN_IP=${CERT_LAN_IP%%/*}
CERT_LAN_IP=$(echo "$CERT_LAN_IP" | awk '{print $1}')
if [ -z "$CERT_LAN_IP" ]; then
    CERT_LAN_IP=$(ip -4 addr show br-lan 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | head -n 1)
fi
case "$CERT_LAN_IP" in
    [0-9]*.[0-9]*.[0-9]*.[0-9]*) ;;
    *) CERT_LAN_IP="" ;;
esac
CERT_SAN="DNS:$CERT_HOST,DNS:localhost,DNS:homelab.lan,IP:127.0.0.1,IP:192.168.100.1"
if [ -n "$CERT_LAN_IP" ] && [ "$CERT_LAN_IP" != "192.168.100.1" ]; then
    CERT_SAN="$CERT_SAN,IP:$CERT_LAN_IP"
fi
if [ "$NGINX_STACK" = "1" ]; then
    WEB_CRT="/etc/nginx/conf.d/_lan.crt"
    WEB_KEY="/etc/nginx/conf.d/_lan.key"
else
    WEB_CRT="/etc/uhttpd.crt"
    WEB_KEY="/etc/uhttpd.key"
fi
CERT_STAMP="/etc/lan-cert-sat.v2"
gen_web_cert() {
    [ -x /usr/sbin/px5g ] || return 1
    mkdir -p "$(dirname "$WEB_CRT")"
    rm -f "$WEB_CRT" "$WEB_KEY"
    # ImmortalWrt px5g-openssl：单条逗号分隔 SAN 即可
    /usr/sbin/px5g selfsigned -days 3650 -newkey rsa:2048 \
        -keyout "$WEB_KEY" -out "$WEB_CRT" \
        -subj "/CN=$CERT_HOST" \
        -addext extendedKeyUsage=serverAuth \
        -addext "subjectAltName=$CERT_SAN" >>"$LOGFILE" 2>&1
    if [ -s "$WEB_CRT" ] && [ -s "$WEB_KEY" ]; then
        return 0
    fi
    # 官方 px5g-mbedtls 回退：每个 -addext 只写一个 subjectAltName 条目
    rm -f "$WEB_CRT" "$WEB_KEY"
    set -- -addext extendedKeyUsage=serverAuth \
        -addext "subjectAltName=DNS:$CERT_HOST" \
        -addext "subjectAltName=DNS:localhost" \
        -addext "subjectAltName=IP:127.0.0.1" \
        -addext "subjectAltName=IP:192.168.100.1"
    if [ -n "$CERT_LAN_IP" ] && [ "$CERT_LAN_IP" != "192.168.100.1" ]; then
        set -- "$@" -addext "subjectAltName=IP:$CERT_LAN_IP"
    fi
    /usr/sbin/px5g selfsigned -days 3650 -newkey rsa:2048 \
        -keyout "$WEB_KEY" -out "$WEB_CRT" \
        -subj "/CN=$CERT_HOST" "$@" >>"$LOGFILE" 2>&1
    [ -s "$WEB_CRT" ] && [ -s "$WEB_KEY" ]
}
if [ ! -f "$CERT_STAMP" ] || [ ! -s "$WEB_CRT" ] || [ ! -s "$WEB_KEY" ]; then
    if gen_web_cert; then
        chmod 600 "$WEB_KEY"
        chmod 644 "$WEB_CRT"
        touch "$CERT_STAMP"
        echo "LAN cert generated: $WEB_CRT (SAN=$CERT_SAN)" >> "$LOGFILE"
    else
        echo "LAN cert generation failed (px5g missing?)" >> "$LOGFILE"
    fi
fi
# 写入系统信任目录，供 Go 后端（quickfile 等）、curl/wget 校验通过
if [ -s "$WEB_CRT" ]; then
    mkdir -p /etc/ssl/certs
    cp -f "$WEB_CRT" /etc/ssl/certs/lan-selfsigned.crt
    chmod 644 /etc/ssl/certs/lan-selfsigned.crt
    _cert_line=$(sed -n '2p' "$WEB_CRT" 2>/dev/null)
    if [ -f /etc/ssl/certs/ca-certificates.crt ] && [ -n "$_cert_line" ] && ! grep -qF "$_cert_line" /etc/ssl/certs/ca-certificates.crt 2>/dev/null; then
        cat "$WEB_CRT" >> /etc/ssl/certs/ca-certificates.crt
        echo "LAN cert appended to ca-certificates.crt" >> "$LOGFILE"
    fi
fi

# 设置所有网口可访问网页终端，并为 ttyd 启用 HTTPS：
# LuCI 已强制 HTTPS，若 ttyd 仍为 HTTP，LuCI 内嵌终端 iframe 会被浏览器混合内容拦截；
# ttyd 复用上面生成的同一张 LAN 证书（同一 CN/SAN），浏览器对 LuCI 证书的信任/例外
# 可同时适用于 7681 端口的终端页面，避免 iframe 内证书校验失败。
if [ -f /etc/config/ttyd ]; then
    uci -q delete ttyd.@ttyd[0].interface
    if [ -s "$WEB_CRT" ] && [ -s "$WEB_KEY" ]; then
        cp -f "$WEB_CRT" /etc/ttyd.crt
        cp -f "$WEB_KEY" /etc/ttyd.key
        chmod 644 /etc/ttyd.crt
        chmod 600 /etc/ttyd.key
        uci set ttyd.@ttyd[0].ssl='1'
        uci set ttyd.@ttyd[0].ssl_cert='/etc/ttyd.crt'
        uci set ttyd.@ttyd[0].ssl_key='/etc/ttyd.key'
        echo "ttyd https enabled (shared LAN cert)" >> "$LOGFILE"
    else
        echo "ttyd https skipped: LAN cert unavailable" >> "$LOGFILE"
    fi
    uci commit ttyd
    if [ -x /etc/init.d/ttyd ]; then
        /etc/init.d/ttyd enable
        /etc/init.d/ttyd restart >>"$LOGFILE" 2>&1
    fi
fi

# 设置所有网口可连接 SSH
uci set dropbear.@dropbear[0].Interface=''
uci commit

# 设置编译作者信息
FILE_PATH="/etc/openwrt_release"
NEW_DESCRIPTION="Packaged by wukongdaily"
sed -i "s/DISTRIB_DESCRIPTION='[^']*'/DISTRIB_DESCRIPTION='$NEW_DESCRIPTION'/" "$FILE_PATH"

# 若luci-app-advancedplus (进阶设置)已安装 则去除zsh的调用 防止命令行报 /usb/bin/zsh: not found的提示
if [ -f /usr/lib/lua/luci/controller/advancedplus.lua ]; then
    sed -i '/\/usr\/bin\/zsh/d' /etc/profile
    sed -i '/\/bin\/zsh/d' /etc/init.d/advancedplus
    sed -i '/\/usr\/bin\/zsh/d' /etc/init.d/advancedplus
    echo "fix ttyd show msg: /usb/bin/zsh: not found" >>$LOGFILE
fi

# Web 栈处理（NGINX_STACK 已在本脚本前部判定；443 证书使用统一生成的 SAN 证书）：
if [ "$NGINX_STACK" = "1" ]; then
    uci set nginx.global.uci_enable='true'
    uci del nginx._lan 2>/dev/null
    uci del nginx._redirect2ssl 2>/dev/null

    # 443 提供 LuCI（自签证书自动生成），80 统一 302 跳转到 HTTPS
    uci add nginx server
    uci rename nginx.@server[-1]='_lan'

    uci set nginx._lan.server_name='_lan'
    uci add_list nginx._lan.listen='443 ssl default_server'
    uci add_list nginx._lan.listen='[::]:443 ssl default_server'
    uci add_list nginx._lan.include='conf.d/*.locations'
    uci set nginx._lan.uci_manage_ssl='self-signed'
    uci set nginx._lan.ssl_certificate='/etc/nginx/conf.d/_lan.crt'
    uci set nginx._lan.ssl_certificate_key='/etc/nginx/conf.d/_lan.key'
    uci set nginx._lan.ssl_session_cache='shared:SSL:32k'
    uci set nginx._lan.ssl_session_timeout='64m'
    uci set nginx._lan.access_log='off; # logd openwrt'

    uci add nginx server
    uci rename nginx.@server[-1]='_redirect2ssl'
    uci set nginx._redirect2ssl.server_name='_redirect2ssl'
    uci add_list nginx._redirect2ssl.listen='80'
    uci add_list nginx._redirect2ssl.listen='[::]:80'
    uci set nginx._redirect2ssl.return='302 https://$host$request_uri'

    uci commit nginx
    echo "fix quickfile nginx config (https + http->https redirect)" >>$LOGFILE
else
    # uhttpd 栈（未安装 quickfile 等插件时）：保留 uhttpd 并开启 HTTPS + 跳转
    if [ -x /etc/init.d/uhttpd ]; then
        uci set uhttpd.main.redirect_https='1'
        if ! uci -q get uhttpd.main.listen_https >/dev/null 2>&1; then
            uci add_list uhttpd.main.listen_https='0.0.0.0:443'
            uci add_list uhttpd.main.listen_https='[::]:443'
        fi
        uci set uhttpd.main.cert='/etc/uhttpd.crt'
        uci set uhttpd.main.key='/etc/uhttpd.key'
        uci commit uhttpd
        echo "uhttpd stack: enabled https 443 + redirect_https (http->https)" >> "$LOGFILE"
    fi
fi

# ============ quickfile 1.0.16 会话 Cookie 适配（sysauth_https -> sysauth_http） ============
# quickfile 1.0.16 只读取名为 sysauth_http 的 LuCI 会话 Cookie；而 nginx HTTPS 栈下
# LuCI 下发的是 sysauth_https，导致文件管理页面与 /api/ 全部返回 401
# （{"error":"invalid session"} / "Invalid or expired session token."），与是否设置 root 密码无关。
# 在 nginx 反向代理层把 sysauth_https 映射为 sysauth_http 后再转发给 quickfile 后端。
QF_LOC="/etc/nginx/conf.d/quickfile.locations"
if [ -f "$QF_LOC" ]; then
    if ! grep -q 'sysauth_http=\$cookie_sysauth_https' "$QF_LOC"; then
        sed -i 's|proxy_set_header Host \$host;|proxy_set_header Host $host;\n\t\tproxy_set_header Cookie "sysauth_http=$cookie_sysauth_https; $http_cookie";|g' "$QF_LOC"
        echo "quickfile locations: map sysauth_https -> sysauth_http" >> "$LOGFILE"
    fi
    # 每次开机再校验一次（apk 升级/重装 quickfile 会重置 locations 文件）
    cat > /etc/init.d/quickfile-cookie-fix <<'QF_COOKIE_EOF'
#!/bin/sh /etc/rc.common
# quickfile 1.0.16 仅识别 sysauth_http Cookie；HTTPS 下 LuCI 下发 sysauth_https。
# 开机为 nginx 的 quickfile 反代补上 Cookie 映射，保证文件管理可通过 LuCI 会话校验。
START=18

QF_LOC="/etc/nginx/conf.d/quickfile.locations"
QF_SED='s|proxy_set_header Host \$host;|proxy_set_header Host $host;\n\t\tproxy_set_header Cookie "sysauth_http=$cookie_sysauth_https; $http_cookie";|g'
start() {
    [ -f "$QF_LOC" ] || return 0
    grep -q 'sysauth_http=\$cookie_sysauth_https' "$QF_LOC" && return 0
    sed -i "$QF_SED" "$QF_LOC" 2>/dev/null
    [ -x /etc/init.d/nginx ] && /etc/init.d/nginx reload >/dev/null 2>&1
}
QF_COOKIE_EOF
    chmod 755 /etc/init.d/quickfile-cookie-fix
    /etc/init.d/quickfile-cookie-fix enable 2>/dev/null
fi

# 若安装了dockerd 则设置docker的防火墙规则
# 扩大docker涵盖的子网范围 '172.16.0.0/12'
# 方便各类docker容器的端口顺利通过防火墙 
if command -v dockerd >/dev/null 2>&1; then
    echo "检测到 Docker，正在配置防火墙规则..."
    FW_FILE="/etc/config/firewall"

    # 删除所有名为 docker 的 zone
    uci delete firewall.docker

    # 先获取所有 forwarding 索引，倒序排列删除
    for idx in $(uci show firewall | grep "=forwarding" | cut -d[ -f2 | cut -d] -f1 | sort -rn); do
        src=$(uci get firewall.@forwarding[$idx].src 2>/dev/null)
        dest=$(uci get firewall.@forwarding[$idx].dest 2>/dev/null)
        echo "Checking forwarding index $idx: src=$src dest=$dest"
        if [ "$src" = "docker" ] || [ "$dest" = "docker" ]; then
            echo "Deleting forwarding @forwarding[$idx]"
            uci delete firewall.@forwarding[$idx]
        fi
    done
    # 提交删除
    uci commit firewall

# 追加新的 zone + forwarding 配置
cat <<EOF >>"$FW_FILE"

config zone 'docker'
  option input 'ACCEPT'
  option output 'ACCEPT'
  option forward 'ACCEPT'
  option name 'docker'
  list subnet '172.16.0.0/12'

config forwarding
  option src 'docker'
  option dest 'lan'

config forwarding
  option src 'docker'
  option dest 'wan'

config forwarding
  option src 'lan'
  option dest 'docker'
EOF

else
    echo "未检测到 Docker，跳过防火墙配置。"
fi

# 仅 nginx 栈需要停用 uhttpd：uhttpd 的 init 脚本注册了 procd 触发器（reload / acme.renew /
# interface up 等会直接执行 /etc/init.d/uhttpd start|reload），仅 disable（删 rc.d 链接）
# 无法阻止其被拉起并抢占 80 端口（导致 nginx crash loop），因此改名彻底禁用并清理残留实例。
# 若镜像本身是默认 uhttpd 栈（未装 nginx），则必须保留 uhttpd 作为 Web 服务。
if [ "$NGINX_STACK" = "1" ]; then
    if [ -x /etc/init.d/uhttpd ]; then
        /etc/init.d/uhttpd stop 2>/dev/null
        /etc/init.d/uhttpd disable 2>/dev/null
    fi
    rm -f /etc/rc.d/S*uhttpd /etc/rc.d/K*uhttpd
    if [ -f /etc/init.d/uhttpd ]; then
        mv -f /etc/init.d/uhttpd /etc/init.d/uhttpd.disabled
        echo "uhttpd init script renamed to uhttpd.disabled (web served by nginx+uwsgi+quickstart)" >> "$LOGFILE"
    fi
    ubus call service delete '{"name":"uhttpd"}' >/dev/null 2>&1
    for p in $(pidof uhttpd 2>/dev/null); do kill "$p" 2>/dev/null; done
fi

# ============ HomeLab OS 启动自愈（/etc/init.d/homelab-bootstrap，每次开机执行） ============
# luci-app-homelab 把前端 dist、auth.json、site.json 都装在 /overlay/apps/hl-home，
# 但本固件的 /overlay 是独立 f2fs/ext4 分区，挂载后会遮住 squashfs 里构建期写进去的这些文件：
#   - dist 缺失      -> 控制台 404
#   - auth.json 缺失 -> agent 未初始化（无管理员密码）
#   - site.json 缺失 -> agent 以 fail-closed 默认运行（只信任 127.0.0.1/localhost 与 Tailscale），
#                       从 192.168.100.1 访问 /api/v1/health 返回 403 JSON，LuCI 卡片显示“异常”
# 这里生成一个幂等的启动脚本，每次开机在 nginx(S80)/homelab-agent(S95) 启动之前运行，
# 补齐 dist / auth.json（默认密码 password）/ site.json，并按 auth.json 的 proxySecretHex 重渲 nginx locations。
if [ -x /usr/local/bin/homelab-agent ] || [ -f /etc/init.d/homelab-agent ]; then
    cat > /etc/init.d/homelab-bootstrap <<'HL_BOOT_EOF'
#!/bin/sh /etc/rc.common
# HomeLab OS boot bootstrap (installed by 99-custom.sh; idempotent, runs before nginx/agent)
START=19
STOP=89

hl_log() { echo "$1" >> /tmp/homelab-bootstrap.log; }

start() {
    [ -x /usr/local/bin/homelab-agent ] || [ -f /etc/init.d/homelab-agent ] || return 0
    local HL_DATA HL_SITE HL_STAMP HL_SECRET _src _cand _gw _net _host _need_agent _reload_nginx _svc _hl_js
    HL_DATA="/overlay/apps/hl-home"
    HL_SITE="$HL_DATA/site.json"
    mkdir -p "$HL_DATA" 2>/dev/null
    chmod 700 "$HL_DATA" 2>/dev/null
    _need_agent=0
    _reload_nginx=0

    # 1) 前端 dist
    if [ ! -f "$HL_DATA/dist/index.html" ]; then
        for _src in /rom/overlay/apps/hl-home/dist /usr/share/homelab-os/dist; do
            if [ -f "$_src/index.html" ]; then
                mkdir -p "$HL_DATA/dist"
                cp -a "$_src/." "$HL_DATA/dist/"
                hl_log "dist restored: $_src"
                break
            fi
        done
    fi

    # 2) auth.json：默认密码固定为 password（首次或旧固件升级后重置一次，之后不再覆盖用户改过的密码）
    HL_STAMP="$HL_DATA/.default-password-applied"
    if [ -x /usr/local/bin/homelab-agent ] && { [ ! -s "$HL_DATA/auth.json" ] || [ ! -f "$HL_STAMP" ]; }; then
        if printf '%s\n' "password" | /usr/local/bin/homelab-agent --init-auth --out "$HL_DATA/auth.json" >/dev/null 2>&1; then
            ( umask 077; printf '%s\n' "password" > "$HL_DATA/initial-password.txt" )
            chmod 600 "$HL_DATA/initial-password.txt" 2>/dev/null
            : > "$HL_STAMP"; chmod 600 "$HL_STAMP" 2>/dev/null
            _need_agent=1
            hl_log "auth.json initialized (default password)"
        else
            hl_log "homelab --init-auth failed"
        fi
    fi

    # 3) site.json（缺失时 agent fail-closed：局域网访问一律 403，控制台显示“异常”）
    if [ ! -s "$HL_SITE" ]; then
        _src=""
        for _cand in /rom/overlay/apps/hl-home/site.json /usr/share/homelab-os/site.json; do
            if [ -s "$_cand" ]; then _src="$_cand"; break; fi
        done
        if [ -n "$_src" ]; then
            cp -f "$_src" "$HL_SITE"
            chmod 600 "$HL_SITE" 2>/dev/null
            _need_agent=1
            hl_log "site.json restored: $_src"
        else
            _gw=$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1 | tr -d ' \t')
            case "$_gw" in
                ''|*[!0-9.]*) _gw="192.168.100.1" ;;
            esac
            [ -n "$_gw" ] || _gw="192.168.100.1"
            _net=$(printf '%s' "$_gw" | awk -F. 'NF==4 { printf "%s.%s.%s.0/24", $1, $2, $3 }')
            [ -n "$_net" ] || _net="192.168.100.0/24"
            _host=$(uci -q get system.@system[0].hostname 2>/dev/null | tr -cd 'A-Za-z0-9._-')
            [ -n "$_host" ] || _host="ImmortalWrt"
            cat > "$HL_SITE" <<EOF
{
  "hostName": "$_host",
  "routerLabel": "主路由本机",
  "gatewayIp": "$_gw",
  "lanSubnet": "$_net",
  "rescuePort": 4443,
  "allowedHosts": ["$_gw", "192.168.100.1", "homelab.lan", "localhost", "$_host"],
  "speedHosts": [],
  "privateDomains": ["lan", "local"],
  "protectedDomains": ["homelab.lan", "homeassistant.local", "localhost", "local"],
  "probeTargets": {
    "localUrl": "https://$_gw:8443",
    "extraTcp": ["127.0.0.1:4180"],
    "localDns": "127.0.0.1:53",
    "pingHosts": ["223.5.5.5"],
    "proxyGroups": ["Github", "国外"]
  },
  "speedNodeLabel": "外网测速节点"
}
EOF
            chmod 600 "$HL_SITE" 2>/dev/null
            _need_agent=1
            hl_log "site.json generated (gateway=$_gw subnet=$_net)"
        fi
    fi

    # 4) nginx locations 的 proxySecret 与运行时 auth.json 对齐（仅内容变化时重写并 reload）
    if [ -f "$HL_DATA/auth.json" ] && [ -f /usr/share/homelab-os/nginx/homelab-console.locations.tpl ] && [ -d /etc/nginx/conf.d ]; then
        HL_SECRET=$(sed -n 's/.*"proxySecretHex"[[:space:]]*:[[:space:]]*"\([0-9A-Fa-f]*\)".*/\1/p' "$HL_DATA/auth.json" 2>/dev/null | head -n 1)
        if [ -n "$HL_SECRET" ]; then
            sed "s/__HL_PROXY_SECRET__/$HL_SECRET/g" /usr/share/homelab-os/nginx/homelab-console.locations.tpl > /etc/nginx/conf.d/.hl-locations.tmp
            if ! cmp -s /etc/nginx/conf.d/.hl-locations.tmp /etc/nginx/conf.d/homelab-console.locations 2>/dev/null; then
                mv -f /etc/nginx/conf.d/.hl-locations.tmp /etc/nginx/conf.d/homelab-console.locations
                chmod 644 /etc/nginx/conf.d/homelab-console.locations
                _reload_nginx=1
                hl_log "nginx locations rendered"
            else
                rm -f /etc/nginx/conf.d/.hl-locations.tmp
            fi
        fi
    fi

    # 5) LuCI 入口页“打开控制台”链接指向 /hl
    _hl_js="/www/luci-static/resources/view/homelab/console_hl2.js"
    if [ -f "$_hl_js" ]; then
        sed -i "s#var httpsUrl = 'https://' + host + '/';#var httpsUrl = 'https://' + host + '/hl';#" "$_hl_js"
    fi

    # 6) 启用服务
    for _svc in homelab-cgroup homelab-guardian homelab-agent; do
        [ -x "/etc/init.d/$_svc" ] && /etc/init.d/$_svc enable 2>/dev/null
    done

    if [ "$_need_agent" = 1 ] && pidof homelab-agent >/dev/null 2>&1; then
        /etc/init.d/homelab-agent restart >/dev/null 2>&1
        hl_log "homelab-agent restarted"
    fi
    if [ "$_reload_nginx" = 1 ] && pidof nginx >/dev/null 2>&1; then
        /etc/init.d/nginx reload >/dev/null 2>&1
        hl_log "nginx reloaded"
    fi
}

boot() { start "$@"; }
HL_BOOT_EOF
    chmod 755 /etc/init.d/homelab-bootstrap
    /etc/init.d/homelab-bootstrap enable 2>/dev/null
    /etc/init.d/homelab-bootstrap start 2>/dev/null
fi

# 为 Docker 数据目录 /opt/docker 准备独立 ext4 文件系统（overlay 根文件系统上不能再叠 overlay）
if command -v dockerd >/dev/null 2>&1 && [ -x /etc/init.d/docker-data ]; then
    /etc/init.d/docker-data enable
    /etc/init.d/docker-data start >> "$LOGFILE" 2>&1
fi

exit 0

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

# 设置所有网口可访问网页终端，并为 ttyd 启用 HTTPS：
# LuCI 已强制 HTTPS，若 ttyd 仍为 HTTP，LuCI 内嵌终端 iframe 会被浏览器混合内容拦截；
# 这里用 px5g 生成 PEM 自签证书（与 uhttpd 的 DER 证书分开），ttyd 以 ssl=1 监听 7681。
if [ -f /etc/config/ttyd ]; then
    uci -q delete ttyd.@ttyd[0].interface
    if [ ! -s /etc/ttyd.crt ] || [ ! -s /etc/ttyd.key ]; then
        if [ -x /usr/sbin/px5g ]; then
            _ttyd_host=$(uci -q get system.@system[0].hostname)
            [ -n "$_ttyd_host" ] || _ttyd_host="OpenWrt"
            _ttyd_ip=$(uci -q get network.lan.ipaddr)
            # 先按 OpenSSL 风格（逗号分隔的多 SAN 列表）生成：ImmortalWrt 的 px5g-openssl 支持该写法；
            # 官方 OpenWrt 用 px5g-mbedtls，要求每个 -addext 只写一个 subjectAltName 条目，失败后重试逐条写入。
            /usr/sbin/px5g selfsigned -days 3650 -newkey rsa:2048 \
                -keyout /etc/ttyd.key -out /etc/ttyd.crt \
                -subj "/CN=$_ttyd_host" \
                -addext extendedKeyUsage=serverAuth \
                -addext "subjectAltName=DNS:$_ttyd_host,DNS:localhost,IP:127.0.0.1${_ttyd_ip:+,IP:$_ttyd_ip}" >>"$LOGFILE" 2>&1
            if [ ! -s /etc/ttyd.crt ] || [ ! -s /etc/ttyd.key ]; then
                rm -f /etc/ttyd.crt /etc/ttyd.key
                set -- -addext extendedKeyUsage=serverAuth \
                    -addext "subjectAltName=DNS:$_ttyd_host" \
                    -addext "subjectAltName=DNS:localhost" \
                    -addext "subjectAltName=IP:127.0.0.1"
                [ -n "$_ttyd_ip" ] && set -- "$@" -addext "subjectAltName=IP:$_ttyd_ip"
                /usr/sbin/px5g selfsigned -days 3650 -newkey rsa:2048 \
                    -keyout /etc/ttyd.key -out /etc/ttyd.crt \
                    -subj "/CN=$_ttyd_host" "$@" >>"$LOGFILE" 2>&1
            fi
        fi
    fi
    if [ -s /etc/ttyd.crt ] && [ -s /etc/ttyd.key ]; then
        chmod 600 /etc/ttyd.key
        uci set ttyd.@ttyd[0].ssl='1'
        uci set ttyd.@ttyd[0].ssl_cert='/etc/ttyd.crt'
        uci set ttyd.@ttyd[0].ssl_key='/etc/ttyd.key'
        echo "ttyd https enabled (ssl=1, cert=/etc/ttyd.crt)" >> "$LOGFILE"
    else
        echo "ttyd https skipped: cert not generated (px5g missing?)" >> "$LOGFILE"
    fi
    uci commit ttyd
    [ -x /etc/init.d/ttyd ] && /etc/init.d/ttyd restart >>"$LOGFILE" 2>&1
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

# Web 栈处理：
#  - 若镜像包含 nginx 且存在 conf.d/*.locations（由 quickfile/quickstart 等插件带入），
#    由 nginx 提供 443（自签证书）+ 80 端口 302 跳转到 HTTPS，并停用 uhttpd；
#  - 否则使用 ImmortalWrt 默认的 uhttpd 栈：保留 uhttpd，开启 443（px5g 自签证书）
#    与 redirect_https（80 自动跳转 HTTPS）。
NGINX_STACK=0
if [ -x /etc/init.d/nginx ] && ls /etc/nginx/conf.d/*.locations >/dev/null 2>&1; then
    NGINX_STACK=1
fi
echo "Web stack: nginx=$NGINX_STACK" >> "$LOGFILE"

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

# 为 Docker 数据目录 /opt/docker 准备独立 ext4 文件系统（overlay 根文件系统上不能再叠 overlay）
if command -v dockerd >/dev/null 2>&1 && [ -x /etc/init.d/docker-data ]; then
    /etc/init.d/docker-data enable
    /etc/init.d/docker-data start >> "$LOGFILE" 2>&1
fi

exit 0

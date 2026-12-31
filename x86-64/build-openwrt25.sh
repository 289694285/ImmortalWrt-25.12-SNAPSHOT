#!/bin/bash
# Log file for debugging
# OpenWrt 25.12.7 专用构建脚本（基于 build25.sh 适配官方 ImageBuilder，工作目录 /builder）
# 目前支持少部分第三方软件apk 通过打开shell/apk-custom-packages.sh的注释来集成
cd /builder || exit 1
source shell/apk-custom-packages.sh
echo "第三方apk软件包: $CUSTOM_PACKAGES"
LOGFILE="/tmp/uci-defaults-log.txt"
echo "Starting 99-custom.sh at $(date)" >> $LOGFILE
echo "编译固件大小为: $PROFILE MB"
echo "Include Docker: $INCLUDE_DOCKER"

echo "Create pppoe-settings"
mkdir -p  /builder/files/etc/config

# 创建pppoe配置文件 yml传入环境变量ENABLE_PPPOE等 写入配置文件 供99-custom.sh读取
cat << EOF > /builder/files/etc/config/pppoe-settings
enable_pppoe=${ENABLE_PPPOE}
pppoe_account=${PPPOE_ACCOUNT}
pppoe_password=${PPPOE_PASSWORD}
EOF

echo "cat pppoe-settings"
cat /builder/files/etc/config/pppoe-settings

# ============= 同步第三方插件库（始终执行）==============
# 说明：即使 shell/apk-custom-packages.sh 中第三方插件全部注释，默认主题 argon / argon-config
# 等“非官方源”包仍然来自该仓库；官方 OpenWrt 源中并没有这些包，因此这里必须始终准备 packages/。
echo "🔄 正在同步第三方软件仓库 Cloning run file repo..."
git clone --depth=1 https://github.com/wukongdaily/apk.git /tmp/store-apk-repo

# 拷贝 run/x86 下所有 run 文件和apk文件 到 extra-packages 目录
mkdir -p /builder/extra-packages
cp -r /tmp/store-apk-repo/run/x86/* /builder/extra-packages/

echo "✅ Run files copied to extra-packages:"
# 解压并拷贝apk到packages目录
sh shell/apk-prepare-packages.sh
# 用工作流预下载的 Lucky Wanji 3.8.1-r1 替换第三方仓库解压出的旧版 Lucky
rm -f packages/lucky-*.apk packages/luci-app-lucky-*.apk packages/luci-i18n-lucky-zh-cn-*.apk
cp /builder/lucky-apks/*.apk packages/
ls -lh packages/lucky-*.apk packages/luci-app-lucky-*.apk packages/luci-i18n-lucky-zh-cn-*.apk
# 加入由仓库内 package/luci-app-device-gateway 源码构建的 APK
if ls /builder/device-gateway-apk/luci-app-device-gateway-*.apk >/dev/null 2>&1; then
  rm -f packages/luci-app-device-gateway-*.apk
  cp -v /builder/device-gateway-apk/luci-app-device-gateway-*.apk packages/
  ls -lh packages/luci-app-device-gateway-*.apk
else
  echo "❌ 未找到 luci-app-device-gateway APK" >&2
  exit 1
fi
ls -lah /builder/packages/


# 输出调试信息
echo "$(date '+%Y-%m-%d %H:%M:%S') - 开始构建固件..."

# ============= imm仓库内的插件==============
# 定义所需安装的包列表 下列插件你都可以自行删减
PACKAGES=""
PACKAGES="$PACKAGES curl"
# 官方 ImageBuilder 传入 PACKAGES 时会覆盖 .config 中的默认包列表，这里必须显式带上 LuCI + uhttpd(HTTPS) 栈
# （官方 25.12.7 默认 .config：luci / luci-light / luci-ssl / uhttpd / uhttpd-mod-ubus / libustream-mbedtls / px5g-mbedtls）
PACKAGES="$PACKAGES luci luci-light luci-ssl uhttpd uhttpd-mod-ubus libustream-mbedtls"
# 注：diskman 及其中文包仅存在于 ImmortalWrt 仓库，官方 OpenWrt 25.12.7 源中无此包，故不安装
PACKAGES="$PACKAGES luci-i18n-firewall-zh-cn"
PACKAGES="$PACKAGES luci-theme-argon"
PACKAGES="$PACKAGES luci-app-argon-config"
PACKAGES="$PACKAGES luci-i18n-argon-config-zh-cn"
#25.12
PACKAGES="$PACKAGES luci-i18n-package-manager-zh-cn"
PACKAGES="$PACKAGES luci-i18n-ttyd-zh-cn"
PACKAGES="$PACKAGES openssh-sftp-server"
# 官方 OpenWrt 默认 luci-ssl 已包含 px5g-mbedtls + libustream-mbedtls（提供 /usr/sbin/px5g 与 HTTPS 支持）；
# 这里显式声明 px5g-mbedtls，确保 99-custom.sh 能用 /usr/sbin/px5g 为 ttyd 生成自签证书
PACKAGES="$PACKAGES px5g-mbedtls"

# 文件管理器
PACKAGES="$PACKAGES luci-i18n-filemanager-zh-cn"
# ======== shell/apk-custom-packages.sh =======
# 合并imm仓库以外的第三方插件 暂时注释
PACKAGES="$PACKAGES $CUSTOM_PACKAGES"


# 判断是否需要编译 Docker 插件
if [ "$INCLUDE_DOCKER" = "yes" ]; then
    PACKAGES="$PACKAGES luci-i18n-dockerman-zh-cn"
    echo "Adding package: luci-i18n-dockerman-zh-cn"
fi

# 若构建openclash 则添加内核
if echo "$PACKAGES" | grep -q "luci-app-openclash"; then
    echo "✅ 已选择 luci-app-openclash，添加 openclash core"
    mkdir -p files/etc/openclash/core
    # Download clash_meta
    META_URL="https://raw.githubusercontent.com/vernesong/OpenClash/core/master/meta/clash-linux-amd64-v1.tar.gz"
    wget -qO- $META_URL | tar xOvz > files/etc/openclash/core/clash_meta
    chmod +x files/etc/openclash/core/clash_meta
    # Download GeoIP and GeoSite
    wget -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geoip.dat -O files/etc/openclash/GeoIP.dat
    wget -q https://github.com/Loyalsoldier/v2ray-rules-dat/releases/latest/download/geosite.dat -O files/etc/openclash/GeoSite.dat
    # Download latest openclash Client
    URL=$(curl -s https://api.github.com/repos/vernesong/OpenClash/releases/latest \
      | grep "browser_download_url.*apk" \
      | head -n1 \
      | cut -d '"' -f 4)
    echo "OpenClash latest apk: $URL"
    wget "$URL" -P /builder/packages/
else
    echo "⚪️ 未选择 luci-app-openclash"
fi

if echo "$PACKAGES" | grep -q "luci-app-ssr-plus"; then
    echo "✅ 已选择 luci-app-ssr-plus，添加 mihomo core"
    mkdir -p files/usr/bin
    # Download mihomo
    MIHOMO_URL="https://github.com/MetaCubeX/mihomo/releases/download/v1.19.36/mihomo-linux-amd64-compatible-v1.19.36.gz"
    mkdir -p files/usr/bin
    wget -qO- "$MIHOMO_URL" | gzip -dc > files/usr/bin/mihomo
    chmod +x files/usr/bin/mihomo
    echo "✅ 已下载 mihomo core"
    ls -lah files/usr/bin
else
    echo "⚪️ 未选择 luci-app-ssr-plus"
fi

# 构建镜像
echo "$(date '+%Y-%m-%d %H:%M:%S') - Building image with the following packages:"
echo "$PACKAGES"

# 大分区支持：Image/pad-to 改用 truncate 稀疏文件，输出镜像启用 sparse
awk 'BEGIN{s=0} /^define Image\/pad-to$/ {print; print "\ttruncate -s $(2) $(1)"; s=1; next} s==1 && /^endef$/ {s=0; print; next} s==1 {next} {print}' /builder/include/image.mk > /tmp/image.mk.new && mv /tmp/image.mk.new /builder/include/image.mk
sed -i 's/conv=notrunc/conv=notrunc,sparse/g' /builder/scripts/gen_image_generic.sh
grep -q 'truncate -s $(2) $(1)' /builder/include/image.mk && echo "Patched Image/pad-to to use truncate"
grep -q 'conv=notrunc,sparse' /builder/scripts/gen_image_generic.sh && echo "Patched gen_image_generic.sh to use sparse output"


# ===== apk 索引预检：确保 apk mkndx 能正常生成 packages.adb =====
APK_BIN="$(command -v apk 2>/dev/null || true)"
if [ -x /builder/staging_dir/host/bin/apk ]; then
    APK_BIN=/builder/staging_dir/host/bin/apk
fi
if [ -n "$APK_BIN" ] && [ -d packages ] && [ -n "$(ls packages/*.apk 2>/dev/null)" ]; then
    echo "🔎 apk 索引预检: $APK_BIN ($("$APK_BIN" --version 2>&1 | head -1))"
    rm -f /tmp/_test_index.adb /tmp/_mkndx_all.log
    ( cd packages && "$APK_BIN" mkndx --allow-untrusted --output /tmp/_test_index.adb *.apk ) > /tmp/_mkndx_all.log 2>&1
    rc=$?
    if [ $rc -ne 0 ] || [ ! -s /tmp/_test_index.adb ]; then
        echo "❌ 整体 mkndx 失败 rc=$rc，日志如下："
        tail -40 /tmp/_mkndx_all.log
        echo "🔎 逐包定位："
        for f in packages/*.apk; do
            b="$(basename "$f")"
            rm -f /tmp/_one.adb
            if ! ( cd packages && "$APK_BIN" mkndx --allow-untrusted --output /tmp/_one.adb "$b" ) >/dev/null 2>&1 || [ ! -s /tmp/_one.adb ]; then
                echo "❌ $b"
            fi
        done
        echo "❌ packages.adb 无法生成，终止构建（请检查 v2 格式 APK 是否已转换为 v3）"
        exit 1
    fi
    echo "✅ apk 索引预检通过（packages.adb $(wc -c < /tmp/_test_index.adb) bytes）"
fi

make image PROFILE="generic" PACKAGES="$PACKAGES" FILES="/builder/files" ROOTFS_PARTSIZE=$PROFILE

if [ $? -ne 0 ]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S') - Error: Build failed!"
    exit 1
fi

echo "$(date '+%Y-%m-%d %H:%M:%S') - Build completed successfully."

#!/bin/sh

BASE_DIR="extra-packages"
TEMP_DIR="$BASE_DIR/temp-unpack"
TARGET_DIR="packages"

# 清理旧的目录
rm -rf "$TEMP_DIR" "$TARGET_DIR"
mkdir -p "$TEMP_DIR" "$TARGET_DIR"

# 解压 .run 文件
for run_file in "$BASE_DIR"/*.run; do
    [ -e "$run_file" ] || continue
    echo "🧩 解压 $run_file -> $TEMP_DIR"
    sh "$run_file" --target "$TEMP_DIR" --noexec
done

# 1. 收集 run 解压出的 .apk 文件
find "$TEMP_DIR" -type f -name "*.apk" -exec cp -v {} "$TARGET_DIR"/ \;

# 2. 收集 extra-packages/*/ 下的 .apk 文件（只查一级子目录）
find "$BASE_DIR" -mindepth 2 -maxdepth 2 -type f -name "*.apk" ! -path "$TEMP_DIR/*" \
  -exec echo "👉 Found:" {} \; \
  -exec cp -v {} "$TARGET_DIR"/ \;

# 3. 下载自定义 GitHub Release APK（HomeLab / Bing Wallpaper / OBR / Bandix 0.12.12）
#    工作流无需额外下载步骤，直接在本脚本内拉取并校验，保证镜像构建可用
CUSTOM_APK_DIR="/home/build/immortalwrt/custom-apks"
[ -d "$CUSTOM_APK_DIR" ] || CUSTOM_APK_DIR="$TEMP_DIR/custom-apks"
mkdir -p "$CUSTOM_APK_DIR"

download_custom_apk() {
    name="$1"
    url="$2"
    sha="$3"
    pkg="${4:-${name%-*}}"
    dst="$CUSTOM_APK_DIR/$name"
    if [ -f "$dst" ] && [ "$(sha256sum "$dst" | awk '{print $1}')" = "$sha" ]; then
        echo "✅ 已存在且校验通过: $name"
    else
        echo "⬇️ 下载 $name ..."
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL --retry 3 --connect-timeout 30 -o "$dst" "$url" || return 1
        else
            wget -qO "$dst" "$url" || return 1
        fi
        got="$(sha256sum "$dst" | awk '{print $1}')"
        if [ "$got" != "$sha" ]; then
            echo "❌ SHA256 校验失败: $name (期望 $sha, 实际 $got)" >&2
            return 1
        fi
    fi
    # 清理旧版本，避免 extra-packages 中的旧包与新包同时进入 packages/
    old_list=$(ls "$TARGET_DIR/$pkg-"*.apk "$TARGET_DIR/${pkg}_"*.apk 2>/dev/null || true)
    if [ -n "$old_list" ]; then
        echo "⬆️ 升级提示：移除旧版 $pkg -> $old_list"
    fi
    rm -f "$TARGET_DIR/$pkg-"*.apk "$TARGET_DIR/${pkg}_"*.apk
    cp -v "$dst" "$TARGET_DIR"/
}

download_custom_apk "luci-app-homelab-1.0-r8.apk" \
  "https://github.com/289694285/luci-app-homelab/releases/download/1.0-r8/luci-app-homelab-1.0-r8.apk" \
  "c203fa9aac89949272d3b8b3982a7eaaaf222bff0d59c57acddcd34283a6c711" || exit 1

download_custom_apk "luci-app-bing-wallpaper-2.0-r5.apk" \
  "https://github.com/289694285/luci-app-bing-wallpaper/releases/download/2.0-r5/luci-app-bing-wallpaper-2.0-r5.apk" \
  "4c6903d144ec50713e8b91fd0ffc6ab5f617ea6d6faf23776694f63345c03aa5" || exit 1

download_custom_apk "luci-app-obr-1.0-r12.apk" \
  "https://github.com/289694285/luci-app-obr/releases/download/1.0-r12/luci-app-obr-1.0-r12.apk" \
  "dd4aed683f17d93188afd15c744bbe58ee7db0253e3ffe4ae3e81fd989d17e15" || exit 1

# Bandix 流量监控 0.12.12（前端 v0.12.12-r5 需匹配后端 v0.12.12）
download_custom_apk "bandix-0.12.12-r1_x86_64.apk" \
  "https://github.com/timsaya/openwrt-bandix/releases/download/v0.12.12/bandix-0.12.12-r1_x86_64.apk" \
  "a54eb38388762fdacd93148897bc5e308070ca0837d920b0c138bfe2cce173de" "bandix" || exit 1

download_custom_apk "luci-app-bandix-0.12.12-r5_all.apk" \
  "https://github.com/timsaya/luci-app-bandix/releases/download/v0.12.12-r5/luci-app-bandix-0.12.12-r5_all.apk" \
  "c685e2a1a9fba219ff9837efe9fc5f6bdc0f6ec0f694ecd462774d27cce0c2b3" "luci-app-bandix" || exit 1

download_custom_apk "luci-i18n-bandix-zh-cn-26.300.03255.108369b-r5_all.apk" \
  "https://github.com/timsaya/luci-app-bandix/releases/download/v0.12.12-r5/luci-i18n-bandix-zh-cn-26.300.03255.108369b-r5_all.apk" \
  "0dfe8b87f1f20771d8bced79c65507a86ace837edebcfea5058b78f7b2a2bd84" "luci-i18n-bandix-zh-cn" || exit 1

# 4. 升级 MosDNS 到 v5.3.4-r15（替换第三方仓库 run 中的旧版 v5.3.4-r5）
MOSDNS_TAR="$CUSTOM_APK_DIR/mosdns-v5.3.4-r15-x86_64-openwrt-25.12.tar.gz"
MOSDNS_URL="https://github.com/sbwml/luci-app-mosdns/releases/download/v5.3.4-r15/x86_64-openwrt-25.12.tar.gz"
MOSDNS_SHA="d7147e3e7af7e2c7e849f3f501d06ec5bfbc8630c26267ee609c4b8601626e2c"
if [ -f "$MOSDNS_TAR" ] && [ "$(sha256sum "$MOSDNS_TAR" | awk '{print $1}')" = "$MOSDNS_SHA" ]; then
    echo "✅ 已存在且校验通过: $(basename "$MOSDNS_TAR")"
else
    echo "⬇️ 下载 MosDNS v5.3.4-r15 ..."
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 30 -o "$MOSDNS_TAR" "$MOSDNS_URL" || exit 1
    else
        wget -qO "$MOSDNS_TAR" "$MOSDNS_URL" || exit 1
    fi
    got="$(sha256sum "$MOSDNS_TAR" | awk '{print $1}')"
    if [ "$got" != "$MOSDNS_SHA" ]; then
        echo "❌ SHA256 校验失败: MosDNS v5.3.4-r15 (期望 $MOSDNS_SHA, 实际 $got)" >&2
        exit 1
    fi
fi
MOSDNS_UNPACK="$TEMP_DIR/mosdns-r15"
mkdir -p "$MOSDNS_UNPACK"
tar -xzf "$MOSDNS_TAR" -C "$MOSDNS_UNPACK" || exit 1
for pkg in mosdns luci-app-mosdns luci-i18n-mosdns-zh-cn v2ray-geoip v2ray-geosite geo2txt; do
    rm -f "$TARGET_DIR/$pkg-"*.apk
done
find "$MOSDNS_UNPACK" -type f -name "*.apk" -exec cp -v {} "$TARGET_DIR"/ \;
echo "⬆️ 升级提示：MosDNS 已升级到 v5.3.4-r15"

# 5. 高级卸载 1.2.6-r1（从 run 包提取 OpenWrt 25.12 apk 格式安装包）
UNINSTALL_RUN="$CUSTOM_APK_DIR/luci-app-uninstall-1.2.6.run"
UNINSTALL_URL="https://plugin.vumstar.com/download/luci-app-uninstall.run"
UNINSTALL_SHA="30ab6871d6fcbcbf81d70e2fcfadc4e8497bcc51dfe65389379a8e0abc4b7c26"
if [ -f "$UNINSTALL_RUN" ] && [ "$(sha256sum "$UNINSTALL_RUN" | awk '{print $1}')" = "$UNINSTALL_SHA" ]; then
    echo "✅ 已存在且校验通过: $(basename "$UNINSTALL_RUN")"
else
    echo "⬇️ 下载高级卸载 1.2.6-r1 ..."
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 30 -o "$UNINSTALL_RUN" "$UNINSTALL_URL" || exit 1
    else
        wget -qO "$UNINSTALL_RUN" "$UNINSTALL_URL" || exit 1
    fi
    got="$(sha256sum "$UNINSTALL_RUN" | awk '{print $1}')"
    if [ "$got" != "$UNINSTALL_SHA" ]; then
        echo "❌ SHA256 校验失败: luci-app-uninstall.run (期望 $UNINSTALL_SHA, 实际 $got)" >&2
        exit 1
    fi
fi
UNINSTALL_UNPACK="$TEMP_DIR/uninstall"
mkdir -p "$UNINSTALL_UNPACK"
sh "$UNINSTALL_RUN" --target "$UNINSTALL_UNPACK" --noexec || exit 1
rm -f "$TARGET_DIR/luci-app-uninstall-"*.apk "$TARGET_DIR/luci-app-uninstall_"*.apk
find "$UNINSTALL_UNPACK" -maxdepth 1 -type f -name "luci-app-uninstall-*.apk" -exec cp -v {} "$TARGET_DIR"/ \;
echo "⬆️ 升级提示：新增高级卸载 1.2.6-r1"

# 6. 看门狗 watchdog 1.0.6（sirpdboy，含界面、中文语言包与 watchdog 服务）
download_custom_apk "luci-app-watchdog-1.0.6-r20250717.apk" \
  "https://github.com/sirpdboy/luci-app-watchdog/releases/download/v1.0.6/luci-app-watchdog-1.0.6-r20250717.apk" \
  "d36b550adf0fa20b984c8693725873b5f3247c44697717373d82000f46072fbc" || exit 1

download_custom_apk "luci-i18n-watchdog-zh-cn-25.191.07803.ff47685.apk" \
  "https://github.com/sirpdboy/luci-app-watchdog/releases/download/v1.0.6/luci-i18n-watchdog-zh-cn-25.191.07803.ff47685.apk" \
  "139834a428ca23bc82bec287e401efc33630c7019d5e191e6eb15bd6c249d6e3" || exit 1

download_custom_apk "watchdog-1-r5.apk" \
  "https://github.com/sirpdboy/luci-app-watchdog/releases/download/v1.0.6/watchdog-1-r5.apk" \
  "2394bd852863c975cff366979368ee74d0794c1c16290ae09e536cf74a83287f" || exit 1

# 7. Open-Box 0.1.526（x86_64 OpenWrt 25 apk，内置 sing-box / mihomo 双内核与 GeoSite / GeoIP）
download_custom_apk "open-box-v0.1.526-openwrt-x64.apk" \
  "https://github.com/liandu2024/Open-Box/releases/download/v0.1.526/open-box-v0.1.526-openwrt-x64.apk" \
  "3963ae4b8a7de5218145481d62031a0691d29a02ec8392faaa77c625bc13597e" "open-box" || exit 1

# 8. 升级 iStore 商店到 0.2.1-r1（官方 OpenWrt 25.12 apk 套件：luci-app-store + luci-lib-taskd 1.0.26 + luci-lib-xterm 4.18.0 + taskd 1.0.3-r2）
ISTORE_APK_BASE="https://istore.istoreos.com/repo-apk/all/store"

download_custom_apk "luci-app-store-0.2.1-r1.apk" \
  "$ISTORE_APK_BASE/luci-app-store-0.2.1-r1.apk" \
  "714258ac76abf7cd4100609ff2b596371e2e8f58e6c58e2b75f300260beedf89" "luci-app-store" || exit 1

download_custom_apk "luci-lib-taskd-1.0.26.apk" \
  "$ISTORE_APK_BASE/luci-lib-taskd-1.0.26.apk" \
  "ad073b8250b7b4e9b68390e7d48a365cd3baba870085fc4b17158956b335e69d" "luci-lib-taskd" || exit 1

download_custom_apk "luci-lib-xterm-4.18.0.apk" \
  "$ISTORE_APK_BASE/luci-lib-xterm-4.18.0.apk" \
  "6e8a0e76ade6b5b0ffef39a18a4e77273847e39e82e903551ba3c5dd9c46f804" "luci-lib-xterm" || exit 1

download_custom_apk "taskd-1.0.3-r2.apk" \
  "$ISTORE_APK_BASE/taskd-1.0.3-r2.apk" \
  "0283c9702d737e75241a8465a3bce32196d35cc4e7e349e1df0c4a90d126144a" "taskd" || exit 1

echo "⬆️ 升级提示：流量监控升级到 0.12.12 版本（由 0.11 升级；bandix 0.12.12-r1 + luci-app-bandix 0.12.12-r5 + luci-i18n-bandix-zh-cn 26.300.03255.108369b-r5）；MosDNS 升级到 v5.3.4-r15、HomeLab 升级到 1.0-r8、Bing Wallpaper 升级到 2.0-r5、OBR 升级到 1.0-r12、新增高级卸载 1.2.6-r1、看门狗 1.0.6、新增 Open-Box 0.1.526、iStore 商店升级到 0.2.1-r1；请在使用 Bandix 前关闭硬件流量卸载与 Turbo ACC"

# 9. 定时限速 luci-app-eqosplus 1.3.0（sirpdboy，含中文包；发布包即 apk v3 格式）
download_custom_apk "luci-app-eqosplus-1.3.0-r20251128.apk" \
  "https://github.com/sirpdboy/luci-app-eqosplus/releases/download/v1.3.0/luci-app-eqosplus-1.3.0-r20251128.apk" \
  "a1e7553e334090ac62ea28a04bfeb4af57922c1fe378a0df66a96a48d5c13251" "luci-app-eqosplus" || exit 1

download_custom_apk "luci-i18n-eqosplus-zh-cn-0.apk" \
  "https://github.com/sirpdboy/luci-app-eqosplus/releases/download/v1.3.0/luci-i18n-eqosplus-zh-cn-0.apk" \
  "93167eda90806e12bf55ff492a904a2b39747affbcab975966ba759edf2e87f7" "luci-i18n-eqosplus-zh-cn" || exit 1

# 10. 上网时间控制 luci-app-timecontrol 3.2.4（sirpdboy，nftables 版；SNAPSHOT-x86_64.tar.gz 内含应用与中文包）
TIME_CONTROL_TAR="$CUSTOM_APK_DIR/SNAPSHOT-x86_64-timecontrol-v3.2.4.tar.gz"
TIME_CONTROL_URL="https://github.com/sirpdboy/luci-app-timecontrol/releases/download/v3.2.4/SNAPSHOT-x86_64.tar.gz"
TIME_CONTROL_SHA="1bb0ca172e994c22681fd22514435f553e6635b06a05159640ce4128b4841b22"
if [ -f "$TIME_CONTROL_TAR" ] && [ "$(sha256sum "$TIME_CONTROL_TAR" | awk '{print $1}')" = "$TIME_CONTROL_SHA" ]; then
    echo "✅ 已存在且校验通过: $(basename "$TIME_CONTROL_TAR")"
else
    echo "⬇️ 下载 timecontrol v3.2.4 (SNAPSHOT x86_64) ..."
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 --connect-timeout 30 -o "$TIME_CONTROL_TAR" "$TIME_CONTROL_URL" || exit 1
    else
        wget -qO "$TIME_CONTROL_TAR" "$TIME_CONTROL_URL" || exit 1
    fi
    got="$(sha256sum "$TIME_CONTROL_TAR" | awk '{print $1}')"
    if [ "$got" != "$TIME_CONTROL_SHA" ]; then
        echo "❌ SHA256 校验失败: timecontrol v3.2.4 (期望 $TIME_CONTROL_SHA, 实际 $got)" >&2
        exit 1
    fi
fi
TIME_CONTROL_UNPACK="$TEMP_DIR/timecontrol"
rm -rf "$TIME_CONTROL_UNPACK"
mkdir -p "$TIME_CONTROL_UNPACK"
tar -xzf "$TIME_CONTROL_TAR" -C "$TIME_CONTROL_UNPACK" || exit 1
rm -f "$TARGET_DIR/luci-app-timecontrol-"*.apk "$TARGET_DIR/luci-i18n-timecontrol-zh-cn-"*.apk
find "$TIME_CONTROL_UNPACK" -type f -name "*.apk" -exec cp -v {} "$TARGET_DIR"/ \;
echo "⬆️ 新增 timecontrol 3.2.4（nftables 上网时间控制）与 eqosplus 1.3.0（定时限速）"

# 11. 兼容修复：ImageBuilder 内置的 apk-tools 3.0.5 在 mkndx 解析 v2(gzip tar) 格式的 APK 时会段错误(rc=139)，
#    导致 packages.adb 无法生成、所有第三方包报 "no such package"。
#    这里把 packages/ 中仍为 v2(gzip) 的 APK 用 apk mkpkg 重新打包为 v3(ADB) 格式。
APK_BIN="$(command -v apk 2>/dev/null || true)"
if [ ! -x "$APK_BIN" ]; then APK_BIN=""; fi
# 兼容两套 ImageBuilder：ImmortalWrt（/home/build/immortalwrt）与官方 OpenWrt（/builder）
for _apk in /builder/staging_dir/host/bin/apk /home/build/immortalwrt/staging_dir/host/bin/apk ./staging_dir/host/bin/apk; do
    if [ -x "$_apk" ]; then
        APK_BIN="$_apk"
        break
    fi
done

convert_apk_v2_to_v3() {
    src="$1"
    base="$(basename "$src")"
    magic="$(head -c 3 "$src" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    case "$magic" in
        1f8b08) ;;
        *) return 0 ;;
    esac

    echo "🔄 检测到 v2(gzip) APK，转换为 v3(ADB): $base"
    work="$(mktemp -d /tmp/apkconv.XXXXXX)" || return 1
    mkdir -p "$work/files" "$work/scripts"
    if ! tar -xzpf "$src" -C "$work/files" 2>/dev/null; then
        echo "❌ v2 APK 解包失败: $base" >&2
        rm -rf "$work"
        return 1
    fi
    if [ ! -f "$work/files/.PKGINFO" ]; then
        echo "❌ v2 APK 缺少 .PKGINFO: $base" >&2
        rm -rf "$work"
        return 1
    fi

    I_NAME=""; I_VERSION=""; I_DESC=""; I_URL=""; I_ARCH=""; I_LICENSE=""; I_ORIGIN=""; I_MAINTAINER=""
    I_DEPENDS=""; I_PROVIDES=""; I_REPLACES=""; I_INSTALL_IF=""; I_PRIORITY=""
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        key="${line%%=*}"
        val="${line#*=}"
        key="$(printf '%s' "$key" | tr -d '[:space:]')"
        val="$(printf '%s' "$val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        case "$key" in
            pkgname) I_NAME="$val" ;;
            pkgver) I_VERSION="$val" ;;
            pkgdesc) I_DESC="$val" ;;
            url) I_URL="$val" ;;
            arch) I_ARCH="$val" ;;
            license) I_LICENSE="$val" ;;
            origin) I_ORIGIN="$val" ;;
            maintainer) I_MAINTAINER="$val" ;;
            depend) I_DEPENDS="${I_DEPENDS:+$I_DEPENDS }$val" ;;
            provides) I_PROVIDES="${I_PROVIDES:+$I_PROVIDES }$val" ;;
            replaces) I_REPLACES="${I_REPLACES:+$I_REPLACES }$val" ;;
            install_if) I_INSTALL_IF="${I_INSTALL_IF:+$I_INSTALL_IF }$val" ;;
            provider_priority) I_PRIORITY="$val" ;;
        esac
    done < "$work/files/.PKGINFO"
    rm -f "$work/files/.PKGINFO"
    rm -f "$work/files/.SIGN."*
    if [ -z "$I_NAME" ] || [ -z "$I_VERSION" ]; then
        echo "❌ v2 APK 的 .PKGINFO 缺少 pkgname/pkgver: $base" >&2
        rm -rf "$work"
        return 1
    fi

    # 安装脚本移出文件目录（v2 中为 .<script>，v3 由 mkpkg -s 写入脚本块）
    for s in pre-install post-install pre-deinstall post-deinstall pre-upgrade post-upgrade trigger; do
        if [ -f "$work/files/.$s" ]; then
            mv "$work/files/.$s" "$work/scripts/$s"
        fi
    done

    set -- -I "name:$I_NAME" -I "version:$I_VERSION" -I "arch:${I_ARCH:-x86_64}"
    [ -n "$I_DESC" ] && set -- "$@" -I "description:$I_DESC"
    [ -n "$I_URL" ] && set -- "$@" -I "url:$I_URL"
    [ -n "$I_LICENSE" ] && set -- "$@" -I "license:$I_LICENSE"
    [ -n "$I_ORIGIN" ] && set -- "$@" -I "origin:$I_ORIGIN"
    [ -n "$I_MAINTAINER" ] && set -- "$@" -I "maintainer:$I_MAINTAINER"
    [ -n "$I_DEPENDS" ] && set -- "$@" -I "depends:$I_DEPENDS"
    [ -n "$I_PROVIDES" ] && set -- "$@" -I "provides:$I_PROVIDES"
    [ -n "$I_REPLACES" ] && set -- "$@" -I "replaces:$I_REPLACES"
    [ -n "$I_INSTALL_IF" ] && set -- "$@" -I "install-if:$I_INSTALL_IF"
    [ -n "$I_PRIORITY" ] && set -- "$@" -I "provider-priority:$I_PRIORITY"
    for s in pre-install post-install pre-deinstall post-deinstall pre-upgrade post-upgrade trigger; do
        if [ -f "$work/scripts/$s" ]; then
            set -- "$@" -s "$s:$work/scripts/$s"
        fi
    done

    out="$work/out.apk"
    if ! "$APK_BIN" mkpkg "$@" -F "$work/files" -o "$out"; then
        echo "❌ v2→v3 转换失败(mkpkg): $base" >&2
        rm -rf "$work"
        return 1
    fi
    outmagic="$(head -c 4 "$out" 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    if [ "$outmagic" != "41444264" ]; then
        echo "❌ 转换结果不是 v3(ADB) 格式: $base ($outmagic)" >&2
        rm -rf "$work"
        return 1
    fi
    if ! "$APK_BIN" mkndx --allow-untrusted --output "$work/verify.adb" "$out" >/dev/null 2>&1; then
        echo "❌ 转换后的包无法被 mkndx 正常索引: $base" >&2
        rm -rf "$work"
        return 1
    fi
    # 本地仓库索引默认按 "${name}-${version}.apk" 查找包文件，输出文件名必须符合该约定
    newdst="$TARGET_DIR/${I_NAME}-${I_VERSION}.apk"
    cp -f "$out" "$newdst" || { rm -rf "$work"; return 1; }
    if [ "$newdst" != "$src" ]; then
        rm -f "$src"
        echo "✏️ 转换后按 apk 索引约定重命名: $base -> $(basename "$newdst")"
    fi
    rm -rf "$work"
    echo "✅ 已转换为 v3(ADB): $base"
    return 0
}

# 9a. 文件名修正：本地仓库索引默认按 "${name}-${version}.apk" 查找包文件；
#     下载源文件名带 _x86_64/_all 后缀或把 "~" 写成 "." 时，apk add 会报
#     "package mentioned in index not found"，这里统一改为约定文件名。
rename_apk_for_index() {
    old="$1"
    new="$2"
    if [ -f "$TARGET_DIR/$old" ] && [ "$old" != "$new" ]; then
        mv -f "$TARGET_DIR/$old" "$TARGET_DIR/$new"
        echo "✏️ 按 apk 索引约定重命名: $old -> $new"
    fi
}
rename_apk_for_index "bandix-0.12.12-r1_x86_64.apk" "bandix-0.12.12-r1.apk"
rename_apk_for_index "luci-app-bandix-0.12.12-r5_all.apk" "luci-app-bandix-0.12.12-r5.apk"
rename_apk_for_index "luci-i18n-bandix-zh-cn-26.300.03255.108369b-r5_all.apk" "luci-i18n-bandix-zh-cn-26.300.03255~108369b-r5.apk"
rename_apk_for_index "luci-i18n-watchdog-zh-cn-25.191.07803.ff47685.apk" "luci-i18n-watchdog-zh-cn-25.191.07803~ff47685.apk"

if [ -n "$APK_BIN" ] && "$APK_BIN" mkpkg --help 2>&1 | grep -q -- "-F"; then
    echo "🔧 apk 工具: $APK_BIN ($("$APK_BIN" --version 2>&1 | head -1))"
    for f in "$TARGET_DIR"/*.apk; do
        [ -f "$f" ] || continue
        convert_apk_v2_to_v3 "$f" || exit 1
    done
else
    echo "⚠️ 未找到支持 mkpkg 的 apk 工具，跳过 v2→v3 转换"
fi

echo "✅ 所有 .apk 文件已整理至 $TARGET_DIR/"

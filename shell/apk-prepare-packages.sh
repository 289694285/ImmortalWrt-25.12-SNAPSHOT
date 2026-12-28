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

# 3. 下载自定义 GitHub Release APK（HomeLab / Bing Wallpaper / OBR）
#    工作流无需额外下载步骤，直接在本脚本内拉取并校验，保证镜像构建可用
CUSTOM_APK_DIR="/home/build/immortalwrt/custom-apks"
[ -d "$CUSTOM_APK_DIR" ] || CUSTOM_APK_DIR="$TEMP_DIR/custom-apks"
mkdir -p "$CUSTOM_APK_DIR"

download_custom_apk() {
    name="$1"
    url="$2"
    sha="$3"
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
    rm -f "$TARGET_DIR/${name%-*}-"*.apk
    cp -v "$dst" "$TARGET_DIR"/
}

download_custom_apk "luci-app-homelab-1.0-r7.apk" \
  "https://github.com/289694285/luci-app-homelab/releases/download/1.0-r7/luci-app-homelab-1.0-r7.apk" \
  "5806336edcc65a9711e5faec92a3afce1b25ae1c67314f3085b6ca97e0127269" || exit 1

download_custom_apk "luci-app-bing-wallpaper-2.0-r5.apk" \
  "https://github.com/289694285/luci-app-bing-wallpaper/releases/download/2.0-r5/luci-app-bing-wallpaper-2.0-r5.apk" \
  "4c6903d144ec50713e8b91fd0ffc6ab5f617ea6d6faf23776694f63345c03aa5" || exit 1

download_custom_apk "luci-app-obr-1.0-r12.apk" \
  "https://github.com/289694285/luci-app-obr/releases/download/1.0-r12/luci-app-obr-1.0-r12.apk" \
  "dd4aed683f17d93188afd15c744bbe58ee7db0253e3ffe4ae3e81fd989d17e15" || exit 1

echo "✅ 所有 .apk 文件已整理至 $TARGET_DIR/"

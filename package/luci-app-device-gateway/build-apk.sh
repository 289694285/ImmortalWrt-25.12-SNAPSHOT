#!/bin/sh
# Build luci-app-device-gateway as an OpenWrt 25.12 (apk-tools v3) package.
#
# Usage: ./build-apk.sh [OUTDIR]
# Output: OUTDIR/luci-app-device-gateway-1.0.0-r1.apk (unsigned)
#
# The package is assembled from the files in this directory (htdocs/ + root/).
# It only needs an x86_64 host (Linux) and network access to Alpine's CDN to
# fetch the static apk-tools v3 binary that provides `apk mkpkg`.

set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PKG=luci-app-device-gateway
VERSION=1.0.0-r1
OUT=${1:-$ROOT/dist}

[ "$(uname -m)" = "x86_64" ] || {
	echo "build-apk.sh: x86_64 host required (needs Alpine apk-tools-static)" >&2
	exit 1
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT INT TERM
APK=$WORK/apk

fetch_apk_tools() {
	for repo in edge v3.23; do
		base="https://dl-cdn.alpinelinux.org/alpine/$repo/main/x86_64"
		rm -rf "$WORK/dl"
		mkdir -p "$WORK/dl/x"
		echo "Fetching apk-tools-static index from $repo ..."
		curl -fsSL --retry 3 --connect-timeout 30 -o "$WORK/dl/APKINDEX.tar.gz" \
			"$base/APKINDEX.tar.gz" || continue
		tar -xzf "$WORK/dl/APKINDEX.tar.gz" -C "$WORK/dl" APKINDEX 2>/dev/null || continue

		ver=$(python3 - "$WORK/dl/APKINDEX" <<'PY'
import sys
for rec in open(sys.argv[1], encoding='utf-8', errors='replace').read().split('\n\n'):
	fields = {}
	for line in rec.splitlines():
		if ':' in line:
			k, v = line.split(':', 1)
			fields[k.strip()] = v.strip()
	if fields.get('P') == 'apk-tools-static' and fields.get('V', '').startswith('3.'):
		print(fields['V'])
		break
PY
)
		[ -n "$ver" ] || continue
		want=$(python3 - "$WORK/dl/APKINDEX" "$ver" <<'PY'
import sys
for rec in open(sys.argv[1], encoding='utf-8', errors='replace').read().split('\n\n'):
	fields = {}
	for line in rec.splitlines():
		if ':' in line:
			k, v = line.split(':', 1)
			fields[k.strip()] = v.strip()
	if fields.get('P') == 'apk-tools-static' and fields.get('V') == sys.argv[2]:
		print(fields['C'])
		break
PY
)

		echo "Downloading apk-tools-static-$ver ..."
		curl -fsSL --retry 3 --connect-timeout 30 -o "$WORK/dl/pkg.apk" \
			"$base/apk-tools-static-$ver.apk" || continue

		got=$(python3 - "$WORK/dl/pkg.apk" <<'PY'
import sys, zlib, hashlib, base64
b = open(sys.argv[1], "rb").read()
segs = []
off = 0
while off < len(b):
    d = zlib.decompressobj(31)
    d.decompress(b[off:])
    n = len(b) - off - len(d.unused_data)
    segs.append(b[off:off + n])
    off += n
print("Q1" + base64.b64encode(hashlib.sha1(segs[1]).digest()).decode(), hashlib.sha256(segs[2]).hexdigest())
PY
)
		[ "${got%% *}" = "$want" ] || {
			echo "apk-tools-static control checksum mismatch, retrying..." >&2
			continue
		}
		tar -xzf "$WORK/dl/pkg.apk" -C "$WORK/dl/x" .PKGINFO sbin/apk.static 2>/dev/null || continue
		[ "$(sed -n 's/^datahash = //p' "$WORK/dl/x/.PKGINFO")" = "${got#* }" ] || {
			echo "apk-tools-static data checksum mismatch, retrying..." >&2
			continue
		}
		install -m 755 "$WORK/dl/x/sbin/apk.static" "$APK"
		return 0
	done
	return 1
}

fetch_apk_tools || {
	echo "build-apk.sh: failed to download apk-tools-static from Alpine CDN" >&2
	exit 1
}
"$APK" --version

# ---- Stage package files ----
STAGE=$WORK/root
mkdir -p "$STAGE/www/luci-static/resources"
cp -a "$ROOT/htdocs/luci-static/resources/." "$STAGE/www/luci-static/resources/"
cp -a "$ROOT/root/." "$STAGE/"
chmod 0755 "$STAGE/etc/init.d/device-gateway" "$STAGE/usr/libexec/device-gateway-sync"

mkdir -p "$STAGE/lib/apk/packages"
(cd "$STAGE" && find . \( -type f -o -type l \) -printf '/%P\n' \
	| grep -v '^/lib/apk/packages/' | sort) > "$WORK/$PKG.list"
mv "$WORK/$PKG.list" "$STAGE/lib/apk/packages/$PKG.list"

printf '%s\n' '/etc/config/device-gateway' > "$STAGE/lib/apk/packages/$PKG.conffiles"
cksum=$(sha256sum "$STAGE/etc/config/device-gateway" | awk '{print $1}')
printf '%s %s\n' '/etc/config/device-gateway' "$cksum" \
	> "$STAGE/lib/apk/packages/$PKG.conffiles_static"

# ---- Package scripts ----
mkdir -p "$WORK/scripts"
cat > "$WORK/scripts/post-install" <<'EOF'
#!/bin/sh
[ "${IPKG_NO_SCRIPT}" = "1" ] && exit 0
[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0
. "${IPKG_INSTROOT}/lib/functions.sh"
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-device-gateway"
add_group_and_user
default_postinst
[ -n "${IPKG_INSTROOT}" ] && exit 0
rm -f /tmp/luci-indexcache.*
rm -rf /tmp/luci-modulecache/
/etc/init.d/device-gateway enable >/dev/null 2>&1 || true
/usr/libexec/device-gateway-sync --migrate || exit 1
/etc/init.d/device-gateway start || exit 1
/etc/init.d/rpcd reload >/dev/null 2>&1 || true
exit 0
EOF

{
	echo '#!/bin/sh'
	echo 'export PKG_UPGRADE=1'
	sed '/^#!/d' "$WORK/scripts/post-install"
} > "$WORK/scripts/post-upgrade"

cat > "$WORK/scripts/pre-deinstall" <<'EOF'
#!/bin/sh
[ -s "${IPKG_INSTROOT}/lib/functions.sh" ] || exit 0
. "${IPKG_INSTROOT}/lib/functions.sh"
export root="${IPKG_INSTROOT}"
export pkgname="luci-app-device-gateway"
default_prerm
[ -n "${IPKG_INSTROOT}" ] && exit 0
[ ! -x /etc/init.d/device-gateway ] || /etc/init.d/device-gateway stop || exit 1
exit 0
EOF
chmod 0755 "$WORK/scripts/post-install" "$WORK/scripts/post-upgrade" "$WORK/scripts/pre-deinstall"

# ---- Build package ----
mkdir -p "$OUT"
OUT="$OUT/$PKG-$VERSION.apk"
rm -f "$OUT"

SOURCE_DATE_EPOCH=0 "$APK" mkpkg \
	--info "name:$PKG" \
	--info "version:$VERSION" \
	--info "tags:openwrt:section=luci" \
	--info "description:Per-device static IPv4, gateway and DNS settings for dnsmasq" \
	--info "arch:noarch" \
	--info "license:Unlicensed" \
	--info "origin:package/$PKG" \
	--info "url:https://github.com/huladabang/luci-app-device-gateway" \
	--info "maintainer:huladabang" \
	--info "depends:luci-base flock" \
	--script "post-install:$WORK/scripts/post-install" \
	--script "post-upgrade:$WORK/scripts/post-upgrade" \
	--script "pre-deinstall:$WORK/scripts/pre-deinstall" \
	--files "$STAGE" \
	--output "$OUT"

ls -lh "$OUT"
printf '%s\n' "$OUT"

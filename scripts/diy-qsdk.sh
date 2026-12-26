#!/bin/bash
#
# RAX3000Q / RAX3000QY · ImmortalWrt 21.02 / QSDK 5.4 / NSS
#
# 与上游仓库的区别：
#   - 不安装 iStore 软件中心，不编译 FRP、WireGuard
#   - 使用 Openwrt-Passwall/openwrt-passwall2，而不是 PassWall v1
#   - 按 PassWall2 当前要求带入新版 Xray-core、GeoView 和 Geo 数据包
#   - 保留 zram-swap + kmod-zram
#
# PassWall2 与依赖包都固定到具体提交，避免上游 main 变动导致今天的
# 固件明天突然编不过。要升级时只改下面四个变量即可。
set -euo pipefail

CONFIG_FILE="${CONFIG_FILE:-configs/qsdk-nss-passwall2.config}"

PASSWALL2_REPO="${PASSWALL2_REPO:-https://github.com/Openwrt-Passwall/openwrt-passwall2.git}"
PASSWALL2_REF="${PASSWALL2_REF:-4764c7deee432aa5d649de5d28c9d4a6c55b0007}"
PASSWALL_PKGS_REPO="${PASSWALL_PKGS_REPO:-https://github.com/Openwrt-Passwall/openwrt-passwall-packages.git}"
PASSWALL_PKGS_REF="${PASSWALL_PKGS_REF:-2aa6a1db882bc0d3d00d2a74d39c343b4dbcebbe}"

WORK_TMP="${RUNNER_TEMP:-/tmp}/rax3000q-build"
mkdir -p "$WORK_TMP"

fetch_ref() {
    local repo="$1"
    local ref="$2"
    local dir="$3"

    rm -rf "$dir"
    git init -q "$dir"
    git -C "$dir" remote add origin "$repo"
    git -C "$dir" fetch --depth 1 origin "$ref"
    git -C "$dir" checkout -q --detach FETCH_HEAD
    echo "  $(git -C "$dir" rev-parse HEAD)  $repo"
}

echo "== 1. 拉取 PassWall2 和它要求的依赖（固定提交）=="
fetch_ref "$PASSWALL2_REPO" "$PASSWALL2_REF" "$WORK_TMP/passwall2"
fetch_ref "$PASSWALL_PKGS_REPO" "$PASSWALL_PKGS_REF" "$WORK_TMP/passwall-packages"

test -f "$WORK_TMP/passwall2/luci-app-passwall2/Makefile"
for p in xray-core v2ray-geodata geoview chinadns-ng; do
    test -f "$WORK_TMP/passwall-packages/$p/Makefile"
done

echo "== 2. 安装 PassWall2（只取 luci-app-passwall2）=="
rm -rf package/luci-app-passwall2
cp -a "$WORK_TMP/passwall2/luci-app-passwall2" package/luci-app-passwall2

# PassWall2 新版仓库用 po/zh-cn、po/zh-tw，并放了 po/zh_Hans、po/zh_Hant
# 两个符号链接给新版 LuCI 用。ImmortalWrt 21.02 的 luci.mk 不认 zh-cn 这个
# 目录名，却会同时扫描实体目录和符号链接，生成两个同名的
# luci-i18n-passwall2-zh-cn。
# 21.02 的正确做法是使用 zh_Hans / zh_Hant 目录（旧 LuCI 会映射成
# luci-i18n-passwall2-zh-cn / zh-tw 并写入正确的中文语言值）。
rm -f package/luci-app-passwall2/po/zh_Hans package/luci-app-passwall2/po/zh_Hant
if [ -d package/luci-app-passwall2/po/zh-cn ]; then
    mv package/luci-app-passwall2/po/zh-cn package/luci-app-passwall2/po/zh_Hans
fi
if [ -d package/luci-app-passwall2/po/zh-tw ]; then
    mv package/luci-app-passwall2/po/zh-tw package/luci-app-passwall2/po/zh_Hant
fi

# 新版 PassWall2 的 Makefile 按 OpenWrt 23.05+ 的 iptables 拆包方式写：
#   - iptables-zz-legacy 在 21.02 不存在（21.02 的 iptables 本体就是 legacy）
#   - iptables-mod-socket 在 21.02 不存在，socket match 已包含在
#     iptables-mod-tproxy 里
#   - iptables-nft 需要 IPTABLES_NFTABLES，本构建使用 firewall3 + iptables legacy，
#     不需要它
# 保留这些 select 会让 defconfig 报未定义符号或引入用不到的分支，这里按 21.02 改写。
sed -i \
    -e '/select PACKAGE_iptables-nft[[:space:]]*$/d' \
    -e '/select PACKAGE_iptables-zz-legacy[[:space:]]*$/d' \
    -e '/select PACKAGE_iptables-mod-socket[[:space:]]*$/d' \
    package/luci-app-passwall2/Makefile

# 运行时的依赖自检也去掉 21.02 不存在的 iptables-mod-socket 包名，
# 否则每次启动都会误报缺少基础依赖。
sed -i 's/ iptables-mod-socket//g' package/luci-app-passwall2/root/usr/share/passwall2/app.sh

# 21.02 使用 firewall3（fw3），默认就让 PassWall2 走 iptables，
# 避免首次启动时先尝试 nftables 再警告回退。
sed -i "s/option prefer_nft '1'/option prefer_nft '0'/" \
    package/luci-app-passwall2/root/usr/share/passwall2/0_default_config

if grep -qE 'select PACKAGE_iptables-(nft|zz-legacy|mod-socket)' package/luci-app-passwall2/Makefile; then
    echo "::error::PassWall2 Makefile 的 21.02 兼容改写未生效"
    exit 1
fi
if grep -q 'iptables-mod-socket' package/luci-app-passwall2/root/usr/share/passwall2/app.sh; then
    echo "::error::PassWall2 运行时的 iptables 依赖自检未按 21.02 改写"
    exit 1
fi
if ! grep -q "option prefer_nft '0'" package/luci-app-passwall2/root/usr/share/passwall2/0_default_config; then
    echo "::error::PassWall2 默认转发方式未按 21.02 改为 iptables"
    exit 1
fi

# 允许在 _balancing 节点通过 UCI 的 probeTimeout / probeSampling 启用 burstObservatory，
# 从而在单节点链式 fallback（leastPing）下实现自定义延迟超时（如 5m / 800ms）且不强行分流（expected>=2）。
# 未设置 probeTimeout 时行为与上游完全一致。
python3 - package/luci-app-passwall2/luasrc/passwall2/util_xray.lua <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text(encoding='utf-8')
old = '''\t\t\tif _node.balancingStrategy == "leastLoad" then
\t\t\t\tburstObservatory = burstObservatory or {
\t\t\t\t\tsubjectSelector = { "blc-" },
\t\t\t\t\tpingConfig = {
\t\t\t\t\t\tdestination = _node.useCustomProbeUrl and _node.probeUrl or nil,
\t\t\t\t\t\tinterval = t,
\t\t\t\t\t\tsampling = 3,
\t\t\t\t\t\ttimeout = "5s"
\t\t\t\t\t}
\t\t\t\t}
\t\t\telse'''
new = '''\t\t\tif _node.balancingStrategy == "leastLoad" or (_node.probeTimeout and _node.probeTimeout ~= "") then
\t\t\t\tburstObservatory = burstObservatory or {
\t\t\t\t\tsubjectSelector = { "blc-" },
\t\t\t\t\tpingConfig = {
\t\t\t\t\t\tdestination = (_node.useCustomProbeUrl == "1" and _node.probeUrl and _node.probeUrl ~= "") and _node.probeUrl or "http://www.gstatic.com/generate_204",
\t\t\t\t\t\tinterval = t,
\t\t\t\t\t\tsampling = tonumber(_node.probeSampling) or ((_node.balancingStrategy == "leastLoad") and 3 or 1),
\t\t\t\t\t\ttimeout = (_node.probeTimeout and _node.probeTimeout ~= "") and _node.probeTimeout or "5s"
\t\t\t\t\t}
\t\t\t\t}
\t\t\telse'''
if old not in text:
    print('::error::未能匹配 util_xray.lua 中的 burstObservatory 代码块')
    sys.exit(1)
path.write_text(text.replace(old, new, 1), encoding='utf-8')
print('  已为 util_xray.lua 添加可选 probeTimeout/probeSampling 支持')
PY

echo "== 3. 安装 PassWall2 依赖包 =="
mkdir -p package/passwall2-deps
for p in xray-core v2ray-geodata geoview chinadns-ng; do
    rm -rf "package/passwall2-deps/$p"
    cp -a "$WORK_TMP/passwall-packages/$p" "package/passwall2-deps/$p"
done

# 基础 feed 里有三个同名旧包：
#   xray-core     1.8.3，低于当前 PassWall2 要求的 26.12.22
#   v2ray-geodata 仍指向已经 404 的 2023 年数据文件
#   chinadns-ng   2023.10.28，不支持新版 PassWall2 的 -C 配置文件参数（分流模式会每分钟崩溃）
# feeds install 后它们会作为 package/feeds/packages/* 出现，必须先移除，
# 否则与 package/passwall2-deps 中的同名包冲突。
rm -rf package/feeds/*/xray-core
rm -rf package/feeds/*/v2ray-geodata
rm -rf package/feeds/*/geoview
rm -rf package/feeds/*/chinadns-ng
rm -rf package/feeds/*/luci-app-passwall2
rm -rf package/feeds/*/luci-i18n-passwall2-*

echo "== 4. 载入配置 =="
if [ -n "${GITHUB_WORKSPACE:-}" ] && [ -f "$GITHUB_WORKSPACE/$CONFIG_FILE" ]; then
    cp "$GITHUB_WORKSPACE/$CONFIG_FILE" .config
elif [ -f "$CONFIG_FILE" ]; then
    cp "$CONFIG_FILE" .config
else
    echo "!! 找不到配置文件 $CONFIG_FILE"
    exit 1
fi

echo "== 5. 补回 sysupgrade 镜像，并兼容 cmcc,rax3000qy =="
IMG_MK="target/linux/ipq50xx/image/Makefile"
if [ -f "$IMG_MK" ]; then
python3 - "$IMG_MK" <<'PY'
import re
import sys

path = sys.argv[1]
text = open(path, encoding='utf-8').read()
pattern = re.compile(r'(define Device/cmcc_rax3000q\b[\s\S]*?)(\n\s*endef)')

def fix(match):
    body = match.group(1)
    body, count = re.subn(
        r'^(\s*)IMAGES := nand-factory\.ubi\s*$',
        r'\1IMAGES := nand-factory.ubi nand-sysupgrade.bin',
        body,
        count=1,
        flags=re.M,
    )
    if count:
        print('  已补回 nand-sysupgrade.bin')
    elif 'nand-sysupgrade' not in body:
        body += '\n  IMAGES := nand-factory.ubi nand-sysupgrade.bin'
        print('  已追加 sysupgrade 镜像定义')
    else:
        print('  已有 sysupgrade 镜像')

    if 'SUPPORTED_DEVICES' in body:
        return body + match.group(2)
    return body + '\n  SUPPORTED_DEVICES := cmcc,rax3000q cmcc,rax3000qy' + match.group(2)

new_text, count = pattern.subn(fix, text, count=1)
if not count:
    print('!! 没匹配到 define Device/cmcc_rax3000q，请检查上游 image/Makefile')
    sys.exit(1)

open(path, 'w', encoding='utf-8').write(new_text)
print('  已写入 SUPPORTED_DEVICES: cmcc,rax3000q cmcc,rax3000qy')
PY
else
    echo "!! 找不到 $IMG_MK"
    exit 1
fi

echo "== 6. 只保留需要进固件的 =y 包，关闭所有 =m 包 =="
sed -i 's|^CONFIG_PACKAGE_\([A-Za-z0-9_.-]*\)=m$|# CONFIG_PACKAGE_\1 is not set|' .config
echo "  待编译的 =y 包数量: $(grep -c '^CONFIG_PACKAGE_.*=y' .config || true)"

echo "== 7. make defconfig =="
make defconfig

echo "== 8. 校验关键包与排除项 =="
require_pkg() {
    if ! grep -q "^CONFIG_PACKAGE_${1}=y$" .config; then
        echo "::error::${1} 没有被选中（=y）"
        exit 1
    fi
    echo "  OK  $1"
}

forbid_pkg() {
    if grep -qE "^CONFIG_PACKAGE_${1}=[ym]$" .config; then
        echo "::error::${1} 仍被选中，应已排除"
        exit 1
    fi
}

for p in \
    luci-app-passwall2 luci-i18n-passwall2-zh-cn \
    xray-core geoview v2ray-geoip v2ray-geosite chinadns-ng \
    tcping lyaml luci-compat luci-lib-jsonc \
    zram-swap kmod-zram; do
    require_pkg "$p"
done

for p in \
    luci-app-frpc frpc luci-app-frps frps \
    luci-app-store luci-lib-taskd luci-lib-xterm taskd \
    luci-app-passwall kmod-wireguard wireguard-tools \
    luci-proto-wireguard luci-app-wireguard; do
    forbid_pkg "$p"
done

if grep -qE '^CONFIG_PACKAGE_(luci-i18n-frpc|luci-i18n-frps|luci-i18n-wireguard|luci-i18n-store|luci-i18n-passwall-).*=[ym]$' .config; then
    echo "::error::FRP/WireGuard/iStore/PassWall v1 的翻译包仍在配置中"
    exit 1
fi

# 用户明确在意 swap / zram：内核 swap 支持不能被裁掉
if ! grep -q '^CONFIG_KERNEL_SWAP=y$' .config; then
    echo "::error::CONFIG_KERNEL_SWAP 未开启"
    exit 1
fi
echo "  OK  CONFIG_KERNEL_SWAP"

echo "== 9. 校验 PassWall2 与 Xray / ChinaDNS-NG 版本匹配 =="
python3 - <<'PY'
import re
from pathlib import Path

xray_mk = Path('package/passwall2-deps/xray-core/Makefile').read_text(encoding='utf-8')
min_lua = Path('package/luci-app-passwall2/luasrc/passwall2/util_xray.lua').read_text(encoding='utf-8')
cdns_mk = Path('package/passwall2-deps/chinadns-ng/Makefile').read_text(encoding='utf-8')

pkg_version = re.search(r'^PKG_VERSION:=(.+)$', xray_mk, re.M).group(1).strip()
minimum = re.search(r'local xray_min_version\s*=\s*"([^"]+)"', min_lua).group(1)
cdns_version = re.search(r'^PKG_VERSION:=(.+)$', cdns_mk, re.M).group(1).strip()
print(f'  Xray 包版本: {pkg_version}')
print(f'  PassWall2 最低要求: {minimum}')
print(f'  ChinaDNS-NG 包版本: {cdns_version}')

def ver(value):
    return tuple(int(x) for x in value.split('.'))

if ver(pkg_version) < ver(minimum):
    raise SystemExit(f'Xray {pkg_version} 低于 PassWall2 要求的 {minimum}')
if ver(cdns_version) < (2024, 1, 1):
    raise SystemExit(f'ChinaDNS-NG {cdns_version} 过旧，不支持 PassWall2 的 -C 配置参数')
PY

echo "== DIY 完成 =="

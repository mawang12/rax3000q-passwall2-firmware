# RAX3000Q / RAX3000QY OpenWrt 固件（PassWall2 版）

为中国移动 **RAX3000Q / RAX3000QY**（IPQ5018）在 **ImmortalWrt 21.02 / QSDK 5.4**
上构建的固件，保留 Wi-Fi、NSS 硬件加速、Argon 主题，通过 GitHub Actions 云编译。

本仓库参考 [talaon2/Actions-OpenWrt-RAX3000Q](https://github.com/talaon2/Actions-OpenWrt-RAX3000Q)，
但按以下要求做了调整：

| 项目 | 本仓库 |
|---|---|
| 代理插件 | **PassWall2**，来自 [Openwrt-Passwall/openwrt-passwall2](https://github.com/Openwrt-Passwall/openwrt-passwall2) |
| 代理内核 | **Xray-core 26.12.22**（PassWall2 当前最低要求就是 26.12.22） |
| Geo 与 DNS | `geoview` + 当前版本的 `v2ray-geoip` / `v2ray-geosite` + **`chinadns-ng 2025.08.09`**（支持 `-C` 配置文件） |
| iStore | 不安装，也不编译其 `taskd` / `luci-lib-xterm` 依赖 |
| FRP | 不安装 `frpc` / `luci-app-frpc` |
| WireGuard | 不安装 `kmod-wireguard`、`wireguard-tools` 和 LuCI WireGuard 页面 |
| 内存压缩 | **保留 `kmod-zram` + `zram-swap`** |
| 其他 | 保留 DHCP、DDNS-Go、TTYD、设置向导、网络检测、Argon 中文界面 |

> PassWall2 使用 Xray 内核，Xray 自身包含 WireGuard 出站协议支持；这里去掉的是
> OpenWrt 的系统级 WireGuard 内核模块、工具和 LuCI 页面。
>
> 只选了 Xray 内核，没有编译 Sing-Box、HAProxy、SSR、Shadowsocks-Rust 等额外组件，
> 以适配 128MB NAND / 256MB RAM 的硬件。需要其他协议时可改
> `configs/qsdk-nss-passwall2.config` 中对应的 `INCLUDE_*` / `Basic_Core_*` 选项。

---

## 一、编译

1. 把本目录完整推送到一个 GitHub 仓库，例如 `Actions-OpenWrt-RAX3000Q-PassWall2`。
2. 仓库 **Settings → Actions → General → Workflow permissions** 选择 **Read and write**。
3. 打开 **Actions** 页，选择 **`RAX3000QY PassWall2 固件编译`**，点击 **Run workflow**。
4. 首次编译约 1～3 小时，产物在运行页底部的 **Artifacts** 和仓库的 **Releases** 中。

| 产物 | 用途 |
|---|---|
| `immortalwrt-ipq50xx-arm-cmcc_rax3000q-squashfs-nand-factory.ubi` | 首次刷机，经 U-Boot 网页刷入 |
| `immortalwrt-ipq50xx-arm-cmcc_rax3000q-squashfs-nand-sysupgrade.bin` | 已在 OpenWrt 上时升级，可保留配置 |

编译固定在以下提交，避免上游更新导致突然编不过：

- `openwrt-passwall2`: `4764c7deee432aa5d649de5d28c9d4a6c55b0007`
- `openwrt-passwall-packages`: `2aa6a1db882bc0d3d00d2a74d39c343b4dbcebbe`

需要升级 PassWall2 时，修改 `.github/workflows/build-qsdk-nss.yml` 里的
`PASSWALL2_REF` 和 `PASSWALL_PKGS_REF` 即可；脚本会自动检查 Xray 版本是否满足
PassWall2 的最低要求。

Xray-core 26.12.22 的 `go.mod` 要求 Go 1.27，所以工作流会把源码树里自带的
Go 1.19 替换成 `kenzok8/golang` 的 1.27 分支。不要把这一步改回 1.25，否则会在
编译 Xray 时直接报 Go 版本过低。

构建脚本还会自动做四处 21.02 兼容与稳定性处理：

- 去掉 PassWall2 Makefile 中 23.05+ 才有的 `iptables-nft` / `iptables-zz-legacy` /
  `iptables-mod-socket` 选择（21.02 的 `iptables-mod-tproxy` 已包含 socket match）。
- 把 PassWall2 的 `po/zh-cn`、`po/zh-tw` 目录改为旧 LuCI 识别的 `zh_Hans`、`zh_Hant`，
  并同步修正运行时的 iptables 依赖自检，避免误报缺少 `iptables-mod-socket`。
- 从 `openwrt-passwall-packages` 拉取新版 `chinadns-ng`（`2025.08.09`）替换基础 feed 的旧版 `2023.10.28`，避免 PassWall2 分流模式下因不支持 `-C` 参数导致反复崩溃；同时为 `util_xray.lua` 增加可选 `probeTimeout` / `probeSampling`（`burstObservatory`）支持，便于配置单节点链式锁 IP 故障转移。
- 首次启动脚本会检测现有配置，保留升级前的 LAN 地址、root 密码和 Wi-Fi 设置。

---

## 二、刷机与你现在的 192.168.88.1

当前路由器的管理地址是 `http://192.168.88.1`。注意事项：

- **从现有 OpenWrt 直接升级**：在 LuCI「系统 → 备份/升级」刷 `*-nand-sysupgrade.bin`，
  勾选保留配置。升级不会重置 LAN 地址，刷完后仍然是 `192.168.88.1`。
- **通过 U-Boot 首次刷写**：刷 `*-nand-factory.ubi`，首次启动默认地址是
  `http://192.168.10.1`（本仓库仍沿用上游默认值），用户名 / 密码 `root / root`。
  电脑可先设静态地址 `192.168.10.100/24`，访问 `192.168.10.1`。
- 无论哪种方式，刷前先在「系统 → 备份/升级」生成并下载配置备份；不要把旧固件的
  备份用于跨设备或不同硬件刷机。
- 首次启动脚本会先检测现有配置：只要检测到自定义 LAN 地址、已设置的 root 密码或
  已加密的 Wi-Fi，就不会再写入 `192.168.10.1` / `root` / 开放 Wi-Fi 这些出厂值。
  因此从你现在的 `192.168.88.1` 固件保留配置升级时，不会被这次构建重置。
- 如果当前固件不是同一套 ImmortalWrt 21.02 / QSDK 目标（例如无 Swap 的旧 Nwrt 23.05，或安装了占满闪存的 OpenClash），**切勿在旧固件网页勾选保留配置升级**（易导致 `/tmp` 爆内存 OOM 假死），优先进 U-Boot 刷 `*-nand-factory.ubi`，或参考 [TROUBLESHOOTING.md](TROUBLESHOOTING.md) 通过 SSH 清缓存后执行 `sysupgrade -n`。

U-Boot 刷机步骤（沿用上游说明，要求机器已刷 NWrt U-Boot）：

1. 电脑设为静态 `192.168.1.8 / 255.255.255.0`，网线接 LAN 口。
2. 断电，按住 **Reset** 上电，约 10 秒后松开。
3. 浏览器打开 `http://192.168.1.1`，上传 `*-nand-factory.ubi`。
4. 等待写入完成并重启；首次启动约 2～3 分钟，默认访问 `http://192.168.10.1`。

> 首次启动默认 Wi-Fi SSID 为 `RAX3000`，无密码；首次登录请立即修改 root 密码，
> 并给 Wi-Fi 加密。不同版本的默认 LAN 地址可能不同，以上以镜像内实际配置为准。

---

## 三、首次启动后检查 Zram

本仓库的构建配置已启用：

```text
CONFIG_PACKAGE_kmod-zram=y
CONFIG_PACKAGE_zram-swap=y
```

生成并刷入本仓库的固件后，登录路由器检查：

```sh
free -m
cat /proc/swaps
ls -l /dev/zram*
```

正常情况下 `/proc/swaps` 会出现 `/dev/zram0`。如果系统刚启动尚未启用，执行：

```sh
/etc/init.d/zram-swap enable
/etc/init.d/zram-swap start
cat /proc/swaps
```

内核的 `CONFIG_KERNEL_SWAP=y` 以及 BusyBox 自带的 `mkswap` / `swapon` / `swapoff`
也保持开启，所以需要时还能把 USB 存储或外部磁盘上的 swap 文件挂上来；日常更推荐
用 Zram，避免频繁擦写板载 NAND。

RAM 只有 256MB，使用 PassWall2 / Xray 时保留 Zram 可以降低 OOM 风险；它不会像
磁盘 swap 那样占用 NAND 擦写寿命。

---

## 四、配置 PassWall2

刷完启动后：

1. 打开 LuCI，进入 **服务 → PassWall2**。
2. 在 **节点列表** 添加节点或导入订阅。
3. 在 **基本设置** 选择默认节点，按需开启透明代理并保存应用。
4. 中文界面需要 `luci-i18n-passwall2-zh-cn`，本构建已经选中；若页面仍是英文，
   到「系统 → 软件包」确认该包已安装，或重新登录 LuCI。

PassWall2 与旧 PassWall v1 不是同一个项目，配置目录也不同；本构建没有安装 v1，
不会出现两个插件争用配置的问题。

首次启动脚本已经执行过 `/etc/init.d/passwall2 enable`。如果升级或重置后服务没有
随系统启动，可手动确认：

```sh
/etc/init.d/passwall2 enable
/etc/init.d/passwall2 start
```

常用排障命令：

```sh
logread -f | grep -i passwall2
/etc/init.d/passwall2 restart
ps | grep -E 'xray|passwall'
```

---

## 五、上游参考与文件说明

- 设备与 QSDK 源码：[kkstone/immortalwrt-ipq50xx](https://github.com/kkstone/immortalwrt-ipq50xx)
- 原始 Actions 仓库：[talaon2/Actions-OpenWrt-RAX3000Q](https://github.com/talaon2/Actions-OpenWrt-RAX3000Q)
- PassWall2 包：[Openwrt-Passwall/openwrt-passwall2](https://github.com/Openwrt-Passwall/openwrt-passwall2)
- PassWall2 依赖包：[Openwrt-Passwall/openwrt-passwall-packages](https://github.com/Openwrt-Passwall/openwrt-passwall-packages)

关键文件：

```text
.github/workflows/build-qsdk-nss.yml   GitHub Actions 编译流程
configs/qsdk-nss-passwall2.config     固件配置（已排除 iStore/FRP/WireGuard）
scripts/diy-qsdk.sh                   拉取 PassWall2、依赖（含新版 chinadns-ng）、设备补丁与校验
files/                                默认网络、Argon、设置向导等首次启动脚本
TROUBLESHOOTING.md                    实机刷机防 OOM、chinadns-ng 修复、锁 IP 链式故障转移与安全定时重启总结
```

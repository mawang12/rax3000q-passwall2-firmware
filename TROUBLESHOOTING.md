# RAX3000Q / RAX3000QY 实机刷机与 PassWall2 排障总结

本文记录在 **CMCC RAX3000QY（IPQ5018 / 256MB RAM / 128MB NAND）** 上从旧版无 Swap 固件跨分支升级至本固件，以及后续 PassWall2 实机调优过程中遇到的关键问题、根因与解决方案。

---

## 1. 从旧固件（无 Swap / 含 OpenClash）网页升级触发 OOM 假死

### 现象
- 在旧固件（如 Nwrt OpenWrt 23.05，内核未开启 `CONFIG_SWAP`，可用内存仅 ~33 MB）的 LuCI 网页上传 36 MB 的 `sysupgrade.bin` 并勾选「保留配置」后，路由器未完成刷写，随后网页彻底超时无响应（`GET /cgi-bin/luci/` 和 `/ubus` 全部卡死），直到重启才恢复回旧固件。

### 根因
- 上传的 36 MB 固件镜像直接写入内存盘 `/tmp`（tmpfs）。
- 旧固件的 `/lib/upgrade/keep.d/luci-app-openclash` 会把整个 `/etc/openclash/`（含 40+ MB 内核与 GeoSite）同步打包备份到 `/tmp/sysupgrade.tgz`（约 18 MB）。
- 两者合计在 `/tmp` 占掉 **53+ MB**，直接吃光 171 MB 无 Swap 内存，内核 OOM Killer 循环强杀 `rpcd`、`uhttpd`、`dnsmasq`、`netifd`，导致升级中止且网页假死。

### 解决方案
- **首选**：进 U-Boot 网页直接刷 `*-nand-factory.ubi`（U-Boot 阶段无 QSDK Wi-Fi/NSS 内存占用，256 MB 内存完全空闲，最稳妥）。
- **SSH 升级替代方案**（有线直连 LAN 口，不保留配置跨分支刷机）：
  1. 刷前通过 SSH 备份 `/etc/config/` 到电脑，切勿勾选或使用保留配置。
  2. 刷前临时停止非必要服务（`uhttpd`、`ttyd`、`dnsmasq`、`rpcd`、`hostapd`、`wpa_supplicant` 等，保留 `dropbear` 和有线 LAN），释放页缓存并临时降低水位线：
     ```sh
     sync
     echo 3 > /proc/sys/vm/drop_caches
     sysctl -w vm.min_free_kbytes=4096
     ```
  3. 确认可用内存 `>= 65 MB` 后流式上传镜像到 `/tmp/sysupgrade.bin`，核对 `sha256sum` 并执行 `sysupgrade -T /tmp/sysupgrade.bin` 预检。
  4. 预检通过后执行 `sysupgrade -n /tmp/sysupgrade.bin`（`-n` 不保留旧配置）。
- 刷入本固件后，内核 `CONFIG_KERNEL_SWAP=y` 与 `zram-swap` 正常生效（实测可见约 184 MB 物理内存 + 90 MB `/dev/zram0`），OOM 缓冲大幅改善。

---

## 2. PassWall2 `26.12.1` 分流模式 `chinadns-ng` 每分钟崩溃重启

### 现象
- PassWall2 选用单节点全局代理正常，但切换至分流节点（`rulenode`）后，`/tmp/log/passwall2.log` 每分钟持续出现：
  ```text
  /tmp/etc/passwall2/bin/chinadns-ng -C /tmp/etc/passwall2/acl/dns_acl_default_direct.conf -v >/dev/null crashed, restarting.
  ```

### 根因
- PassWall2 `26.12.1` 的 `app.sh` 启动 `chinadns-ng` 时使用 `-C <配置文件>` 参数。
- 早期构建脚本 `scripts/diy-qsdk.sh` 仅从 `openwrt-passwall-packages` 引入了 `xray-core`、`v2ray-geodata`、`geoview`，遗漏了 `chinadns-ng`，导致编译时落回基础 feed 中的旧版 **`chinadns-ng 2023.10.28`**，该版本不支持 `-C` 参数（运行报错 `unknown option: '-C'`）。

### 修复
- **源码/构建修复（已合入本仓库）**：
  - `scripts/diy-qsdk.sh` 已补充从 `openwrt-passwall-packages` 拉取新版 `chinadns-ng`（`2025.08.09`）、移除基础 feed 中的同名旧包，并在构建校验步骤强制检查 `chinadns-ng >= 2024.1.1`。
  - `configs/qsdk-nss-passwall2.config` 与 `.github/workflows/build-qsdk-nss.yml` 已同步显式启用并校验 `chinadns-ng`。
- **已刷旧版镜像的在线热修复方法**：
  - 从 [zfl9/chinadns-ng Releases](https://github.com/zfl9/chinadns-ng/releases) 下载 `chinadns-ng+wolfssl@arm-linux-musleabihf@generic+v7a@fast+lto`，备份原文件后替换 `/usr/bin/chinadns-ng` 并 `chmod 755`，重启 PassWall2 即可（验证 `/usr/bin/chinadns-ng -V` 为 `2025.08.09`）。

---

## 3. PassWall2 锁单 IP + 延迟阈值链式故障转移实践

### 为什么不推荐默认多节点 `leastPing`、`leastLoad` 或 `socks_auto_switch`
1. **多节点 `leastPing`（每 1 分钟）**：会在多个同延迟节点之间频繁切换出口 IP，对需要稳定出口 IP 的服务不友好。
2. **`leastLoad`**：PassWall2 在 `util_xray.lua` 中强制 `expected = math.max(2, ...)`，会把流量拆分到至少 2 个节点并发轮换出口 IP。
3. **`socks_auto_switch.sh`**：需要额外起第二个（检测时第三个）`xray` 进程，在 256MB 内存（可用约 184MB）路由器上内存占用偏高；且切换时会重启 Socks 进程断流，其 `curl` 超时也只支持整秒级。

### 推荐方案：Xray 单进程单节点链式 Fallback + `burstObservatory`
本仓库 `scripts/diy-qsdk.sh` 已为 `util_xray.lua` 增加向后兼容的可选参数支持（未配置 `probeTimeout` 时与上游行为完全一致）：
- 在 `_balancing` 节点配置 `probeTimeout`（如 `'800ms'`）与 `probeSampling`（如 `'1'`）后，自动改用 Xray 原生 `burstObservatory`，配合 `leastPing` 单成员 balancer 实现：
  - **单进程零额外内存开销**；
  - **锁死单一主节点不换 IP**（每个主选节点单独建一个仅包含 1 个成员的 `_balancing` 节点，按优先级链式 `fallback_node` 指向下一个主选节点，末尾再指向多节点备用池，备用池末尾配一个非池内保底节点防止落入 `blackhole`）；
  - **自定义探测间隔与延迟阈值**：`probeInterval='5m'`、`probeTimeout='800ms'`、`probeSampling='1'`，探测地址使用明文 `http://www.gstatic.com/generate_204`（避免冷 HTTPS 双层 TLS 握手抖动误杀）。

示例 UCI 结构（节点 ID 按实际替换）：

```sh
# 链式主节点 1 -> 主节点 2 -> ... -> 备用池 blc_other
uci set passwall2.blc_jp_1=nodes
uci set passwall2.blc_jp_1.remarks='主链-1'
uci set passwall2.blc_jp_1.type='Xray'
uci set passwall2.blc_jp_1.protocol='_balancing'
uci set passwall2.blc_jp_1.balancingStrategy='leastPing'
uci set passwall2.blc_jp_1.probeInterval='5m'
uci set passwall2.blc_jp_1.probeTimeout='800ms'
uci set passwall2.blc_jp_1.probeSampling='1'
uci set passwall2.blc_jp_1.useCustomProbeUrl='1'
uci set passwall2.blc_jp_1.probeUrl='http://www.gstatic.com/generate_204'
uci add_list passwall2.blc_jp_1.balancing_node='<NODE_ID_1>'
uci set passwall2.blc_jp_1.fallback_node='blc_jp_2'

# 分流节点默认指向链首，国内规则走直连
uci set passwall2.rulenode.default_node='blc_jp_1'
uci set passwall2.rulenode.CN='_direct'
uci set passwall2.rulenode.DirectFront='_direct'
uci set passwall2.rulenode.DirectGame='_direct'
uci set passwall2.rulenode.ProxyFront='_default'
uci set passwall2.rulenode.ProxyGame='_default'
uci commit passwall2
/etc/init.d/passwall2 restart
```

> **实机注意事项**：
> - `burstObservatory` 在重启后的首个 `interval`（5 分钟）内会错峰依次完成所有节点的初次预热，约 2～3 分钟预热完成后进入稳定锁死状态。
> - 若发现已锁定单一节点但外网 IP 仍变化，先检查该节点服务端自身是否为多出口 IP 池，把固定单 IP 节点排在链首即可。
> - 本固件仅编译了 `xray-core`（未装 `sing-box`），订阅中的 `anytls` 节点会被 PassWall2 自动跳过；VLESS Reality、Hysteria2 等可正常使用。

---

## 4. 无 RTC 路由器的安全定时重启写法

RAX3000QY 没有硬件实时时钟（RTC）。若直接在计划任务写 `0 5 * * * /sbin/reboot`，断网无法同步 NTP 时重启可能停留在 `05:00` 触发无限重启死循环。

推荐在 LuCI「系统 → 计划任务」或 `crontab` 中采用 OpenWrt 官方安全写法（末尾保留换行）：

```cron
0 5 * * * sleep 70 && touch /etc/banner && sync && /sbin/reboot
```

重启前等待 70 秒并更新 `/etc/banner` 时间戳，确保 `sysfixtime` 下次开机时间至少从 `05:01` 起算。

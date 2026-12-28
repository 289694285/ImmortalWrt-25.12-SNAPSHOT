# ImmortalWrt 25.12-SNAPSHOT（独立仓库）

> 本仓库为独立维护的构建仓库，已与任何上游 fork 完全切断，不跟随上游同步。
> 默认使用 `25.12-SNAPSHOT`（ImageBuilder: `immortalwrt/imagebuilder:x86-64-25.12-SNAPSHOT`），构建后自动校验 uhttpd 等关键组件是否包含安全修复。

## 工作流来源

本仓库的工作流由开源项目 **wukongdaily/AutoBuildImmortalWrt** 的 x86-64 ImageBuilder 构建流程改造而来，并在其基础上做了大幅裁剪与定制：

> 感谢 **wukongdaily** 开源分享 `AutoBuildImmortalWrt` 构建工作流，为本仓库的定制与演进提供了基础。

| 组成部分 | 来源 |
| --- | --- |
| 工作流骨架 / 构建脚本 | wukongdaily/AutoBuildImmortalWrt（x86-64 ImageBuilder 流程） |
| 固件打包工具 | ImmortalWrt 官方 ImageBuilder 镜像 `immortalwrt/imagebuilder`（Docker Hub） |
| Lucky Wanji 安装包 | 官方发布源 `https://release.66666.host/v3.8.1/apk/`（备用 `https://lucky666.cn/release`），下载后做 SHA256 校验 |
| Store 商店 | `luci-app-store`（构建时追加到 `shell/apk-custom-packages.sh`） |
| 许可证 | 沿用仓库根目录 `LICENSE` |

本仓库相对原流程的定制内容：

- 只保留 x86-64 的 25.12 工作流（`build-x86-64-25.12.x.yml`），其余设备目录、工作流与旧文档全部删除；
- 集成 **Bandix 流量监控 0.12.12**：构建前下载 `bandix-0.12.12-r1_x86_64.apk`、`luci-app-bandix-0.12.12-r5_all.apk`、`luci-i18n-bandix-zh-cn-26.300.03255.108369b-r5_all.apk` 并校验 SHA256，自动替换 extra-packages 中的旧版 0.11；
- 集成 **Lucky Wanji 3.8.1-r1**：构建前下载 `lucky-3.8.1-r1.apk`、`luci-app-lucky-3.0.0-r31.apk`、`luci-i18n-lucky-zh-cn-0.261104.04254.apk` 并校验 SHA256；`x86-64/build25.sh` 中删除旧版 Lucky 并替换为上述新包；构建后用 manifest 断言 `lucky - 3.8.1-r1`；
- 支持 `1G / 2G / 3G / 4G / 10G / 20G / 30G` 根分区：`Image/pad-to` 改用 `truncate` 生成稀疏文件，`gen_image_generic.sh` 启用 `conv=notrunc,sparse`；
- 可选集成 store 商店（`enable_store`）；
- 安全校验：manifest 中 `uhttpd` 不能为存在漏洞的旧版本。

## 目录结构

```
.github/workflows/
  build-x86-64-25.12.x.yml   # 25.12 系列构建（1G~30G，支持 store / Docker / PPPoE）
x86-64/
  build25.sh                 # 25.12 构建脚本（含 Lucky Wanji 替换与大分区补丁）
  imm25.config               # ImageBuilder 配置
shell/                       # 软件包列表与第三方仓库准备脚本
files/etc/uci-defaults/      # 首次启动初始化脚本（99-custom.sh）
PACKAGES.md                  # 软件包说明
```

## 升级提示（本次升级到以下版本）

| 软件 | 由 | 升级到 | 具体包版本 |
| --- | --- | --- | --- |
| Bandix 流量监控 | 0.11 | **0.12.12** | `bandix 0.12.12-r1`、`luci-app-bandix 0.12.12-r5`、`luci-i18n-bandix-zh-cn 26.300.03255.108369b-r5` |
| HomeLab OS | — | **1.0-r7** | `luci-app-homelab 1.0-r7` |
| 必应壁纸 | — | **2.0-r5** | `luci-app-bing-wallpaper 2.0-r5` |
| OBR 一键备份还原 | — | **1.0-r12** | `luci-app-obr 1.0-r12` |
| Lucky Wanji | — | **3.8.1-r1** | `lucky 3.8.1-r1`、`luci-app-lucky 3.0.0-r31`、`luci-i18n-lucky-zh-cn 0.261104.04254` |
| MosDNS | v5.3.4-r5 | **v5.3.4-r15** | `mosdns 5.3.4-r15`、`luci-app-mosdns 1.7.15-r1`、`luci-i18n-mosdns-zh-cn 26.255.53985~73981c0` 等 |
| mihomo 内核（仅 ssr-plus 启用时） | v1.19.24 | **v1.19.36** | `mihomo-linux-amd64-compatible-v1.19.36.gz` |
| Open-Box 透明代理 | — | **0.1.526** | `open-box 0.1.526-r0`（内置 sing-box / mihomo 双内核与 GeoSite / GeoIP） |
| iStore 商店 | 0.2.0-r3 | **0.2.1-r1** | `luci-app-store 0.2.1-r1`、`luci-lib-taskd 1.0.26`、`luci-lib-xterm 4.18.0`、`taskd 1.0.3-r2` |
| Samba4 网络共享 | — | **4.22.7-r3** | `samba4-server 4.22.7-r3`、`samba4-utils 4.22.7-r3`、`luci-app-samba4 26.298.29275~c84adb9`、`luci-i18n-samba4-zh-cn 26.353.78055~f868ae9` |

- **流量监控升级到 0.12.12 版本**（原 0.11）：前后端必须同版本，构建脚本会自动下载校验并清理 `extra-packages` 中的旧版 0.11；使用前请在网络设置中关闭**硬件流量卸载**与 **Turbo ACC**，升级后在 LuCI「网络 → Bandix → 设置」确认已勾选启用并选对 LAN 接口；
- **内置自建应用**：`luci-app-homelab 1.0-r7`、`luci-app-bing-wallpaper 2.0-r5`、`luci-app-obr 1.0-r12` 已随固件集成，均由 `shell/apk-prepare-packages.sh` 下载并校验 SHA256，升级固件时会自动替换旧版 APK；HomeLab 的管理密码与站点配置保存在 `/overlay/apps/hl-home/`，升级保留配置时不会丢失；
- **Lucky Wanji 3.8.1-r1**：构建时自动替换第三方仓库中的旧版 Lucky；
- **Open-Box 0.1.526**：构建时自动下载并校验官方 OpenWrt 25 x64 apk，刷机后 LuCI「服务 → Open-Box」可直接打开面板（默认端口 3036，首次打开设置面板密码）；需至少 256MB 内存与 256MB 可用存储，与 OpenClash / PassWall 等代理同时启用时请勿重复配置相同防火墙规则；
- **iStore 商店升级到 0.2.1-r1**（原 0.2.0-r3）：构建时自动下载并校验官方 `repo-apk` 源的 OpenWrt 25.12 apk 套件（`luci-app-store 0.2.1-r1`、`luci-lib-taskd 1.0.26`、`luci-lib-xterm 4.18.0`、`taskd 1.0.3-r2`），替换第三方仓库里的 0.2.0-r3；仅工作流勾选 `enable_store=true` 时随固件安装；
- **Samba4 网络共享**：由 ImmortalWrt 25.12 官方软件源直接集成 `samba4-server`、`samba4-utils`、`luci-app-samba4` 与中文语言包，无需额外下载；刷机后在 LuCI「服务 → 网络共享」添加共享目录即可通过 `\\路由器IP` 访问（USB 磁盘请先在「系统 → 挂载点」挂载）；请勿与 KSMBD 同时启用；
- **刷写新固件前**：建议先在 LuCI「系统 → 备份/升级」导出配置（`luci-app-obr` 也可一键备份）；若从旧版固件平滑升级遇到插件异常，可在升级时选择「不保留配置」重新初始化，再按需恢复配置；
- **查看升级结果**：固件构建日志中会出现 `升级提示` 与版本替换记录，构建完成后可在路由器执行 `apk info -e bandix luci-app-bandix luci-app-homelab` 核对已安装版本。

## 使用方法

### 1. Fork 本仓库

登录 GitHub，点击本仓库右上角 **Fork**，将仓库复制到自己的账号下（也可以直接在原仓库运行，但产物会写到原仓库的 Release）。

### 2. 手动触发工作流

1. 进入自己仓库的 **Actions** 页面；
2. 左侧选择 **Build 25.12.x x86-64**；
3. 点击右侧 **Run workflow** 下拉按钮，填写参数后点击绿色的 **Run workflow** 开始构建。

### 3. 参数说明

**Build 25.12.x x86-64**

| 参数 | 说明 | 可选值 / 默认 |
| --- | --- | --- |
| `luci_version` | LuCI / 源码版本 | `25.12-SNAPSHOT`（默认）、`25.12.2`、`25.12.1`、`25.12.0` |
| `custom_router_ip` | 路由器管理地址（仅多网口有效） | 默认 `192.168.100.1` |
| `profile` | 软件包空间大小 | `1G`（默认）、`2G`、`3G`、`4G`、`10G`、`20G`、`30G` |
| `enable_store` | 是否集成 store 商店（追加 `luci-app-store`） | `false`（默认）/ `true` |
| `include_docker` | 是否编译 Docker 插件 | `yes`（默认）/ `no` |
| `enable_pppoe` | 是否写入 PPPoE 拨号信息 | `no`（默认）/ `yes` |
| `pppoe_account` | 宽带账号（启用 PPPoE 时必填） | — |
| `pppoe_password` | 宽带密码（启用 PPPoE 时必填） | — |

### 4. 等待构建完成

- 25.12 全流程约 10~30 分钟（取决于分区大小与是否含 Docker/store）；
- 若 `Verify security fixes` 步骤失败，会依次检查：Lucky 必须为 `3.8.1-r1`、uhttpd 不能是存在漏洞的旧版。

### 5. 下载固件

构建成功后，产物会自动发布到 **Release → `Autobuild-x86-64`** 标签下：

- 文件：`immortalwrt-25.12-snapshot-x86-64-generic-squashfs-combined-efi.img.gz`
- Release 说明中会列出后台地址、用户名（`root`）、密码（无）。

### 6. 刷写与首次使用

1. 解压 `*.img.gz` 得到 `.img`；
2. 用写盘工具（如 balenaEtcher、Rufus、`dd`）写入 U 盘或硬盘，也可在 PVE/ESXi 中直通磁盘后导入；
3. 启动后：
   - **单网口设备**：默认 DHCP 自动获取 IP，请在上级路由器中查看分配到的地址再访问后台；
   - **多网口设备**：`eth0` 为 WAN（DHCP 或按参数 PPPoE 拨号），其余网口为 LAN，管理地址为 `custom_router_ip`（默认 `192.168.100.1`）；
4. 浏览器访问管理地址，用户名 `root`，密码为空；
5. 若参数选择了 `enable_pppoe=yes`，首次启动会自动完成拨号配置。

### 7. 升级 Lucky Wanji / 调整软件包

- Lucky Wanji 已内置在固件中（3.8.1-r1），无需手动安装；
- 如需增减软件包，编辑 `shell/apk-custom-packages.sh` 后重新运行工作流；
- 首次启动逻辑在 `files/etc/uci-defaults/99-custom.sh`，可按需修改。

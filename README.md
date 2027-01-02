# ImmortalWrt 25.12-SNAPSHOT（独立仓库）

> 本仓库为独立维护的构建仓库，已与任何上游 fork 完全切断，不跟随上游同步。
> 默认使用 ImmortalWrt `25.12-SNAPSHOT`（ImageBuilder: `immortalwrt/imagebuilder:x86-64-25.12-SNAPSHOT`）；另提供基于官方 OpenWrt `25.12.7`（ImageBuilder: `openwrt/imagebuilder:x86-64-25.12.7`）的构建工作流，两套流程都会在构建后自动校验 uhttpd 等关键组件是否包含安全修复。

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
- 内置 **luci-app-device-gateway** 源码（`package/luci-app-device-gateway`，来自 huladabang/luci-app-device-gateway）：工作流构建前用 `package/luci-app-device-gateway/build-apk.sh` 调用 apk-tools v3（`apk mkpkg`）打包为 `luci-app-device-gateway-1.0.0-r1.apk`，挂载进容器后由 `x86-64/build25.sh` 放入 `packages/`，并在 `shell/apk-custom-packages.sh` 中加入 `CUSTOM_PACKAGES`（声明依赖 `luci-base`、`flock`）；构建后校验 manifest 包含该插件；
- 支持 `1G / 2G / 3G / 4G / 10G / 20G / 30G` 根分区：`Image/pad-to` 改用 `truncate` 生成稀疏文件，`gen_image_generic.sh` 启用 `conv=notrunc,sparse`；
- **Web 栈与 HTTP→HTTPS 重定向**：镜像含 nginx + `conf.d/*.locations`（启用 quickfile/quickstart 等插件）时，停用 uhttpd（改名 `uhttpd.disabled`，避免其触发器重新拉起后抢占 80 端口导致 nginx 崩溃），由 nginx + uwsgi + quickstart 提供 LuCI，nginx 启用 443（自签证书自动生成）、80 端口统一 302 跳转 HTTPS；未安装 nginx 的最小构建则保留 uhttpd，开启 443（px5g 自签证书）与 `redirect_https`（80 以 307 跳转 HTTPS）；
- **ttyd 网页终端 HTTPS**：LuCI 强制 HTTPS 后，若 ttyd 仍为 HTTP，LuCI 内嵌终端 iframe 会被浏览器按“混合内容”拦截；`99-custom.sh` 会用 px5g 生成 PEM 自签证书 `/etc/ttyd.crt`、`/etc/ttyd.key` 并设置 `ttyd.@ttyd[0].ssl=1`，LuCI 终端页自动改走 `https://<IP>:7681`。首次访问 7681 端口时浏览器可能再次提示自签证书，选择“继续前往”即可；
- 可选集成 store 商店（`enable_store`）；
- 安全校验：manifest 中 `uhttpd` 不能为存在漏洞的旧版本。

## 目录结构

```
.github/workflows/
  build-x86-64-25.12.x.yml         # ImmortalWrt 25.12 系列固件构建（1G~30G，支持 store / Docker / PPPoE）
  build-iso-25.12.x.yml            # ImmortalWrt 25.12 系列安装器 ISO 构建（基于 img-installer，产物发布到 Release）
  build-x86-64-openwrt-25.12.7.yml # 官方 OpenWrt 25.12.7 固件构建（同一套脚本与插件，独立 Release）
x86-64/
  build25.sh                       # ImmortalWrt 25.12 构建脚本（含 Lucky Wanji 替换与大分区补丁）
  build-openwrt25.sh               # 官方 OpenWrt 25.12.7 构建脚本（/builder 路径适配、uhttpd 证书改用 px5g-mbedtls）
  imm25.config                     # ImageBuilder 配置
shell/                             # 软件包列表与第三方仓库准备脚本
files/etc/uci-defaults/            # 首次启动初始化脚本（99-custom.sh）
PACKAGES.md                        # 软件包说明
```

## 升级提示（本次升级到以下版本）

| 软件 | 由 | 升级到 | 具体包版本 |
| --- | --- | --- | --- |
| Bandix 流量监控 | 0.11 | **0.12.12** | `bandix 0.12.12-r1`、`luci-app-bandix 0.12.12-r5`、`luci-i18n-bandix-zh-cn 26.300.03255.108369b-r5` |
| HomeLab OS | 1.0-r10 | **1.0-r53** | `luci-app-homelab 1.0-r53` |
| 必应壁纸 | — | **2.0-r5** | `luci-app-bing-wallpaper 2.0-r5` |
| OBR 一键备份还原 | — | **1.0-r14** | `luci-app-obr 1.0-r14` |
| 看门狗 watchdog | 1.0.6 | **1.0.8** | `luci-app-watchdog 1.0.8-r20260312`、`watchdog 1-r6`、`luci-i18n-watchdog-zh-cn 26.071.44963~b254296`（默认未启用，需在 `shell/apk-custom-packages.sh` 取消注释） |
| Lucky Wanji | — | **3.8.1-r1** | `lucky 3.8.1-r1`、`luci-app-lucky 3.0.0-r31`、`luci-i18n-lucky-zh-cn 0.261104.04254` |
| MosDNS | v5.3.4-r5 | **v5.3.4-r15** | `mosdns 5.3.4-r15`、`luci-app-mosdns 1.7.15-r1`、`luci-i18n-mosdns-zh-cn 26.255.53985~73981c0` 等 |
| mihomo 内核（仅 ssr-plus 启用时） | v1.19.24 | **v1.19.36** | `mihomo-linux-amd64-compatible-v1.19.36.gz` |
| Open-Box 透明代理 | 0.1.526 | **0.1.536** | `open-box 0.1.536-r0`（内置 sing-box / mihomo 双内核与 GeoSite / GeoIP） |
| iStore 商店 | 0.2.0-r3 | **0.2.1-r1** | `luci-app-store 0.2.1-r1`、`luci-lib-taskd 1.0.26`、`luci-lib-xterm 4.18.0`、`taskd 1.0.3-r2` |
| Samba4 网络共享 | — | **4.22.7-r3** | `samba4-server 4.22.7-r3`、`samba4-utils 4.22.7-r3`、`luci-app-samba4 26.298.29275~c84adb9`、`luci-i18n-samba4-zh-cn 26.353.78055~f868ae9` |

- **流量监控升级到 0.12.12 版本**（原 0.11）：前后端必须同版本，构建脚本会自动下载校验并清理 `extra-packages` 中的旧版 0.11；使用前请在网络设置中关闭**硬件流量卸载**与 **Turbo ACC**，升级后在 LuCI「网络 → Bandix → 设置」确认已勾选启用并选对 LAN 接口；
- **内置自建应用**：`luci-app-homelab 1.0-r53`、`luci-app-bing-wallpaper 2.0-r5`、`luci-app-obr 1.0-r14` 已随固件集成，均由 `shell/apk-prepare-packages.sh` 下载并校验 SHA256，升级固件时会自动替换旧版 APK；HomeLab 的管理密码与站点配置保存在 `/overlay/apps/hl-home/`，升级保留配置时不会丢失；
- **OBR 一键备份/恢复 1.0-r14**：备份 overlay 时启用 GNU tar `--sparse` 跳过稀疏文件（如 `/overlay/docker.img`）空洞，修复一键备份长时间卡在 95% 的问题（实机备份耗时约 93s 降到约 5s）；进度条改为按真实阶段显示，恢复空间检查按实际展开大小计算；
- **HomeLab OS 1.0-r53**（原 1.0-r10）：同步上游 2027-01-01 版本，累积 43 个版本更新，含越南语/日语界面、USB 存储自动识别与目录空间分析、NVMe/固态/机械盘分类 S.M.A.R.T. 健康页（USB 插盘显示、拔盘隐藏）、代理规则集与分组测延迟修复、「已管控/固定IP」终端筛选等；
- **Lucky Wanji 3.8.1-r1**：构建时自动替换第三方仓库中的旧版 Lucky；
- **Open-Box 0.1.536**（原 0.1.526）：构建时自动下载并校验官方 OpenWrt 25 x64 apk，刷机后 LuCI「服务 → Open-Box」可直接打开面板（默认端口 3036，首次打开设置面板密码）；新版为 API Key 新增「并发数」可调参数并放宽 API Key 活跃流 / 重型探测 / 接口速率配额；需至少 256MB 内存与 256MB 可用存储，与 OpenClash / PassWall 等代理同时启用时请勿重复配置相同防火墙规则；
- **看门狗 watchdog 1.0.8**（原 1.0.6）：构建时下载上游 `SNAPSHOT-x86_64.tar.gz` 并校验 SHA256，解压出 `watchdog 1-r6`、`luci-app-watchdog 1.0.8-r20260312` 与中文语言包；默认在 `shell/apk-custom-packages.sh` 中保持注释（不随固件安装），需要时取消注释即可；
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
| `luci_version` | LuCI / 源码版本（25.12.0/1/2 含 uhttpd 漏洞已移除） | `25.12-SNAPSHOT`（默认） |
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

### 7. 官方 OpenWrt 25.12.7 工作流（可选）

仓库内另有 **Build OpenWrt 25.12.7 x86-64** 工作流（`.github/workflows/build-x86-64-openwrt-25.12.7.yml`），使用官方镜像 `openwrt/imagebuilder:x86-64-25.12.7`，复用同一套 `files/`（含 `99-custom.sh` 首次启动初始化）、`shell/apk-custom-packages.sh` 插件列表与 QEMU 冒烟测试脚本。

- 参数：`custom_router_ip`、**`openwrt_version`（字符串，默认 `25.12.7`，官方发布新版本时直接填新版本号即可，例如 `25.12.8`）**、`profile`（1G~30G）、`enable_store`、`include_docker`、`enable_pppoe` 等；无 `luci_version`（官方镜像版本由 `openwrt_version` 决定，LuCI 随该版本镜像自带）；
- 构建镜像固定为 `openwrt/imagebuilder:x86-64-<openwrt_version>`；产物发布到 Release 标签 **`Autobuild-openwrt-<openwrt_version>-x86-64`**（如 `Autobuild-openwrt-25.12.7-x86-64`），文件名形如 `openwrt-25.12.7-x86-64-generic-squashfs-combined-efi-runN-20G.img.gz`，不会覆盖 ImmortalWrt 的 `Autobuild-x86-64`；
- 与 ImmortalWrt 版本的差异：官方源没有 `luci-i18n-diskman-zh-cn`，构建脚本不安装它；由于官方 ImageBuilder 传入 `PACKAGES` 会覆盖默认包，`x86-64/build-openwrt25.sh` 显式安装 `luci luci-light luci-ssl uhttpd uhttpd-mod-ubus libustream-mbedtls px5g-mbedtls`；第三方仓库（`wukongdaily/apk` 的 run/x86，含 argon 主题等）始终会被准备，不依赖是否启用第三方插件；HTTPS 自签证书使用官方默认的 `px5g-mbedtls`（`99-custom.sh` 已兼容其逐条写入 SAN 的参数格式）；
- 同样会校验 manifest 中 `uhttpd` ≥ `2026.11.05~93b05e0b`，并自动执行 QEMU 启动 + 冒烟探测（报告在 Actions 的 `smoke-test-openwrt-<版本>-runN` artifact 中）。

### 8. 升级 Lucky Wanji / 调整软件包

- Lucky Wanji 已内置在固件中（3.8.1-r1），无需手动安装；
- 如需增减软件包，编辑 `shell/apk-custom-packages.sh` 后重新运行工作流；
- 首次启动逻辑在 `files/etc/uci-defaults/99-custom.sh`，可按需修改。

## ISO 安装器工作流（Build 25.12.x ISO x86-64）

工作流文件：`.github/workflows/build-iso-25.12.x.yml`

用途：把固件打包成可引导的安装器 ISO（Debian live + wukongdaily/img-installer 安装菜单），适用于虚拟机（PVE / ESXi / VMware / VirtualBox / Hyper-V）与物理机。安装时可在菜单中选择目标硬盘，安装后根分区自动占满整块硬盘（不会浪费空间）。

### 一、触发工作流

1. 打开仓库页面 → **Actions** → 左侧选择 **Build 25.12.x ISO x86-64**。
2. 点击右侧 **Run workflow**，分支保持 `main`，按下表填写参数后运行：

| 参数 | 说明 | 默认值 / 可选值 |
| --- | --- | --- |
| `luci_version` | 使用的 ImageBuilder 版本 | `25.12-SNAPSHOT`（默认）/ `25.12.2` / `25.12.1` / `25.12.0` |
| `custom_router_ip` | 路由器管理地址（仅多网口设备生效；单网口自动 DHCP） | 默认 `192.168.100.1`，格式 `192.168.x.1` 或 `10.x.x.1` |
| `profile` | 根分区大小 | 默认 `1G`，可选 `1G` `2G` `3G` `4G` `10G` `20G` `30G`（装 Docker 建议 ≥ `20G`） |
| `enable_store` | 是否集成 iStore 商店 | 默认关闭（勾选后追加 `luci-app-store`） |
| `include_docker` | 是否集成 Docker 插件 | 默认 `yes` |
| `enable_pppoe` | 是否预置 PPPoE 宽带账号 | 默认 `no`；选 `yes` 时必须同时填写下面两项 |
| `pppoe_account` / `pppoe_password` | PPPoE 账号 / 密码 | `enable_pppoe=yes` 时必填 |

3. 构建包含两个串行 Job：
   - `build_immortalwrt`：用 ImageBuilder 构建固件（与普通 `Build 25.12.x x86-64` 完全相同的构建流程：Lucky Wanji 3.8.1-r1 替换、大分区补丁、安全组件校验），并把 `squashfs-combined-efi.img.gz` 作为名为 `firmware-img` 的 Artifact 上传；
   - `build_installer_iso`：下载该固件，克隆 `wukongdaily/img-installer`，自动生成 `custom-installer-x86_64.iso`，并发布到 Release。

### 二、下载产物

- **ISO 镜像**：仓库 **Releases** → 标签 `Custom-Installer-x86_64-ISO` → 下载 `custom-installer-x86_64.iso`（每次运行会更新该 Release 下的同名文件，始终是最新一次成功构建的结果）。
- 仅需 `.img.gz` 固件时：对应 Actions 运行页面底部 **Artifacts** → `firmware-img`。

### 三、使用 ISO 安装（实际使用流程）

1. **制作启动盘**：用 Rufus / balenaEtcher / Ventoy 把 `custom-installer-x86_64.iso` 写入 U 盘；或在虚拟机中把 ISO 挂到光驱并设为第一启动项（固件需为 UEFI 启动）。
2. **启动进入 Debian live**：开机后会自动以 root 登录并直接进入终端界面（tty1 自动登录）；如果看到的是图形界面，则在桌面打开终端即可，无需输入密码。
3. **调出安装菜单**：在终端输入**全小写**命令后回车：
   ```bash
   ddd
   ```
   命令区分大小写，必须是小写 `ddd`（`DDD` 会提示 command not found）；它实际执行镜像内的 `/usr/bin/ddd` 脚本。随后显示菜单：
   - `1. Install Custom OpenWrt`
   - `0. Quit`
4. **选择安装**：输入 `1` 回车。
5. **选择目标硬盘**：脚本会列出所有可用磁盘及容量，输入对应序号回车。**多硬盘时务必核对容量型号，选错会清空整块硬盘。**
6. **确认写入**：脚本会再次显示目标设备和镜像文件，并要求输入**大写 `YES`** 才会继续（输入其他内容会取消退出）；确认后开始 `dd` 写入并显示进度条。
7. **重启并从硬盘启动**：写入完成后重启机器，拔掉 U 盘或卸载 ISO，改为从目标硬盘 UEFI 启动。
8. **首次开机初始化**：系统会自动运行 `/etc/uci-defaults/99-custom.sh` 完成初始化（分区扩容、cgroup 开启、Docker 数据盘创建、Web 服务与防火墙配置等），约 1~3 分钟。
9. **登录管理后台**：浏览器访问管理地址——多网口为上面填写的 `custom_router_ip`；单网口为上级路由分配的 DHCP 地址。用户名 `root`，密码为空。

### 四、注意事项

- ISO 仅适用于 **x86-64 UEFI** 平台（产物是 `squashfs-combined-efi.img.gz`）。
- 每次触发会完整重新构建固件再制作 ISO，TCG/常规构建耗时约 10~20 分钟，请等 `build_installer_iso` 也变绿后再下载。
- `enable_pppoe=yes` 时必须填账号密码，否则工作流在参数校验步骤直接失败。
- Release 标签固定为 `Custom-Installer-x86_64-ISO`，只保留最新一次成功的 ISO；需要保留历史版本请自行下载保存。

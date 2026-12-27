# ImmortalWrt 25.12-SNAPSHOT（独立仓库）

> 本仓库为独立维护的构建仓库，已与任何上游 fork 完全切断，不跟随上游同步。
> 默认使用 `25.12-SNAPSHOT`（ImageBuilder: `immortalwrt/imagebuilder:x86-64-25.12-SNAPSHOT`），构建后自动校验 uhttpd 等关键组件是否包含安全修复。

## 工作流来源

本仓库的工作流由开源项目 **wukongdaily/AutoBuildImmortalWrt** 的 x86-64 ImageBuilder 构建流程改造而来，并在其基础上做了大幅裁剪与定制：

| 组成部分 | 来源 |
| --- | --- |
| 工作流骨架 / 构建脚本 | wukongdaily/AutoBuildImmortalWrt（x86-64 ImageBuilder 流程） |
| 固件打包工具 | ImmortalWrt 官方 ImageBuilder 镜像 `immortalwrt/imagebuilder`（Docker Hub） |
| Lucky Wanji 安装包 | 官方发布源 `https://release.66666.host/v3.8.1/apk/`（备用 `https://lucky666.cn/release`），下载后做 SHA256 校验 |
| Store 商店 | `luci-app-store`（构建时追加到 `shell/apk-custom-packages.sh`） |
| 许可证 | 沿用仓库根目录 `LICENSE` |

本仓库相对原流程的定制内容：

- 只保留 x86-64 的两条工作流（`build-x86-64-25.12.x.yml`、`build-x86-64-24.10.x.yml`），其余设备目录、工作流与旧文档全部删除；
- 集成 **Lucky Wanji 3.8.1-r1**：构建前下载 `lucky-3.8.1-r1.apk`、`luci-app-lucky-3.0.0-r31.apk`、`luci-i18n-lucky-zh-cn-0.261104.04254.apk` 并校验 SHA256；`x86-64/build25.sh` 中删除旧版 Lucky 并替换为上述新包；构建后用 manifest 断言 `lucky - 3.8.1-r1`；
- 支持 `1G / 2G / 3G / 4G / 10G / 20G / 30G` 根分区：`Image/pad-to` 改用 `truncate` 生成稀疏文件，`gen_image_generic.sh` 启用 `conv=notrunc,sparse`；
- 可选集成 store 商店（`enable_store`）；
- 安全校验：manifest 中 `uhttpd` 不能为存在漏洞的旧版本。

## 目录结构

```
.github/workflows/
  build-x86-64-25.12.x.yml   # 25.12 系列构建（1G~30G，支持 store / Docker / PPPoE）
  build-x86-64-24.10.x.yml   # 24.10 系列构建（1G~4G）
x86-64/
  build25.sh                 # 25.12 构建脚本（含 Lucky Wanji 替换与大分区补丁）
  build24.sh                 # 24.10 构建脚本
  imm25.config / imm.config  # ImageBuilder 配置
shell/                       # 软件包列表与第三方仓库准备脚本
files/etc/uci-defaults/      # 首次启动初始化脚本（99-custom.sh）
PACKAGES.md                  # 软件包说明
```

## 使用方法

### 1. Fork 本仓库

登录 GitHub，点击本仓库右上角 **Fork**，将仓库复制到自己的账号下（也可以直接在原仓库运行，但产物会写到原仓库的 Release）。

### 2. 手动触发工作流

1. 进入自己仓库的 **Actions** 页面；
2. 左侧选择 **Build 25.12.x x86-64**（24.10 用户选 **Build 24.10.x x86-64**）；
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

**Build 24.10.x x86-64**

| 参数 | 说明 | 可选值 / 默认 |
| --- | --- | --- |
| `luci_version` | LuCI 版本 | `24.10.0` ~ `24.10.6`（默认 `24.10.6`） |
| `custom_router_ip` | 路由器管理地址 | 默认 `192.168.100.1` |
| `profile` | 软件包空间大小 | `1G`、`2G`、`3G`、`4G` |
| `enable_store` | 是否集成 store 商店 | `true`（默认）/ `false` |
| `include_docker` | 是否编译 Docker 插件 | `yes`（默认）/ `no` |
| `enable_pppoe` / `pppoe_account` / `pppoe_password` | PPPoE 拨号信息 | `no`（默认） |

### 4. 等待构建完成

- 25.12 全流程约 10~30 分钟（取决于分区大小与是否含 Docker/store）；
- 若 `Verify security fixes` 步骤失败，会依次检查：Lucky 必须为 `3.8.1-r1`、uhttpd 不能是存在漏洞的旧版。

### 5. 下载固件

构建成功后，产物会自动发布到 **Release → `Autobuild-x86-64`** 标签下：

- 文件：`immortalwrt-25.12-snapshot-x86-64-generic-squashfs-combined-efi.img.gz`
- Release 说明中会列出后台地址、用户名（`root`）、密码（无）以及 Lucky Wanji 版本。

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

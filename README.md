# ImmortalWrt 25.12-SNAPSHOT（独立仓库）

> 本仓库为独立维护的构建仓库，已与任何上游 fork 完全切断，不跟随上游同步。
> 默认使用 `25.12-SNAPSHOT`（ImageBuilder: `immortalwrt/imagebuilder:x86-64-25.12-SNAPSHOT`），构建后自动校验 uhttpd 等关键组件是否包含安全修复。

## 构建

在 Actions 中手动运行「Build 25.12.x x86-64」，可选参数：

- `luci_version`：`25.12-SNAPSHOT` / `25.12.2` / `25.12.1` / `25.12.0`
- `profile`：`1G` / `2G` / `3G` / `4G` / `10G` / `20G` / `30G`
- `include_docker`：`yes` / `no`
- `enable_store`：是否追加 `luci-app-store`
- 其他：管理地址、PPPoE 参数

构建产物发布在 Release `Autobuild-x86-64`。

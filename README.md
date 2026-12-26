<div align="center">

# luci-app-wrtmimi

mihomo 图形面板 · OpenWrt 25+ · 全架构通用

[![OpenWrt](https://img.shields.io/badge/OpenWrt-25%2B%20(apk)-00B5E2?style=flat-square&logo=openwrt&logoColor=white)](https://openwrt.org/)
[![Core](https://img.shields.io/badge/Core-MetaCubeX%2Fmihomo-6E44FF?style=flat-square)](https://github.com/MetaCubeX/mihomo)
[![License](https://img.shields.io/badge/License-Apache--2.0-orange?style=flat-square)](Makefile)

</div>

## 特性

- 订阅管理与 YAML 编辑、实时日志
- mihomo 内核独立管理，支持一键更新
- 内核下载 CDN 测速选源

## 安装

```sh
wget -qO- https://fastly.jsdelivr.net/gh/OpenSourceVision/luci-app-wrtmimi@latest/install-jsdelivr.sh | sh
```

可替换为其余 jsDelivr 镜像：`gcore.jsdelivr.net`、`testingcf.jsdelivr.net`、`cdn.jsdelivr.net`。请使用 `@latest` 而非 `@main`，后者缓存最长 12 小时。

手动安装：下载 [Releases](https://github.com/OpenSourceVision/luci-app-wrtmimi/releases) 中的 APK 至 `/tmp` 后安装：

```sh
apk add --allow-untrusted /tmp/luci-app-wrtmimi-*.apk
apk add --allow-untrusted /tmp/luci-i18n-wrtmimi-zh-cn-*.apk
```

## 卸载

```sh
wget -qO- https://fastly.jsdelivr.net/gh/OpenSourceVision/luci-app-wrtmimi@latest/uninstall.sh | sh
```

移除插件、配置、订阅、内核、计划任务与缓存，保留依赖包。可选参数：`-n` 演练、`-y` 跳过确认、`-k` 保留配置、`-b` 备份至 `/root`。

## 依赖

安装后自动检测：已装跳过，源内安装，内建则记 `n/a`；固件升级后于下次启动重新检测。

| 场景 | 依赖包 |
| :--- | :--- |
| TUN | `kmod-tun` `nftables` |
| TProxy | `kmod-nft-tproxy` `kmod-nft-socket` `kmod-nft-queue` |
| 通用 | `kmod-inet-diag` `ca-bundle` |

`kmod-*` 须与固件内核严格一致，请通过本机包管理器安装。

## 目录

| 用途 | 路径 |
| :--- | :--- |
| 内核 | `/usr/libexec/wrtmimi/mihomo` |
| 配置 | `/etc/wrtmimi/profiles/` |
| 运行配置 | `/etc/wrtmimi/active.yaml` |
| 插件设置 | `/etc/config/wrtmimi` |

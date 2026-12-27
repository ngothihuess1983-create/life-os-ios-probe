# Life OS — iOS P0 真机探针工程（脱敏构建仓）

本目录是**独立可推送至 GitHub 的脱敏 iOS 源码根目录**（严禁放入个人 SQLite、Token、账单、日志或 `daily/`/`memory/` 任何文件）。

## 1. 本地 Windows 无需 Mac 的云端编译流程

1. 将本 `ios/` 目录初始化为独立的 GitHub 仓库（公开仓可无限免费使用 `xcode-27` 云端 Mac；私有仓使用月度免费额度）。
2. 在 GitHub 仓库页面进入 **Actions → Life OS P0 iOS Probe Build → Run workflow**：
   - `version`：`0.1.0`
   - `build_number`：`1`
   - 若希望直接用 AltStore 订阅源下载，勾选 `publish_release = true`（会发布 GitHub Release 生成直链）。
3. 构建完成后下载产出包：
   - `LifeOS-base.ipa`：无扩展基础版（验 P0-01 首次安装与离线 SQLite）
   - `LifeOS-full.ipa`：含 `LifeOSWidget` + `App Groups` + `HealthKit`（同主 Bundle ID，验 P0-02 覆盖升级保数据与 P0-03~06）
   - `LifeOS-unsigned.ipa`：纯无签名对照包（排障用）
   - `source.json`：AltStore Classic 订阅源

## 2. 真机安装与局域网联调（AltStore Classic + Windows AltServer）

1. 先导入安装 `LifeOS-base.ipa`，启动后点「记录抽烟 +1」确认离线写入成功；
2. 再导入安装 `LifeOS-full.ipa` 覆盖升级，确认原本地记录完整保留、主界面显示 `LifeOSFull` 且动态解析出 `ALTAppGroups`；
3. 在手机桌面添加「Life OS 状态探针」小组件，点主 App「刷新随机探针码」，核对小组件显示一致；
4. 在 Windows 启动 `hub/`，将局域网地址（如 `http://192.168.31.86:8787`）与 32 字节 Bearer Token 填入手机 App，依次验证 `/health`、`/sync`、WS 实时刷新与 HealthKit / 快捷指令。

> **注意**：如家用路由器分配给电脑的局域网 IP 不是 `192.168.31.86`，请在 `project.yml` 的 `NSExceptionDomains` 中同步更新为固定 DHCP 保留 IP 后重新触发构建。

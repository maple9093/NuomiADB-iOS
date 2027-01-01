# ADB 调试助手（iOS 版）

iPhone 上的甲壳虫 ADB 调试助手同类应用：无线连接安卓车机（经典 ADB 端口，如 5555），
装 App、传图片、文件传输、Shell、截图。全中文界面，浅色液态玻璃苹果风。
为长安糯玉米安卓 4.2.2 车机优化（经典 shell:/sync: 协议，不依赖新版安卓特性）。

## 功能
- **连接**：输入车机 IP:端口（默认 5555），RSA 密钥存 iOS 钥匙串，首次连接车机弹授权点「允许」后自动记住；最近连接一键填入；显示型号/安卓版本等设备信息。
- **装 App**：从「文件」选 APK，一键推送并 `pm install -r` 覆盖安装，进度+结果明确。
- **传图片**：相册多选（PhotosPicker）或文件选图，批量传到车机 `/sdcard/Pictures/` 并触发媒体扫描，车机相册可直接看到；HEIC 自动转 JPEG。
- **文件传输**：浏览车机目录、上传任意文件到当前目录、下载文件到 iPhone 并分享/保存、新建文件夹、删除。
- **Shell**：快捷命令、任意命令、车机截图（保存相册/分享）、日志、重启车机。

## 前提
1. iPhone 与车机在同一网络：连同一 Wi-Fi，或车机连 iPhone 热点。
2. 车机已开启 ADB 调试且无线端口开放（糯玉米常用 5555，以实车为准）。
3. 首次连接在车机屏幕上点「允许」授权（可勾选始终允许）。

## 构建（本机无 Xcode 时走云编译）
本工程为标准 Xcode 工程（iOS 16+，SwiftUI，无第三方依赖），macOS 上用 Xcode 打开
`NuomiADB.xcodeproj` 即可编译。没有 Mac 时用 GitHub Actions 云编译：

1. 把本目录内容推到一个 GitHub 仓库根目录（`.github/workflows/build-ipa.yml` 已备好）。
2. 仓库 Actions 页手动运行 **Build unsigned IPA**（或 push 到 main 自动跑）。
3. 下载 artifact `NuomiADB-unsigned-ipa`，里面是未签名 `NuomiADB-unsigned.ipa`。

## 安装到 iPhone（未签名 IPA 必须自签）
用 AltStore / SideStore / Sideloadly 以你的 Apple ID 自签安装。
免费 Apple ID 签名有效期 **7 天**，到期需重新自签（SideStore/AltStore 可自动续签）。
有苹果开发者账号则可在 Xcode 里选自己的 Team 直接真机运行/归档。

## 限制（说清）
- 只支持经典 ADB over TCP（5555 类端口）；安卓 11+「无线调试」TLS 配对码模式未做。
- 无投屏/远程控制（scrcpy 类）功能。
- iOS 后台会挂起网络连接，App 切后台后连接可能断开，回来重连即可。
- 未在真车机上验证过：协议按 AOSP 公开文档实现，`Tools/protocol_selftest.py` 验证了报文/公钥编码/签名格式的算法逻辑，但首次实车连接仍可能遇到固件差异，报错信息会显示在界面上。

## 协议实现说明
ADB wire protocol（CNXN/AUTH/OPEN/OKAY/WRTE/CLSE）与 sync 协议（LIST/STAT/RECV/SEND）
按 AOSP 公开文档（protocol.txt / SYNC.TXT）独立实现，未复制任何第三方代码。

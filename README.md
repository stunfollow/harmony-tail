# HarmonyTail

纯血鸿蒙（HarmonyOS NEXT）上的 Tailscale 兼容客户端（非官方）。

把手机接入自己的 Tailscale tailnet，并按需接管整机流量，让其它应用也能访问
tailnet 内的设备（例如家里或办公室跑着开发环境的电脑）。

> **非官方声明**：本项目是独立的第三方客户端，与 Tailscale Inc. 无关联，
> 未获其背书或赞助。`Tailscale` 是 Tailscale Inc. 的商标，本文仅作描述性使用。
> `Not affiliated with, endorsed by, or sponsored by Tailscale Inc.`

## 为什么做这个

鸿蒙 NEXT 上没有官方的 Tailscale 客户端，而我的手机、开发机和几台服务器都在
自己的 tailnet 里：SSH、看板、内部服务，经常需要从手机直接访问。现有替代方案
要么依赖第三方中转，要么在鸿蒙上根本跑不起来。

所以用 Go 的 tsnet 做原生内核、ArkTS 写 VPN 扩展和界面，把手机接进自己的
tailnet。做完之后顺手开源，给同样在鸿蒙上需要访问自己设备的人省点时间。

这是一个个人项目：不收费、不提供 VPN 服务、只发布源码。

## 界面

<p align="center">
  <img src="docs/images/app-connected.jpg" width="320" alt="HarmonyTail App">
</p>

| 桌面卡片 | 添加卡片 |
|:---:|:---:|
| <img src="docs/images/home-cards.jpg" width="240" alt="桌面卡片 2*2 与 1*2"> | <img src="docs/images/card-picker.jpg" width="240" alt="卡片选择器"> |

## 能力

- 使用自己的 Auth Key 登录自己的 tailnet，不依赖任何自建服务端
- 展示本机 tailnet 地址与在线设备列表
- 一键启用 / 关闭系统 VPN，接管全机流量
- **桌面卡片两种尺寸**
  - `2*2`：5 行节点，每行显示在线状态、直连/中继、隧道延迟
  - `1*2`：状态行 + 2 列 × 3 行的紧凑设备网格
  - 两张都可分别添加到桌面，均带滑动开关和手动测速
- **开关即时反馈**：点击立刻变黄，隧道建立后转绿，不回弹
- **节点简称**：点设备行给节点起短名，卡片与 App 同步
- **网络诊断**：UDP 可达性、NAT 端口可变性、公网端点、默认网卡、最近 DERP 延迟
- **网络切换自动重绑**：Wi-Fi 与蜂窝互切、换卡后自动 rebind
- **凭据加密**：Auth Key 用系统 HUKS 密钥（AES-256-GCM）加密后才落盘

## 环境要求

| 项 | 要求 |
|---|---|
| 设备 | HarmonyOS NEXT / API 26（HarmonyOS 7.0）真机 |
| 开发 | DevEco Studio 26，鸿蒙开发者账号（用于签名） |
| 账号 | 自己的 Tailscale 账号与 Auth Key（免费 Personal 计划可用） |

> 模拟器没有系统 VPN 对话框，无法验证建链，必须真机。

## 构建环境

`build.sh` 会先检查这些依赖，缺了直接报错退出：

| 项 | 要求 |
|---|---|
| 构建机 | macOS arm64 |
| 鸿蒙命令行工具 | 默认 `~/command-line-tools`，可用 `CLI_TOOLS=/path` 覆盖 |
| JDK | 17，`JAVA_HOME` 指向安装目录（DevEco 自带的 JBR 也可以） |
| Node | 系统 `node`（命令行工具自带的 `tool/node` 在部分机器会挂起） |
| 其他 | `curl`、`tar`、`shasum` |
| 网络 | 默认从 `gh-proxy.com` 镜像拉上游，可用 `GITHUB_MIRROR` 覆盖 |

## 构建

```bash
# JDK 17；用 DevEco 自带的也可以
export JAVA_HOME=/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home

# 1) 原生库（自动拉取固定版本上游并校验 sha256）
./build.sh native

# 2) 打包 HAP
./build.sh hap

# 或者一次跑完
./build.sh
```

产物：`src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap`

## 签名与安装

鸿蒙真机只信任华为签发的证书，需用 DevEco Studio：

1. 打开 `src/harmony`
2. `文件 → 项目结构 → 签名配置`，勾选「自动生成签名」并登录华为开发者账号
3. 连接手机后点运行

详细步骤与常见问题见 `SIGN_AND_RUN.md`。注意：

- 仓库里的 `build-profile.json5` **故意不包含签名配置**。DevEco 自动生成签名后
  会把本机证书路径写进这个文件，请不要把改动提交上去。
- 该文件必须包含 `"signingConfig": "default"` 才能产出签名包，否则安装时报
  `no signature file`。
- 不要把 `.cer/.p7b/.p12` 或 DevEco 的 `material` 目录放进仓库。

## 首次使用

1. 打开应用，填入自己的 Auth Key（`tskey-auth-...`）与设备名，保存
2. 打开开关，状态栏出现 VPN 图标后即已接管流量
3. 需要桌面卡片时，长按桌面 → 卡片 → 选择 `HarmonyTail` 或 `HarmonyTail 小`

## 安全说明

- 仓库不包含 Auth Key、证书私钥或签名材料
- Auth Key 经 HUKS 加密后保存在应用 Preferences，磁盘上只有密文，不上传
- 旧版本的明文 Key 会在首次启动时自动加密迁移并删除明文
- 卸载应用会同时删除 HUKS 密钥，重装后需要重新绑定 Auth Key
- 建议使用可撤销的 Auth Key

## 已知限制

- 界面不提供 OAuth 交互登录，只支持 Auth Key
- 蜂窝网下受运营商 CGNAT 影响，可能回退到 DERP 中继（延迟更高但可用）
- 对端 `ping <手机的 100.x 地址>` 不通：内核生成的 ICMP 回包不走 uid 策略路由，
  属平台限制；`tailscale ping` 与手机上的 TCP/UDP 服务正常
- MagicDNS 未启用（沙箱里拿不到上游 DNS），请用 100.x 地址直连
- 桌面卡片是静态快照，VPN 异常退出后可能停留在旧状态，点一下刷新或开关即可纠正

## 目录结构

```
build.sh                 构建入口（native / hap）
src/app/                 Go 原生层：tsnet 封装、TUN、网卡枚举、诊断、测速
src/harmony/             HarmonyOS 工程（hvigor 根）
  entry/src/main/ets/
    entryability/        UIAbility：承接卡片 call、后台开关 VPN
    vpnextension/        VpnExtensionAbility：TUN、状态循环、网络切换重绑
    form/                桌面卡片（2*2 与 1*2）
    pages/               App 界面
    common/              卡片数据、开关逻辑、简称、凭据
AUDIT.md                 上游版本 pin、校验和与信任边界
SIGN_AND_RUN.md          签名、安装与常见问题
THIRD_PARTY_NOTICES.md   第三方许可证汇总
licenses/                上游许可证全文
docs/card-widget.md      卡片设计与尺寸说明
```

## 上游依赖

| 组件 | 用途 | 许可 |
|---|---|---|
| [tailscale/tailscale](https://github.com/tailscale/tailscale) | 内核基线 | BSD-3-Clause |
| [tailscale/libtailscale](https://github.com/tailscale/libtailscale) | tsnet 绑定参考 | BSD-3-Clause |
| [Xinlong-Wu/tailscale-oh](https://github.com/Xinlong-Wu/tailscale-oh) | OpenHarmony 移植 | BSD-3-Clause |
| [Xinlong-Wu/go-ohos](https://github.com/Xinlong-Wu/go-ohos) | 鸿蒙 Go 工具链 | BSD-3-Clause |
| [Xinlong-Wu/ohos-napi](https://github.com/Xinlong-Wu/ohos-napi) | Go ↔ 鸿蒙 NAPI 桥 | MIT |

具体 commit 与校验和见 `AUDIT.md`，许可证全文见 `licenses/` 与
`THIRD_PARTY_NOTICES.md`。

## 许可证与商标

- 本项目代码采用 **MIT**，见 `LICENSE`
- 上游依赖各自保留原许可证（BSD-3-Clause / MIT），本项目许可证不改变这些义务
- 上游依赖的版权声明与许可证见 `THIRD_PARTY_NOTICES.md` 与 `licenses/`
- `Tailscale` 是 Tailscale Inc. 的注册商标。本项目与其无关联，不以该名称作为
  产品名，也不使用其官方图标
- 分发二进制时请保留上述版权与许可证声明

## 免责声明

本项目仅供个人在自己的 tailnet 内使用。请遵守所在地区的法律法规与 Tailscale 的
服务条款，不得用于未经授权的网络访问。作者不对使用后果承担责任，亦不提供担保。

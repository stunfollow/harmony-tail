# AUDIT — 上游溯源与构建审计

本文件记录本次自建鸿蒙 Tailscale 客户端所用的**全部**上游源码与二进制，
供复核。原则：只基于可审计开源源码自建，不引入任何未审计的第三方闭源
二进制 / APK / HAP。

- 首次构建：2026-11-08；1.0.0 开源版更新：2026-11-29
- 构建机：macOS 26.6.2 / arm64
- 产物：`src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap`
  （哈希随构建变化，见第 5 节）

---

## 1. 上游源码清单（全部按 commit 固定）

| # | 仓库 | URL | 固定 commit | License | 归档 sha256 |
|---|------|-----|------------|---------|-------------|
| 1 | tailscale/tailscale | https://github.com/tailscale/tailscale | `503010831ecd44ab3d86864e5e65ff9f8b969d88` | BSD-3-Clause | `4a958a6235549dc0792d321486ddb704d258fb2fd72f9aeefa34121e844035e0` |
| 2 | Xinlong-Wu/tailscale-oh | https://github.com/Xinlong-Wu/tailscale-oh | `40a8ac55b87a10070ea76d0cf298449db67b8b63` | BSD-3-Clause | `7f22d006df51b1cc82b03a17a931a46c2005db031d1b53c90b7128ee12d434c4` |
| 3 | Xinlong-Wu/go-ohos | https://github.com/Xinlong-Wu/go-ohos | `8ceecb00c2fd8450e01284237c660f492e9c7542`（tag `go1.27.3-ohos.1`） | BSD-3-Clause | `5862f2b9db89100c2b20cd61c147c82a5244c7908d31aa89085efae19a487220` |
| 4 | Xinlong-Wu/ohos-napi | https://github.com/Xinlong-Wu/ohos-napi | `53712182b2b4589f70bf4c9073772ea7f260615f` | MIT | `6e4917032672723129a81955f6bb30199ec91f4aaf43825da1745d53019d9fa4` |
| 5 | tailscale/libtailscale | https://github.com/tailscale/libtailscale | `dacde75057ff350e146505829beff446e6823966` | BSD-3-Clause | `d1f63819f16818c53c8e6be6e33a976ef977a9a492bc3d6723321beb5c11ad12` |

说明：

- **#1 tailscale/tailscale 未被直接编译**。它是官方基线，用于证明 #2 是同一
  代码库的 fork，并作为审计对照。实际编译的是 #2。
- **#2 tailscale-oh** 是 tailscale/tailscale 的 fork（`fork: true`，
  `parent: tailscale/tailscale`），版本 `1.104.2`，module 路径改为
  `github.com/Xinlong-Wu/tailscale-oh`，新增了 `openharmony` 构建标签下的
  `net/netns/netns_openharmony.go`、`net/netmon/interfaces_openharmony.go`
  等文件。
- **#5 libtailscale** 是 Tailscale 官方的 C ABI 封装（`-buildmode=c-shared`）。
  本仓库只取它的 `tailscale.go / fd_*.go / tailscale.c / tailscale.h`，
  **重写了 import 路径**（见第 4 节）。

### 关键文件 sha256

```
91583e6c36d839850fce5092b42d39eef4fa9a7302a63f876bf2d66a1d566fc7  third_party/tailscale-oh/go.mod
53c055dd50b6ff2b01636a865f794a9d52f595498c5a15b334d0ccc3f5a6762f  third_party/tailscale-oh/version/openharmony.go
932520bb61310c47f127cb2f38ae114c3cfb34d076a7fda21b147c69dbb363b0  third_party/tailscale-oh/net/netns/netns_openharmony.go
4dffd61bf4b1e877e9f45c7d2e785f4219d81e194e9efd17fc4637cb3d6f2f6c  third_party/tailscale-oh/VERSION.txt   (= 1.104.2)
49b1651ee92b70282766993b556905e9464050a811572e047a74f95534ee9ce6  third_party/go-ohos/VERSION          (= go1.27.3)
161340eccb63623715c642760b03c170ca8cd9574ebaf0cf8fe1b177f63f5698  third_party/ohos-napi/go.mod
7e692a59124fd9d6988fa542385ae209e75c6cd54a053e9b9bbfcd10b814d8c6  third_party/ohos-napi/LICENSE
5e010d30874f06721139e533813feecee9e3989c5343e2c472f52a20daac2672  third_party/libtailscale/tailscale.go
36e87d165bbd3bdca5fa9b21a861c793ce052b7539f271c0b8c802e8b66e937a  third_party/libtailscale/tailscale.h
71b27d3e43394c4722730e1e08a23afff48a691eb1ebec5552dcb7c60bff13d9  third_party/libtailscale/go.mod
```

---

## 2. 预编译二进制（仅两项，均记录 sha256）

| 用途 | 来源 | sha256 | 说明 |
|------|------|--------|------|
| Go 工具链（host） | Xinlong-Wu/go-ohos release `go1.27.3-ohos.1-darwin-arm64.tar.gz` | `c723ba8663883b6711e79035ca79e5a244297539d33848afa4e13a9a0c86fd1b` | 与 tag `go1.27.3-ohos.1` 同源发布；该 sha256 同时是仓库发布的 `.sha256` 文件内容，已比对一致。若需完全自举，可用同 commit 源码 `./make.bash` 重建（本次未做，见第 6 节）。 |
| JDK（仅打包 HAP 用） | Temurin 17.0.21+9 (Adoptium, GPLv2+CE) | `78b08c7f5a0598242d5719c022e19479cb4a3aa45c37c19726a757a469ed1c15` | 只用于运行 `app_packing_tool.jar`，**不进入产物**。 |

未使用的可选件：`~/Downloads/devecostudio-mac-arm-26.0.0.865.zip`（DevEco 安装包）本次未解压、未使用。

---

## 3. 构建工具链

| 组件 | 版本 | 位置 |
|------|------|------|
| 鸿蒙 Command Line Tools | 26.0.0.865，API 26 | `~/command-line-tools`（已完整解压，`hdc` 位于 `sdk/default/openharmony/toolchains/hdc`，实测可运行） |
| OpenHarmony SDK | 26.0.0.105 / platform 26.0.0 | `~/command-line-tools/sdk/default/openharmony` |
| OHOS NDK clang | 15.0.4 (`aarch64-unknown-linux-ohos-clang`) | 同上 `native/llvm/bin` |
| hvigor | 6.26.9 | `~/command-line-tools/hvigor` |
| Node | 22.21.0（系统 `/usr/local/bin/node`） | 命令行工具自带的 `tool/node` 在本机会挂起，已改用系统 node |
| Go（构建用） | go1.27.3 (go-ohos) | `tools/go-ohos/go1.27.3-ohos.1` |

SDK 目录布局适配（**未改动系统工具目录**）：hvigor 6.x 期望 `sdk/<version>/{ets,js,native,...}`，
而命令行工具是 `sdk/default/openharmony/...`。构建脚本在工作区内创建
`tools/sdk/26.0.0/` 镜像（5 个符号链接 + 一个 `oh-uni-package.json`），
通过 `OHOS_BASE_SDK_HOME` 指向它。

---

## 4. 我方新增 / 修改（全部在本仓库，可逐行复核）

| 文件 | 性质 | 说明 |
|------|------|------|
| `src/app/tailscale.go` | 复制 + 修改 | 来自 libtailscale，唯一改动是 import 前缀 `tailscale.com/` → `github.com/Xinlong-Wu/tailscale-oh/` |
| `src/app/fd_linux.go` / `fd_other.go` / `tailscale.c` / `tailscale.h` | 原样复制 | 未改 |
| `src/app/bridge.go` | 新增 | NAPI 桥：`entry.RegisterModule("tailscale")` + 12 个导出函数，全部返回数字或 JSON 字符串 |
| `src/app/tun_ohos.go` | 新增 | `//go:build openharmony` 的 `tun.Device` 实现，把 VPN Kit 下发的 fd 包成 wireguard-go 设备（slab 批量读接口） |
| `src/app/vpn.go` | 新增 | `startVpn/stopVpn/startAsync`：把 TUN 交给 `tsnet.Server.Tun`，`Start` 放后台协程避免阻塞 JS 线程 |
| `src/harmony/` | 新增 | Stage 模型工程：ArkTS UI、VpnExtensionAbility、权限声明、NAPI 类型声明 |

未修改任何平台代码、框架参数或 SDK 文件。

---

## 5. 产物哈希

```
62ec35742461355c3520c3a1d1cd9762f5ccede241385d307c2f658741c694cb  entry-default-unsigned.hap（2026-11-29，1.0.0）
3628535b6ef57d4f05eff869da7a4291e6fc31aeefdcf26ae6fa6d242233969c  HAP 内 libs/arm64-v8a/libtailscale.so（strip 后）
5f0807f636b4c87c4ab8655e61fb1417857a5b79b6ade52f32161f40ee6416b2  src/app/libtailscale.so（未 strip，33,124,400 B）
```

哈希会随代码和工具链变化，仅用于核对同一次构建；上游下载件的 sha256
（第 1、2 节）才是需要长期固定的校验值。

HAP 内部清单（`unzip -l`）：`module.json`、`ets/modules.abc`、`resources.index`、
`libs/arm64-v8a/libtailscale.so`、资源与 `pack.info`，共 11 个文件。

---

## 6. 已知的信任边界与残余风险

1. **go-ohos 工具链是预编译二进制**。它来自官方 release 且 sha256 与发布文件一致，
   但仍属于"二进制信任"。彻底做法是用同 commit 源码 `make.bash` 自举（需
   darwin/arm64 宿主上的完整构建，约 10–20 分钟），本次未执行。
2. **tailscale-oh 的 OpenHarmony 适配层**（`netns`、`netmon` 的 openharmony 分支）
   由第三方维护，非 Tailscale 官方。本次只做了构建可用性验证，未逐行审计其
   网络行为。
3. **VPN 权限**：本工程**不申请** `ohos.permission.MANAGE_VPN`，也不需要 AGC ACL。
   `type: "vpn"` 的 `VpnExtensionAbility` 在首次启动时由系统弹窗向用户授权。
   工程声明的权限只有 `INTERNET` / `GET_NETWORK_INFO` /
   `KEEP_BACKGROUND_RUNNING` / `STORE_PERSISTENT_DATA`。早期文档里的
   MANAGE_VPN 说明已废弃。
4. **真机验证状态**：已在 CMM-AL10（HarmonyOS 7.0.0.111 / API 26）上验证：
   登录、设备列表、整机流量接管、桌面卡片（`2*2` / `1*2`）、快捷开关、
   网络切换 rebind。仍存在的平台限制：对端 ICMP `ping` 手机不通
   （uid 策略路由），见 README「已知限制」。

---

## 7. 复核命令

```bash
cd harmony-tail
# 1. 校验所有下载件
shasum -a 256 third_party/_dl/*.tar.gz tools/*.tar.gz
# 2. 校验关键源码
shasum -a 256 third_party/tailscale-oh/go.mod third_party/go-ohos/VERSION
# 3. 复现构建（会校验 sha256，不匹配即失败）
JAVA_HOME=/path/to/jdk17 ./build.sh
# 4. 检查产物
unzip -l src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap
nm -D src/app/libtailscale.so | grep -E "InitializeModule|TsnetNewServer"
```

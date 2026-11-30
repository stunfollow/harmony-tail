# 签名与安装

仓库**不提供签名后的 HAP，也不提供 Release**。请用你自己的证书签名后安装。

## 前提

- 构建机：macOS arm64（Windows/Linux 可用 DevEco 内置工具链，未验证）
- DevEco Studio 26 + 鸿蒙开发者账号（用于签名）
- HarmonyOS NEXT / API 26 真机

> 模拟器没有系统 VPN 对话框，无法验证建链，必须真机。

## 方式一：DevEco 运行（推荐）

1. 打开 `src/harmony`（hvigor 根，不是项目根目录）
2. `文件 → 项目结构 → Signing Configs`，勾选「自动生成签名」并登录华为账号
3. 连接手机，点运行

仓库里的 `build-profile.json5` 故意不含签名配置，DevEco 会把本机证书路径写进去。
**不要把这次改动提交**，也不要把 `.cer/.p7b/.p12` 或 DevEco 的 `material` 目录放进仓库。

## 方式二：命令行构建 + DevEco 签名

```bash
# 1) 构建未签名 HAP（会校验上游 sha256）
JAVA_HOME=/path/to/jdk17 ./build.sh

# 产物：
# src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap

# 2) 在 DevEco 里 Build → Build Hap(s)，产出 entry-default-signed.hap
# 3) 安装
hdc install -r entry-default-signed.hap
```

## 关于 VPN 权限

**不需要 `ohos.permission.MANAGE_VPN`，也不需要 AGC ACL。**

`type: "vpn"` 的 `VpnExtensionAbility` 在首次启动时由系统弹窗向用户授权，
普通应用权限即可。工程声明的权限只有：

```
ohos.permission.INTERNET
ohos.permission.GET_NETWORK_INFO
ohos.permission.KEEP_BACKGROUND_RUNNING
ohos.permission.STORE_PERSISTENT_DATA
```

## 调试证书与设备

调试证书只允许安装到 Profile 里列出的设备：

1. 手机开启开发者模式（设置 → 关于本机 → 连点版本号）
2. 打开 USB 调试，连接电脑并信任
3. 取 UDID：`hdc shell bm get --udid`
4. DevEco 自动签名时会提示添加设备；或在 AGC → 用户与访问 → 设备管理里添加

## 常见问题

| 现象 | 原因 / 处理 |
|---|---|
| `no signature file` | `build-profile.json5` 的 product 缺 `"signingConfig": "default"`，或没配签名 |
| `install version downgrade` | 新包 versionCode 低于已安装版本；用 `bm install -r -d -p <hap>` 允许降级 |
| 模拟器能装但 VPN 不工作 | 模拟器没有系统 VPN 对话框，必须真机 |
| 卡片不刷新 | 卡片是静态快照，点卡片上的 `↻` 或开关会重新推送 |

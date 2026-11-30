# Third-Party Notices

本项目包含或依赖下列第三方开源软件。分发本项目的源码或二进制时，
必须保留对应的版权声明与许可证全文。全文已随仓库提供在 `licenses/` 目录
（上游源码位于 `third_party/`，构建时拉取，不入库）。

本项目自身代码以 **MIT** 发布（见 `LICENSE`）；本文件所列许可证独立适用于
对应的上游组件，不因本项目的许可证而改变。

## Tailscale 开源项目

本项目的原生内核来自 Tailscale 官方开源客户端：

- 源码：https://github.com/tailscale/tailscale
- 许可证：BSD-3-Clause，`Copyright (c) 2020 Tailscale Inc & contributors`
- 全文：`licenses/tailscale.txt`
- OpenHarmony 移植：https://github.com/Xinlong-Wu/tailscale-oh（同为 BSD-3-Clause）

`libtailscale.so` 由上述源码交叉编译产出。分发编译产物或源码时，
请保留 `licenses/` 下的版权声明与许可证全文。

## 运行时依赖

| 组件 | 版本（固定 commit） | 许可证 | 许可证位置 |
|---|---|---|---|
| [tailscale/tailscale](https://github.com/tailscale/tailscale) | `503010831ecd44ab3d86864e5e65ff9f8b969d88` | BSD-3-Clause | `licenses/tailscale.txt` |
| [tailscale/libtailscale](https://github.com/tailscale/libtailscale) | `dacde75057ff350e146505829beff446e6823966` | BSD-3-Clause | `licenses/libtailscale.txt` |
| [Xinlong-Wu/tailscale-oh](https://github.com/Xinlong-Wu/tailscale-oh) | `40a8ac55b87a10070ea76d0cf298449db67b8b63` | BSD-3-Clause | `licenses/tailscale-oh.txt` |
| [Xinlong-Wu/go-ohos](https://github.com/Xinlong-Wu/go-ohos) | `8ceecb00c2fd8450e01284237c660f492e9c7542` | BSD-3-Clause | `licenses/go-ohos.txt` |
| [Xinlong-Wu/ohos-napi](https://github.com/Xinlong-Wu/ohos-napi) | `53712182b2b4589f70bf4c9073772ea7f260615f` | MIT | `licenses/ohos-napi.txt` |

各上游的 sha256 校验和、构建方式与信任边界见 `AUDIT.md`。

## 仅用于构建、不进入产物

| 组件 | 用途 | 许可证 |
|---|---|---|
| Temurin JDK 17 | 运行 hvigor 的 `app_packing_tool.jar` 打包 HAP | GPLv2 + Classpath Exception |

## 商标

`Tailscale` 是 Tailscale Inc. 的注册商标。本项目是独立的第三方客户端，
与 Tailscale Inc. 无关联，未获其背书或赞助；不以 `Tailscale` 作为产品名，
也不包含其官方图标。

## 免责

本项目按“现状”提供，不附带任何明示或暗示的担保。使用者应自行遵守所在地区的
法律法规以及 Tailscale 的服务条款。

# 桌面卡片设计

HarmonyTail 提供两张桌面卡片：`2*2` 与 `1*2`。两者共用同一份数据和同一套开关逻辑，
只是布局不同，可在桌面卡片选择器里分别添加。

## 尺寸

鸿蒙卡片尺寸枚举只有 `1*1 / 1*2 / 2*2 / 2*4 / 4*4 / 6*4`（另有手表用 `2*3 / 3*3`），
**没有 `2*1`**。命名是「高 × 宽」，所以横向短卡片写作 `1*2`（高 1 格、宽 2 格）。

`form_config.json` 里是两条独立条目，共用同一个 `TailscaleFormAbility`：

| 条目名 | 尺寸 | 入口文件 |
|---|---|---|
| `tailscale_card` | `2*2` | `TailscaleCard.ets` |
| `tailscale_card_small` | `1*2` | `TailscaleCardSmall.ets` |

不使用“一个条目声明多个尺寸”的方式：那样卡片要在运行时判断自己多大，还要处理
系统改写尺寸的事件，风险高；两个独立入口各自固定布局。

## 数据流

```
VpnExtensionAbility ──每 2 秒写──▶ files/ts-status.json
        │                              │
        └── pushCard ──▶ formProvider.updateForm(formId, 扁平绑定数据)
                                          │
                    TailscaleCard / TailscaleCardSmall （LocalStorage）
```

- 绑定数据是扁平的：`light / statusText / peers / vpnOn / n0..n4 / m0..m4 /
  o0..o4 / v0..v4 / upd / rev`
- 卡片组件每次 `updateForm` 都会重建，组件内 `@State` 会丢；点击意图存在
  `LocalStorage` 的 `want / wantTs` 里，配合文件 `toggle.req` 扛过重建
- ArkUI 的 `@Builder` 值参数在首次渲染后就冻结，所以节点行必须内联写，不能用
  `@Builder` 传值

## 2*2 布局

- 状态行：状态灯 + 状态文字 + 最后更新时间 + `↻` + 滑动开关
- 5 行节点：在线圆点、名称（简称）、直连/中继标签、延时
- 左下角文案：`HarmonyTail`

## 1*2 布局

可用区域约 147×70vp：

- 内边距 左10 / 右8 / 上4 / 下8（左侧与底部让开约 16vp 的卡片圆角）
- 状态行 20vp：灯 7 + 状态 12fp + 在线数 9fp + `↻` 20×18 + 开关 36×20
- 设备网格 2 列 × 3 行、行高 11vp：`● 名称(8.5fp) 直/继(7.5fp) 延时(8.5fp)`
- 「直连/中继」缩成单字「直/继」，延时列 23vp，四位数不溢出
- 「无在线设备」显示为「无在线」，避免多出刷新按钮后被省略号截断

## 开关与刷新

- 点开关：卡片先本地置为过渡态，再同时发 `message(intent)` 和 `call(toggle)`；
  `call` 由 `EntryAbility` 执行真正的开关，`toggle.req` 只由它写
- 关停完成：先清标记，再立刻推最终状态，不依赖延迟补推
- `↻` 刷新：`call` 触发真实测速，同时发 `message` 兜底，即使 VPN 未运行，
  卡片进程也会在 2.8 秒后自己推一次，转圈不会卡死

## 限制

- 卡片是静态快照，没有定时器；系统定投刷新最快 30 分钟
- VPN 异常退出后卡片可能停留在旧状态，点刷新或开关即可纠正
- 卡片进程空闲 10 秒会被系统回收，所以开关必须交给 `UIAbility` 执行，
  不能直接在 `FormExtensionAbility` 里启动 VPN

// 桌面卡片（2*2）：状态灯 + 每个节点的在线状态与延迟 + VPN 开关。
// 数据由 TailscaleFormAbility 通过 LocalStorage 灌进来（字段见 carddata.toFormData）。
// 点击上半部分打开 App；点击底部按钮直接开关 VPN。
//
// 布局预算（2*2 卡片高度约 147vp）：上下 padding 10，标题行 16，
// 5 个节点行各 14，按钮 24，行间距少量。字号压到 10fp 才放得下 5 行。
//
// 点击反馈必须在本组件内完成：跨进程拉起后台 App 要 1 秒左右，
// 所以点下去先用本地 pending 状态把界面切成"连接中/断开中"，
// 等真实数据推回来（LocalStorage 变化）再解除。
let storage = new LocalStorage();

@Entry(storage)
@Component
struct TailscaleCard {
  @LocalStorageProp('light') @Watch('onData') light: string = 'red';
  @LocalStorageProp('statusText') @Watch('onData') statusText: string = '未连接';
  @LocalStorageProp('vpnOn') @Watch('onData') vpnOn: boolean = false;

  // 节点明细：名字 / 延迟 / 是否在线，卡槽固定 5 行
  @LocalStorageProp('n0') n0: string = '';
  @LocalStorageProp('m0') m0: string = '—';
  @LocalStorageProp('o0') o0: boolean = false;
  @LocalStorageProp('n1') n1: string = '';
  @LocalStorageProp('m1') m1: string = '—';
  @LocalStorageProp('o1') o1: boolean = false;
  @LocalStorageProp('n2') n2: string = '';
  @LocalStorageProp('m2') m2: string = '—';
  @LocalStorageProp('o2') o2: boolean = false;
  @LocalStorageProp('n3') n3: string = '';
  @LocalStorageProp('m3') m3: string = '—';
  @LocalStorageProp('o3') o3: boolean = false;
  @LocalStorageProp('n4') n4: string = '';
  @LocalStorageProp('m4') m4: string = '—';
  @LocalStorageProp('o4') o4: boolean = false;
  // 每行的连接方式标签：直连 / 中继
  @LocalStorageProp('v0') v0: string = '';
  @LocalStorageProp('v1') v1: string = '';
  @LocalStorageProp('v2') v2: string = '';
  @LocalStorageProp('v3') v3: string = '';
  @LocalStorageProp('v4') v4: string = '';
  // 状态文件最后更新时间，用来确认卡片数据真的在刷新
  @LocalStorageProp('upd') upd: string = '';

  // 点击意图存在 LocalStorage 里：组件每次推送都会被重建，@State 会丢，
  // 但这个键不会被推送覆盖，重建后还能读回来继续显示"连接中"
  @LocalStorageProp('want') @Watch('onRev') want: string = '';
  @LocalStorageProp('wantTs') wantTs: number = 0;
  // 后台每次推送都会带一个新的 rev，用来解除过渡态（卡片里不能用定时器）
  @LocalStorageProp('rev') @Watch('onRev') rev: string = '';
  // 这次点击期望变成的状态：true=要开启
  @State wantOn: boolean = true;
  // 连接中三个小点的跳动开关
  @State animTick: boolean = false;
  // 手动刷新中：右上角换成系统转圈，后台推回新数据（rev 变化）后停下
  @State refreshing: boolean = false;
  // 收到过几次推送，用来在没有定时器的卡片里做"超时"兜底
  @State revCount: number = 0;
  @State pendingStart: number = 0;

  onData(): void {
    if (!this.intentActive()) {
      this.animTick = false;
    }
  }

  onRev(): void {
    this.revCount++;
    this.refreshing = false;
    if (!this.intentActive()) {
      this.animTick = false;
      return;
    }
    // 真实状态已经和意图一致 → 清掉意图
    const wantOn: boolean = this.want === 'on';
    if (this.vpnOn === wantOn) {
      storage.setOrCreate('want', '');
      storage.setOrCreate('wantTs', 0);
      this.animTick = false;
    }
  }

  // 本地点击意图是否仍然有效（12 秒内）；没有定时器，靠每 2 秒的推送触发重算
  private intentActive(): boolean {
    return this.want !== '' && this.wantTs > 0 && (Date.now() - this.wantTs) < 12000;
  }

  // 是否处于过渡态：本地意图，或后台说"连接中"
  private busy(): boolean {
    return this.intentActive() || this.statusText === '连接中' || this.statusText === '断开中';
  }

  private dotColor(): ResourceColor {
    if (this.busy()) {
      return $r('app.color.state_warn');
    }
    if (this.light === 'green') {
      return $r('app.color.state_ok');
    }
    if (this.light === 'amber') {
      return $r('app.color.state_warn');
    }
    return $r('app.color.state_off');
  }

  private line1(): string {
    if (this.intentActive()) {
      return this.want === 'on' ? '连接中' : '断开中';
    }
    return this.statusText;
  }

  // 开关滑到哪边：有意图按意图，其它按真实状态
  private switchOn(): boolean {
    return this.intentActive() ? (this.want === 'on') : this.vpnOn;
  }

  private trackColor(): ResourceColor {
    if (this.busy()) {
      return $r('app.color.state_warn');
    }
    return this.switchOn() ? $r('app.color.state_ok') : $r('app.color.state_off');
  }

  // 点开关：明确告诉后台要开还是要关
  private tapSwitch(): void {
    if (this.busy()) {
      return;
    }
    const target: string = this.vpnOn ? 'off' : 'on';
    // 本地立刻变黄/滑动：桌面宿主对 updateForm 有节流，等数据会慢好几秒。
    // 之前这么做会"滑过去又被打回"，是因为下一条推送带的是点击前的旧快照；
    // 现在卡片进程会毫秒级写入 toggle.req，下一条推送一定带"连接中"，
    // 所以本地状态能稳稳保持到真实数据到达。
    // 写进 LocalStorage：组件被重建也不会丢
    storage.setOrCreate('want', target);
    storage.setOrCreate('wantTs', Date.now());
    this.animTick = true;
    // 先让卡片自己的进程立刻落标记：它已经在跑，几十毫秒就能写完，
    // 这样系统紧接着的强制刷新也会带着"连接中"，不会被旧快照弹回
    postCardAction(this, {
      action: 'message',
      params: { method: 'intent', want: target }
    });
    postCardAction(this, {
      action: 'call',
      abilityName: 'EntryAbility',
      params: { method: 'toggle', want: target }
    });
  }

  build() {
    Column({ space: 2 }) {
      // 顶部：状态灯 + 状态文字 + 刷新，点击打开 App
      Row({ space: 5 }) {
        Row()
          .width(7)
          .height(7)
          .borderRadius(3.5)
          .backgroundColor(this.dotColor())
        Text(this.line1())
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.card_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.upd)
          .fontSize(8)
          .fontColor($r('app.color.card_sub'))
          .margin({ right: 2 })
        if (!this.busy() && !this.refreshing) {
          Text('↻')
            .fontSize(14)
            .fontColor($r('app.color.card_sub'))
            .width(22)
            .height(20)
            .textAlign(TextAlign.Center)
            .borderRadius(10)
            .onClick(() => {
              // 状态是静态快照，点一下让卡片进程重读 ts-status.json
              // 先切成转圈，等后台把新数据推回来（rev 变化）再切回图标
              this.refreshing = true;
              // 走 call 而不是 message：message 通道要拉起 10 秒就被回收的
              // FormExtensionAbility，实测有时收不到；call 的链路和开关一样稳。
              postCardAction(this, {
                action: 'call',
                abilityName: 'EntryAbility',
                params: { method: 'refresh' }
              });
            })
        }
        if (!this.busy() && this.refreshing) {
          LoadingProgress()
            .width(16)
            .height(16)
            .color($r('app.color.card_sub'))
        }
        if (this.busy()) {
          Row({ space: 3 }) {
            Row()
              .width(5).height(5).borderRadius(2.5)
              .backgroundColor($r('app.color.state_warn'))
              .translate({ y: this.animTick ? -4 : 0 })
              .animation({ duration: 420, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
            Row()
              .width(5).height(5).borderRadius(2.5)
              .backgroundColor($r('app.color.state_warn'))
              .translate({ y: this.animTick ? -4 : 0 })
              .animation({ duration: 420, delay: 120, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
            Row()
              .width(5).height(5).borderRadius(2.5)
              .backgroundColor($r('app.color.state_warn'))
              .translate({ y: this.animTick ? -4 : 0 })
              .animation({ duration: 420, delay: 240, iterations: -1, playMode: PlayMode.Alternate, curve: Curve.EaseInOut })
          }
          .height(12)
          .alignItems(VerticalAlign.Center)
          .onAppear(() => {
            this.animTick = true;
          })
        }
      }
      .width('100%')
      .height(16)
      .onClick(() => {
        // 点击状态区：打开 App
        postCardAction(this, {
          action: 'router',
          abilityName: 'EntryAbility',
          params: { from: 'card' }
        });
      })

      // 节点明细：在线在前，最多 5 行；没有数据时给一句提示
      Column({ space: 0 }) {
        if (this.n0 !== '') {
          Row({ space: 4 }) {
            Row()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor(this.o0 ? $r('app.color.state_ok') : $r('app.color.state_off'))
            Text(this.n0)
              .fontSize(10)
              .fontColor(this.o0 ? $r('app.color.card_text') : $r('app.color.card_sub'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.v0)
              .fontSize(8)
              .fontColor(this.v0 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
              .backgroundColor($r('app.color.card_btn_bg'))
              .padding({ left: 2, right: 2, top: 1, bottom: 1 })
              .borderRadius(3)
              .width(26)
              .textAlign(TextAlign.Center)
            Text(this.m0)
              .fontSize(10)
              .fontColor($r('app.color.card_sub'))
              .maxLines(1)
              .width(40)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .height(14)
          .alignItems(VerticalAlign.Center)
        }
        if (this.n1 !== '') {
          Row({ space: 4 }) {
            Row()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor(this.o1 ? $r('app.color.state_ok') : $r('app.color.state_off'))
            Text(this.n1)
              .fontSize(10)
              .fontColor(this.o1 ? $r('app.color.card_text') : $r('app.color.card_sub'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.v1)
              .fontSize(8)
              .fontColor(this.v1 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
              .backgroundColor($r('app.color.card_btn_bg'))
              .padding({ left: 2, right: 2, top: 1, bottom: 1 })
              .borderRadius(3)
              .width(26)
              .textAlign(TextAlign.Center)
            Text(this.m1)
              .fontSize(10)
              .fontColor($r('app.color.card_sub'))
              .maxLines(1)
              .width(40)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .height(14)
          .alignItems(VerticalAlign.Center)
        }
        if (this.n2 !== '') {
          Row({ space: 4 }) {
            Row()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor(this.o2 ? $r('app.color.state_ok') : $r('app.color.state_off'))
            Text(this.n2)
              .fontSize(10)
              .fontColor(this.o2 ? $r('app.color.card_text') : $r('app.color.card_sub'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.v2)
              .fontSize(8)
              .fontColor(this.v2 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
              .backgroundColor($r('app.color.card_btn_bg'))
              .padding({ left: 2, right: 2, top: 1, bottom: 1 })
              .borderRadius(3)
              .width(26)
              .textAlign(TextAlign.Center)
            Text(this.m2)
              .fontSize(10)
              .fontColor($r('app.color.card_sub'))
              .maxLines(1)
              .width(40)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .height(14)
          .alignItems(VerticalAlign.Center)
        }
        if (this.n3 !== '') {
          Row({ space: 4 }) {
            Row()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor(this.o3 ? $r('app.color.state_ok') : $r('app.color.state_off'))
            Text(this.n3)
              .fontSize(10)
              .fontColor(this.o3 ? $r('app.color.card_text') : $r('app.color.card_sub'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.v3)
              .fontSize(8)
              .fontColor(this.v3 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
              .backgroundColor($r('app.color.card_btn_bg'))
              .padding({ left: 2, right: 2, top: 1, bottom: 1 })
              .borderRadius(3)
              .width(26)
              .textAlign(TextAlign.Center)
            Text(this.m3)
              .fontSize(10)
              .fontColor($r('app.color.card_sub'))
              .maxLines(1)
              .width(40)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .height(14)
          .alignItems(VerticalAlign.Center)
        }
        if (this.n4 !== '') {
          Row({ space: 4 }) {
            Row()
              .width(5)
              .height(5)
              .borderRadius(2.5)
              .backgroundColor(this.o4 ? $r('app.color.state_ok') : $r('app.color.state_off'))
            Text(this.n4)
              .fontSize(10)
              .fontColor(this.o4 ? $r('app.color.card_text') : $r('app.color.card_sub'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
            Text(this.v4)
              .fontSize(8)
              .fontColor(this.v4 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
              .backgroundColor($r('app.color.card_btn_bg'))
              .padding({ left: 2, right: 2, top: 1, bottom: 1 })
              .borderRadius(3)
              .width(26)
              .textAlign(TextAlign.Center)
            Text(this.m4)
              .fontSize(10)
              .fontColor($r('app.color.card_sub'))
              .maxLines(1)
              .width(40)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .height(14)
          .alignItems(VerticalAlign.Center)
        }
        if (this.n0 === '') {
          Text(this.vpnOn ? '等待节点信息…' : '点下方开启')
            .fontSize(10)
            .fontColor($r('app.color.card_sub'))
            .width('100%')
            .height(70)
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .onClick(() => {
        postCardAction(this, {
          action: 'router',
          abilityName: 'EntryAbility',
          params: { from: 'card' }
        });
      })

      // 底部：系统 VPN 开关（跟手机里其它卡片一样，点一下滑块滑动）
      Row() {
        Text('HarmonyTail')
          .fontSize(10)
          .fontColor($r('app.color.card_sub'))
        Blank()
        // 自绘开关：轨道 + 白色滑块，200ms 滑动；卡片里不能只用系统 Toggle 的动效
        Row() {
          Row()
            .width(18)
            .height(18)
            .borderRadius(9)
            .backgroundColor(Color.White)
            .translate({ x: this.switchOn() ? 18 : 0 })
            .animation({ duration: 200, curve: Curve.EaseInOut })
        }
        .width(40)
        .height(22)
        .padding(2)
        .borderRadius(11)
        .backgroundColor(this.trackColor())
        .alignItems(VerticalAlign.Center)
        .onClick(() => { this.tapSwitch(); })
      }
      .width('100%')
      .height(24)
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .padding(10)
    .backgroundColor($r('app.color.card_bg'))
  }
}

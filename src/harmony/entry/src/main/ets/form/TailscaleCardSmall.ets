// 桌面小卡片（1*2，高 1 格 × 宽 2 格）：状态 + 5 台设备的在线/直连/延时 + 开关。
// 与 2*2 卡片共用同一份数据（TailscaleFormAbility 用 toFormData 灌进 LocalStorage），
// 区别只在于布局：高度只有一半，所以设备改成 2 列 × 3 行的紧凑网格。
//
// 布局预算（1*2 卡片高度约 70vp）：上下 padding 6，状态行 24，设备行 3 × 11 = 33，
// 合计 69vp。字号压到 8.5fp/7.5fp 才放得下。
//
// 开关的点击反馈和 2*2 卡片完全一致：卡片进程写 toggle.req → 下次推送必带"连接中"，
// 本地用 LocalStorage 里的 want/wantTs 扛住组件重建，避免开关滑过去又被弹回来。
let smallStorage = new LocalStorage();

@Entry(smallStorage)
@Component
struct TailscaleCardSmall {
  @LocalStorageProp('light') @Watch('onData') light: string = 'red';
  @LocalStorageProp('statusText') @Watch('onData') statusText: string = '未连接';
  @LocalStorageProp('vpnOn') @Watch('onData') vpnOn: boolean = false;
  @LocalStorageProp('peers') peers: string = '—/—';

  // 节点明细：与 2*2 卡片同一套扁平字段，卡槽固定 5 行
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
  // 连接方式：直连 / 中继
  @LocalStorageProp('v0') v0: string = '';
  @LocalStorageProp('v1') v1: string = '';
  @LocalStorageProp('v2') v2: string = '';
  @LocalStorageProp('v3') v3: string = '';
  @LocalStorageProp('v4') v4: string = '';

  // 点击意图（同 2*2 卡片）：组件每次推送都会被重建，@State 会丢，LocalStorage 不会
  @LocalStorageProp('want') @Watch('onRev') want: string = '';
  @LocalStorageProp('wantTs') wantTs: number = 0;
  @LocalStorageProp('rev') @Watch('onRev') rev: string = '';
  @State animTick: boolean = false;
  // 手动刷新中：右上角换成系统转圈，下一次推送（rev 变化）后停下
  @State refreshing: boolean = false;

  onData(): void {
    if (!this.intentActive()) {
      this.animTick = false;
    }
  }

  onRev(): void {
    this.refreshing = false;
    if (!this.intentActive()) {
      this.animTick = false;
      return;
    }
    const wantOn: boolean = this.want === 'on';
    if (this.vpnOn === wantOn) {
      smallStorage.setOrCreate('want', '');
      smallStorage.setOrCreate('wantTs', 0);
      this.animTick = false;
    }
  }

  private intentActive(): boolean {
    return this.want !== '' && this.wantTs > 0 && (Date.now() - this.wantTs) < 12000;
  }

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

  // 小卡片状态行窄，长状态文字缩一下，避免多出刷新按钮后被省略号截断
  private statusShort(): string {
    const t: string = this.line1();
    if (t === '无在线设备') {
      return '无在线';
    }
    return t;
  }

  private switchOn(): boolean {
    return this.intentActive() ? (this.want === 'on') : this.vpnOn;
  }

  private trackColor(): ResourceColor {
    if (this.busy()) {
      return $r('app.color.state_warn');
    }
    return this.switchOn() ? $r('app.color.state_ok') : $r('app.color.state_off');
  }

  // 2*2 卡片的延时是 "34 ms"，小卡片格子窄，去掉单位只留数字
  private msOf(s: string): string {
    if (s === '' || s === '—') {
      return '—';
    }
    return s.replace(' ms', '');
  }

  // 小卡片格子窄：直连/中继缩成一个字，省出的宽度留给四位数的延时
  private viaOf(s: string): string {
    if (s === '直连') {
      return '直';
    }
    if (s === '中继') {
      return '继';
    }
    return s;
  }

  private tapSwitch(): void {
    if (this.busy()) {
      return;
    }
    const target: string = this.vpnOn ? 'off' : 'on';
    smallStorage.setOrCreate('want', target);
    smallStorage.setOrCreate('wantTs', Date.now());
    this.animTick = true;
    // 卡片自己的进程先落"正在切换"标记，紧接着的系统强制刷新也不会用旧快照把开关弹回去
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
    Column({ space: 1 }) {
      // 状态行：灯 + 状态 + 在线数 + 开关
      Row({ space: 3 }) {
        Row()
          .width(7)
          .height(7)
          .borderRadius(3.5)
          .backgroundColor(this.dotColor())
        Text(this.statusShort())
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.card_text'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(this.peers)
          .fontSize(9)
          .fontColor($r('app.color.card_sub'))
          .maxLines(1)
        // 手动刷新：call 走 App 进程触发真实测速，message 兜底保证 2.8 秒后
        // 卡片进程自己推一次，转圈不会因为 VPN 没开而一直停在那里
        if (!this.busy() && !this.refreshing) {
          Text('↻')
            .fontSize(14)
            .fontColor($r('app.color.card_sub'))
            .width(20)
            .height(18)
            .textAlign(TextAlign.Center)
            .borderRadius(9)
            .onClick(() => {
              this.refreshing = true;
              postCardAction(this, {
                action: 'call',
                abilityName: 'EntryAbility',
                params: { method: 'refresh' }
              });
              postCardAction(this, {
                action: 'message',
                params: { method: 'refresh' }
              });
            })
        }
        if (!this.busy() && this.refreshing) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color($r('app.color.card_sub'))
        }
        // 自绘开关，尺寸比 2*2 略小（36×20），滑块 16
        Row() {
          Row()
            .width(16)
            .height(16)
            .borderRadius(8)
            .backgroundColor(Color.White)
            .translate({ x: this.switchOn() ? 16 : 0 })
            .animation({ duration: 200, curve: Curve.EaseInOut })
        }
        .width(36)
        .height(20)
        .padding(2)
        .borderRadius(10)
        .backgroundColor(this.trackColor())
        .alignItems(VerticalAlign.Center)
        .onClick(() => { this.tapSwitch(); })
      }
      .width('100%')
      .height(20)
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        postCardAction(this, {
          action: 'router',
          abilityName: 'EntryAbility',
          params: { from: 'card' }
        });
      })

      // 设备网格：2 列 × 3 行，5 个卡槽 + 1 个占位
      Row({ space: 4 }) {
        Row({ space: 2 }) {
          Row()
            .width(4).height(4).borderRadius(2)
            .backgroundColor(this.o0 ? $r('app.color.state_ok') : $r('app.color.state_off'))
          Text(this.n0)
            .fontSize(8.5)
            .fontColor(this.o0 ? $r('app.color.card_text') : $r('app.color.card_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.viaOf(this.v0))
            .fontSize(7.5)
            .fontColor(this.v0 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
            .width(9)
            .textAlign(TextAlign.Center)
          Text(this.msOf(this.m0))
            .fontSize(8.5)
            .fontColor($r('app.color.card_sub'))
            .width(23)
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        Row({ space: 2 }) {
          Row()
            .width(4).height(4).borderRadius(2)
            .backgroundColor(this.o1 ? $r('app.color.state_ok') : $r('app.color.state_off'))
          Text(this.n1)
            .fontSize(8.5)
            .fontColor(this.o1 ? $r('app.color.card_text') : $r('app.color.card_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.viaOf(this.v1))
            .fontSize(7.5)
            .fontColor(this.v1 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
            .width(9)
            .textAlign(TextAlign.Center)
          Text(this.msOf(this.m1))
            .fontSize(8.5)
            .fontColor($r('app.color.card_sub'))
            .width(23)
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height(11)
      .visibility(this.n0 !== '' ? Visibility.Visible : Visibility.None)
      .alignItems(VerticalAlign.Center)

      Row({ space: 4 }) {
        Row({ space: 2 }) {
          Row()
            .width(4).height(4).borderRadius(2)
            .backgroundColor(this.o2 ? $r('app.color.state_ok') : $r('app.color.state_off'))
          Text(this.n2)
            .fontSize(8.5)
            .fontColor(this.o2 ? $r('app.color.card_text') : $r('app.color.card_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.viaOf(this.v2))
            .fontSize(7.5)
            .fontColor(this.v2 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
            .width(9)
            .textAlign(TextAlign.Center)
          Text(this.msOf(this.m2))
            .fontSize(8.5)
            .fontColor($r('app.color.card_sub'))
            .width(23)
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        Row({ space: 2 }) {
          Row()
            .width(4).height(4).borderRadius(2)
            .backgroundColor(this.o3 ? $r('app.color.state_ok') : $r('app.color.state_off'))
          Text(this.n3)
            .fontSize(8.5)
            .fontColor(this.o3 ? $r('app.color.card_text') : $r('app.color.card_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.viaOf(this.v3))
            .fontSize(7.5)
            .fontColor(this.v3 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
            .width(9)
            .textAlign(TextAlign.Center)
          Text(this.msOf(this.m3))
            .fontSize(8.5)
            .fontColor($r('app.color.card_sub'))
            .width(23)
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')
      .height(11)
      .visibility(this.n0 !== '' ? Visibility.Visible : Visibility.None)
      .alignItems(VerticalAlign.Center)

      Row({ space: 4 }) {
        Row({ space: 2 }) {
          Row()
            .width(4).height(4).borderRadius(2)
            .backgroundColor(this.o4 ? $r('app.color.state_ok') : $r('app.color.state_off'))
          Text(this.n4)
            .fontSize(8.5)
            .fontColor(this.o4 ? $r('app.color.card_text') : $r('app.color.card_sub'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.viaOf(this.v4))
            .fontSize(7.5)
            .fontColor(this.v4 === '直连' ? $r('app.color.state_ok') : $r('app.color.card_sub'))
            .width(9)
            .textAlign(TextAlign.Center)
          Text(this.msOf(this.m4))
            .fontSize(8.5)
            .fontColor($r('app.color.card_sub'))
            .width(23)
            .textAlign(TextAlign.End)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        // 第 6 个格子留空，保证前 5 台的列宽和第一行一致
        Row()
          .layoutWeight(1)
      }
      .width('100%')
      .height(11)
      .visibility(this.n0 !== '' ? Visibility.Visible : Visibility.None)
      .alignItems(VerticalAlign.Center)

      // 没有节点数据时给一句提示，覆盖网格区域
      if (this.n0 === '') {
        Text(this.vpnOn ? '等待节点信息…' : '点开关开启')
          .fontSize(9)
          .fontColor($r('app.color.card_sub'))
          .width('100%')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .height('100%')
    .padding({ left: 10, right: 8, top: 4, bottom: 8 })
    .backgroundColor($r('app.color.card_bg'))
  }
}

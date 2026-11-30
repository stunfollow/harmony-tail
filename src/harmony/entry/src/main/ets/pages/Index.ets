// 首页：绑定一次 Auth Key，之后只保留「启用/关闭系统 VPN」一个动作。
// 隧道由 VpnExtensionAbility 负责，状态通过共享文件回报给界面。
import common from '@ohos.app.ability.common';
import Want from '@ohos.app.ability.Want';
import vpnExtension from '@ohos.net.vpnExtension';
import connection from '@ohos.net.connection';
import hilog from '@ohos.hilog';
import fs from '@ohos.file.fs';
import preferences from '@ohos.data.preferences';
import util from '@ohos.util';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';
import { buildCardData, readFormIds, CardData, toFormData } from '../common/carddata';
import { vpnRunning } from '../common/vpntoggle';
import { loadAuthKey, saveAuthKey } from '../common/securekey';
import { readAliases, writeAliases } from '../common/aliases';
import * as tsNative from 'libtailscale.so';

const TAG: string = 'Index';
const STATUS_FILE: string = '/ts-status.json';

interface PeerInfo {
  HostName?: string;
  DNSName?: string;
  Online?: boolean;
  TailscaleIPs?: string[];
  CurAddr?: string;
}

interface StatusInfo {
  Peer?: Record<string, PeerInfo>;
}

interface StatusFile {
  ip: string;
  status: string;
  err: string;
  ts: number;
  peerLat?: Record<string, number>;
}

interface DiagDerp {
  name: string;
  ms: number;
}

interface DiagResult {
  udp?: boolean;
  ipv4?: boolean;
  ipv6?: boolean;
  mappingVaries?: boolean;
  measured?: boolean;
  endpoint?: string;
  iface?: string;
  derp?: DiagDerp[];
}

class PeerItem {
  name: string = '';
  ip: string = '';
  online: boolean = false;
  // 用户设的简称，空表示没设
  alias: string = '';
  // 隧道延迟与连接方式，跟卡片一致
  latency: string = '—';
  via: string = '中继';

  constructor(name: string, ip: string, online: boolean) {
    this.name = name;
    this.ip = ip;
    this.online = online;
  }
}

// 点设备名弹出的简称输入框：填完保存，卡片上马上变
@CustomDialog
struct AliasDialog {
  controller: CustomDialogController;
  peerName: string = '';
  initial: string = '';
  onSave: (v: string) => void = () => {};
  @State draft: string = '';

  aboutToAppear(): void {
    this.draft = this.initial;
  }

  build() {
    Column({ space: 14 }) {
      Text('节点简称')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#111827')
        .width('100%')
      Text(this.peerName)
        .fontSize(12)
        .fontColor('#6B7280')
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      TextInput({ text: this.draft, placeholder: '留空则显示原名' })
        .height(44)
        .borderRadius(10)
        .backgroundColor('#F3F4F6')
        .onChange((v: string) => { this.draft = v; })
      Row({ space: 12 }) {
        Button('取消')
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .backgroundColor('#F3F4F6')
          .fontColor('#111827')
          .onClick(() => { this.controller.close(); })
        Button('保存')
          .layoutWeight(1)
          .height(44)
          .borderRadius(10)
          .backgroundColor('#2563EB')
          .onClick(() => {
            this.onSave(this.draft);
            this.controller.close();
          })
      }
      .width('100%')
    }
    .width('86%')
    .padding(20)
    .borderRadius(16)
    .backgroundColor(Color.White)
  }
}

@Entry
@Component
struct Index {
  @State authKey: string = '';
  @State hostname: string = 'harmony-phone';
  @State ip: string = '';
  @State lastIp: string = '';   // 上次登录拿到的节点地址，作为启动 VPN 时的兜底种子
  @State stateText: string = '未启用';
  @State peers: PeerItem[] = [];
  @State busy: boolean = false;
  @State vpnOn: boolean = false;
  @State paired: boolean = false;
  @State showKeyEditor: boolean = false;
  @State diagText: string = '';
  @State diagBusy: boolean = false;
  @State latencyBusy: boolean = false;

  private timer: number = -1;
  private aliasDialog: CustomDialogController | null = null;

  aboutToAppear(): void {
    // 卡片可能已经把 VPN 打开了：先用状态文件对齐一次，再走网卡探测
    this.vpnOn = vpnRunning(this.appDir());
    this.syncVpnState();
    this.loadPrefs();
    this.startStatusPolling();
    // 打开 App 时顺手校正一次桌面卡片（安装/异常退出后卡片可能停在旧状态）
    setTimeout(() => { this.pushCards(); }, 800);
  }

  onPageShow(): void {
    this.vpnOn = this.vpnOn || vpnRunning(this.appDir());
    this.syncVpnState();
    this.readStatus();
  }

  aboutToDisappear(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }

  private appDir(): string {
    const ctx = getContext(this) as common.UIAbilityContext;
    return ctx.getApplicationContext().filesDir;
  }

  private sharedDir(): string {
    const ctx = getContext(this) as common.UIAbilityContext;
    return ctx.filesDir + '/tailscale-ui';
  }

  private async loadPrefs(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const pref = await preferences.getPreferences(ctx, 'tailscale');
      const key = await loadAuthKey(ctx);
      const host = await pref.get('hostname', '') as string;
      const lastIp = await pref.get('lastIp', '') as string;
      if (host !== '') {
        this.hostname = host;
      }
      if (lastIp !== '') {
        this.lastIp = lastIp;
      }
      hilog.info(0x0000, TAG, 'loadPrefs keyLen=%{public}d host=%{public}s', key.length, host);
      if (key !== '') {
        this.authKey = key;
        this.paired = true;
        this.showKeyEditor = false;
      }
    } catch (e) {
      hilog.error(0x0000, TAG, 'loadPrefs failed %{public}s', (e as Error).message);
    }
  }

  private async savePrefs(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const pref = await preferences.getPreferences(ctx, 'tailscale');
      await pref.put('hostname', this.hostname);
      await pref.put('lastIp', this.lastIp);
      // Auth Key 走 HUKS 加密存储，不再写明文；空值不写，避免误删
      if (this.authKey !== '') {
        await saveAuthKey(ctx, this.authKey);
      }
      await pref.flush();
    } catch (e) {
      hilog.error(0x0000, TAG, 'savePrefs failed %{public}s', (e as Error).message);
    }
  }

  private startStatusPolling(): void {
    if (this.timer >= 0) {
      clearInterval(this.timer);
    }
    this.timer = setInterval(() => { this.readStatus(); }, 2000);
  }

  private readStatus(): void {
    // 卡片和 App 用同一个判断：状态文件 15 秒内有更新 = VPN 在跑
    const on: boolean = vpnRunning(this.appDir());
    if (on !== this.vpnOn) {
      this.vpnOn = on;
      if (!on) {
        this.ip = '';
        this.peers = [];
        this.stateText = '未启用';
      }
      this.pushCards();
    }
    if (!on) {
      return;
    }
    try {
      const path: string = this.appDir() + STATUS_FILE;
      const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(131072);
      const n = fs.readSync(f.fd, buf);
      fs.closeSync(f);
      if (n <= 0) {
        return;
      }
      const decoder = util.TextDecoder.create('utf-8');
      const text: string = decoder.decodeToString(new Uint8Array(buf.slice(0, n)));
      const st = JSON.parse(text) as StatusFile;
      const first: string = (st.ip !== undefined && st.ip !== '') ? st.ip.split(',')[0] : '';
      this.ip = (first === 'invalid IP') ? '' : first;
      if (this.ip !== '' && this.ip !== this.lastIp) {
        this.lastIp = this.ip;
        this.savePrefs();
      }
      if (st.err !== undefined && st.err !== '') {
        this.stateText = st.err;
      } else if (this.ip !== '') {
        this.stateText = '已接管全机流量';
      } else {
        this.stateText = '正在建立隧道…';
      }
      if (st.status !== undefined && st.status !== '' && st.status !== '{}') {
        this.refreshPeers(st.status, st.peerLat !== undefined ? st.peerLat : {});
      }
    } catch (e) {
      // 文件尚未生成时忽略
    }
  }

  private refreshPeers(txt: string, lat: Record<string, number>): void {
    try {
      const st = JSON.parse(txt) as StatusInfo;
      const aliases: Record<string, string> = readAliases(this.appDir());
      const list: PeerItem[] = [];
      if (st.Peer !== undefined) {
        const keys: string[] = Object.keys(st.Peer);
        for (let i = 0; i < keys.length; i++) {
          const p = st.Peer[keys[i]];
          const name: string = (p.HostName !== undefined && p.HostName !== '') ? p.HostName : keys[i];
          const ips: string[] = (p.TailscaleIPs !== undefined) ? p.TailscaleIPs : [];
          const online: boolean = (p.Online !== undefined) ? p.Online : false;
          const item = new PeerItem(name, ips.length > 0 ? ips[0] : '', online);
          const ms: number = (item.ip !== '' && lat[item.ip] !== undefined) ? lat[item.ip] : 0;
          item.latency = (online && ms > 0) ? `${ms} ms` : '—';
          item.via = (p.CurAddr !== undefined && p.CurAddr !== '') ? '直连' : '中继';
          const a: string | undefined = aliases[item.ip];
          if (a !== undefined) {
            item.alias = a;
          }
          list.push(item);
        }
      }
      this.peers = list;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'status parse failed');
    }
  }

  // 设备列表的手动测速：和卡片上的刷新走同一条请求文件
  private refreshLatency(): void {
    if (this.latencyBusy) {
      return;
    }
    this.latencyBusy = true;
    try {
      const f = fs.openSync(this.appDir() + '/refresh.req', fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.closeSync(f);
    } catch (e) {
      this.latencyBusy = false;
      return;
    }
    // VPN 扩展 2 秒内看到请求就补测一轮，3 秒后重新读状态
    setTimeout(() => {
      this.readStatus();
      this.latencyBusy = false;
    }, 3000);
  }

  // 网络诊断：UDP 可达性、NAT 类型、公网端点、默认网卡、最近 DERP
  private runDiag(): void {
    if (this.diagBusy) {
      return;
    }
    this.diagBusy = true;
    this.diagText = '检测中…最多 8 秒';
    // 先让界面把"检测中"画出来，再跑阻塞的原生探测
    setTimeout(() => {
      try {
        const raw: string = tsNative.netdiag();
        const d = JSON.parse(raw) as DiagResult;
        const lines: string[] = [];
        lines.push(`UDP：${d.udp === true ? '可用' : '不通'}`);
        lines.push(`IPv4：${d.ipv4 === true ? '有' : '无'}    IPv6：${d.ipv6 === true ? '有' : '无'}`);
        if (d.udp === true && d.measured === true) {
          lines.push(d.mappingVaries === true
            ? 'NAT：端口随目的地变化（硬 NAT，容易走中继）'
            : 'NAT：端口稳定（容易直连）');
        } else {
          lines.push('NAT：未测出（UDP 不通或 STUN 无响应）');
        }
        lines.push(`公网端点：${d.endpoint !== undefined && d.endpoint !== '' ? d.endpoint : '—'}`);
        lines.push(`默认网卡：${d.iface !== undefined && d.iface !== '' ? d.iface : '—'}`);
        if (d.derp !== undefined && d.derp !== null && d.derp.length > 0) {
          const parts: string[] = [];
          for (let i = 0; i < d.derp.length; i++) {
            parts.push(`${d.derp[i].name} ${d.derp[i].ms}ms`);
          }
          lines.push('DERP 最近：' + parts.join(' · '));
        }
        this.diagText = lines.join('\n');
      } catch (e) {
        this.diagText = '检测失败：' + (e as Error).message;
      }
      this.diagBusy = false;
    }, 120);
  }

  // 点设备行：弹框输入简称
  private editAlias(p: PeerItem): void {
    this.aliasDialog = new CustomDialogController({
      builder: AliasDialog({
        peerName: p.name,
        initial: p.alias,
        onSave: (v: string) => { this.setAlias(p.ip, v); }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    this.aliasDialog.open();
  }

  // 设置节点简称：写文件后立刻推一次卡片，卡片上的名字马上变
  private setAlias(ip: string, v: string): void {
    if (ip === '') {
      return;
    }
    const val: string = v.trim();
    for (let i = 0; i < this.peers.length; i++) {
      if (this.peers[i].ip === ip) {
        this.peers[i].alias = val;
      }
    }
    const map: Record<string, string> = {};
    for (let i = 0; i < this.peers.length; i++) {
      if (this.peers[i].alias !== '') {
        map[this.peers[i].ip] = this.peers[i].alias;
      }
    }
    writeAliases(this.appDir(), map);
    // 不整体重建列表：TextInput 正在输入时重建会丢焦点，
    // 设备列表下一次 2 秒轮询会自己刷成简称
    this.pushCards();
  }

  private syncVpnState(): void {
    connection.getAllNets().then((nets: connection.NetHandle[]) => {
      if (nets.length === 0) {
        return;
      }
      let pending: number = nets.length;
      let found: boolean = false;
      for (let i = 0; i < nets.length; i++) {
        connection.getNetCapabilities(nets[i]).then((caps: connection.NetCapabilities) => {
          if (caps.bearerTypes !== undefined &&
              caps.bearerTypes.indexOf(connection.NetBearType.BEARER_VPN) >= 0) {
            found = true;
          }
          pending--;
          if (pending === 0) {
            this.vpnOn = found;
          }
        }).catch(() => {
          pending--;
          if (pending === 0) {
            this.vpnOn = found;
          }
        });
      }
    }).catch(() => {});
  }

  private vpnWant(): Want {
    return {
      bundleName: 'com.ronnie.harmonytailscale',
      abilityName: 'VpnExtAbility',
      parameters: {
        // 只是兜底种子；扩展会用无 TUN 的临时实例探出真实地址后再建 VPN
        address: this.lastIp !== '' ? this.lastIp : this.ip,
        mtu: '1280',
        hostname: this.hostname,
        authKey: this.authKey,
        controlURL: '',
        dir: this.sharedDir()
      }
    };
  }

  private bindKey(): void {
    if (this.authKey === '') {
      return;
    }
    this.savePrefs();
    this.paired = true;
    this.showKeyEditor = false;
    this.stateText = this.vpnOn ? this.stateText : '未启用';
  }

  // App 内开关后主动推一下桌面卡片，不用等卡片自己刷新
  private pushCards(): void {
    try {
      const d: CardData = buildCardData(this.appDir() + STATUS_FILE);
      const ids: string[] = readFormIds(this.appDir());
      for (let i = 0; i < ids.length; i++) {
        formProvider.updateForm(ids[i], formBindingData.createFormBindingData(toFormData(d))).catch(() => {});
      }
    } catch (e) {
    }
  }

  private enableVpn(): void {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.stateText = '正在启用…';
    vpnExtension.startVpnExtensionAbility(this.vpnWant()).then(() => {
      this.vpnOn = true;
      this.busy = false;
      this.stateText = '正在建立隧道…';
      this.pushCards();
    }).catch((e: Error) => {
      this.busy = false;
      this.vpnOn = false;
      this.stateText = '启动失败：' + e.message;
      this.pushCards();
    });
  }

  private stopVpn(): void {
    vpnExtension.stopVpnExtensionAbility(this.vpnWant()).then(() => {
      try {
        fs.unlinkSync(this.appDir() + STATUS_FILE);
      } catch (e) {
      }
      this.vpnOn = false;
      this.ip = '';
      this.peers = [];
      this.stateText = '未启用';
      this.pushCards();
    }).catch((e: Error) => {
      this.stateText = '关闭失败：' + e.message;
      this.pushCards();
    });
  }

  private toggleVpn(): void {
    if (this.vpnOn) {
      this.getUIContext().showAlertDialog({
        title: '关闭系统 VPN',
        message: '关闭后，手机其它应用的流量将不再经 tailnet 转发。',
        primaryButton: {
          value: '取消',
          action: () => {}
        },
        secondaryButton: {
          value: '关闭',
          fontColor: '#B91C1C',
          action: () => { this.stopVpn(); }
        }
      });
      return;
    }
    if (!this.paired || this.authKey === '') {
      this.showKeyEditor = true;
      this.paired = false;
      return;
    }
    this.enableVpn();
  }

  @Builder
  field(label: string, placeholder: string, isSecret: boolean) {
    Column({ space: 6 }) {
      Text(label).fontSize(13).fontColor('#6B7280').width('100%')
      if (isSecret) {
        TextInput({ placeholder: placeholder, text: this.authKey })
          .type(InputType.Password)
          .height(48)
          .borderRadius(10)
          .backgroundColor('#F3F4F6')
          .onChange((v: string) => { this.authKey = v; })
      } else {
        TextInput({ placeholder: placeholder, text: this.hostname })
          .height(48)
          .borderRadius(10)
          .backgroundColor('#F3F4F6')
          .onChange((v: string) => { this.hostname = v; })
      }
    }
    .width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 18 }) {
        Row() {
          Column({ space: 4 }) {
            Text('HarmonyTail').fontSize(28).fontWeight(FontWeight.Bold).fontColor('#111827')
          }
          .alignItems(HorizontalAlign.Start)
          Blank()
          Text('v1.0.0').fontSize(13).fontColor('#9CA3AF')
        }
        .width('100%')
        .alignItems(VerticalAlign.Top)
        .margin({ top: 12 })

        Column({ space: 14 }) {
          if (!this.paired || this.showKeyEditor) {
            this.field('Auth Key', 'tskey-auth-...', true)
          } else {
            Row() {
              Text('账号已绑定').fontSize(13).fontColor('#6B7280')
              Blank()
              Text('更新 Key')
                .fontSize(13)
                .fontColor('#2563EB')
                .onClick(() => {
                  this.showKeyEditor = true;
                  this.paired = false;
                  this.authKey = '';
                })
            }
            .width('100%')
            .height(28)
          }
          this.field('设备名', 'harmony-phone', false)

          if (!this.paired || this.showKeyEditor) {
            Button('绑定')
              .width('100%')
              .height(48)
              .borderRadius(12)
              .backgroundColor('#2563EB')
              .onClick(() => { this.bindKey(); })
          }
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor(Color.White)

        Column({ space: 8 }) {
          Row() {
            Text('状态').fontSize(13).fontColor('#6B7280')
            Blank()
            Text(this.stateText).fontSize(13).fontColor('#111827')
          }.width('100%')
          Row() {
            Text('tailnet IP').fontSize(13).fontColor('#6B7280')
            Blank()
            Text(this.ip === '' ? '—' : this.ip).fontSize(13).fontColor('#111827')
          }.width('100%')
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor(Color.White)

        Column({ space: 10 }) {
          Row() {
            Text('网络诊断').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#111827')
            Blank()
            Text(this.diagBusy ? '检测中…' : '开始检测')
              .fontSize(13)
              .fontColor(this.diagBusy ? '#9CA3AF' : '#2563EB')
              .onClick(() => { this.runDiag(); })
          }
          .width('100%')
          if (this.diagText !== '') {
            Text(this.diagText)
              .fontSize(12)
              .fontColor('#4B5563')
              .lineHeight(19)
              .width('100%')
          }
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor(Color.White)

        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Text('设备').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#111827')
            Blank()
            Text(this.latencyBusy ? '测速中…' : '刷新')
              .fontSize(13)
              .fontColor(this.latencyBusy ? '#9CA3AF' : '#2563EB')
              .onClick(() => { this.refreshLatency(); })
            Text(this.peers.length.toString()).fontSize(13).fontColor('#6B7280')
          }.width('100%')

          if (this.peers.length === 0) {
            Text('暂无设备').fontSize(13).fontColor('#9CA3AF').width('100%')
          } else {
            ForEach(this.peers, (p: PeerItem) => {
              Row({ space: 10 }) {
                Circle({ width: 8, height: 8 }).fill(p.online ? '#10B981' : '#D1D5DB')
                Column({ space: 2 }) {
                  Text(p.alias !== '' ? p.alias : p.name)
                    .fontSize(14)
                    .fontColor('#111827')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(p.ip).fontSize(11).fontColor('#9CA3AF')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                // 连接方式：直连绿字、中继灰字
                Text(p.via)
                  .fontSize(10)
                  .fontColor(p.via === '直连' ? '#10B981' : '#6B7280')
                  .backgroundColor('#F3F4F6')
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .borderRadius(4)
                Text(p.latency)
                  .fontSize(12)
                  .fontColor('#6B7280')
                  .width(54)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .height(52)
              .onClick(() => { this.editAlias(p); })
            }, (p: PeerItem) => `${p.name}|${p.ip}|${p.online}|${p.latency}|${p.via}|${p.alias}`)
          }
        }
        .width('100%')
        .padding(16)
        .borderRadius(16)
        .backgroundColor(Color.White)

        Button(this.vpnOn ? '关闭系统 VPN' : '启用系统 VPN（接管全机流量）')
          .width('100%')
          .height(52)
          .borderRadius(14)
          .backgroundColor(this.vpnOn ? '#B91C1C' : '#111827')
          .onClick(() => { this.toggleVpn(); })
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 12, bottom: 24 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F7F8FA')
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }
}

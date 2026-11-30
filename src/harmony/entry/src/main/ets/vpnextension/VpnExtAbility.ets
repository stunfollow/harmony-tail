// VpnExtensionAbility：用系统 VPN Kit 建立 TUN，并把 fd 交给 Go 侧的 tailnet 内核。
//
// 流程：
//   1. UI 调用 vpnExtension.startVpnExtensionAbility(want)，参数里带上 tailnet 地址等；
//   2. 本扩展先用一个「无 TUN」的临时 tsnet 探出本节点真实的 tailnet IP；
//   3. 用这个 IP 创建 VpnConnection，系统返回 TUN fd；
//   4. fd 交给 libtailscale.so 的 startVpn()，由 tsnet 接管该 TUN 收发。
//
// 第 2 步不能省：vNIC 的地址必须是节点真实的 100.x 地址。写死一个占位地址时，
// 入站包会因目的地址不是本机而被内核丢弃，出站包的源地址对端也不认，
// 表现就是「tailscale ping 通、业务流量两头都不通」。
//
// 注意：不要申请 ohos.permission.MANAGE_VPN（system_basic 受限权限，需要 AGC 审核）。
// type: "vpn" 的扩展在首次启动时由系统弹窗向用户授权，普通应用的普通权限即可。
import VpnExtensionAbility from '@ohos.app.ability.VpnExtensionAbility';
import vpnExtension from '@ohos.net.vpnExtension';
import connection from '@ohos.net.connection';
import Want from '@ohos.app.ability.Want';
import hilog from '@ohos.hilog';
import fs from '@ohos.file.fs';
import formProvider from '@ohos.app.form.formProvider';
import formBindingData from '@ohos.app.form.formBindingData';
import * as tsNative from 'libtailscale.so';
import { buildCardData, readFormIds, CardData, toFormData } from '../common/carddata';

const TAG: string = 'VpnExtAbility';
// 兜底地址：探测失败且没有缓存时才用，此时数据面大概率不通，但至少能起隧道。
const FALLBACK_IP: string = '100.64.0.1';

interface ProbeResult {
  done: boolean;
  ip: string;
  err: string;
}

function param(want: Want, key: string, def: string): string {
  const p = want.parameters;
  if (p === undefined) {
    return def;
  }
  const v: Object | undefined = p[key];
  if (typeof v === 'string') {
    return v as string;
  }
  return def;
}

export default class VpnExtAbility extends VpnExtensionAbility {
  private conn: vpnExtension.VpnConnection | null = null;
  private sd: number = -1;
  private timer: number = -1;
  private pingTimer: number = -1;
  private pingMs: number = 0;
  // 连续失败次数：偶发一次超时不清空延迟显示
  private pingFails: number = 0;
  // 每个节点的隧道延迟（ip -> ms），写进状态文件给卡片显示
  private peerLat: Record<string, number> = {};
  // 网络变化监听：Wi-Fi ↔ 蜂窝切换后要重新绑定 socket
  private netConn: connection.NetConnection | null = null;
  private netDebounce: number = -1;
  private lastCardKey: string = '';
  private tunAddr: string = '';

  // 缓存上一次探测到的节点地址，探测超时（比如刚开机没网）时兜底。
  private cachePath(): string {
    return this.context.filesDir + '/tailscale/myip.txt';
  }

  private readCachedIP(): string {
    try {
      const f = fs.openSync(this.cachePath(), fs.OpenMode.READ_ONLY);
      const buf = new ArrayBuffer(64);
      const n = fs.readSync(f.fd, buf);
      fs.closeSync(f);
      if (n <= 0) {
        return '';
      }
      // 手动解一下 UTF-8/ASCII，避免多引一个 util
      const bytes = new Uint8Array(buf.slice(0, n));
      let s = '';
      for (let i = 0; i < bytes.length; i++) {
        if (bytes[i] === 0 || bytes[i] === 10 || bytes[i] === 13) {
          break;
        }
        s += String.fromCharCode(bytes[i]);
      }
      return s.trim();
    } catch (e) {
      return '';
    }
  }

  private saveCachedIP(ip: string): void {
    // mkdir 单独 try：目录已存在时 mkdirSync 会抛 "File exists"，
    // 之前把它和写文件放在一起，导致缓存 IP 永远写不进去、每次启动都跑探测实例。
    try {
      fs.mkdirSync(this.context.filesDir + '/tailscale', true);
    } catch (e) {
      // 已存在，忽略
    }
    try {
      const f = fs.openSync(this.cachePath(), fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, ip);
      fs.closeSync(f);
      hilog.info(0x0000, TAG, 'cached ip=%{public}s', ip);
    } catch (e) {
      hilog.error(0x0000, TAG, 'save ip failed %{public}s', (e as Error).message);
    }
  }

  private writeStatus(): void {
    try {
      const ips: string = this.sd >= 0 ? tsNative.getIPs(this.sd) : '';
      const ready: boolean = ips !== '' && ips.indexOf('invalid') < 0 && ips.indexOf('<nil>') < 0;
      // 节点地址变了（比如后台删节点重登）就把缓存更新掉，下次启用自动用新地址
      if (ready && this.tunAddr !== '') {
        const cur: string = ips.split(',')[0];
        if (cur !== '' && cur !== this.tunAddr) {
          this.saveCachedIP(cur);
        }
      }
      const st: string = ready ? tsNative.status(this.sd) : '';
      const err: string = this.sd >= 0 ? tsNative.errmsg(this.sd) : '';
      const tun: string = tsNative.tunStats();
      // 诊断窗口开大一点：查直连时要看 magicsock/disco 的完整过程，4KB 不够
      const diag: string = tsNative.diag(this.context.filesDir + '/tailscale', 16384);
      const payload: string = JSON.stringify({
        ip: ips,
        status: st,
        err: err,
        addr: this.tunAddr,   // vNIC 上实际配置的地址，用于核对是否与 ip 一致
        tun: tun,             // TUN 收发计数，rdPkts=0 说明出站没走进来
        diag: diag,           // tsnet 内部日志尾部，真机排查用
        pingMs: this.pingMs,  // 到首个在线节点的隧道延迟，卡片上显示的 ms
        peerLat: this.peerLat, // 每个节点的延迟：卡片按节点逐个显示
        ts: Date.now()
      });
      const path: string = this.context.getApplicationContext().filesDir + '/ts-status.json';
      const f = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, payload);
      fs.closeSync(f);
      this.pushCard();
    } catch (e) {
      hilog.error(0x0000, TAG, 'writeStatus failed %{public}s', (e as Error).message);
    }
  }

  // 状态变化时主动刷新桌面卡片。没有变化就不刷，避免卡片每 2 秒重绘。
  private pushCard(): void {
    try {
      const d: CardData = buildCardData(this.context.getApplicationContext().filesDir + '/ts-status.json');
      // key 必须覆盖卡片上显示的全部字段：名称、每行延迟、直连/中继。
      // 只比 light/peers/最小延迟的话，行内数字和标签会在最小延迟不变时冻结。
      let rows: string = '';
      for (let i = 0; i < d.list.length; i++) {
        rows += `${d.list[i].name}:${d.list[i].latency}:${d.list[i].via},`;
      }
      const key: string = `${d.light}|${d.peers}|${d.latency}|${rows}`;
      if (key === this.lastCardKey) {
        return;
      }
      this.lastCardKey = key;
      const ids: string[] = readFormIds(this.context.getApplicationContext().filesDir);
      for (let i = 0; i < ids.length; i++) {
        formProvider.updateForm(ids[i], formBindingData.createFormBindingData(toFormData(d))).catch(() => {});
      }
    } catch (e) {
    }
  }

  // 跑一轮并发延迟探测，结果写进 peerLat
  private pingOnce(): void {
    if (this.sd < 0) {
      return;
    }
    const ips: string[] = this.pickPeerIPs(8);
    if (ips.length === 0) {
      hilog.info(0x0000, TAG, 'ping skipped: no online peer');
      return;
    }
    try {
      const res: string = tsNative.pingAll(this.sd, ips.join(','));
      const obj = JSON.parse(res) as Record<string, number>;
      const out: Record<string, number> = {};
      let min: number = 0;
      const keys: string[] = Object.keys(obj);
      for (let i = 0; i < keys.length; i++) {
        const ms: number = Number(obj[keys[i]]);
        if (ms > 0) {
          out[keys[i]] = ms;
          if (min === 0 || ms < min) {
            min = ms;
          }
        }
      }
      // 一个都没测通时先保留上一轮结果，避免卡片数字整体闪成 "—"；
      // 但连续 3 轮全失败必须清空，否则卡片的数字会一直是过期的假数据。
      this.pingFails = min > 0 ? 0 : this.pingFails + 1;
      if (min > 0) {
        this.peerLat = out;
        this.pingMs = min;
      } else if (this.pingFails >= 3) {
        this.peerLat = {};
        this.pingMs = 0;
      }
      hilog.info(0x0000, TAG, 'pingAll %{public}d/%{public}d ok min=%{public}d',
        keys.length, ips.length, min);
    } catch (e) {
      hilog.error(0x0000, TAG, 'pingAll failed %{public}s', (e as Error).message);
    }
  }

  // 连上后先密集测（每 3 秒，最多 60 秒），拿到延迟后转 15 秒一次。
  private startPingLoop(): void {
    let fast: number = 0;
    const tick = (): void => {
      this.pingOnce();
      fast++;
      if (fast === 20 && this.pingTimer >= 0) {
        // 前 60 秒密集探测结束，转常规频率
        clearInterval(this.pingTimer);
        this.pingTimer = setInterval(tick, 15000);
      }
    };
    tick();
    this.pingTimer = setInterval(tick, 3000);
  }

  // 卡片上点刷新时，卡片扩展会写一个 refresh.req 文件，这里看到就立刻重测一轮
  private takeRefreshRequest(): boolean {
    const path: string = this.context.getApplicationContext().filesDir + '/refresh.req';
    try {
      fs.accessSync(path);
      fs.unlinkSync(path);
      hilog.info(0x0000, TAG, 'manual refresh requested');
      return true;
    } catch (e) {
      return false;
    }
  }

  // 挑延迟探测目标：先试上次成功的节点，再补几个在线节点。
  // 只挑一个的话，正好挑到握手不稳的节点就会一直显示 "—"。
  private pickPeerIPs(limit: number): string[] {
    const out: string[] = [];
    try {
      const st: string = tsNative.status(this.sd);
      const obj = JSON.parse(st) as Record<string, Object>;
      const peers = obj['Peer'] as Record<string, Object> | undefined;
      if (peers === undefined) {
        return out;
      }
      const keys: string[] = Object.keys(peers);
      const online: string[] = [];
      for (let i = 0; i < keys.length; i++) {
        const p = peers[keys[i]] as Record<string, Object>;
        if (p['Online'] === true) {
          const ips = p['TailscaleIPs'] as string[] | undefined;
          if (ips !== undefined && ips.length > 0) {
            online.push(ips[0]);
          }
        }
      }
      for (let i = 0; i < online.length && out.length < limit; i++) {
        if (out.indexOf(online[i]) < 0) {
          out.push(online[i]);
        }
      }
    } catch (e) {
    }
    return out;
  }

  // 网络切换（Wi-Fi↔蜂窝、IP 变更）后重新绑定：不重建 server，保持 node key/disco key
  private watchNetwork(): void {
    try {
      this.netConn = connection.createNetConnection();
      const onChange = (tag: string): void => {
        hilog.info(0x0000, TAG, 'network event: %{public}s', tag);
        // 切换时系统会连着发好几个事件，去抖 1.5 秒只重绑一次
        if (this.netDebounce >= 0) {
          clearTimeout(this.netDebounce);
        }
        this.netDebounce = setTimeout(() => {
          this.netDebounce = -1;
          if (this.sd >= 0) {
            const r: number = tsNative.rebind(this.sd);
            hilog.info(0x0000, TAG, 'rebind result=%{public}d', r);
          }
        }, 1500);
      };
      this.netConn.on('netAvailable', (h: connection.NetHandle) => { onChange('available'); });
      this.netConn.on('netLost', (h: connection.NetHandle) => { onChange('lost'); });
      this.netConn.on('netCapabilitiesChange', (info: connection.NetCapabilityInfo) => { onChange('caps'); });
      this.netConn.register((err) => {
        if (err) {
          hilog.error(0x0000, TAG, 'net watch register failed: %{public}s', JSON.stringify(err));
        }
      });
    } catch (e) {
      hilog.error(0x0000, TAG, 'watchNetwork failed: %{public}s', (e as Error).message);
    }
  }

  onCreate(want: Want): void {
    this.watchNetwork();
    const seedAddr: string = param(want, 'address', '');
    const mtu: number = Number(param(want, 'mtu', '1280'));
    const hostname: string = param(want, 'hostname', 'harmony-phone');
    const authKey: string = param(want, 'authKey', '');
    const controlURL: string = param(want, 'controlURL', '');
    hilog.info(0x0000, TAG, 'onCreate mtu=%{public}d seed=%{public}s', mtu, seedAddr);

    // 探测要联网，可能要一两秒。放到 onCreate 返回之后做，避免拖慢生命周期回调。
    setTimeout(() => {
      this.bootstrap(seedAddr, mtu, hostname, authKey, controlURL);
    }, 0);
  }

  private bootstrap(seedAddr: string, mtu: number, hostname: string, authKey: string, controlURL: string): void {
    const dir: string = this.context.filesDir + '/tailscale';

    // 1) 已知地址就直接用，不再起探测实例。
    //    同一进程里先后起两个 tsnet 会让正式实例收不到 DERP 入站包（只出不进），
    //    所以只有「完全不知道地址」的首次启动才探测。
    const cached: string = this.readCachedIP();
    const known: string = cached !== '' ? cached : seedAddr;
    if (known !== '') {
      hilog.info(0x0000, TAG, 'use known address %{public}s', known);
      this.startWithAddress(known, seedAddr, mtu, hostname, authKey, controlURL);
      return;
    }

    // 2) 首次启动：后台探测真实 tailnet IP。
    //    探测在 Go 侧协程里跑，这里只轮询，不能同步等待——
    //    堵住扩展的 JS 线程会被系统判 command ability timeout。
    try {
      tsNative.probeStart(dir, hostname, authKey, controlURL);
    } catch (e) {
      hilog.error(0x0000, TAG, 'probeStart failed %{public}s', (e as Error).message);
    }
    this.pollProbe(0, seedAddr, mtu, hostname, authKey, controlURL);
  }

  private pollProbe(waited: number, seedAddr: string, mtu: number, hostname: string,
                    authKey: string, controlURL: string): void {
    let r: ProbeResult = { done: false, ip: '', err: '' };
    try {
      r = JSON.parse(tsNative.probePoll()) as ProbeResult;
    } catch (e) {
      hilog.warn(0x0000, TAG, 'probePoll parse failed');
    }
    if (!r.done && waited < 40000) {
      setTimeout(() => {
        this.pollProbe(waited + 250, seedAddr, mtu, hostname, authKey, controlURL);
      }, 250);
      return;
    }
    hilog.info(0x0000, TAG, 'probe done ip=%{public}s err=%{public}s', r.ip, r.err);
    this.startWithAddress(r.ip, seedAddr, mtu, hostname, authKey, controlURL);
  }

  private startWithAddress(probed: string, seedAddr: string, mtu: number, hostname: string,
                           authKey: string, controlURL: string): void {
    const dir: string = this.context.filesDir + '/tailscale';
    let addr: string = probed;
    if (addr !== '') {
      this.saveCachedIP(addr);
    } else {
      addr = this.readCachedIP();
    }
    if (addr === '' && seedAddr !== '') {
      addr = seedAddr;
    }
    if (addr === '') {
      addr = FALLBACK_IP;
    }
    this.tunAddr = addr;
    hilog.info(0x0000, TAG, 'vNIC address=%{public}s', addr);

    // 2) 用真实地址建 TUN
    this.conn = vpnExtension.createVpnConnection(this.context);

    // 100.64.0.0/10 是 Tailscale 使用的 CGNAT 网段
    const netAddr: connection.NetAddress = { address: addr, family: 1 };
    const link: connection.LinkAddress = { address: netAddr, prefixLength: 32 };
    const dest: connection.NetAddress = { address: '100.64.0.0', family: 1 };
    const destLink: connection.LinkAddress = { address: dest, prefixLength: 10 };
    // 系统实际创建的 vNIC 名字是 vpn-tun；这里必须和它一致，路由才会落到 VPN 网络里。
    const route: connection.RouteInfo = {
      interface: 'vpn-tun',
      destination: destLink,
      gateway: netAddr,
      hasGateway: false,
      isDefaultRoute: false
    };

    const config: vpnExtension.VpnConfig = {
      addresses: [link],
      routes: [route],
      // 不接管 DNS：tsnet 在沙箱里读不到上游 DNS，配 100.100.100.100 会让全机解析全部 SERVFAIL。
      // MagicDNS 暂不可用，用 100.x 地址直连即可。
      mtu: mtu,
      isIPv4Accepted: true,
      isIPv6Accepted: false,
      isBlocking: false
    };

    this.conn.create(config).then((fd: number) => {
      hilog.info(0x0000, TAG, 'TUN fd=%{public}d addr=%{public}s', fd, addr);
      // 状态目录放在扩展自己的沙箱里；authKey 只在内存中使用，不落盘
      this.sd = tsNative.startVpn(fd, mtu, dir, hostname, authKey, controlURL);
      hilog.info(0x0000, TAG, 'startVpn sd=%{public}d', this.sd);
      // 1.5 秒就写第一份状态，让卡片尽快从"连接中"走到真实状态
      setTimeout(() => {
        this.writeStatus();
        this.timer = setInterval(() => {
          // 卡片点了刷新：先补一轮延迟测试，再把新数据推回卡片
          if (this.takeRefreshRequest()) {
            this.pingOnce();
            // 手动刷新：强制推一次，即使数字没变也让转圈结束、界面确认收到
            this.lastCardKey = '';
          }
          this.writeStatus();
        }, 2000);
        this.startPingLoop();
      }, 1500);
    }).catch((e: Error) => {
      hilog.error(0x0000, TAG, 'create VpnConnection failed: %{public}s', e.message);
    });
  }

  onDestroy(): void {
    hilog.info(0x0000, TAG, 'onDestroy');
    if (this.netDebounce >= 0) {
      clearTimeout(this.netDebounce);
      this.netDebounce = -1;
    }
    if (this.netConn !== null) {
      this.netConn.unregister(() => {});
      this.netConn = null;
    }
    if (this.timer >= 0) {
      clearInterval(this.timer);
      this.timer = -1;
    }
    if (this.pingTimer >= 0) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
    if (this.sd >= 0) {
      tsNative.stopVpn();
      this.sd = -1;
    }
    if (this.conn !== null) {
      this.conn.destroy();
      this.conn = null;
    }
    // 扩展被销毁（用户关 VPN / App 退出 / 系统回收）后，状态文件已经过期。
    // 删掉它并把"未连接"推给卡片，否则卡片会停在最后一次的绿色快照，
    // 出现「VPN 已关闭但卡片仍显示已连接」。
    try {
      const dir: string = this.context.getApplicationContext().filesDir;
      fs.unlinkSync(dir + '/ts-status.json');
      this.lastCardKey = '';
      this.pushCard();
    } catch (e) {
    }
  }
}

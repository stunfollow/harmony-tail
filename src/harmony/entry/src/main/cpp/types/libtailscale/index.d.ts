// libtailscale.so 的 ArkTS 类型声明（与 NAPI 具名导出一致）

export const createServer: () => number;
export const setDir: (sd: number, dir: string) => number;
export const setHostname: (sd: number, name: string) => number;
export const setAuthKey: (sd: number, key: string) => number;
export const setControlURL: (sd: number, url: string) => number;
export const start: (sd: number) => number;
export const startAsync: (sd: number) => number;
export const up: (sd: number) => number;
export const getIPs: (sd: number) => string;
export const status: (sd: number) => string;
export const errmsg: (sd: number) => string;
export const close: (sd: number) => number;
export const startVpn: (fd: number, mtu: number, dir: string, hostname: string, authKey: string, controlURL: string) => number;
export const stopVpn: () => number;
// 后台探测本节点真实的 tailnet IPv4：probeStart 立即返回，probePoll 轮询结果。
// probePoll 返回 JSON：{"done":bool,"ip":"100.x.x.x","err":""}
export const probeStart: (dir: string, hostname: string, authKey: string, controlURL: string) => number;
export const probePoll: () => string;
// TUN 收发计数 JSON：rdPkts/rdBytes（出站读）、wrPkts/wrBytes（入站写）、rdErr/wrErr
export const tunStats: () => string;
// 读取沙箱内 ts-diag.log 的尾部（最多 n 字节）
export const diag: (dir: string, n: number) => string;
// 隧道层延迟：ping(sd, ip) 返回毫秒，失败返回 -1
export const ping: (sd: number, ip: string) => number;
// 并发探测多个节点：pingAll(sd, "ip1,ip2") 返回 JSON {"100.x":123}，没测通的不出现
export const pingAll: (sd: number, ips: string) => string;
// 网络切换后重新绑定 socket + 重新 STUN（localapi debug?action=rebind/restun）
export const rebind: (sd: number) => number;
// 网络诊断 JSON：udp/ipv4/ipv6/mappingVaries/endpoint/iface/derp[]
export const netdiag: () => string;

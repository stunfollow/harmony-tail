// 网络诊断：给 App 里的"网络诊断"页提供数据。
//
// 报告里缺的几项（UDP 是否可用、NAT 是否随目的地变端口、公网端点、
// 默认出口网卡、各 DERP 区域延迟）在这里自测，不依赖官方 netcheck。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/netip"
	"sort"
	"strings"
	"sync"
	"time"

	napi "github.com/Xinlong-Wu/ohos-napi"
	"github.com/Xinlong-Wu/ohos-napi/entry"
)

func init() {
	entry.Export("rebind", jsRebind)
	entry.Export("netdiag", jsNetdiag)
}

// jsRebind(sd) 让 tsnet 重新绑定 socket、重新做 STUN。
// 对应 localapi 的 debug?action=rebind / restun。
func jsRebind(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 1 {
		return retInt(env, -1)
	}
	sd := C.int(num(a[0], env))
	servers.mu.Lock()
	s := servers.m[sd]
	servers.mu.Unlock()
	if s == nil {
		return retInt(env, -1)
	}
	// 先把默认出口网卡刷新一遍，再让 magicsock 重绑
	refreshDefaultRoute()
	lc, err := s.s.LocalClient()
	if err != nil {
		return retInt(env, -1)
	}
	for _, action := range []string{"rebind", "restun"} {
		req, err := http.NewRequest("POST", "http://local-tailscaled.sock/localapi/v0/debug",
			strings.NewReader("action="+action))
		if err != nil {
			return retInt(env, -1)
		}
		req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		res, err := lc.DoLocalRequest(req)
		if err != nil {
			return retInt(env, -1)
		}
		io.Copy(io.Discard, res.Body)
		res.Body.Close()
	}
	return retInt(env, 0)
}

// jsNetdiag() 返回诊断 JSON，最多跑几秒。
func jsNetdiag(env napi.Env, info napi.CallbackInfo) napi.Value {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	type stunOut struct {
		ip   netip.AddrPort
		ok   bool
	}

	// 两个不同目的地的 STUN：端口是否随目的地变化 = 对称 NAT（硬 NAT）
	var a1, a2 stunOut
	var wg sync.WaitGroup
	wg.Add(2)
	go func() { defer wg.Done(); if ip, err := stunQuery(ctx, "stun.cloudflare.com:3478", "udp4"); err == nil { a1 = stunOut{ip, true} } }()
	go func() { defer wg.Done(); if ip, err := stunQuery(ctx, "stun.l.google.com:19302", "udp4"); err == nil { a2 = stunOut{ip, true} } }()

	// IPv6 粗略探测：能对公网 v6 地址完成 STUN 才算可用
	ipv6 := false
	wg.Add(1)
	go func() { defer wg.Done(); if _, err := stunQuery(ctx, "stun.cloudflare.com:3478", "udp6"); err == nil { ipv6 = true } }()

	derp := derpLatencies(ctx, 5)
	wg.Wait()

	mappingVaries := false
	endpoint := ""
	if a1.ok && a2.ok {
		mappingVaries = a1.ip.Port() != a2.ip.Port() || a1.ip.Addr() != a2.ip.Addr()
		endpoint = a1.ip.String()
	} else if a1.ok {
		endpoint = a1.ip.String()
	} else if a2.ok {
		endpoint = a2.ip.String()
	}

	out := map[string]interface{}{
		"udp":           a1.ok || a2.ok,
		"ipv4":          a1.ok || a2.ok,
		"ipv6":          ipv6,
		"mappingVaries": mappingVaries,
		"measured":      a1.ok && a2.ok,
		"endpoint":      endpoint,
		"iface":         detectDefaultInterface(),
		"derp":          derp,
		"ts":            time.Now().UnixMilli(),
	}
	b, err := json.Marshal(out)
	if err != nil {
		return retStr(env, "{}")
	}
	return retStr(env, string(b))
}

type derpItem struct {
	Name string `json:"name"`
	Ms   int64  `json:"ms"`
}

// derpLatencies 拉官方 derpmap，对每个区域的首个节点做一次 TCP 443 握手测 RTT
func derpLatencies(ctx context.Context, topN int) []derpItem {
	type dmNode struct {
		HostName string `json:"hostName"`
	}
	type dmRegion struct {
		RegionCode string   `json:"regionCode"`
		Nodes      []dmNode `json:"nodes"`
	}
	type dmDoc struct {
		Regions map[string]dmRegion `json:"Regions"`
	}

	var doc dmDoc
	req, err := http.NewRequestWithContext(ctx, "GET", "https://controlplane.tailscale.com/derpmap/default", nil)
	if err != nil {
		return nil
	}
	cli := &http.Client{Timeout: 2500 * time.Millisecond}
	res, err := cli.Do(req)
	if err != nil {
		return nil
	}
	defer res.Body.Close()
	if err := json.NewDecoder(res.Body).Decode(&doc); err != nil {
		return nil
	}

	var mu sync.Mutex
	items := make([]derpItem, 0)
	var wg sync.WaitGroup
	for _, r := range doc.Regions {
		if len(r.Nodes) == 0 || r.Nodes[0].HostName == "" {
			continue
		}
		host := r.Nodes[0].HostName
		name := r.RegionCode
		if name == "" {
			name = host
		}
		wg.Add(1)
		go func(name, host string) {
			defer wg.Done()
			start := time.Now()
			c, err := net.DialTimeout("tcp", net.JoinHostPort(host, "443"), 1200*time.Millisecond)
			if err != nil {
				return
			}
			c.Close()
			mu.Lock()
			items = append(items, derpItem{Name: name, Ms: time.Since(start).Milliseconds()})
			mu.Unlock()
		}(name, host)
	}
	wg.Wait()
	sort.Slice(items, func(i, j int) bool { return items[i].Ms < items[j].Ms })
	if len(items) > topN {
		items = items[:topN]
	}
	return items
}

// stunQuery 发一个最简 STUN Binding 请求，解析 XOR-MAPPED-ADDRESS
func stunQuery(ctx context.Context, server, network string) (netip.AddrPort, error) {
	d := net.Dialer{Timeout: 1200 * time.Millisecond}
	conn, err := d.DialContext(ctx, network, server)
	if err != nil {
		return netip.AddrPort{}, err
	}
	defer conn.Close()
	deadline := time.Now().Add(1200 * time.Millisecond)
	conn.SetDeadline(deadline)

	req := make([]byte, 20)
	binary.BigEndian.PutUint16(req[0:], 0x0001) // Binding Request
	binary.BigEndian.PutUint16(req[2:], 0)
	binary.BigEndian.PutUint32(req[4:], 0x2112A442)
	rand.Read(req[8:20])
	if _, err := conn.Write(req); err != nil {
		return netip.AddrPort{}, err
	}

	buf := make([]byte, 1500)
	for {
		n, err := conn.Read(buf)
		if err != nil {
			return netip.AddrPort{}, err
		}
		if n < 20 || binary.BigEndian.Uint16(buf[0:]) != 0x0101 {
			continue
		}
		alen := int(binary.BigEndian.Uint16(buf[2:]))
		if 20+alen > n {
			continue
		}
		off := 20
		for off+4 <= 20+alen {
			at := binary.BigEndian.Uint16(buf[off:])
			al := int(binary.BigEndian.Uint16(buf[off+2:]))
			if off+4+al > n {
				break
			}
			v := buf[off+4 : off+4+al]
			if at == 0x0020 && al >= 8 {
				fam := v[1]
				port := binary.BigEndian.Uint16(v[2:]) ^ 0x2112
				// XOR 的密钥是 magic cookie + transaction id，正好是 req[4:20]
				if fam == 0x01 && al >= 8 {
					var ip4 [4]byte
					for i := 0; i < 4; i++ {
						ip4[i] = v[4+i] ^ req[4+i]
					}
					return netip.AddrPortFrom(netip.AddrFrom4(ip4), port), nil
				}
				if fam == 0x02 && al >= 20 {
					var ip6 [16]byte
					for i := 0; i < 16; i++ {
						ip6[i] = v[4+i] ^ req[4+i]
					}
					return netip.AddrPortFrom(netip.AddrFrom16(ip6), port), nil
				}
			}
			next := off + 4 + al
			if al%4 != 0 {
				next += 4 - al%4
			}
			off = next
		}
	}
}

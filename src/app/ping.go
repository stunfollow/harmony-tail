// 延迟探测：卡片上显示的 "38 ms" 来自这里。
// 用 tsnet 的 LocalClient Ping 打一个在线节点，得到隧道层的往返时间。
// 不依赖系统 ICMP（鸿蒙 VPN 的 uid 策略路由会拦掉内核自己发的包）。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"net/netip"
	"strings"
	"sync"
	"time"

	napi "github.com/Xinlong-Wu/ohos-napi"
	"github.com/Xinlong-Wu/ohos-napi/entry"
	"github.com/Xinlong-Wu/tailscale-oh/tailcfg"
)

func init() {
	entry.Export("ping", jsPing)
	entry.Export("pingAll", jsPingAll)
}

// jsPing(sd, ip) 返回毫秒数；失败返回 -1。
// 调用方（VpnExtAbility）每 15 秒调一次，把结果写进 ts-status.json。
func jsPing(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 2 {
		return retInt(env, -1)
	}
	sd := C.int(num(a[0], env))
	ip := str(a[1], env)

	servers.mu.Lock()
	s := servers.m[sd]
	servers.mu.Unlock()
	if s == nil {
		return retInt(env, -1)
	}
	addr, err := netip.ParseAddr(ip)
	if err != nil {
		return retInt(env, -1)
	}
	lc, err := s.s.LocalClient()
	if err != nil {
		return retInt(env, -1)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	res, err := lc.Ping(ctx, addr, tailcfg.PingTSMP)
	if err != nil || res == nil || res.Err != "" || res.LatencySeconds <= 0 {
		return retInt(env, -1)
	}
	return retInt(env, int(res.LatencySeconds*1000))
}

// jsPingAll(sd, "ip1,ip2,...") 并发探测多个节点，返回 JSON 对象：{"100.x.x.x":123,...}
// 没测通的节点不出现在结果里。卡片要同时显示每个节点的延迟，
// 串行 ping 每个最多等 3 秒，5 个节点就要 15 秒，太慢。
func jsPingAll(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 2 {
		return retStr(env, "{}")
	}
	sd := C.int(num(a[0], env))
	raw := str(a[1], env)

	servers.mu.Lock()
	s := servers.m[sd]
	servers.mu.Unlock()
	if s == nil {
		return retStr(env, "{}")
	}
	lc, err := s.s.LocalClient()
	if err != nil {
		return retStr(env, "{}")
	}

	var targets []netip.Addr
	for _, p := range strings.Split(raw, ",") {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		if ad, err := netip.ParseAddr(p); err == nil {
			targets = append(targets, ad)
		}
	}

	var mu sync.Mutex
	out := make(map[string]int)
	var wg sync.WaitGroup
	for _, ad := range targets {
		wg.Add(1)
		go func(ad netip.Addr) {
			defer wg.Done()
			// 单节点最长 2.5 秒，和前端 3 秒一轮的节奏对齐
			ctx, cancel := context.WithTimeout(context.Background(), 2500*time.Millisecond)
			defer cancel()
			res, err := lc.Ping(ctx, ad, tailcfg.PingTSMP)
			if err != nil || res == nil || res.Err != "" || res.LatencySeconds <= 0 {
				return
			}
			mu.Lock()
			out[ad.String()] = int(res.LatencySeconds * 1000)
			mu.Unlock()
		}(ad)
	}
	wg.Wait()

	b, err := json.Marshal(out)
	if err != nil {
		return retStr(env, "{}")
	}
	return retStr(env, string(b))
}

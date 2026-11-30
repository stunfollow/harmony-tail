// VPN 启动路径：把 VpnExtension 下发的 TUN fd 交给 tsnet，使其成为系统级出口。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime/debug"
	"sync"
	"time"

	napi "github.com/Xinlong-Wu/ohos-napi"
	"github.com/Xinlong-Wu/ohos-napi/entry"
)

// appendDiag 把诊断信息写入应用沙箱，便于在真机上排查崩溃点。
// 超过 512KB 就截断重建，避免 tsnet 的日志把沙箱写满。
var diagWrites int

func appendDiag(dir, msg string) {
	if dir == "" {
		return
	}
	os.MkdirAll(dir, 0777)
	path := filepath.Join(dir, "ts-diag.log")
	diagWrites++
	if diagWrites%200 == 0 {
		if fi, err := os.Stat(path); err == nil && fi.Size() > 512*1024 {
			os.Remove(path)
		}
	}
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0644)
	if err != nil {
		return
	}
	f.WriteString(time.Now().Format("15:04:05.000") + " " + msg + "\n")
	f.Close()
}

// appendDiagTail 读取日志尾部，交给 ArkTS 塞进状态文件（沙箱文件 shell 读不到）。
func appendDiagTail(dir string, n int) string {
	if dir == "" {
		return ""
	}
	b, err := os.ReadFile(filepath.Join(dir, "ts-diag.log"))
	if err != nil {
		return ""
	}
	if len(b) > n {
		b = b[len(b)-n:]
	}
	return string(b)
}

// prepareSandboxEnv 让 tailscale 的日志/状态目录落在应用沙箱内。
// 鸿蒙应用进程的 HOME/TMPDIR 不可用，logpolicy 会因此 panic。
func prepareSandboxEnv(dir string) {
	if dir == "" {
		return
	}
	os.MkdirAll(dir, 0777)
	cache := filepath.Join(dir, "cache")
	tmp := filepath.Join(dir, "tmp")
	state := filepath.Join(dir, "state")
	os.MkdirAll(cache, 0777)
	os.MkdirAll(tmp, 0777)
	os.MkdirAll(state, 0777)
	os.Setenv("HOME", dir)
	os.Setenv("XDG_CACHE_HOME", cache)
	os.Setenv("TMPDIR", tmp)
	os.Setenv("TS_STATE_DIR", state)
}

var vpnMu sync.Mutex
var vpnSd C.int = -1

func init() {
	entry.Export("startVpn", jsStartVpn)
	entry.Export("stopVpn", jsStopVpn)
	entry.Export("startAsync", jsStartAsync)
	entry.Export("probeStart", jsProbeStart)
	entry.Export("probePoll", jsProbePoll)
	entry.Export("tunStats", jsTunStats)
	entry.Export("diag", jsDiag)
}

// jsDiag(dir, n) 返回诊断日志尾部，方便在真机上把沙箱日志带出来。
func jsDiag(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 2 {
		return retStr(env, "")
	}
	return retStr(env, appendDiagTail(str(a[0], env), num(a[1], env)))
}

// probeState 让「探测 tailnet IP」在后台跑，ArkTS 侧轮询结果。
// 不能在 onCreate 里同步跑：会堵住扩展的 JS 线程，被系统判 command ability timeout。
var probeState struct {
	mu      sync.Mutex
	running bool
	done    bool
	ip      string
	err     string
}

// runProbe 用一个「不接管 TUN」的临时 tsnet 实例完成登录，
// 问出本节点在 tailnet 里的 100.x 地址，然后把它关掉。
//
// 为什么必须先问：VPN 的 vNIC 地址必须是节点真实的 tailnet IP。
// 如果随便填一个（比如 100.64.0.1）：
//   - 入站包写进 TUN 后目的地址不是本机地址，内核直接丢；
//   - 出站包源地址变成 vNIC 地址，对端按 AllowedIPs 校验后丢掉。
//
// 结果就是「WireGuard 握手正常、tailscale ping 通，但业务流量两头都不通」。
func runProbe(dir, hostname, authKey, controlURL string, timeout time.Duration) (string, string) {
	prepareSandboxEnv(dir)

	sd := TsnetNewServer()
	servers.mu.Lock()
	s := servers.m[sd]
	servers.mu.Unlock()
	if s == nil {
		return "", "no server slot"
	}
	if dir != "" {
		s.s.Dir = dir
	}
	if hostname != "" {
		s.s.Hostname = hostname
	}
	if authKey != "" {
		s.s.AuthKey = authKey
	}
	if controlURL != "" {
		s.s.ControlURL = controlURL
	}
	s.s.Logf = func(format string, a ...any) { appendDiag(dir, fmt.Sprintf(format, a...)) }
	defer func() {
		// Start/Up 都已返回，此时 Close 一定生效，不会和正式实例抢状态文件。
		TsnetClose(sd)
		appendDiag(dir, "probe: finished")
		// 给 tsnet 一点时间把 DERP/WireGuard 会话彻底断开，
		// 否则正式实例紧接着起来时，探测实例残留的会话会让握手失败（只出不进）。
		time.Sleep(1500 * time.Millisecond)
	}()

	appendDiag(dir, "probe: start")
	if err := s.s.Start(); err != nil {
		appendDiag(dir, "probe: Start error: "+err.Error())
		return "", err.Error()
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	if _, err := s.s.Up(ctx); err != nil {
		appendDiag(dir, "probe: Up error: "+err.Error())
		// Up 超时也再看一眼，有时 netmap 已经到了但状态还没切到 Running。
	}
	if ip4, _ := s.s.TailscaleIPs(); ip4.IsValid() {
		ip := ip4.String()
		appendDiag(dir, "probe: ip="+ip)
		return ip, ""
	}
	return "", "no tailnet IP"
}

func jsProbeStart(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 4 {
		return retInt(env, -1)
	}
	probeState.mu.Lock()
	if probeState.running {
		probeState.mu.Unlock()
		return retInt(env, 0)
	}
	probeState.running = true
	probeState.done = false
	probeState.ip = ""
	probeState.err = ""
	probeState.mu.Unlock()

	dir, host, key, ctl := str(a[0], env), str(a[1], env), str(a[2], env), str(a[3], env)
	go func() {
		ip, errStr := runProbe(dir, host, key, ctl, 10*time.Second)
		probeState.mu.Lock()
		probeState.ip = ip
		probeState.err = errStr
		probeState.running = false
		probeState.done = true
		probeState.mu.Unlock()
	}()
	return retInt(env, 0)
}

func jsProbePoll(env napi.Env, info napi.CallbackInfo) napi.Value {
	probeState.mu.Lock()
	b, _ := json.Marshal(map[string]any{
		"done": probeState.done,
		"ip":   probeState.ip,
		"err":  probeState.err,
	})
	probeState.mu.Unlock()
	return retStr(env, string(b))
}

func jsTunStats(env napi.Env, info napi.CallbackInfo) napi.Value {
	return retStr(env, tunStatJSON())
}

// startVpnTun 用给定的 TUN fd 启动一个 tsnet 实例。
// 返回 sd；错误信息通过 errmsg 查询。
func startVpnTun(fd, mtu int, dir, hostname, authKey, controlURL string) C.int {
	sd := TsnetNewServer()
	servers.mu.Lock()
	s := servers.m[sd]
	servers.mu.Unlock()
	if s == nil {
		return -1
	}

	if dir != "" {
		s.s.Dir = dir
	}
	if hostname != "" {
		s.s.Hostname = hostname
	}
	if authKey != "" {
		s.s.AuthKey = authKey
	}
	if controlURL != "" {
		s.s.ControlURL = controlURL
	}
	s.s.Tun = newFDTun(fd, mtu, "tailscale0")
	// tsnet 内部日志落到沙箱，再由状态文件带出来，真机排查用。
	s.s.Logf = func(format string, a ...any) { appendDiag(dir, fmt.Sprintf(format, a...)) }

	vpnMu.Lock()
	vpnSd = sd
	vpnMu.Unlock()

	prepareSandboxEnv(dir)
	// Start 会阻塞到登录完成，必须放到后台，不能阻塞 JS 线程。
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		if err := s.s.Start(); err != nil {
			s.recErr(err)
			return
		}
		if _, err := s.s.Up(ctx); err != nil {
			s.recErr(err)
		}
	}()
	return sd
}

func jsStartVpn(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 6 {
		return retInt(env, -1)
	}
	sd := startVpnTun(num(a[0], env), num(a[1], env), str(a[2], env), str(a[3], env), str(a[4], env), str(a[5], env))
	return retInt(env, int(sd))
}

func jsStopVpn(env napi.Env, info napi.CallbackInfo) napi.Value {
	vpnMu.Lock()
	sd := vpnSd
	vpnSd = -1
	vpnMu.Unlock()
	if sd < 0 {
		return retInt(env, 0)
	}
	return retInt(env, int(TsnetClose(sd)))
}

// startAsync 在后台启动普通 tsnet（不接管 TUN），供 UI 登录/发现设备使用。
func jsStartAsync(env napi.Env, info napi.CallbackInfo) napi.Value {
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
	dir := s.s.Dir
	prepareSandboxEnv(dir)
	appendDiag(dir, "before go, dir="+dir)
	go func() {
		defer func() {
			if r := recover(); r != nil {
				appendDiag(dir, fmt.Sprintf("PANIC: %v\n%s", r, string(debug.Stack())))
				s.recErr(fmt.Errorf("panic: %v", r))
			}
		}()
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
		defer cancel()
		s.s.Logf = func(format string, args ...any) { appendDiag(dir, fmt.Sprintf(format, args...)) }
		appendDiag(dir, "Start begin")
		if err := s.s.Start(); err != nil {
			appendDiag(dir, "Start error: "+err.Error())
			s.recErr(err)
			return
		}
		appendDiag(dir, "Start ok")
		s.started = true
		if _, err := s.s.Up(ctx); err != nil {
			appendDiag(dir, "Up error: "+err.Error())
			s.recErr(err)
			return
		}
		appendDiag(dir, "Up ok")
	}()
	return retInt(env, int(sd))
}

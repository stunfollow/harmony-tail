// NAPI 桥：把 libtailscale 的 C ABI 暴露给 ArkTS。
// 所有函数都返回 JSON 字符串或数字，避免 ArkTS 侧处理裸指针。
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	napi "github.com/Xinlong-Wu/ohos-napi"
	"github.com/Xinlong-Wu/ohos-napi/entry"
)

func init() {
	entry.Export("createServer", wrapInt1(func() int { return int(TsnetNewServer()) }))
	entry.Export("start", wrapSd(TsnetStart))
	entry.Export("up", wrapSd(TsnetUp))
	entry.Export("close", wrapSd(TsnetClose))
	entry.Export("setDir", wrapSdStr(TsnetSetDir))
	entry.Export("setHostname", wrapSdStr(TsnetSetHostname))
	entry.Export("setAuthKey", wrapSdStr(TsnetSetAuthKey))
	entry.Export("setControlURL", wrapSdStr(TsnetSetControlURL))
	entry.Export("getIPs", getIPs)
	entry.Export("status", status)
	entry.Export("errmsg", errmsg)
}

// args 取出回调参数，失败时返回 nil。
func args(env napi.Env, info napi.CallbackInfo) []napi.Value {
	ci, _ := napi.GetCbInfo(env, info)
	return ci.Args
}

func num(v napi.Value, env napi.Env) int {
	n, _ := napi.GetValueInt32(env, v)
	return int(n)
}

func str(v napi.Value, env napi.Env) string {
	s, _ := napi.GetValueStringUtf8(env, v)
	return s
}

func retInt(env napi.Env, n int) napi.Value {
	v, _ := napi.CreateDouble(env, float64(n))
	return v
}

func retStr(env napi.Env, s string) napi.Value {
	v, _ := napi.CreateStringUtf8(env, s)
	return v
}

func wrapInt1(f func() int) func(napi.Env, napi.CallbackInfo) napi.Value {
	return func(env napi.Env, info napi.CallbackInfo) napi.Value {
		return retInt(env, f())
	}
}

// wrapSd 包装只接收一个 sd 参数的导出函数。
func wrapSd(f func(C.int) C.int) func(napi.Env, napi.CallbackInfo) napi.Value {
	return func(env napi.Env, info napi.CallbackInfo) napi.Value {
		a := args(env, info)
		if len(a) < 1 {
			return retInt(env, -1)
		}
		return retInt(env, int(f(C.int(num(a[0], env)))))
	}
}

// wrapSdStr 包装 (sd, string) 形式的导出函数。
func wrapSdStr(f func(C.int, *C.char) C.int) func(napi.Env, napi.CallbackInfo) napi.Value {
	return func(env napi.Env, info napi.CallbackInfo) napi.Value {
		a := args(env, info)
		if len(a) < 2 {
			return retInt(env, -1)
		}
		cs := C.CString(str(a[1], env))
		defer C.free(unsafe.Pointer(cs))
		return retInt(env, int(f(C.int(num(a[0], env)), cs)))
	}
}

func getIPs(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 1 {
		return retStr(env, "")
	}
	buf := make([]byte, 128)
	n := TsnetGetIps(C.int(num(a[0], env)), (*C.char)(unsafe.Pointer(&buf[0])), 128)
	if n != 0 {
		return retStr(env, "")
	}
	s := string(buf)
	for i, b := range buf {
		if b == 0 {
			s = string(buf[:i])
			break
		}
	}
	return retStr(env, s)
}

func status(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 1 {
		return retStr(env, "{}")
	}
	var out *C.char
	rc := TsnetStatusJSON(C.int(num(a[0], env)), &out)
	if rc != 0 || out == nil {
		return retStr(env, "{}")
	}
	defer C.free(unsafe.Pointer(out))
	return retStr(env, C.GoString(out))
}

func errmsg(env napi.Env, info napi.CallbackInfo) napi.Value {
	a := args(env, info)
	if len(a) < 1 {
		return retStr(env, "")
	}
	buf := make([]byte, 512)
	TsnetErrmsg(C.int(num(a[0], env)), (*C.char)(unsafe.Pointer(&buf[0])), 512)
	s := ""
	for i, b := range buf {
		if b == 0 {
			s = string(buf[:i])
			break
		}
	}
	return retStr(env, s)
}

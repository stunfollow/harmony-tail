//go:build openharmony

// 鸿蒙 TUN 设备：VpnExtensionAbility 通过 VPN Kit 创建 TUN 并下发 fd，
// 这里把该 fd 包装成 wireguard-go 的 tun.Device，交给 tsnet 使用。
// 注意：接口地址与路由由 VpnConfig 在系统侧配置，这里只负责收发 IP 包。
package main

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/tailscale/wireguard-go/tun"
)

// pktRing 记录最近若干个 IP 包的源/目的，真机上排查「包到底有没有进 TUN、
// 源地址对不对」时非常有用。只保留最近 12 条。
var pktRing struct {
	mu    sync.Mutex
	items []string
}

func notePkt(dir string, p []byte) {
	if len(p) < 20 || p[0]>>4 != 4 {
		return
	}
	ihl := int(p[0]&0x0f) * 4
	if ihl < 20 || len(p) < ihl {
		return
	}
	var name string
	switch p[9] {
	case 6:
		name = "tcp"
	case 17:
		name = "udp"
	case 1:
		name = "icmp"
	default:
		name = fmt.Sprintf("ip%d", p[9])
	}
	s := dir + " " + name + " " + net.IP(p[12:16]).String() + "->" + net.IP(p[16:20]).String()
	if (p[9] == 6 || p[9] == 17) && len(p) >= ihl+4 {
		s += fmt.Sprintf(":%d->%d", binary.BigEndian.Uint16(p[ihl:ihl+2]), binary.BigEndian.Uint16(p[ihl+2:ihl+4]))
	}
	pktRing.mu.Lock()
	pktRing.items = append(pktRing.items, s)
	if len(pktRing.items) > 12 {
		pktRing.items = pktRing.items[len(pktRing.items)-12:]
	}
	pktRing.mu.Unlock()
}

func pktRingCopy() []string {
	pktRing.mu.Lock()
	defer pktRing.mu.Unlock()
	out := make([]string, len(pktRing.items))
	copy(out, pktRing.items)
	return out
}

// tunStats 记录 TUN 的收发计数，写到 ts-status.json 里方便真机排查。
// 入站通、出站不通时，rdPkts 会一直是 0，一眼就能看出断在哪一侧。
var tunStats struct {
	rdPkts  atomic.Int64
	rdBytes atomic.Int64
	wrPkts  atomic.Int64
	wrBytes atomic.Int64
	rdErr   atomic.Value // string
	wrErr   atomic.Value // string
}

func setStat(v *atomic.Value, s string) {
	if s != "" {
		v.Store(s)
	}
}

// tunStatJSON 返回给 ArkTS 的统计 JSON。
func tunStatJSON() string {
	get := func(v *atomic.Value) string {
		if x := v.Load(); x != nil {
			return x.(string)
		}
		return ""
	}
	b, _ := json.Marshal(map[string]any{
		"rdPkts":  tunStats.rdPkts.Load(),
		"rdBytes": tunStats.rdBytes.Load(),
		"wrPkts":  tunStats.wrPkts.Load(),
		"wrBytes": tunStats.wrBytes.Load(),
		"rdErr":   get(&tunStats.rdErr),
		"wrErr":   get(&tunStats.wrErr),
		"last":    pktRingCopy(),
	})
	return string(b)
}

type fdTun struct {
	f      *os.File
	mtu    int
	name   string
	events chan tun.Event
	once   sync.Once
}

func newFDTun(fd, mtu int, name string) *fdTun {
	// dup 一份，避免 Go 运行时与 ArkTS 侧同时关闭同一个 fd
	dup, err := syscall.Dup(fd)
	if err != nil {
		dup = fd
	}
	syscall.CloseOnExec(dup)
	d := &fdTun{
		f:      os.NewFile(uintptr(dup), name),
		mtu:    mtu,
		name:   name,
		events: make(chan tun.Event, 1),
	}
	d.events <- tun.EventUp
	return d
}

func (d *fdTun) File() *os.File { return d.f }

// Read 采用新版 wireguard-go 的 slab 批量接口：
// slab 前面保留 tun.ReadPacketSpacing 字节，数据从该偏移写入。
func (d *fdTun) Read(slab []byte, packets []tun.ReadPacket) (int, error) {
	start := tun.ReadPacketSpacing
	readInto := slab[start : len(slab)-tun.ReadPacketSpacing]
	var n int
	var err error
	for {
		n, err = d.f.Read(readInto)
		// fd 如果不是可 poll 的，会一直返回 EAGAIN。这里退化成轮询，
		// 否则 wireguard-go 会把读错误当成设备故障直接停掉数据面。
		if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EWOULDBLOCK) {
			time.Sleep(5 * time.Millisecond)
			continue
		}
		if errors.Is(err, syscall.EINTR) {
			continue
		}
		break
	}
	if err != nil {
		setStat(&tunStats.rdErr, err.Error())
		return 0, err
	}
	packets[0].Offset = start
	packets[0].Size = n
	tunStats.rdPkts.Add(1)
	tunStats.rdBytes.Add(int64(n))
	notePkt("rd", readInto[:n])
	return 1, nil
}

func (d *fdTun) Write(bufs [][]byte, offset int) (int, error) {
	for i, b := range bufs {
		for {
			_, err := d.f.Write(b[offset:])
			if errors.Is(err, syscall.EAGAIN) || errors.Is(err, syscall.EWOULDBLOCK) {
				time.Sleep(2 * time.Millisecond)
				continue
			}
			if err != nil {
				setStat(&tunStats.wrErr, err.Error())
				return i, err
			}
			break
		}
		tunStats.wrPkts.Add(1)
		tunStats.wrBytes.Add(int64(len(b) - offset))
		notePkt("wr", b[offset:])
	}
	return len(bufs), nil
}

func (d *fdTun) MTU() (int, error)        { return d.mtu, nil }
func (d *fdTun) Name() (string, error)    { return d.name, nil }
func (d *fdTun) Events() <-chan tun.Event { return d.events }
func (d *fdTun) BatchSize() int           { return 1 }

func (d *fdTun) Close() error {
	var err error
	d.once.Do(func() {
		close(d.events)
		err = d.f.Close()
	})
	return err
}

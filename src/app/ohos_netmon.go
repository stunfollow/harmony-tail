//go:build openharmony

// 鸿蒙沙箱不允许应用打开 netlink 路由 socket，标准库的 net.Interfaces()
// 会因此报 "netlinkrib: permission denied"。这里改用 ioctl(SIOCGIF*)
// 枚举网卡，并通过 netmon.Interface.AltAddrs 提供地址，避免再走 netlink。
package main

import (
	"errors"
	"net"
	"syscall"
	"time"
	"unsafe"

	"github.com/Xinlong-Wu/tailscale-oh/net/netmon"
)

const (
	siocgifflags   = 0x8913
	siocgifaddr    = 0x8915
	siocgifnetmask = 0x891b
	siocgifmtu     = 0x8921
	siocgifindex   = 0x8933
	siocgifconf    = 0x8912

	iffUp       = 0x1
	iffLoopback = 0x8
	iffRunning  = 0x40
)

type ifreq struct {
	name [16]byte
	data [24]byte
}

func newIfreq(name string) ifreq {
	var r ifreq
	copy(r.name[:], name)
	return r
}

func ioctlIfreq(fd int, req uintptr, r *ifreq) error {
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), req, uintptr(unsafe.Pointer(r)))
	if errno != 0 {
		return errno
	}
	return nil
}

func ipv4FromIfreq(r *ifreq) net.IP {
	sa := (*syscall.RawSockaddrInet4)(unsafe.Pointer(&r.data[0]))
	if sa.Family != syscall.AF_INET {
		return nil
	}
	ip := make(net.IP, 4)
	copy(ip, sa.Addr[:])
	return ip
}

type ifconf struct {
	length int32
	_      [4]byte
	buf    *byte
}

// ohosInterfaces 用 SIOCGIFCONF 枚举网卡名，再用 ioctl 补齐属性。
// 沙箱既不允许 netlink，也不允许读 /proc/net/dev，所以只能走 ioctl。
func ohosInterfaces() ([]netmon.Interface, error) {
	fd, err := syscall.Socket(syscall.AF_INET, syscall.SOCK_DGRAM, 0)
	if err != nil {
		return nil, err
	}
	defer syscall.Close(fd)

	const maxIf = 32
	buf := make([]byte, maxIf*int(unsafe.Sizeof(ifreq{})))
	conf := ifconf{length: int32(len(buf)), buf: &buf[0]}
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), siocgifconf, uintptr(unsafe.Pointer(&conf)))
	if errno != 0 {
		return nil, errno
	}

	itemSize := int(unsafe.Sizeof(ifreq{}))
	count := int(conf.length) / itemSize
	if count <= 0 {
		return nil, errors.New("no interface returned by SIOCGIFCONF")
	}

	var out []netmon.Interface
	for i := 0; i < count; i++ {
		base := i * itemSize
		nameBytes := buf[base : base+16]
		end := 0
		for end < len(nameBytes) && nameBytes[end] != 0 {
			end++
		}
		name := string(nameBytes[:end])
		if name == "" {
			continue
		}

		ni := &net.Interface{Name: name}

		r := newIfreq(name)
		if err := ioctlIfreq(fd, siocgifindex, &r); err == nil {
			ni.Index = int(*(*int32)(unsafe.Pointer(&r.data[0])))
		}
		r = newIfreq(name)
		if err := ioctlIfreq(fd, siocgifmtu, &r); err == nil {
			ni.MTU = int(*(*int32)(unsafe.Pointer(&r.data[0])))
		}
		r = newIfreq(name)
		if err := ioctlIfreq(fd, siocgifflags, &r); err == nil {
			flags := *(*int16)(unsafe.Pointer(&r.data[0]))
			if flags&iffUp != 0 {
				ni.Flags |= net.FlagUp
			}
			if flags&iffLoopback != 0 {
				ni.Flags |= net.FlagLoopback
			}
			if flags&iffRunning != 0 {
				ni.Flags |= net.FlagRunning
			}
		}

		var addrs []net.Addr
		r = newIfreq(name)
		if err := ioctlIfreq(fd, siocgifaddr, &r); err == nil {
			if ip := ipv4FromIfreq(&r); ip != nil {
				mask := net.CIDRMask(32, 32)
				r2 := newIfreq(name)
				if err := ioctlIfreq(fd, siocgifnetmask, &r2); err == nil {
					if m := ipv4FromIfreq(&r2); m != nil {
						mask = net.IPMask(m)
					}
				}
				addrs = append(addrs, &net.IPNet{IP: ip, Mask: mask})
			}
		}

		out = append(out, netmon.Interface{Interface: ni, AltAddrs: addrs})
	}
	if len(out) == 0 {
		return nil, errors.New("no interface found in /proc/net/dev")
	}
	return out, nil
}

func init() {
	netmon.RegisterInterfaceGetter(ohosInterfaces)
	netmon.HookInterfacesFallback.Set(ohosInterfaces)
	refreshDefaultRoute()
	go func() {
		for {
			time.Sleep(60 * time.Second)
			refreshDefaultRoute()
		}
	}()
}

// detectDefaultInterface 用 UDP connect 技巧拿到出口 IP，再匹配网卡名。
// 鸿蒙禁 netlink 和 /proc/net/route，这是相对可靠的默认路由探测方式。
func detectDefaultInterface() string {
	c, err := net.Dial("udp4", "1.1.1.1:53")
	if err != nil {
		return ""
	}
	defer c.Close()
	ua, ok := c.LocalAddr().(*net.UDPAddr)
	if !ok || ua.IP == nil {
		return ""
	}
	ifaces, err := ohosInterfaces()
	if err != nil {
		return ""
	}
	for _, ni := range ifaces {
		for _, a := range ni.AltAddrs {
			if ipnet, ok := a.(*net.IPNet); ok && ipnet.IP.Equal(ua.IP) {
				return ni.Name
			}
		}
	}
	return ""
}

func refreshDefaultRoute() {
	if name := detectDefaultInterface(); name != "" {
		netmon.UpdateLastKnownDefaultRouteInterface(name)
	}
}

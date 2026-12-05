// The relay accepts TLS CONNECT only for the printer's wired HTTPS address.
// Its WireGuard interface exists in process, with no system route or admin prompts.
package main

import (
	"bufio"
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"sync"
	"time"

	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

const printer = "192.168.5.200:8875"

type profile struct {
	PrivateKey string `json:"private_key"`
	PeerKey    string `json:"peer_key"`
	Endpoint   string `json:"endpoint"`
	Address    string `json:"address"`
}

func wgKey(encoded string) (string, error) {
	raw, err := base64.StdEncoding.Strict().DecodeString(encoded)
	if err != nil || len(raw) != 32 {
		return "", errors.New("invalid WireGuard key")
	}
	return hex.EncodeToString(raw), nil
}

// selectLocalIPv4 picks the active physical LAN/Wi-Fi IPv4 address so macOS TUN
// split-routes (e.g. 0/1 -> lo0) cannot break wildcard 0.0.0.0 UDP binds with EADDRNOTAVAIL.
func selectLocalIPv4() net.IP {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var fallback net.IP
	bestScore := -1
	var bestIP net.IP
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		name := iface.Name
		if strings.HasPrefix(name, "utun") || strings.HasPrefix(name, "awdl") ||
			strings.HasPrefix(name, "llw") || strings.HasPrefix(name, "bridge") ||
			strings.HasPrefix(name, "ap") || strings.HasPrefix(name, "anpi") {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok {
				continue
			}
			v4 := ipNet.IP.To4()
			if v4 == nil || v4.IsLoopback() || v4.IsLinkLocalUnicast() {
				continue
			}
			score := 1
			if name == "en0" {
				score = 10
			} else if strings.HasPrefix(name, "en") {
				score = 5
			}
			if iface.Flags&net.FlagPointToPoint != 0 {
				score = 0
			}
			if score > bestScore {
				bestScore = score
				bestIP = append(net.IP(nil), v4...)
			}
			if fallback == nil {
				fallback = append(net.IP(nil), v4...)
			}
		}
	}
	if bestIP != nil {
		return bestIP
	}
	return fallback
}

type directEndpoint struct {
	dst netip.AddrPort
}

func (e *directEndpoint) ClearSrc()           {}
func (e *directEndpoint) SrcToString() string { return "" }
func (e *directEndpoint) DstToString() string { return e.dst.String() }
func (e *directEndpoint) DstToBytes() []byte {
	b, _ := e.dst.MarshalBinary()
	return b
}
func (e *directEndpoint) DstIP() netip.Addr { return e.dst.Addr() }
func (e *directEndpoint) SrcIP() netip.Addr { return netip.Addr{} }

// directBind binds WireGuard's UDP socket to the active physical IPv4 interface
// and automatically re-binds when macOS switches Wi-Fi networks.
type directBind struct {
	mu      sync.RWMutex
	udp     *net.UDPConn
	localIP net.IP
	closed  bool
	rebind  chan struct{}
}

func newDirectBind() *directBind {
	return &directBind{rebind: make(chan struct{}, 1)}
}

func (b *directBind) openSocketLocked() error {
	ip := selectLocalIPv4()
	laddr := &net.UDPAddr{IP: ip, Port: 0}
	c, err := net.ListenUDP("udp4", laddr)
	if err != nil && ip != nil {
		c, err = net.ListenUDP("udp4", &net.UDPAddr{Port: 0})
		ip = nil
	}
	if err != nil {
		return err
	}
	_ = c.SetReadBuffer(2 * 1024 * 1024)
	_ = c.SetWriteBuffer(2 * 1024 * 1024)
	old := b.udp
	b.udp = c
	b.localIP = ip
	if old != nil {
		_ = old.Close()
	}
	select {
	case b.rebind <- struct{}{}:
	default:
	}
	return nil
}

func (b *directBind) ensureInterface() {
	current := selectLocalIPv4()
	b.mu.RLock()
	closed := b.closed
	same := (current == nil && b.localIP == nil) || (current != nil && current.Equal(b.localIP))
	b.mu.RUnlock()
	if closed || same {
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.closed {
		return
	}
	_ = b.openSocketLocked()
}

func (b *directBind) Open(_ uint16) ([]conn.ReceiveFunc, uint16, error) {
	b.mu.Lock()
	b.closed = false
	if err := b.openSocketLocked(); err != nil {
		b.mu.Unlock()
		return nil, 0, err
	}
	actualPort := uint16(b.udp.LocalAddr().(*net.UDPAddr).Port)
	b.mu.Unlock()

	recv := func(packets [][]byte, sizes []int, eps []conn.Endpoint) (int, error) {
		for {
			b.mu.RLock()
			if b.closed {
				b.mu.RUnlock()
				return 0, net.ErrClosed
			}
			c := b.udp
			b.mu.RUnlock()
			if c == nil {
				time.Sleep(100 * time.Millisecond)
				continue
			}
			n, addr, err := c.ReadFromUDPAddrPort(packets[0])
			if err != nil {
				b.mu.RLock()
				closed := b.closed
				cur := b.udp
				b.mu.RUnlock()
				if closed {
					return 0, net.ErrClosed
				}
				if cur != c {
					// Socket was swapped after Wi-Fi change; continue reading from new socket.
					continue
				}
				time.Sleep(50 * time.Millisecond)
				continue
			}
			sizes[0] = n
			eps[0] = &directEndpoint{dst: addr}
			return 1, nil
		}
	}
	return []conn.ReceiveFunc{recv}, actualPort, nil
}

func (b *directBind) Close() error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.closed = true
	if b.udp != nil {
		err := b.udp.Close()
		b.udp = nil
		return err
	}
	return nil
}

func (b *directBind) SetMark(_ uint32) error { return nil }
func (b *directBind) BatchSize() int         { return 1 }

func (b *directBind) ParseEndpoint(s string) (conn.Endpoint, error) {
	ap, err := netip.ParseAddrPort(s)
	if err != nil {
		return nil, err
	}
	return &directEndpoint{dst: ap}, nil
}

func (b *directBind) Send(bufs [][]byte, ep conn.Endpoint) error {
	dep, ok := ep.(*directEndpoint)
	if !ok {
		return conn.ErrWrongEndpointType
	}
	b.mu.RLock()
	if b.closed || b.udp == nil {
		b.mu.RUnlock()
		return net.ErrClosed
	}
	c := b.udp
	b.mu.RUnlock()

	for _, buf := range bufs {
		if _, err := c.WriteToUDPAddrPort(buf, dep.dst); err != nil {
			// Network interface likely changed (e.g. Wi-Fi switch); re-bind and retry once.
			b.mu.Lock()
			if !b.closed && b.openSocketLocked() == nil && b.udp != nil {
				c = b.udp
				b.mu.Unlock()
				if _, retryErr := c.WriteToUDPAddrPort(buf, dep.dst); retryErr != nil {
					return retryErr
				}
				continue
			}
			b.mu.Unlock()
			return err
		}
	}
	return nil
}

func run() error {
	input := bufio.NewReaderSize(os.Stdin, 4096)
	line, err := input.ReadSlice('\n')
	if err != nil {
		return errors.New("missing WireGuard profile")
	}
	var p profile
	if json.Unmarshal(line, &p) != nil {
		return errors.New("invalid WireGuard profile")
	}
	privateKey, privateErr := wgKey(p.PrivateKey)
	peerKey, peerErr := wgKey(p.PeerKey)
	endpoint, endpointErr := netip.ParseAddrPort(p.Endpoint)
	address, addressErr := netip.ParseAddr(p.Address)
	if privateErr != nil || peerErr != nil || endpointErr != nil || addressErr != nil ||
		!endpoint.Addr().Is4() || !endpoint.Addr().IsPrivate() || endpoint.Port() == 0 ||
		!address.Is4() || !address.IsPrivate() {
		return errors.New("invalid WireGuard profile fields")
	}
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{address}, nil, 1380)
	if err != nil {
		return err
	}
	bind := newDirectBind()
	wg := device.NewDevice(tun, bind, device.NewLogger(device.LogLevelSilent, ""))
	defer wg.Close()
	config := fmt.Sprintf("private_key=%s\npublic_key=%s\nendpoint=%s\nallowed_ip=192.168.5.200/32\npersistent_keepalive_interval=25\n",
		privateKey, peerKey, endpoint)
	if err = wg.IpcSet(config); err != nil {
		return errors.New("could not configure WireGuard")
	}
	if err = wg.Up(); err != nil {
		return err
	}
	stopWatch := make(chan struct{})
	defer close(stopWatch)
	go func() {
		ticker := time.NewTicker(3 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-stopWatch:
				return
			case <-ticker.C:
				bind.ensureInterface()
			}
		}
	}()
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return err
	}
	target := netip.MustParseAddrPort(printer)
	slots := make(chan struct{}, 16)
	server := &http.Server{
		ReadHeaderTimeout: 2 * time.Second,
		MaxHeaderBytes:    2048,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodConnect || r.RequestURI != printer || r.Host != printer {
				http.Error(w, "printer CONNECT only", http.StatusForbidden)
				return
			}
			select {
			case slots <- struct{}{}:
				defer func() { <-slots }()
			default:
				http.Error(w, "printer relay busy", http.StatusServiceUnavailable)
				return
			}
			ctx, cancel := context.WithTimeout(r.Context(), 2100*time.Millisecond)
			upstream, err := stack.DialContextTCPAddrPort(ctx, target)
			cancel()
			if err != nil {
				http.Error(w, "campus printer unavailable", http.StatusBadGateway)
				return
			}
			defer upstream.Close()
			client, stream, err := w.(http.Hijacker).Hijack()
			if err != nil {
				return
			}
			defer client.Close()
			if _, err = stream.WriteString("HTTP/1.1 200 Connection Established\r\n\r\n"); err != nil {
				return
			}
			if err = stream.Flush(); err != nil {
				return
			}
			done := make(chan struct{})
			go func() {
				_, _ = io.Copy(upstream, stream.Reader)
				_ = upstream.CloseWrite()
				close(done)
			}()
			_, _ = io.Copy(client, upstream)
			_ = client.Close()
			<-done
		}),
	}
	go func() {
		_, _ = io.Copy(io.Discard, input)
		_ = server.Close()
	}()
	fmt.Println(listener.Addr().(*net.TCPAddr).Port)
	if err = server.Serve(listener); !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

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
	wg := device.NewDevice(tun, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	defer wg.Close()
	config := fmt.Sprintf("private_key=%s\npublic_key=%s\nendpoint=%s\nallowed_ip=192.168.5.200/32\n",
		privateKey, peerKey, endpoint)
	if err = wg.IpcSet(config); err != nil {
		return errors.New("could not configure WireGuard")
	}
	if err = wg.Up(); err != nil {
		return err
	}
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

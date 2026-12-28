package main

import (
	"bytes"
	"crypto/x509"
	"encoding/binary"
	"encoding/pem"
	"io"
	"net"
	"os"
	"testing"

	"github.com/danielpaulus/go-ios/ios"
	"howett.net/plist"
)

func samplePairingPlist(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	enc := plist.NewEncoderForFormat(&buf, plist.XMLFormat)
	err := enc.Encode(map[string]any{
		"HostID":          "11111111-2222-3333-4444-555555555555",
		"SystemBUID":      "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
		"WiFiMACAddress":  "aa:bb:cc:dd:ee:ff",
		"HostCertificate": []byte("dummy-cert"),
		"HostPrivateKey":  []byte("dummy-key"),
	})
	if err != nil {
		t.Fatalf("encode sample pairing: %v", err)
	}
	return buf.Bytes()
}

func TestEmbeddedCACertsIncludeAppleRoot(t *testing.T) {
	pool := x509.NewCertPool()
	if !pool.AppendCertsFromPEM(embeddedCACertsPEM) {
		t.Fatalf("failed to parse embeddedCACertsPEM")
	}
	foundAppleRoot := false
	rest := embeddedCACertsPEM
	for {
		var block *pem.Block
		block, rest = pem.Decode(rest)
		if block == nil {
			break
		}
		cert, err := x509.ParseCertificate(block.Bytes)
		if err != nil {
			continue
		}
		if cert.Subject.CommonName == "Apple Root CA" {
			foundAppleRoot = true
			break
		}
	}
	if !foundAppleRoot {
		t.Fatalf("embeddedCACertsPEM missing Apple Root CA required for https://gs.apple.com/TSS")
	}
}

func TestLocalUsbmuxServerListAndPairRecord(t *testing.T) {
	srv, err := NewLocalUsbmuxServer(nil)
	if err != nil {
		t.Fatalf("NewLocalUsbmuxServer: %v", err)
	}
	defer srv.Close()

	meta, err := srv.SetPairing(samplePairingPlist(t), "00008140-001905412107801C.plist")
	if err != nil {
		t.Fatalf("SetPairing: %v", err)
	}
	if meta.UDID != "00008140-001905412107801C" {
		t.Fatalf("expected UDID from filename, got %q", meta.UDID)
	}
	if meta.SystemBUID != "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE" {
		t.Fatalf("unexpected SystemBUID: %q", meta.SystemBUID)
	}

	srv.SetTargetIP("10.7.0.1")
	t.Setenv("USBMUXD_SOCKET_ADDRESS", "tcp://"+srv.Address())

	list, err := ios.ListDevices()
	if err != nil {
		t.Fatalf("ios.ListDevices: %v", err)
	}
	if len(list.DeviceList) != 1 {
		t.Fatalf("expected 1 device, got %d", len(list.DeviceList))
	}
	d := list.DeviceList[0]
	if d.Properties.SerialNumber != "00008140-001905412107801C" {
		t.Fatalf("unexpected SerialNumber: %q", d.Properties.SerialNumber)
	}
	if d.Properties.ConnectionType != "Network" {
		t.Fatalf("expected Network ConnectionType, got %q", d.Properties.ConnectionType)
	}

	pr, err := ios.ReadPairRecord(d.Properties.SerialNumber)
	if err != nil {
		t.Fatalf("ios.ReadPairRecord: %v", err)
	}
	if pr.HostID != "11111111-2222-3333-4444-555555555555" {
		t.Fatalf("unexpected HostID: %q", pr.HostID)
	}
}

func TestLocalUsbmuxServerConnectProxy(t *testing.T) {
	// Start a local echo TCP server simulating iPhone lockdown port
	echoLn, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatalf("listen echo: %v", err)
	}
	defer echoLn.Close()
	echoPort := echoLn.Addr().(*net.TCPAddr).Port

	go func() {
		c, err := echoLn.Accept()
		if err != nil {
			return
		}
		defer c.Close()
		_, _ = io.Copy(c, c)
	}()

	srv, err := NewLocalUsbmuxServer(nil)
	if err != nil {
		t.Fatalf("NewLocalUsbmuxServer: %v", err)
	}
	defer srv.Close()

	_, _ = srv.SetPairing(samplePairingPlist(t), "test.plist")
	srv.SetTargetIP("127.0.0.1")

	conn, err := net.Dial("tcp", srv.Address())
	if err != nil {
		t.Fatalf("dial local usbmuxd: %v", err)
	}
	defer conn.Close()

	// Send usbmux Connect with network byte order port
	netPort := int(ntohs16(uint16(echoPort)))
	if err := writeUsbmuxPlist(conn, 42, map[string]any{
		"MessageType": "Connect",
		"DeviceID":    1,
		"PortNumber":  netPort,
	}); err != nil {
		t.Fatalf("write Connect: %v", err)
	}

	// Read Result frame
	hdr := make([]byte, usbmuxHeaderSize)
	if _, err := io.ReadFull(conn, hdr); err != nil {
		t.Fatalf("read Result hdr: %v", err)
	}
	totalLen := binary.LittleEndian.Uint32(hdr[0:4])
	payload := make([]byte, totalLen-usbmuxHeaderSize)
	if _, err := io.ReadFull(conn, payload); err != nil {
		t.Fatalf("read Result payload: %v", err)
	}
	var resp map[string]any
	if _, err := plist.Unmarshal(payload, &resp); err != nil {
		t.Fatalf("unmarshal Result: %v", err)
	}
	if extractInt(resp["Number"]) != 0 {
		t.Fatalf("expected Result 0, got %v", resp)
	}

	// Verify bidirectional TCP tunneling through usbmux Connect
	msg := []byte("hello-iphone-loopback")
	if _, err := conn.Write(msg); err != nil {
		t.Fatalf("write payload: %v", err)
	}
	got := make([]byte, len(msg))
	if _, err := io.ReadFull(conn, got); err != nil {
		t.Fatalf("read echoed payload: %v", err)
	}
	if !bytes.Equal(got, msg) {
		t.Fatalf("got %q, want %q", got, msg)
	}
}

func TestValidateCoordinatesAndEngineInit(t *testing.T) {
	if err := validateCoordinates(43.238949, 76.889709); err != nil {
		t.Fatalf("expected valid coords: %v", err)
	}
	if err := validateCoordinates(95, 0); err == nil {
		t.Fatalf("expected error for lat=95")
	}

	eng := &Engine{}
	tmpDir := t.TempDir()
	res := eng.Init(tmpDir)
	if !res.OK {
		t.Fatalf("Init failed: %+v", res)
	}
	defer func() {
		_ = eng.mux.Close()
		_ = os.Unsetenv("USBMUXD_SOCKET_ADDRESS")
	}()

	loadRes := eng.LoadPairing(samplePairingPlist(t), "00008101-000D25DC2168001E.plist")
	if !loadRes.OK || loadRes.Pairing == nil || loadRes.Pairing.UDID != "00008101-000D25DC2168001E" {
		t.Fatalf("LoadPairing failed: %+v", loadRes)
	}
}

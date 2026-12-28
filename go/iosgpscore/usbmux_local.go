package main

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
	"strconv"
	"strings"
	"sync"
	"time"

	"howett.net/plist"
)

const (
	usbmuxHeaderSize  = 16
	usbmuxVersionP    = 1
	usbmuxMessageP    = 8
	usbmuxDeviceID    = 1
	usbmuxResultOK    = 0
	usbmuxBadCommand  = 1
	usbmuxBadDevice   = 2
	usbmuxConnRefused = 3
)

// PairingMetadata summarizes the parsed lockdown pairing record imported by the user.
type PairingMetadata struct {
	UDID           string `json:"udid"`
	SystemBUID     string `json:"systemBuid"`
	HostID         string `json:"hostId"`
	WiFiMACAddress string `json:"wifiMac"`
}

// LocalUsbmuxServer is an in-process TCP usbmuxd server bound to 127.0.0.1:<ephemeral>.
// It bridges go-ios directly to a target IP (such as 10.7.0.1 via a local loopback VPN
// or another iPhone's LAN Wi-Fi IP) using the imported lockdown PairRecord.
type LocalUsbmuxServer struct {
	mu          sync.RWMutex
	listener    net.Listener
	addr        string
	targetIP    string
	udid        string
	systemBUID  string
	pairBytes   []byte
	closed      bool
	logFn       func(level, msg string)
}

func NewLocalUsbmuxServer(logFn func(level, msg string)) (*LocalUsbmuxServer, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, fmt.Errorf("listen local usbmuxd: %w", err)
	}
	s := &LocalUsbmuxServer{
		listener: ln,
		addr:     ln.Addr().String(),
		logFn:    logFn,
	}
	go s.acceptLoop()
	return s, nil
}

func (s *LocalUsbmuxServer) Address() string {
	return s.addr
}

func (s *LocalUsbmuxServer) Close() error {
	s.mu.Lock()
	s.closed = true
	ln := s.listener
	s.mu.Unlock()
	if ln != nil {
		return ln.Close()
	}
	return nil
}

// SetPairing validates and stores a lockdown pairing file (.plist or .mobiledevicepairing).
func (s *LocalUsbmuxServer) SetPairing(raw []byte, filenameHint string) (PairingMetadata, error) {
	if len(raw) == 0 {
		return PairingMetadata{}, errors.New("pairing file is empty")
	}
	var dict map[string]any
	if _, err := plist.Unmarshal(raw, &dict); err != nil {
		return PairingMetadata{}, fmt.Errorf("invalid plist pairing file: %w", err)
	}

	hostID, _ := dict["HostID"].(string)
	sysBUID, _ := dict["SystemBUID"].(string)
	wifiMac, _ := dict["WiFiMACAddress"].(string)
	_, hasHostCert := dict["HostCertificate"]
	_, hasHostKey := dict["HostPrivateKey"]

	if hostID == "" || !hasHostCert || !hasHostKey {
		return PairingMetadata{}, errors.New("файл не является корректным Lockdown PairRecord (нет HostID / HostCertificate / HostPrivateKey)")
	}

	udid := ""
	for _, k := range []string{"UDID", "UniqueDeviceID", "DeviceUDID"} {
		if v, ok := dict[k].(string); ok && strings.TrimSpace(v) != "" {
			udid = strings.TrimSpace(v)
			break
		}
	}
	if udid == "" && filenameHint != "" {
		base := filenameHint
		if idx := strings.LastIndexAny(base, "/\\"); idx >= 0 {
			base = base[idx+1:]
		}
		base = strings.TrimSuffix(base, ".mobiledevicepairing")
		base = strings.TrimSuffix(base, ".plist")
		base = strings.TrimSuffix(base, ".xml")
		if len(base) >= 16 && !strings.ContainsAny(base, " \t") {
			udid = base
		}
	}
	if udid == "" {
		udid = "00000000-0000000000000000"
	}
	if sysBUID == "" {
		sysBUID = hostID
	}

	// Re-encode to clean XML plist so go-ios ReadPairRecord always parses it consistently.
	var xmlBuf bytes.Buffer
	enc := plist.NewEncoderForFormat(&xmlBuf, plist.XMLFormat)
	if err := enc.Encode(dict); err != nil {
		return PairingMetadata{}, fmt.Errorf("encode pairing plist: %w", err)
	}

	s.mu.Lock()
	s.udid = udid
	s.systemBUID = sysBUID
	s.pairBytes = xmlBuf.Bytes()
	s.mu.Unlock()

	return PairingMetadata{
		UDID:           udid,
		SystemBUID:     sysBUID,
		HostID:         hostID,
		WiFiMACAddress: wifiMac,
	}, nil
}

func (s *LocalUsbmuxServer) SetTargetIP(ip string) {
	s.mu.Lock()
	s.targetIP = strings.TrimSpace(ip)
	s.mu.Unlock()
}

func (s *LocalUsbmuxServer) GetConfig() (targetIP, udid, buid string, pair []byte) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.targetIP, s.udid, s.systemBUID, s.pairBytes
}

func (s *LocalUsbmuxServer) acceptLoop() {
	for {
		conn, err := s.listener.Accept()
		if err != nil {
			s.mu.RLock()
			closed := s.closed
			s.mu.RUnlock()
			if closed {
				return
			}
			continue
		}
		if tc, ok := conn.(*net.TCPConn); ok {
			_ = tc.SetNoDelay(true)
		}
		go s.handleClient(conn)
	}
}

func (s *LocalUsbmuxServer) handleClient(conn net.Conn) {
	defer conn.Close()

	hdr := make([]byte, usbmuxHeaderSize)
	for {
		if _, err := io.ReadFull(conn, hdr); err != nil {
			return
		}
		totalLen := binary.LittleEndian.Uint32(hdr[0:4])
		version := binary.LittleEndian.Uint32(hdr[4:8])
		msgType := binary.LittleEndian.Uint32(hdr[8:12])
		tag := binary.LittleEndian.Uint32(hdr[12:16])

		if totalLen < usbmuxHeaderSize || totalLen > 4*1024*1024 {
			return
		}
		payloadLen := totalLen - usbmuxHeaderSize
		payload := make([]byte, payloadLen)
		if payloadLen > 0 {
			if _, err := io.ReadFull(conn, payload); err != nil {
				return
			}
		}

		if version != usbmuxVersionP || msgType != usbmuxMessageP {
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxBadCommand})
			continue
		}

		var req map[string]any
		if _, err := plist.Unmarshal(payload, &req); err != nil {
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxBadCommand})
			continue
		}

		mtype, _ := req["MessageType"].(string)
		switch mtype {
		case "ListDevices":
			targetIP, udid, _, pair := s.GetConfig()
			list := make([]map[string]any, 0, 1)
			if targetIP != "" && len(pair) > 0 {
				list = append(list, attachedDeviceMap(udid))
			}
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"DeviceList": list})

		case "Listen":
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxResultOK})
			targetIP, udid, _, pair := s.GetConfig()
			if targetIP != "" && len(pair) > 0 {
				_ = writeUsbmuxPlist(conn, 0, attachedDeviceMap(udid))
			}
			// Keep open until peer closes
			_, _ = io.Copy(io.Discard, conn)
			return

		case "ReadBUID":
			_, _, buid, _ := s.GetConfig()
			if buid == "" {
				buid = "00000000-0000-0000-0000-000000000000"
			}
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"BUID": buid})

		case "ReadPairRecord":
			_, _, _, pair := s.GetConfig()
			if len(pair) == 0 {
				_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxBadDevice})
			} else {
				_ = writeUsbmuxPlist(conn, tag, map[string]any{"PairRecordData": pair})
			}

		case "Connect":
			targetIP, _, _, _ := s.GetConfig()
			if targetIP == "" {
				_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxBadDevice})
				return
			}
			rawPort := extractInt(req["PortNumber"])
			hostPort := ntohs16(uint16(rawPort))
			dest := net.JoinHostPort(targetIP, strconv.Itoa(int(hostPort)))
			remote, err := net.DialTimeout("tcp", dest, 6*time.Second)
			if err != nil {
				if s.logFn != nil {
					s.logFn("warn", fmt.Sprintf("TCP Connect %s failed: %v", dest, err))
				}
				_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxConnRefused})
				return
			}
			if tc, ok := remote.(*net.TCPConn); ok {
				_ = tc.SetNoDelay(true)
				_ = tc.SetKeepAlive(true)
			}
			if err := writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxResultOK}); err != nil {
				_ = remote.Close()
				return
			}
			proxyBidirectional(conn, remote)
			return

		default:
			_ = writeUsbmuxPlist(conn, tag, map[string]any{"MessageType": "Result", "Number": usbmuxBadCommand})
		}
	}
}

func attachedDeviceMap(udid string) map[string]any {
	return map[string]any{
		"MessageType": "Attached",
		"DeviceID":    usbmuxDeviceID,
		"Properties": map[string]any{
			"ConnectionSpeed": 0,
			"ConnectionType":  "Network",
			"DeviceID":        usbmuxDeviceID,
			"LocationID":      0x200000,
			"ProductID":       0x12A8,
			"SerialNumber":    udid,
		},
	}
}

func writeUsbmuxPlist(w io.Writer, tag uint32, body any) error {
	var buf bytes.Buffer
	enc := plist.NewEncoderForFormat(&buf, plist.XMLFormat)
	if err := enc.Encode(body); err != nil {
		return err
	}
	payload := buf.Bytes()
	frame := make([]byte, usbmuxHeaderSize+len(payload))
	binary.LittleEndian.PutUint32(frame[0:4], uint32(len(frame)))
	binary.LittleEndian.PutUint32(frame[4:8], usbmuxVersionP)
	binary.LittleEndian.PutUint32(frame[8:12], usbmuxMessageP)
	binary.LittleEndian.PutUint32(frame[12:16], tag)
	copy(frame[usbmuxHeaderSize:], payload)
	_, err := w.Write(frame)
	return err
}

func ntohs16(v uint16) uint16 {
	return (v>>8)&0xFF | (v&0xFF)<<8
}

func extractInt(v any) int {
	switch n := v.(type) {
	case uint64:
		return int(n)
	case int64:
		return int(n)
	case int:
		return n
	case uint32:
		return int(n)
	default:
		return 0
	}
}

func proxyBidirectional(a, b net.Conn) {
	var wg sync.WaitGroup
	wg.Add(2)
	cp := func(dst, src net.Conn) {
		defer wg.Done()
		_, _ = io.Copy(dst, src)
		if tc, ok := dst.(*net.TCPConn); ok {
			_ = tc.CloseWrite()
		}
	}
	go cp(a, b)
	go cp(b, a)
	wg.Wait()
	_ = b.Close()
}

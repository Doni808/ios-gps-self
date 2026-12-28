package main

import (
	"crypto/tls"
	"crypto/x509"
	_ "embed"
	"errors"
	"fmt"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/Masterminds/semver"
	"github.com/danielpaulus/go-ios/ios"
	"github.com/danielpaulus/go-ios/ios/imagemounter"
	"github.com/danielpaulus/go-ios/ios/instruments"
	"github.com/danielpaulus/go-ios/ios/simlocation"
	"github.com/danielpaulus/go-ios/ios/tunnel"
)

const coreVersion = "1.0.0"

//go:embed cacerts.pem
var embeddedCACertsPEM []byte

type LogEntry struct {
	Timestamp string `json:"timestamp"`
	Level     string `json:"level"`
	Message   string `json:"message"`
}

type DeviceInfo struct {
	Udid           string `json:"udid"`
	Name           string `json:"name"`
	ProductType    string `json:"productType"`
	ProductVersion string `json:"productVersion"`
	Mode           string `json:"mode"`
}

type EngineResponse struct {
	OK        bool             `json:"ok"`
	Code      string           `json:"code,omitempty"`
	Message   string           `json:"message,omitempty"`
	Version   string           `json:"version,omitempty"`
	Device    *DeviceInfo      `json:"device,omitempty"`
	Pairing   *PairingMetadata `json:"pairing,omitempty"`
	Connected bool             `json:"connected,omitempty"`
	Lat       *float64         `json:"lat,omitempty"`
	Lon       *float64         `json:"lon,omitempty"`
}

type Engine struct {
	mu           sync.Mutex
	initialized  bool
	ddiDir       string
	mux          *LocalUsbmuxServer
	connected    bool
	mode         string
	device       ios.DeviceEntry
	tun          *tunnel.Tunnel
	rsdService   *ios.RsdService
	locSvc       *instruments.LocationSimulationService
	heartbeatEnd chan struct{}
	deviceInfo   *DeviceInfo

	logMu sync.Mutex
	logs  []LogEntry
}

var (
	globalEngine     = &Engine{}
	tlsConfigureOnce sync.Once
)

func configureTLSOnce(logFn func(string, string)) {
	tlsConfigureOnce.Do(func() {
		rootPool, err := x509.SystemCertPool()
		if err != nil || rootPool == nil {
			rootPool = x509.NewCertPool()
		}
		rootPool.AppendCertsFromPEM(embeddedCACertsPEM)

		if dt, ok := http.DefaultTransport.(*http.Transport); ok {
			cloned := dt.Clone()
			cloned.TLSClientConfig = &tls.Config{RootCAs: rootPool}
			http.DefaultTransport = cloned
		} else {
			http.DefaultTransport = &http.Transport{
				Proxy:                 http.ProxyFromEnvironment,
				ForceAttemptHTTP2:     true,
				MaxIdleConns:          32,
				IdleConnTimeout:       90 * time.Second,
				TLSHandshakeTimeout:   15 * time.Second,
				ExpectContinueTimeout: 1 * time.Second,
				TLSClientConfig:       &tls.Config{RootCAs: rootPool},
			}
		}
		if logFn != nil {
			logFn("info", fmt.Sprintf("TLS CA bundle loaded (%d bytes incl. Apple Root CA)", len(embeddedCACertsPEM)))
		}
	})
}

func (e *Engine) appendLog(level, msg string) {
	ts := time.Now().Format("15:04:05")
	e.logMu.Lock()
	e.logs = append(e.logs, LogEntry{
		Timestamp: ts,
		Level:     level,
		Message:   msg,
	})
	if len(e.logs) > 250 {
		e.logs = e.logs[len(e.logs)-250:]
	}
	e.logMu.Unlock()
}

func (e *Engine) GetLogs() []LogEntry {
	e.logMu.Lock()
	defer e.logMu.Unlock()
	out := make([]LogEntry, len(e.logs))
	copy(out, e.logs)
	return out
}

func (e *Engine) ClearLogs() {
	e.logMu.Lock()
	e.logs = nil
	e.logMu.Unlock()
}

func (e *Engine) Init(ddiDir string) EngineResponse {
	e.mu.Lock()
	defer e.mu.Unlock()

	configureTLSOnce(e.appendLog)

	if ddiDir != "" {
		_ = os.MkdirAll(ddiDir, 0o755)
		e.ddiDir = ddiDir
	}

	if !e.initialized {
		srv, err := NewLocalUsbmuxServer(e.appendLog)
		if err != nil {
			e.appendLog("error", fmt.Sprintf("usbmuxd init failed: %v", err))
			return EngineResponse{OK: false, Code: "INIT_FAILED", Message: err.Error()}
		}
		e.mux = srv
		_ = os.Setenv("USBMUXD_SOCKET_ADDRESS", "tcp://"+srv.Address())
		e.initialized = true
		e.appendLog("info", fmt.Sprintf("iOS GPS Core v%s готов (локальный usbmuxd %s)", coreVersion, srv.Address()))
	}

	return EngineResponse{OK: true, Version: coreVersion, Message: "Initialized"}
}

func (e *Engine) LoadPairing(raw []byte, filename string) EngineResponse {
	e.mu.Lock()
	defer e.mu.Unlock()

	if !e.initialized || e.mux == nil {
		return EngineResponse{OK: false, Code: "NOT_INITIALIZED", Message: "Engine not initialized"}
	}
	meta, err := e.mux.SetPairing(raw, filename)
	if err != nil {
		e.appendLog("error", fmt.Sprintf("Ошибка файла пары: %v", err))
		return EngineResponse{OK: false, Code: "INVALID_PAIRING", Message: err.Error()}
	}
	e.appendLog("info", fmt.Sprintf("Файл пары загружен: UDID=%s", meta.UDID))
	return EngineResponse{OK: true, Pairing: &meta, Message: "Pairing file loaded"}
}

func (e *Engine) closeLocked() {
	if e.locSvc != nil {
		e.locSvc.Close()
		e.locSvc = nil
	}
	if e.rsdService != nil {
		_ = e.rsdService.Close()
		e.rsdService = nil
	}
	if e.tun != nil {
		_ = e.tun.Close()
		e.tun = nil
	}
	if e.heartbeatEnd != nil {
		close(e.heartbeatEnd)
		e.heartbeatEnd = nil
	}
	e.connected = false
	e.mode = ""
}

func (e *Engine) Connect(targetIP string, autoMountDDI bool) EngineResponse {
	e.mu.Lock()
	defer e.mu.Unlock()

	if !e.initialized || e.mux == nil {
		return EngineResponse{OK: false, Code: "NOT_INITIALIZED", Message: "Engine not initialized"}
	}
	cleanIP := strings.TrimSpace(targetIP)
	if cleanIP == "" {
		return EngineResponse{OK: false, Code: "INVALID_IP", Message: "Укажите IP-адрес (для этого iPhone через Loopback VPN: 10.7.0.1)"}
	}
	_, _, _, pair := e.mux.GetConfig()
	if len(pair) == 0 {
		return EngineResponse{OK: false, Code: "PAIR_REQUIRED", Message: "Сначала импортируйте файл сопряжения (.plist / .mobiledevicepairing)"}
	}

	e.closeLocked()
	e.mux.SetTargetIP(cleanIP)
	e.appendLog("info", fmt.Sprintf("Подключение к %s:62078...", cleanIP))

	list, err := ios.ListDevices()
	if err != nil || len(list.DeviceList) == 0 {
		msg := "Устройство не найдено в локальном usbmuxd"
		if err != nil {
			msg = err.Error()
		}
		e.appendLog("error", msg)
		return EngineResponse{OK: false, Code: "NO_DEVICE", Message: msg}
	}
	dev := list.DeviceList[0]

	info := DeviceInfo{
		Udid: dev.Properties.SerialNumber,
		Name: "iPhone",
	}
	if vals, err := ios.GetValues(dev); err == nil {
		if vals.Value.DeviceName != "" {
			info.Name = vals.Value.DeviceName
		}
		info.ProductType = vals.Value.ProductType
		info.ProductVersion = vals.Value.ProductVersion
		e.appendLog("info", fmt.Sprintf("Lockdown OK: %s (iOS %s, %s)", info.Name, info.ProductVersion, info.ProductType))
	} else {
		e.appendLog("warn", fmt.Sprintf("GetValues предупреждение: %v", err))
	}

	// CRITICAL on iOS 17.4-27 network/loopback: start com.apple.mobile.heartbeat BEFORE CoreDeviceProxy!
	stopCh := make(chan struct{})
	e.heartbeatEnd = stopCh
	if !e.startHeartbeatLoop(dev, stopCh) {
		close(stopCh)
		e.heartbeatEnd = nil
	}

	if isModernIOS(info.ProductVersion) {
		if err := e.connectDVT(dev, autoMountDDI); err != nil {
			e.closeLocked()
			e.appendLog("error", fmt.Sprintf("Ошибка туннеля / DVT: %v", err))
			return EngineResponse{
				OK:      false,
				Code:    classifyError(err),
				Message: err.Error(),
				Device:  &info,
			}
		}
		info.Mode = "dvt"
	} else {
		e.device = dev
		e.mode = "legacy"
		e.connected = true
		info.Mode = "legacy"
	}

	e.deviceInfo = &info
	e.appendLog("info", fmt.Sprintf("Готово! %s (iOS %s) подключён [%s]", info.Name, info.ProductVersion, info.Mode))
	return EngineResponse{
		OK:        true,
		Connected: true,
		Device:    &info,
		Message:   fmt.Sprintf("%s (iOS %s) готов", info.Name, info.ProductVersion),
	}
}

func (e *Engine) startHeartbeatLoop(dev ios.DeviceEntry, stopCh <-chan struct{}) bool {
	conn, err := ios.ConnectToService(dev, "com.apple.mobile.heartbeat")
	if err != nil {
		e.appendLog("warn", fmt.Sprintf("Heartbeat не запущен: %v", err))
		return false
	}
	e.appendLog("info", "Heartbeat подключён (Marco/Polo)")

	firstPolo := make(chan struct{}, 1)
	go func() {
		defer conn.Close()
		go func() {
			<-stopCh
			_ = conn.Close()
		}()
		prw := ios.NewPlistCodecReadWriter(conn.Reader(), conn.Writer())
		loggedFirst := false
		for {
			var msg map[string]any
			if err := prw.Read(&msg); err != nil {
				return
			}
			if cmd, _ := msg["Command"].(string); cmd == "Marco" {
				if err := prw.Write(map[string]any{"Command": "Polo"}); err != nil {
					return
				}
				if !loggedFirst {
					loggedFirst = true
					e.appendLog("info", "Heartbeat Marco -> Polo OK")
					select {
					case firstPolo <- struct{}{}:
					default:
					}
				}
			}
		}
	}()

	select {
	case <-firstPolo:
	case <-time.After(1200 * time.Millisecond):
	}
	return true
}

func (e *Engine) openTunnelAndDVTOnce(dev ios.DeviceEntry) (ios.DeviceEntry, *tunnel.Tunnel, *ios.RsdService, *instruments.LocationSimulationService, error) {
	tunPort, err := pickFreePort()
	if err != nil {
		return dev, nil, nil, nil, fmt.Errorf("pick free port: %w", err)
	}
	e.appendLog("info", fmt.Sprintf("Запуск CoreDeviceProxy userspace-туннеля (порт %d)...", tunPort))
	tun, err := tunnel.ConnectUserSpaceTunnelLockdown(dev, tunPort)
	if err != nil {
		return dev, nil, nil, nil, fmt.Errorf("userspace tunnel failed: %w", err)
	}
	dev.UserspaceTUN = true
	dev.UserspaceTUNPort = tunPort
	e.appendLog("info", fmt.Sprintf("Туннель активен: [%s]:%d", tun.Address, tun.RsdPort))

	rsdSvc, err := ios.NewWithAddrPortDevice(tun.Address, tun.RsdPort, dev)
	if err != nil {
		_ = tun.Close()
		return dev, nil, nil, nil, fmt.Errorf("RSD connect failed: %w", err)
	}
	handshake, err := rsdSvc.Handshake()
	if err != nil {
		_ = rsdSvc.Close()
		_ = tun.Close()
		return dev, nil, nil, nil, fmt.Errorf("RSD handshake failed: %w", err)
	}
	dev.Rsd = handshake

	locSvc, err := instruments.NewLocationSimulationService(dev)
	if err != nil {
		_ = rsdSvc.Close()
		_ = tun.Close()
		return dev, nil, nil, nil, fmt.Errorf("open DVT LocationSimulation failed: %w", err)
	}
	return dev, &tun, &rsdSvc, locSvc, nil
}

func (e *Engine) connectDVT(dev ios.DeviceEntry, autoMountDDI bool) error {
	updatedDev, tun, rsdSvc, locSvc, err := e.openTunnelAndDVTOnce(dev)
	if err != nil && autoMountDDI && e.ddiDir != "" && classifyError(err) == "DDI_REQUIRED" {
		e.appendLog("warn", "DVT отсутствует в RSD — скачиваем и монтируем Personalized DDI...")
		if mountErr := e.mountDDI(dev); mountErr != nil {
			return fmt.Errorf("DVT unavailable and auto DDI mount failed: %w", mountErr)
		}
		time.Sleep(1200 * time.Millisecond)
		updatedDev, tun, rsdSvc, locSvc, err = e.openTunnelAndDVTOnce(dev)
	}
	if err != nil {
		return err
	}
	e.device = updatedDev
	e.tun = tun
	e.rsdService = rsdSvc
	e.locSvc = locSvc
	e.mode = "dvt"
	e.connected = true
	return nil
}

func (e *Engine) mountDDI(dev ios.DeviceEntry) error {
	if e.ddiDir == "" {
		return errors.New("DDI cache directory is not configured")
	}
	e.appendLog("info", fmt.Sprintf("Проверка/загрузка DDI в %s...", e.ddiDir))
	imgPath, err := imagemounter.DownloadImageFor(dev, e.ddiDir)
	if err != nil {
		return fmt.Errorf("download DDI failed: %w", err)
	}
	e.appendLog("info", fmt.Sprintf("DDI готов (%s) — подпись Apple TSS и монтирование...", imgPath))
	if err := imagemounter.MountImage(dev, imgPath); err != nil {
		return fmt.Errorf("mount DDI failed: %w", err)
	}
	e.appendLog("info", "Personalized DDI успешно смонтирован!")
	return nil
}

func (e *Engine) SetLocation(lat, lon float64) EngineResponse {
	if err := validateCoordinates(lat, lon); err != nil {
		return EngineResponse{OK: false, Code: "INVALID_COORDS", Message: err.Error()}
	}
	e.mu.Lock()
	defer e.mu.Unlock()

	if !e.connected {
		return EngineResponse{OK: false, Code: "NOT_CONNECTED", Message: "Сначала подключитесь к туннелю"}
	}

	if e.mode == "dvt" {
		if e.locSvc == nil {
			svc, err := instruments.NewLocationSimulationService(e.device)
			if err != nil {
				return EngineResponse{OK: false, Code: classifyError(err), Message: err.Error()}
			}
			e.locSvc = svc
		}
		if err := e.locSvc.StartSimulateLocation(lat, lon); err != nil {
			e.locSvc.Close()
			e.locSvc = nil
			e.appendLog("error", fmt.Sprintf("Ошибка отправки GPS: %v", err))
			return EngineResponse{OK: false, Code: classifyError(err), Message: err.Error()}
		}
	} else {
		latStr := strconv.FormatFloat(lat, 'f', 6, 64)
		lonStr := strconv.FormatFloat(lon, 'f', 6, 64)
		if err := simlocation.SetLocation(e.device, latStr, lonStr); err != nil {
			e.appendLog("error", fmt.Sprintf("Ошибка legacy GPS: %v", err))
			return EngineResponse{OK: false, Code: classifyError(err), Message: err.Error()}
		}
	}

	latCopy := lat
	lonCopy := lon
	return EngineResponse{OK: true, Connected: true, Lat: &latCopy, Lon: &lonCopy}
}

func (e *Engine) ClearLocation() EngineResponse {
	e.mu.Lock()
	defer e.mu.Unlock()

	if !e.connected {
		return EngineResponse{OK: false, Code: "NOT_CONNECTED", Message: "Нет активного подключения"}
	}
	if e.mode == "dvt" {
		if e.locSvc != nil {
			if err := e.locSvc.StopSimulateLocation(); err != nil {
				return EngineResponse{OK: false, Code: classifyError(err), Message: err.Error()}
			}
		}
	} else {
		if err := simlocation.ResetLocation(e.device); err != nil {
			return EngineResponse{OK: false, Code: classifyError(err), Message: err.Error()}
		}
	}
	e.appendLog("info", "Симуляция остановлена — восстановлен реальный GPS")
	return EngineResponse{OK: true, Connected: true, Message: "GPS reset"}
}

func (e *Engine) Disconnect() EngineResponse {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.closeLocked()
	e.appendLog("info", "Туннель закрыт")
	return EngineResponse{OK: true, Connected: false, Message: "Disconnected"}
}

func pickFreePort() (int, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	_ = ln.Close()
	return port, nil
}

func validateCoordinates(lat, lon float64) error {
	if lat < -90 || lat > 90 {
		return fmt.Errorf("широта %.6f вне диапазона [-90, 90]", lat)
	}
	if lon < -180 || lon > 180 {
		return fmt.Errorf("долгота %.6f вне диапазона [-180, 180]", lon)
	}
	return nil
}

func isModernIOS(versionStr string) bool {
	if versionStr == "" {
		return true
	}
	v, err := semver.NewVersion(versionStr)
	if err != nil {
		return true
	}
	return !v.LessThan(semver.MustParse("17.0.0"))
}

func classifyError(err error) string {
	if err == nil {
		return ""
	}
	msg := strings.ToLower(err.Error())
	switch {
	case strings.Contains(msg, "passwordprotected") || strings.Contains(msg, "device is locked"):
		return "DEVICE_LOCKED"
	case strings.Contains(msg, "invalidhostid") || strings.Contains(msg, "readpair failed") || strings.Contains(msg, "pair"):
		return "PAIR_REQUIRED"
	case strings.Contains(msg, "developer disk image") || strings.Contains(msg, "not available in rsd") || strings.Contains(msg, "imagemounter"):
		return "DDI_REQUIRED"
	case strings.Contains(msg, "developer mode") || strings.Contains(msg, "developermode"):
		return "DEV_MODE_REQUIRED"
	case strings.Contains(msg, "connection refused") || strings.Contains(msg, "i/o timeout") || strings.Contains(msg, "no route"):
		return "LOOPBACK_UNREACHABLE"
	default:
		return "BRIDGE_ERROR"
	}
}

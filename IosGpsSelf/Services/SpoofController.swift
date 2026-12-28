import Combine
import Foundation
import MapKit
import SwiftUI

struct SearchSuggestion: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let point: GeoPoint
}

@MainActor
final class SpoofController: ObservableObject {
    let store = StorageStore()

    @Published var stage: ConnectionStage = .idle
    @Published var statusMessage: String = "Импортируйте файл пары и включите Loopback VPN (10.7.0.1)"
    @Published var targetIP: String
    @Published var pairingMeta: CorePairingMeta?
    @Published var pairingFilename: String = ""
    @Published var deviceInfo: CoreDeviceInfo?

    @Published var mode: SimulationMode = .teleport
    @Published var mapLayer: MapLayerChoice = .standard
    @Published var selectedPoint: GeoPoint = GeoPoint(lat: 43.238949, lon: 76.889709)
    @Published var activeLocation: GeoPoint?
    @Published var isSimulating: Bool = false

    @Published var routePoints: [GeoPoint] = []
    @Published var isRoutePlaying: Bool = false
    @Published var isRoutePaused: Bool = false
    @Published var routeProgress: Double = 0.0
    @Published var routeSpeedKmh: Double = 30.0
    @Published var routeLoop: Bool = false

    @Published var joystickSpeedKmh: Double = 12.0
    @Published var isJoystickActive: Bool = false

    @Published var favorites: [SavedPlace] = []
    @Published var savedRoutes: [SavedRoute] = []
    @Published var logs: [CoreLogEntry] = []

    @Published var searchQuery: String = ""
    @Published var searchResults: [SearchSuggestion] = []
    @Published var isSearching: Bool = false
    @Published var searchError: String?

    @Published var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 43.238949, longitude: 76.889709),
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )
    )

    private var routeTask: Task<Void, Never>?
    private var joystickTask: Task<Void, Never>?
    private var joyDx: Double = 0
    private var joyDy: Double = 0

    init() {
        self.targetIP = store.loadTargetIP()
        self.favorites = store.loadFavorites()
        self.savedRoutes = store.loadRoutes()
        Task {
            await bootstrapCore()
        }
    }

    func bootstrapCore() async {
        let initRes = await GoBridge.shared.initialize(ddiDir: store.ddiCacheDir.path)
        if !initRes.ok {
            statusMessage = "Ошибка запуска ядра: \(initRes.message ?? "")"
        }
        if let (data, name) = store.loadSavedPairingData() {
            let res = await GoBridge.shared.loadPairingFile(data: data, filename: name)
            if res.ok {
                pairingMeta = res.pairing
                pairingFilename = name
                statusMessage = "Пара загружена (\(res.pairing?.udid.prefix(12) ?? "")). Включите Loopback VPN и нажмите «Подкл.»"
            }
        }
        await refreshLogs()
    }

    func importPairingFile(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent
            Task {
                let res = await GoBridge.shared.loadPairingFile(data: data, filename: name)
                if res.ok {
                    try? store.savePairingFile(data: data, originalName: name)
                    pairingMeta = res.pairing
                    pairingFilename = name
                    statusMessage = "Файл пары импортирован (\(name)). Нажмите «Подключить»"
                } else {
                    statusMessage = res.message ?? "Некорректный файл пары"
                }
                await refreshLogs()
            }
        } catch {
            statusMessage = "Не удалось прочитать файл: \(error.localizedDescription)"
        }
    }

    func removePairingFile() {
        store.deleteSavedPairing()
        pairingMeta = nil
        pairingFilename = ""
        statusMessage = "Файл пары удалён"
    }

    func connect() {
        let cleanIP = targetIP.trimmingCharacters(in: .whitespacesAndNewlines)
        store.saveTargetIP(cleanIP)
        stage = .connecting
        statusMessage = "Подключение к \(cleanIP):62078 (Heartbeat + CoreDeviceProxy + DVT)..."
        Task {
            let res = await GoBridge.shared.connect(targetIP: cleanIP, autoMountDDI: true)
            if res.ok {
                deviceInfo = res.device
                stage = .ready
                statusMessage = res.message ?? "Готов к подмене GPS"
            } else {
                stage = .error
                switch res.code {
                case "PAIR_REQUIRED":
                    statusMessage = "Импортируйте корректный файл пары (.plist) для этого iPhone"
                case "LOOPBACK_UNREACHABLE":
                    statusMessage = "Недоступен \(cleanIP):62078 — включите Loopback VPN (Clash Mi / WireGuard) и Wi-Fi"
                case "DEV_MODE_REQUIRED":
                    statusMessage = "Включите «Режим разработчика» в Настройки → Конфиденциальность"
                default:
                    statusMessage = res.message ?? "Ошибка подключения"
                }
            }
            await refreshLogs()
        }
    }

    func disconnect() {
        stopRoute()
        stopJoystick()
        Task {
            _ = await GoBridge.shared.disconnect()
            stage = .idle
            isSimulating = false
            activeLocation = nil
            statusMessage = "Отключено"
            await refreshLogs()
        }
    }

    func onMapTapped(_ point: GeoPoint) {
        selectedPoint = point
        if mode == .route {
            routePoints.append(point)
        }
    }

    func focusCamera(on point: GeoPoint, spanDelta: Double = 0.025) {
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: point.coordinate,
                    span: MKCoordinateSpan(latitudeDelta: spanDelta, longitudeDelta: spanDelta)
                )
            )
        }
    }

    func selectPoint(_ point: GeoPoint, pan: Bool = true) {
        selectedPoint = point
        searchResults = []
        searchError = nil
        if pan {
            focusCamera(on: point)
        }
    }

    func teleport(to point: GeoPoint? = nil) {
        let target = point ?? selectedPoint
        stopRoute()
        Task {
            await sendPoint(target)
        }
    }

    func clearLocation() {
        stopRoute()
        stopJoystick()
        Task {
            let res = await GoBridge.shared.clearLocation()
            if res.ok {
                isSimulating = false
                activeLocation = nil
                statusMessage = "Реальный GPS восстановлен"
            } else {
                statusMessage = res.message ?? "Ошибка сброса GPS"
            }
            await refreshLogs()
        }
    }

    func updateJoystick(dx: Double, dy: Double) {
        joyDx = dx
        joyDy = dy
        let (_, strength) = GeoMath.joystickVectorToBearingAndStrength(dx: dx, dy: dy)
        if strength < 0.05 {
            stopJoystick()
            return
        }
        stopRoute()
        guard joystickTask == nil else { return }
        isJoystickActive = true

        joystickTask = Task { [weak self] in
            guard let self else { return }
            var current = self.activeLocation ?? self.selectedPoint
            let tickSec = 0.4
            while !Task.isCancelled {
                let (bearing, mag) = GeoMath.joystickVectorToBearingAndStrength(dx: self.joyDx, dy: self.joyDy)
                if mag < 0.05 { break }
                let stepMeters = (self.joystickSpeedKmh / 3.6) * tickSec * mag
                current = GeoMath.moveByBearing(from: current, distanceMeters: stepMeters, bearingDegrees: bearing)
                self.selectedPoint = current
                await self.sendPoint(current, refreshLogsAfter: false)
                try? await Task.sleep(nanoseconds: UInt64(tickSec * 1_000_000_000))
            }
            self.isJoystickActive = false
            self.joystickTask = nil
        }
    }

    func stopJoystick() {
        joyDx = 0
        joyDy = 0
        joystickTask?.cancel()
        joystickTask = nil
        isJoystickActive = false
    }

    func startRoute() {
        guard routePoints.count >= 2 else { return }
        stopJoystick()
        stopRoute()
        let pts = routePoints
        let totalDist = GeoMath.totalRouteDistanceMeters(pts)
        isRoutePlaying = true
        isRoutePaused = false
        routeProgress = 0

        routeTask = Task { [weak self] in
            guard let self else { return }
            var traveled = 0.0
            let tickSec = 0.8
            if let first = pts.first {
                await self.sendPoint(first)
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(tickSec * 1_000_000_000))
                if Task.isCancelled { break }
                if self.isRoutePaused { continue }
                traveled += (self.routeSpeedKmh / 3.6) * tickSec
                if traveled >= totalDist {
                    if self.routeLoop {
                        traveled = traveled.truncatingRemainder(dividingBy: max(1.0, totalDist))
                    } else {
                        let (endPt, _) = GeoMath.pointAlongRoute(pts, traveledMeters: totalDist)
                        self.routeProgress = 1.0
                        self.selectedPoint = endPt
                        await self.sendPoint(endPt)
                        self.isRoutePlaying = false
                        self.isRoutePaused = false
                        break
                    }
                }
                let (pt, prog) = GeoMath.pointAlongRoute(pts, traveledMeters: traveled)
                self.routeProgress = prog
                self.selectedPoint = pt
                await self.sendPoint(pt, refreshLogsAfter: false)
            }
            self.routeTask = nil
        }
    }

    func toggleRoutePause() {
        isRoutePaused.toggle()
    }

    func stopRoute() {
        routeTask?.cancel()
        routeTask = nil
        isRoutePlaying = false
        isRoutePaused = false
        routeProgress = 0
    }

    func undoRoutePoint() {
        if !routePoints.isEmpty {
            routePoints.removeLast()
        }
    }

    func clearRoute() {
        stopRoute()
        routePoints.removeAll()
    }

    func addFavorite(name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = clean.isEmpty
            ? String(format: "%.5f, %.5f", selectedPoint.lat, selectedPoint.lon)
            : clean
        favorites.insert(SavedPlace(name: finalName, point: selectedPoint), at: 0)
        store.saveFavorites(favorites)
    }

    func deleteFavorite(_ id: String) {
        favorites.removeAll { $0.id == id }
        store.saveFavorites(favorites)
    }

    func saveCurrentRoute(name: String) {
        guard routePoints.count >= 2 else { return }
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = clean.isEmpty ? "Маршрут (\(routePoints.count) точек)" : clean
        savedRoutes.insert(SavedRoute(name: finalName, points: routePoints, speedKmh: routeSpeedKmh), at: 0)
        store.saveRoutes(savedRoutes)
    }

    func loadSavedRoute(_ route: SavedRoute) {
        stopRoute()
        mode = .route
        routePoints = route.points
        routeSpeedKmh = route.speedKmh
        if let first = route.points.first {
            selectPoint(first, pan: true)
        }
    }

    func deleteSavedRoute(_ id: String) {
        savedRoutes.removeAll { $0.id == id }
        store.saveRoutes(savedRoutes)
    }

    func performSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }

        if let direct = GeoMath.parseDirectCoordinates(q) {
            selectPoint(direct, pan: true)
            return
        }

        isSearching = true
        searchError = nil
        Task {
            let req = MKLocalSearch.Request()
            req.naturalLanguageQuery = q
            let search = MKLocalSearch(request: req)
            do {
                let response = try await search.start()
                let items = response.mapItems.prefix(5).map { item -> SearchSuggestion in
                    let coord = item.placemark.coordinate
                    let title = item.name ?? item.placemark.title ?? q
                    let subtitle = item.placemark.title ?? ""
                    return SearchSuggestion(title: title, subtitle: subtitle, point: GeoPoint(coord))
                }
                searchResults = items
                if items.isEmpty {
                    searchError = "Ничего не найдено"
                }
            } catch {
                searchResults = []
                searchError = "Поиск недоступен: \(error.localizedDescription)"
            }
            isSearching = false
        }
    }

    func refreshLogs() async {
        logs = await GoBridge.shared.getLogs()
    }

    func clearLogs() {
        Task {
            await GoBridge.shared.clearLogs()
            logs = []
        }
    }

    private func sendPoint(_ point: GeoPoint, refreshLogsAfter: Bool = true) async {
        guard stage == .ready else {
            statusMessage = "Сначала подключитесь (иконка цепи/терминала сверху)"
            return
        }
        let res = await GoBridge.shared.setLocation(lat: point.lat, lon: point.lon)
        if res.ok {
            activeLocation = point
            isSimulating = true
        } else {
            statusMessage = res.message ?? "Ошибка отправки GPS"
            if res.code == "NOT_CONNECTED" {
                stage = .error
            }
        }
        if refreshLogsAfter {
            await refreshLogs()
        }
    }
}

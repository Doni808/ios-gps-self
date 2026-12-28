import MapKit
import SwiftUI

struct MainView: View {
    @EnvironmentObject private var controller: SpoofController

    @State private var showConnectionSheet = false
    @State private var showSettingsSheet = false
    @State private var showSaveFavoriteAlert = false
    @State private var showSaveRouteAlert = false
    @State private var nameDraft = ""

    private var currentMapStyle: MapStyle {
        switch controller.mapLayer {
        case .standard: return .standard(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        case .imagery: return .imagery(elevation: .realistic)
        }
    }

    var body: some View {
        ZStack {
            // 1. Fullscreen Native Apple MapKit (iOS 17+)
            MapReader { proxy in
                Map(position: $controller.cameraPosition) {
                    if controller.routePoints.count >= 2 {
                        MapPolyline(coordinates: controller.routePoints.map(\.coordinate))
                            .stroke(.cyan, lineWidth: 5)
                    }

                    ForEach(Array(controller.routePoints.enumerated()), id: \.offset) { idx, pt in
                        Annotation("", coordinate: pt.coordinate) {
                            ZStack {
                                Circle().fill(Color.black.opacity(0.85)).frame(width: 22, height: 22)
                                Circle().fill(Color.cyan).frame(width: 17, height: 17)
                                Text("\(idx + 1)")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.black)
                            }
                        }
                    }

                    Annotation("Цель", coordinate: controller.selectedPoint.coordinate) {
                        ZStack {
                            Circle().fill(Color.cyan.opacity(0.25)).frame(width: 40, height: 40)
                            Circle().fill(Color.black).frame(width: 20, height: 20)
                            Circle().fill(Color.cyan).frame(width: 15, height: 15)
                            Circle().fill(Color.white).frame(width: 6, height: 6)
                        }
                    }

                    if let active = controller.activeLocation {
                        Annotation("iPhone GPS", coordinate: active.coordinate) {
                            ZStack {
                                Circle().fill(Color.green.opacity(0.28)).frame(width: 48, height: 48)
                                Circle().fill(Color.black).frame(width: 22, height: 22)
                                Circle().fill(Color.green).frame(width: 17, height: 17)
                                Circle().fill(Color.white).frame(width: 7, height: 7)
                            }
                        }
                    }
                }
                .mapStyle(currentMapStyle)
                .ignoresSafeArea()
                .onTapGesture { screenCoord in
                    if let coord = proxy.convert(screenCoord, from: .local) {
                        controller.onMapTapped(GeoPoint(coord))
                    }
                }
            }

            // 2. Top Overlay (Status Bar + Search + Map Style Chips)
            VStack(spacing: 8) {
                topStatusBar
                searchOverlay
                mapLayerChips
                Spacer()
                bottomControlPanel
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 6)
        }
        .sheet(isPresented: $showConnectionSheet) {
            ConnectionSheetView()
                .environmentObject(controller)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheetView()
                .environmentObject(controller)
        }
        .alert("Сохранить точку", isPresented: $showSaveFavoriteAlert) {
            TextField("Например: Дом, Офис, Центр", text: $nameDraft)
            Button("Сохранить") {
                controller.addFavorite(name: nameDraft)
                nameDraft = ""
            }
            Button("Отмена", role: .cancel) { nameDraft = "" }
        }
        .alert("Сохранить маршрут", isPresented: $showSaveRouteAlert) {
            TextField("Например: Прогулка по парку", text: $nameDraft)
            Button("Сохранить") {
                controller.saveCurrentRoute(name: nameDraft)
                nameDraft = ""
            }
            Button("Отмена", role: .cancel) { nameDraft = "" }
        }
    }

    private var statusDotColor: Color {
        switch controller.stage {
        case .ready: return .green
        case .connecting: return .cyan
        case .error: return .red
        case .idle: return .gray
        }
    }

    private var primaryStatusTitle: String {
        switch controller.stage {
        case .ready:
            if let dev = controller.deviceInfo {
                return "\(dev.name) (iOS \(dev.productVersion))"
            }
            return "Туннель активен"
        case .connecting:
            return "Подключение к \(controller.targetIP)..."
        case .error:
            return "Ошибка подключения"
        case .idle:
            return controller.pairingMeta == nil ? "Нужен файл пары (.plist)" : "Готов к подключению (\(controller.targetIP))"
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 11, height: 11)

            VStack(alignment: .leading, spacing: 2) {
                Text(primaryStatusTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(
                    controller.activeLocation.map {
                        String(format: "Активный GPS: %.5f, %.5f", $0.lat, $0.lon)
                    } ?? controller.statusMessage
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { showConnectionSheet = true }

            if controller.stage != .ready {
                Button {
                    if controller.pairingMeta == nil {
                        showConnectionSheet = true
                    } else {
                        controller.connect()
                    }
                } label: {
                    if controller.stage == .connecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Подкл.", systemImage: "bolt.horizontal.fill")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .foregroundStyle(.black)
                .controlSize(.small)
            }

            Button {
                Task { await controller.refreshLogs() }
                showConnectionSheet = true
            } label: {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(controller.stage == .ready ? .green : .white)
                    .frame(width: 32, height: 32)
            }

            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var searchOverlay: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Поиск адреса или «43.2389, 76.8897»", text: $controller.searchQuery)
                    .font(.subheadline)
                    .submitLabel(.search)
                    .onSubmit { controller.performSearch() }
                if controller.isSearching {
                    ProgressView().controlSize(.small)
                } else if !controller.searchQuery.isEmpty {
                    Button {
                        controller.searchQuery = ""
                        controller.searchResults = []
                        controller.searchError = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if !controller.searchResults.isEmpty || controller.searchError != nil {
                VStack(alignment: .leading, spacing: 0) {
                    if let err = controller.searchError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(10)
                    } else {
                        ForEach(controller.searchResults) { item in
                            Button {
                                controller.selectPoint(item.point, pan: true)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "mappin.circle.fill")
                                        .foregroundStyle(.cyan)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        if !item.subtitle.isEmpty {
                                            Text(item.subtitle)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                            }
                            Divider()
                        }
                    }
                }
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
    }

    private var mapLayerChips: some View {
        HStack(spacing: 6) {
            ForEach(MapLayerChoice.allCases) { layer in
                Button {
                    controller.mapLayer = layer
                } label: {
                    Text(layer.rawValue)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            controller.mapLayer == layer
                                ? Color.cyan.opacity(0.28)
                                : Color.black.opacity(0.55),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                controller.mapLayer == layer ? Color.cyan : Color.white.opacity(0.15),
                                lineWidth: 1
                            )
                        )
                        .foregroundStyle(.white)
                }
            }
            Spacer()
        }
    }

    private var bottomControlPanel: some View {
        VStack(spacing: 10) {
            Picker("Режим", selection: $controller.mode) {
                ForEach(SimulationMode.allCases) { m in
                    Label(m.title, systemImage: m.systemImage).tag(m)
                }
            }
            .pickerStyle(.segmented)

            switch controller.mode {
            case .teleport:
                teleportControls
            case .joystick:
                joystickControls
            case .route:
                routeControls
            }
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var teleportControls: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Выбранная точка (WGS-84)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(String(format: "%.6f, %.6f", controller.selectedPoint.lat, controller.selectedPoint.lon))
                        .font(.subheadline.monospaced().weight(.semibold))
                        .foregroundStyle(.white)
                }
                Spacer()
                Button {
                    showSaveFavoriteAlert = true
                } label: {
                    Image(systemName: "bookmark.fill")
                        .padding(8)
                        .background(Color.white.opacity(0.1), in: Circle())
                }
                .foregroundStyle(.cyan)
            }

            HStack(spacing: 10) {
                Button {
                    controller.teleport()
                } label: {
                    Label("Установить локацию", systemImage: "location.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .foregroundStyle(.black)
                .disabled(controller.stage != .ready)

                Button {
                    controller.clearLocation()
                } label: {
                    Label("Сброс", systemImage: "location.slash.fill")
                        .font(.subheadline.weight(.medium))
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(controller.stage != .ready || !controller.isSimulating)
            }

            if !controller.favorites.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(controller.favorites) { fav in
                            Button {
                                controller.selectPoint(fav.point, pan: true)
                                if controller.stage == .ready {
                                    controller.teleport(to: fav.point)
                                }
                            } label: {
                                Label(fav.name, systemImage: "bookmark.fill")
                                    .font(.caption)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.white.opacity(0.1), in: Capsule())
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                }
            }
        }
    }

    private var joystickControls: some View {
        HStack(spacing: 16) {
            VirtualJoystickView(
                enabled: controller.stage == .ready,
                size: 136,
                onMove: { dx, dy in controller.updateJoystick(dx: dx, dy: dy) },
                onRelease: { controller.stopJoystick() }
            )

            VStack(alignment: .leading, spacing: 8) {
                Text("Скорость: \(Int(controller.joystickSpeedKmh)) км/ч")
                    .font(.subheadline.weight(.semibold))
                let cur = controller.activeLocation ?? controller.selectedPoint
                Text(String(format: "%.5f, %.5f", cur.lat, cur.lon))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    ForEach([5.0, 12.0, 25.0, 60.0], id: \.self) { spd in
                        Button("\(Int(spd))") {
                            controller.joystickSpeedKmh = spd
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            abs(controller.joystickSpeedKmh - spd) < 1 ? Color.cyan : Color.white.opacity(0.1),
                            in: Capsule()
                        )
                        .foregroundStyle(abs(controller.joystickSpeedKmh - spd) < 1 ? .black : .white)
                    }
                }

                Button {
                    controller.clearLocation()
                } label: {
                    Label("Сбросить GPS", systemImage: "location.slash.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .disabled(controller.stage != .ready || !controller.isSimulating)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var routeControls: some View {
        let totalMeters = GeoMath.totalRouteDistanceMeters(controller.routePoints)
        let distText = totalMeters >= 1000
            ? String(format: "%.2f км", totalMeters / 1000.0)
            : String(format: "%.0f м", totalMeters)

        return VStack(spacing: 8) {
            HStack {
                Text(
                    controller.routePoints.isEmpty
                        ? "Нажимайте на карту для добавления точек"
                        : "Точек: \(controller.routePoints.count) • Длина: \(distText)"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button { controller.undoRoutePoint() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(controller.routePoints.isEmpty || controller.isRoutePlaying)
                Button { showSaveRouteAlert = true } label: { Image(systemName: "square.and.arrow.down") }
                    .disabled(controller.routePoints.count < 2)
                Button { controller.clearRoute() } label: { Image(systemName: "trash") }
                    .disabled(controller.routePoints.isEmpty)
            }
            .foregroundStyle(.cyan)

            if controller.isRoutePlaying {
                ProgressView(value: controller.routeProgress)
                    .tint(.cyan)
            }

            HStack {
                Text("\(Int(controller.routeSpeedKmh)) км/ч")
                    .font(.caption.monospaced())
                    .frame(width: 56, alignment: .leading)
                Slider(value: $controller.routeSpeedKmh, in: 3...150)
                    .tint(.cyan)
                Toggle("Цикл", isOn: $controller.routeLoop)
                    .labelsHidden()
                Text("Цикл").font(.caption2).foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if !controller.isRoutePlaying {
                    Button {
                        controller.startRoute()
                    } label: {
                        Label("Запустить маршрут", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .foregroundStyle(.black)
                    .disabled(controller.stage != .ready || controller.routePoints.count < 2)
                } else {
                    Button {
                        controller.toggleRoutePause()
                    } label: {
                        Label(
                            controller.isRoutePaused ? "Продолжить" : "Пауза",
                            systemImage: controller.isRoutePaused ? "play.fill" : "pause.fill"
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.cyan)
                    .foregroundStyle(.black)

                    Button {
                        controller.stopRoute()
                    } label: {
                        Label("Стоп", systemImage: "stop.fill")
                            .padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
            }
        }
    }
}

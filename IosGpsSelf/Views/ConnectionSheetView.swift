import SwiftUI
import UniformTypeIdentifiers

struct ConnectionSheetView: View {
    @EnvironmentObject private var controller: SpoofController
    @Environment(\.dismiss) private var dismiss

    @State private var showFileImporter = false
    @State private var loopbackProfileURL: URL?

    var body: some View {
        NavigationStack {
            List {
                // 1. Pairing file section
                Section {
                    if let meta = controller.pairingMeta {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Файл пары загружен", systemImage: "checkmark.seal.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.green)
                            Text("Файл: \(controller.pairingFilename)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("UDID: \(meta.udid)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Импортируйте файл сопряжения (.plist / .mobiledevicepairing), созданный 1 раз по кабелю (через ПК / idevice_pair / SideStore / Android-пульт).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label(
                                controller.pairingMeta == nil ? "Импортировать Pairing File" : "Заменить файл пары",
                                systemImage: "doc.badge.plus"
                            )
                        }
                        Spacer()
                        if controller.pairingMeta != nil {
                            Button(role: .destructive) {
                                controller.removePairingFile()
                            } label: {
                                Image(systemName: "trash")
                            }
                        }
                    }
                } header: {
                    Text("1. Файл сопряжения (1 раз для iPhone)")
                }

                // 2. Loopback VPN / Wi-Fi target section
                Section {
                    HStack {
                        Text("IP цели")
                            .font(.subheadline)
                        TextField("10.7.0.1", text: $controller.targetIP)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                    }

                    HStack(spacing: 8) {
                        Button("Этот iPhone (10.7.0.1)") {
                            controller.targetIP = "10.7.0.1"
                        }
                        .font(.caption)
                        .buttonStyle(.bordered)

                        if let url = loopbackProfileURL {
                            ShareLink(item: url) {
                                Label("Loopback.yaml (Clash Mi)", systemImage: "square.and.arrow.up")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Text("Для смены GPS на ЭТОМ iPhone: установите бесплатный Clash Mi (App Store), импортируйте Loopback.yaml, включите TUN и Wi-Fi, затем нажмите «Подключить». Также можно указать Wi-Fi IP другого сопряжённого iPhone.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("2. Loopback VPN (10.7.0.1) или Wi-Fi IP")
                }

                // 3. Connect / Disconnect controls
                Section {
                    HStack(spacing: 10) {
                        Button {
                            controller.connect()
                        } label: {
                            Label("Подключить", systemImage: "bolt.horizontal.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                        .foregroundStyle(.black)
                        .disabled(controller.stage == .connecting)

                        Button(role: .destructive) {
                            controller.disconnect()
                        } label: {
                            Label("Стоп", systemImage: "xmark.circle.fill")
                        }
                        .buttonStyle(.bordered)
                    }
                } header: {
                    Text("3. Управление туннелем CoreDeviceProxy + DVT")
                }

                // 4. Logs section
                Section {
                    HStack {
                        Button {
                            let text = controller.logs.map { "[\($0.timestamp)] [\($0.level)] \($0.message)" }.joined(separator: "\n")
                            UIPasteboard.general.string = text
                        } label: {
                            Label("Копировать", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                        Spacer()
                        Button {
                            Task { await controller.refreshLogs() }
                        } label: {
                            Label("Обновить", systemImage: "arrow.clockwise")
                                .font(.caption)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            controller.clearLogs()
                        } label: {
                            Text("Очистить").font(.caption)
                        }
                    }

                    if controller.logs.isEmpty {
                        Text("Логи пусты")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(controller.logs.reversed()) { entry in
                            Text("\(entry.timestamp)  \(entry.message)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(colorForLevel(entry.level))
                                .textSelection(.enabled)
                        }
                    }
                } header: {
                    Text("Журнал диагностики (\(controller.logs.count))")
                }
            }
            .navigationTitle("Подключение iPhone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .onAppear {
                loopbackProfileURL = controller.store.writeLoopbackClashProfile()
                Task { await controller.refreshLogs() }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data, .propertyList, .xml, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    controller.importPairingFile(from: url)
                }
            }
        }
    }

    private func colorForLevel(_ level: String) -> Color {
        switch level {
        case "error": return .red
        case "warn": return .yellow
        default: return .primary
        }
    }
}

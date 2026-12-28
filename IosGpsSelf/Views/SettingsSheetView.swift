import SwiftUI

struct SettingsSheetView: View {
    @EnvironmentObject private var controller: SpoofController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Избранные точки (\(controller.favorites.count))") {
                    ForEach(controller.favorites) { fav in
                        Button {
                            controller.selectPoint(fav.point, pan: true)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(fav.name)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(String(format: "%.5f, %.5f", fav.point.lat, fav.point.lon))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            controller.deleteFavorite(controller.favorites[idx].id)
                        }
                    }
                }

                if !controller.savedRoutes.isEmpty {
                    Section("Сохранённые маршруты (\(controller.savedRoutes.count))") {
                        ForEach(controller.savedRoutes) { route in
                            Button {
                                controller.loadSavedRoute(route)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(route.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("\(route.points.count) точек • \(Int(route.speedKmh)) км/ч")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                controller.deleteSavedRoute(controller.savedRoutes[idx].id)
                            }
                        }
                    }
                }

                Section("О приложении") {
                    LabeledContent("Движок", value: "go-ios CoreDeviceProxy + DVT")
                    LabeledContent("Поддержка iOS", value: "iOS 17.0 – 27.x")
                    LabeledContent("Подпись DDI", value: "Apple TSS (Apple Root CA)")
                }
            }
            .navigationTitle("Избранное и маршруты")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
    }
}

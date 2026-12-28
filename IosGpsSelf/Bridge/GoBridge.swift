import Foundation

/// Swift wrapper around the statically linked Go `libiosgpscore.a` C ABI.
final class GoBridge {
    static let shared = GoBridge()
    private let queue = DispatchQueue(label: "com.iosgps.self.gobridge", qos: .userInitiated)
    private let decoder = JSONDecoder()

    private init() {}

    func initialize(ddiDir: String) async -> CoreResponse {
        await runOnBridge {
            ddiDir.withCString { cPath in
                self.consumeResponse(IosGps_Init(UnsafeMutablePointer(mutating: cPath)))
            }
        }
    }

    func loadPairingFile(data: Data, filename: String) async -> CoreResponse {
        await runOnBridge {
            data.withUnsafeBytes { rawBuf in
                filename.withCString { cName in
                    self.consumeResponse(
                        IosGps_LoadPairingFile(
                            UnsafeMutableRawPointer(mutating: rawBuf.baseAddress),
                            Int32(rawBuf.count),
                            UnsafeMutablePointer(mutating: cName)
                        )
                    )
                }
            }
        }
    }

    func connect(targetIP: String, autoMountDDI: Bool = true) async -> CoreResponse {
        await runOnBridge {
            targetIP.withCString { cIP in
                self.consumeResponse(
                    IosGps_Connect(UnsafeMutablePointer(mutating: cIP), autoMountDDI ? 1 : 0)
                )
            }
        }
    }

    func setLocation(lat: Double, lon: Double) async -> CoreResponse {
        await runOnBridge {
            self.consumeResponse(IosGps_SetLocation(lat, lon))
        }
    }

    func clearLocation() async -> CoreResponse {
        await runOnBridge {
            self.consumeResponse(IosGps_ClearLocation())
        }
    }

    func disconnect() async -> CoreResponse {
        await runOnBridge {
            self.consumeResponse(IosGps_Disconnect())
        }
    }

    func getLogs() async -> [CoreLogEntry] {
        await runOnBridge {
            guard let ptr = IosGps_GetLogs() else { return [] }
            defer { IosGps_FreeString(ptr) }
            let str = String(cString: ptr)
            guard let data = str.data(using: .utf8),
                  let parsed = try? self.decoder.decode([CoreLogEntry].self, from: data)
            else { return [] }
            return parsed
        }
    }

    func clearLogs() async {
        await runOnBridge {
            IosGps_ClearLogs()
        }
    }

    private func runOnBridge<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            queue.async {
                cont.resume(returning: work())
            }
        }
    }

    private func consumeResponse(_ ptr: UnsafeMutablePointer<CChar>?) -> CoreResponse {
        guard let ptr else {
            return CoreResponse(
                ok: false,
                code: "NULL_PTR",
                message: "Нет ответа от ядра iosgpscore",
                version: nil,
                device: nil,
                pairing: nil,
                connected: false,
                lat: nil,
                lon: nil
            )
        }
        defer { IosGps_FreeString(ptr) }
        let jsonStr = String(cString: ptr)
        guard let data = jsonStr.data(using: .utf8),
              let parsed = try? decoder.decode(CoreResponse.self, from: data)
        else {
            return CoreResponse(
                ok: false,
                code: "DECODE_ERROR",
                message: "Ошибка декодирования ответа ядра: \(jsonStr)",
                version: nil,
                device: nil,
                pairing: nil,
                connected: false,
                lat: nil,
                lon: nil
            )
        }
        return parsed
    }
}

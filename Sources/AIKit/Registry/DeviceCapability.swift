import Foundation

#if canImport(Darwin)
    import Darwin
#endif
#if os(iOS) || os(tvOS) || os(visionOS)
    import os
#endif

/// The operating-system family this binary was compiled for.
public enum HostPlatform: String, Sendable, Codable, Hashable, CaseIterable {

    /// macOS, the only host with both a subprocess API and an MLX runtime.
    case macOS

    /// iOS, and the Apple platforms that share its SDK shape — tvOS, watchOS, visionOS, and Mac Catalyst.
    case iOS

    /// Linux. ShellKit builds here, MLX does not.
    case linux

    /// Windows. Neither ShellKit nor MLX; `PATH` is also separated differently
    /// (ShellKit's `PlatformPaths`).
    case windows

    /// A host no row describes.
    case other

    /// The platform this binary was compiled for.
    public static var current: HostPlatform {
        #if os(macOS)
            .macOS
        #elseif os(iOS) || os(tvOS) || os(watchOS) || os(visionOS) || targetEnvironment(macCatalyst)
            .iOS
        #elseif os(Linux)
            .linux
        #elseif os(Windows)
            .windows
        #else
            .other
        #endif
    }
}

/// The hardware class inference runs on.
public enum DeviceClass: String, Sendable, Codable, Hashable, CaseIterable {

    /// A14 — iPhone 12 family.
    case iPhoneA14
    /// A15 — iPhone 13 family, iPhone 14 and 14 Plus.
    case iPhoneA15
    /// A16 — iPhone 14 Pro, iPhone 15 and 15 Plus. The fleet's floor target.
    case iPhoneA16
    /// A17 Pro — iPhone 15 Pro.
    case iPhoneA17
    /// A18 — iPhone 16 family.
    case iPhoneA18
    /// A19 — iPhone 17 family.
    case iPhoneA19
    /// A20 — the iPhone 18 line.
    case iPhoneA20
    /// The foldable iPhone, the DUO.
    case iPhoneDuo

    /// M1 — iPad Pro and iPad Air of that generation.
    case iPadM1
    /// M2 — iPad Pro and iPad Air of that generation.
    case iPadM2
    /// M3 — iPad Air of that generation.
    case iPadM3
    /// M4 — iPad Pro of that generation.
    case iPadM4
    /// M5 — current iPad Pro.
    case iPadM5

    case macM1
    case macM2
    case macM3
    case macM4
    case macM5
    case macM6

    /// A Linux host. ShellKit builds here, so a CLI provider works; MLX does
    /// not, so no local video or in-process inference does.
    case linuxHost

    /// A Windows host. No ShellKit in this package's dependency conditions and
    /// no MLX.
    case windowsHost
}

/// Whether a table row's machine prefixes were read off a shipped device or forecast from Apple's numbering.
public enum DeviceRowProvenance: String, Sendable, Codable, Hashable, CaseIterable {

    /// The prefixes were read from a device that shipped.
    case shipped

    /// The prefixes are a forecast of Apple's numbering and are unverified.
    case projected
}

/// One row of the device table: a class, the host it belongs to, the machine identifiers that mean it, and the most
/// video it may attempt.
public struct DeviceRow: Sendable, Equatable {

    /// The class this row describes.
    public let deviceClass: DeviceClass

    /// The host family the class belongs to. Keeps a RAM fallback from
    /// answering `macM1` on an iPhone, which the pre-W25 `#else` branch did.
    public let platform: HostPlatform

    /// `uname -m` prefixes that identify this class, comma-terminated.
    public let machinePrefixes: [String]

    /// Whether ``machinePrefixes`` is measured or forecast.
    public let provenance: DeviceRowProvenance

    /// The largest video preset this class may attempt, or `nil` when it has no MLX video runtime at all.
    public let videoCeiling: MLXVideoPreset?

    public init(
        deviceClass: DeviceClass,
        platform: HostPlatform,
        machinePrefixes: [String],
        provenance: DeviceRowProvenance,
        videoCeiling: MLXVideoPreset?
    ) {
        self.deviceClass = deviceClass
        self.platform = platform
        self.machinePrefixes = machinePrefixes
        self.provenance = provenance
        self.videoCeiling = videoCeiling
    }
}

/// Why a device may not attempt a video preset.
public enum VideoPresetRefusal: Sendable, Equatable {

    /// The host has no MLX video runtime, whatever the preset.
    case unsupportedPlatform(HostPlatform)

    /// The preset asks for more pixels per second than the class is budgeted.
    case throughput(required: Int, ceiling: Int, deviceClass: DeviceClass)
}

/// Runtime snapshot of the current device's capability to load local models.
public struct DeviceCapability: Sendable, Equatable {

    /// Hardware class detected at runtime.
    public let deviceClass: DeviceClass

    /// Total physical RAM in gigabytes.
    public let totalRAMGB: Double

    /// Available (free) RAM in gigabytes, measured at instance-creation time.
    public let availableRAMGB: Double

    /// Conservative tokens-per-second floor reported for a model that carries
    /// no estimate for this device class, so the UI never promises zero speed.
    public static let estimatedTokPerSecFloor: Double = 10.0

    /// Create a capability snapshot from known numbers.
    public init(
        deviceClass: DeviceClass,
        totalRAMGB: Double,
        availableRAMGB: Double
    ) {
        self.deviceClass = deviceClass
        self.totalRAMGB = totalRAMGB
        self.availableRAMGB = availableRAMGB
    }

    /// Every device class, with its host, its machine identifiers and its video budget. One table, in class order.
    public static let deviceTable: [DeviceRow] = [
        DeviceRow(
            deviceClass: .iPhoneA14,
            platform: .iOS,
            machinePrefixes: ["iPhone13,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .hd720, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA15,
            platform: .iOS,
            machinePrefixes: ["iPhone14,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .hd720, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA16,
            platform: .iOS,
            machinePrefixes: ["iPhone15,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .hd720, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA17,
            platform: .iOS,
            machinePrefixes: ["iPhone16,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .hd720, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA18,
            platform: .iOS,
            machinePrefixes: ["iPhone17,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA19,
            platform: .iOS,
            machinePrefixes: ["iPhone18,"],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneA20,
            platform: .iOS,
            machinePrefixes: ["iPhone19,"],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPhoneDuo,
            platform: .iOS,
            machinePrefixes: [],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),

        DeviceRow(
            deviceClass: .iPadM1,
            platform: .iOS,
            machinePrefixes: [
                "iPad13,4", "iPad13,5", "iPad13,6", "iPad13,7",
                "iPad13,8", "iPad13,9", "iPad13,10", "iPad13,11",
                "iPad13,16", "iPad13,17",
            ],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPadM2,
            platform: .iOS,
            machinePrefixes: [
                "iPad14,3", "iPad14,4", "iPad14,5", "iPad14,6",
                "iPad14,8", "iPad14,9", "iPad14,10", "iPad14,11",
            ],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .iPadM3,
            platform: .iOS,
            machinePrefixes: ["iPad15,3", "iPad15,4", "iPad15,5", "iPad15,6"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps60)
        ),
        DeviceRow(
            deviceClass: .iPadM4,
            platform: .iOS,
            machinePrefixes: ["iPad16,3", "iPad16,4", "iPad16,5", "iPad16,6"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps60)
        ),
        DeviceRow(
            deviceClass: .iPadM5,
            platform: .iOS,
            machinePrefixes: ["iPad17,"],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps60)
        ),

        DeviceRow(
            deviceClass: .macM1,
            platform: .macOS,
            machinePrefixes: [
                "Mac13,", "MacBookAir10,", "MacBookPro17,", "MacBookPro18,", "Macmini9,", "iMac21,",
            ],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps60)
        ),
        DeviceRow(
            deviceClass: .macM2,
            platform: .macOS,
            machinePrefixes: ["Mac14,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps60)
        ),
        DeviceRow(
            deviceClass: .macM3,
            platform: .macOS,
            machinePrefixes: ["Mac15,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .uhd4K, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .macM4,
            platform: .macOS,
            machinePrefixes: ["Mac16,"],
            provenance: .shipped,
            videoCeiling: MLXVideoPreset(resolution: .uhd4K, frameRate: .fps30)
        ),
        DeviceRow(
            deviceClass: .macM5,
            platform: .macOS,
            machinePrefixes: ["Mac17,"],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .uhd4K, frameRate: .fps60)
        ),
        DeviceRow(
            deviceClass: .macM6,
            platform: .macOS,
            machinePrefixes: ["Mac18,"],
            provenance: .projected,
            videoCeiling: MLXVideoPreset(resolution: .uhd4K, frameRate: .fps60)
        ),

        DeviceRow(
            deviceClass: .linuxHost,
            platform: .linux,
            machinePrefixes: [],
            provenance: .shipped,
            videoCeiling: nil
        ),
        DeviceRow(
            deviceClass: .windowsHost,
            platform: .windows,
            machinePrefixes: [],
            provenance: .shipped,
            videoCeiling: nil
        ),
    ]

    /// The row for a class. Total by construction: every ``DeviceClass`` has a row, which ``DeviceCapabilityTests``
    /// pins, so this cannot be reached with a class the table does not describe.
    public static func row(for deviceClass: DeviceClass) -> DeviceRow {
        deviceTable.first { $0.deviceClass == deviceClass }
            ?? DeviceRow(
                deviceClass: deviceClass,
                platform: .other,
                machinePrefixes: [],
                provenance: .projected,
                videoCeiling: nil
            )
    }

    /// Snapshot the current device's capability.
    public static func current() -> DeviceCapability {
        let total = totalRAMGigabytes()
        let available = availableRAMGigabytes(total: total)
        let deviceClass = self.deviceClass(
            forMachineIdentifier: machineIdentifier(),
            totalRAMGB: total,
            platform: .current
        )
        return DeviceCapability(
            deviceClass: deviceClass,
            totalRAMGB: total,
            availableRAMGB: available
        )
    }

    /// The class a machine identifier means on a given host.
    public static func deviceClass(
        forMachineIdentifier machineIdentifier: String,
        totalRAMGB: Double,
        platform: HostPlatform
    ) -> DeviceClass {
        let matched =
            deviceTable
            .flatMap { row in row.machinePrefixes.map { (prefix: $0, deviceClass: row.deviceClass) } }
            .sorted { $0.prefix.count > $1.prefix.count }
            .first { entry in
                entry.prefix.hasSuffix(",")
                    ? machineIdentifier.hasPrefix(entry.prefix)
                    : machineIdentifier == entry.prefix
            }

        if let matched { return matched.deviceClass }
        return fallbackDeviceClass(totalRAMGB: totalRAMGB, platform: platform)
    }

    /// The class to report when no identifier matched.
    static func fallbackDeviceClass(totalRAMGB: Double, platform: HostPlatform) -> DeviceClass {
        switch platform {
        case .iOS:
            if totalRAMGB >= 11.5 { return .iPadM4 }
            if totalRAMGB >= 7.5 { return .iPhoneA19 }
            if totalRAMGB >= 5.5 { return .iPhoneA16 }
            return .iPhoneA15
        case .macOS:
            if totalRAMGB >= 32 { return .macM3 }
            return .macM1
        case .linux:
            return .linuxHost
        case .windows:
            return .windowsHost
        case .other:
            return .linuxHost
        }
    }

    /// Whether the model's minimum RAM fits current availability.
    public func canLoad(_ model: ModelDescriptor) -> Bool {
        shortfall(for: model) == nil
    }

    /// The memory limit that stops this model loading, or `nil` when it fits.
    public func shortfall(for model: ModelDescriptor) -> (required: Double, available: Double)? {
        guard let required = model.minRAMGB, availableRAMGB < required else { return nil }
        return (required: required, available: availableRAMGB)
    }

    /// Expected tokens-per-second for the given model on this device.
    public func estimatedTokPerSec(_ model: ModelDescriptor) -> Double {
        model.estimatedTokPerSec[deviceClass] ?? Self.estimatedTokPerSecFloor
    }

    /// This device's row in ``deviceTable``.
    public var row: DeviceRow { Self.row(for: deviceClass) }

    /// The largest video preset this device may attempt, or `nil` on a host
    /// with no MLX video runtime.
    public var videoCeiling: MLXVideoPreset? { row.videoCeiling }

    /// Whether this device may attempt the preset.
    public func supports(_ preset: MLXVideoPreset) -> Bool {
        refusal(for: preset) == nil
    }

    /// Why this device may not attempt the preset, or `nil` when it may.
    public func refusal(for preset: MLXVideoPreset) -> VideoPresetRefusal? {
        let row = self.row
        guard let ceiling = row.videoCeiling else {
            return .unsupportedPlatform(row.platform)
        }
        guard preset.pixelsPerSecond <= ceiling.pixelsPerSecond else {
            return .throughput(
                required: preset.pixelsPerSecond,
                ceiling: ceiling.pixelsPerSecond,
                deviceClass: deviceClass
            )
        }
        return nil
    }

    // MARK: - Footprint: weights + KV cache + runtime overhead

    /// The context the app budgets for a chat by default, in tokens. The fit
    /// check must hold for at least this much context.
    package static let defaultContextBudgetTokens = 4096

    /// The smallest context worth running; below it a model is refused.
    package static let minimumContextTokens = 1024

    /// The most a cache is ever allowed to grow to, however much memory is left.
    package static let maximumContextTokens = 32768

    /// Runtime cost beyond weights and KV: MLX's capped buffer cache (512 MB),
    /// activations, tokenizer. Measured 2026-11-13: the 8B (4.2 GiB of weights)
    /// stood at 5.06 GiB resident, so about 0.8 GiB.
    package static let runtimeOverheadGB = 0.8

    /// Gigabytes a model occupies: weights, plus the KV cache for
    /// `contextTokens`, plus runtime overhead. With no geometry the KV term is
    /// left out and the result is the floor, never the estimate.
    package static func footprintGB(
        weightsBytes: Int64,
        kv: KVCacheGeometry?,
        contextTokens: Int
    ) -> Double {
        let gib = 1_073_741_824.0
        let kvBytes = Double((kv?.bytesPerToken() ?? 0) * contextTokens)
        return (Double(weightsBytes) + kvBytes) / gib + runtimeOverheadGB
    }

    /// The memory limit that stops this model running with `contextTokens` of
    /// context, or nil when weights + KV + overhead fit `availableRAMGB`, which
    /// already holds the lower of the process ceiling and the system-headroom
    /// share of physical RAM.
    package func footprintShortfall(
        for model: ModelDescriptor,
        kv: KVCacheGeometry?,
        contextTokens: Int = DeviceCapability.defaultContextBudgetTokens
    ) -> (required: Double, available: Double)? {
        let required = Self.footprintGB(weightsBytes: model.sizeBytes, kv: kv, contextTokens: contextTokens)
        return availableRAMGB < required ? (required: required, available: availableRAMGB) : nil
    }

    /// How many tokens of context the KV cache may grow to once weights and
    /// overhead are paid for: pass it to the engine as its KV cache limit
    /// (`maxKVSize`, a rotating cache) so memory cannot grow past it. Nil when
    /// not even `minimumContextTokens` fit.
    package func contextTokenCap(weightsBytes: Int64, kv: KVCacheGeometry) -> Int? {
        let gib = 1_073_741_824.0
        let left = availableRAMGB - Double(weightsBytes) / gib - Self.runtimeOverheadGB
        let perToken = Double(kv.bytesPerToken()) / gib
        guard left > 0, perToken > 0 else { return nil }
        let tokens = min(Int(left / perToken), Self.maximumContextTokens)
        return tokens >= Self.minimumContextTokens ? tokens : nil
    }

    /// Every preset of the resolution × frame-rate grid this device may
    /// attempt, in grid order.
    public var supportedVideoPresets: [MLXVideoPreset] {
        MLXVideoPreset.grid.filter(supports)
    }

    private static func totalRAMGigabytes() -> Double {
        Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    }

    /// Fraction of physical RAM one app may occupy before the system, not the
    /// process ceiling, starts killing. Measured: the host app was jetsammed for
    /// `vm-pageshortage` at 5.06 GiB resident on an 8 GiB iPad (63%), and iOS
    /// jetsam is documented to act around 65-70% of total. 0.6 stays under both,
    /// leaves ~4.8 GB on 8 GB (a 3B at 3.2 fits, the 8B at 6.5 does not) and
    /// ~3.6 GB on 6 GB (the 3B still fits), and gives 9.6 GB on 16 GB.
    static let systemSafeFractionOfPhysicalRAM = 0.6

    /// What a model may still occupy: the smaller of the process's own headroom
    /// and the share of physical RAM left once what the app already holds is
    /// taken off. Pure, so every device size is testable from any host.
    static func systemSafeAvailableGB(
        processHeadroomGB: Double,
        residentGB: Double,
        physicalGB: Double
    ) -> Double {
        let systemShare = physicalGB * systemSafeFractionOfPhysicalRAM - residentGB
        return max(0.0, min(processHeadroomGB, systemShare))
    }

    private static func residentGigabytes() -> Double {
        #if canImport(Darwin)
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(
                MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
            )
            let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
                infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPtr in
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), reboundPtr, &count)
                }
            }
            return kerr == KERN_SUCCESS ? Double(info.resident_size) / 1_073_741_824.0 : 0
        #else
            return 0
        #endif
    }

    private static func availableRAMGigabytes(total: Double) -> Double {
        #if os(iOS) || os(tvOS) || os(visionOS)
            // On iOS the limit is not physical RAM: the kernel caps each app
            // (jetsam) well below it, and raises the cap only for an app with
            // `com.apple.developer.kernel.increased-memory-limit`. The process's
            // real headroom is what `os_proc_available_memory` returns, read at
            // decision time. The physical-RAM estimate below answered ~6.8 GB
            // free on an 8 GB iPad, so it offered an 8B the app could not hold.
            // The process ceiling alone is not enough either: with the
            // increased-memory-limit entitlement it reports ~8 GB on an 8 GB
            // iPad, and the app was killed for `vm-pageshortage` at 5.06 GiB
            // resident. `systemSafeAvailableGB` also keeps system headroom.
            return systemSafeAvailableGB(
                processHeadroomGB: Double(os_proc_available_memory()) / 1_073_741_824.0,
                residentGB: residentGigabytes(),
                physicalGB: total
            )
        #elseif canImport(Darwin)
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(
                MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
            )

            let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
                infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPtr in
                    task_info(
                        mach_task_self_,
                        task_flavor_t(MACH_TASK_BASIC_INFO),
                        reboundPtr,
                        &count
                    )
                }
            }

            if kerr == KERN_SUCCESS {
                let usedBytes = Double(info.resident_size)
                let usedGB = usedBytes / 1_073_741_824.0
                let systemReserveGB = total * 0.15
                let available = max(0.0, total - usedGB - systemReserveGB)
                return available
            }
            return total * 0.75
        #else
            return total * 0.75
        #endif
    }

    /// `uname -m`-style machine identifier (e.g. `"iPhone15,2"`, `"Mac14,3"`).
    static func machineIdentifier() -> String {
        #if canImport(Darwin)
            var sysinfo = utsname()
            uname(&sysinfo)
            let machine = withUnsafePointer(to: &sysinfo.machine) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { cstr in
                    String(cString: cstr)
                }
            }
            return machine
        #else
            return ""
        #endif
    }
}

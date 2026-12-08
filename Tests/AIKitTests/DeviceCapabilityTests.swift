import Foundation
import Testing

@testable import AIKit

@Suite("DeviceCapability")
struct DeviceCapabilityTests {

    @Test("Every DeviceClass has exactly one row")
    func everyClassHasOneRow() {
        for deviceClass in DeviceClass.allCases {
            let rows = DeviceCapability.deviceTable.filter { $0.deviceClass == deviceClass }
            #expect(
                rows.count == 1,
                "\(deviceClass.rawValue) has \(rows.count) rows; expected exactly 1"
            )
        }
        #expect(DeviceCapability.deviceTable.count == DeviceClass.allCases.count)
    }

    @Test("row(for:) answers for every class without falling through")
    func rowForEveryClass() {
        for deviceClass in DeviceClass.allCases {
            let row = DeviceCapability.row(for: deviceClass)
            #expect(row.deviceClass == deviceClass)
            #expect(row.platform != .other, "\(deviceClass.rawValue) fell through to the default row")
        }
    }

    @Test("The M5 and M6 Mac rows are present")
    func macM5AndM6RowsPresent() {
        for deviceClass in [DeviceClass.macM5, .macM6] {
            let row = DeviceCapability.row(for: deviceClass)
            #expect(row.platform == .macOS)
            #expect(row.machinePrefixes.isEmpty == false)
            #expect(row.videoCeiling == MLXVideoPreset(resolution: .uhd4K, frameRate: .fps60))
        }
        #expect(DeviceCapability.row(for: .macM5).machinePrefixes == ["Mac17,"])
        #expect(DeviceCapability.row(for: .macM6).machinePrefixes == ["Mac18,"])
    }

    @Test("The iPhone 18 line and the DUO are present")
    func iPhone18AndDuoRowsPresent() {
        let a20 = DeviceCapability.row(for: .iPhoneA20)
        #expect(a20.platform == .iOS)
        #expect(a20.machinePrefixes == ["iPhone19,"])
        #expect(a20.videoCeiling == MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30))

        let duo = DeviceCapability.row(for: .iPhoneDuo)
        #expect(duo.platform == .iOS)
        #expect(duo.videoCeiling == MLXVideoPreset(resolution: .fullHD1080, frameRate: .fps30))
        #expect(duo.machinePrefixes.isEmpty)
        #expect(duo.provenance == .projected)
    }

    @Test("The current iPad rows are present, M1 through M5")
    func iPadRowsPresent() {
        let iPads: [DeviceClass] = [.iPadM1, .iPadM2, .iPadM3, .iPadM4, .iPadM5]
        for deviceClass in iPads {
            let row = DeviceCapability.row(for: deviceClass)
            #expect(row.platform == .iOS, "\(deviceClass.rawValue) should be an iOS-family host")
            #expect(row.machinePrefixes.isEmpty == false, "\(deviceClass.rawValue) needs an identifier")
            #expect(row.videoCeiling != nil, "\(deviceClass.rawValue) runs MLX and needs a ceiling")
        }
        #expect(DeviceCapability.row(for: .iPadM2).videoCeiling?.frameRate == .fps30)
        #expect(DeviceCapability.row(for: .iPadM3).videoCeiling?.frameRate == .fps60)
    }

    @Test("Linux and Windows hosts are rows, with no video ceiling")
    func nonAppleHostRowsPresent() {
        let linux = DeviceCapability.row(for: .linuxHost)
        #expect(linux.platform == .linux)
        #expect(linux.videoCeiling == nil)

        let windows = DeviceCapability.row(for: .windowsHost)
        #expect(windows.platform == .windows)
        #expect(windows.videoCeiling == nil)
    }

    @Test(
        "A machine identifier maps to its class",
        arguments: [
            ("iPhone13,2", DeviceClass.iPhoneA14),
            ("iPhone14,3", .iPhoneA15),
            ("iPhone15,2", .iPhoneA16),
            ("iPhone16,1", .iPhoneA17),
            ("iPhone17,1", .iPhoneA18),
            ("iPhone18,1", .iPhoneA19),
            ("iPhone19,1", .iPhoneA20),
            ("iPad13,8", .iPadM1),
            ("iPad14,5", .iPadM2),
            ("iPad16,6", .iPadM4),
            ("iPad17,1", .iPadM5),
        ]
    )
    func identifierMapsToClass(identifier: String, expected: DeviceClass) {
        #expect(
            DeviceCapability.deviceClass(
                forMachineIdentifier: identifier,
                totalRAMGB: 8,
                platform: .iOS
            ) == expected
        )
    }

    @Test(
        "Every M-series iPad identifier maps to its chip",
        arguments: [
            ("iPad13,4", DeviceClass.iPadM1), ("iPad13,5", .iPadM1), ("iPad13,6", .iPadM1), ("iPad13,7", .iPadM1),
            ("iPad13,8", .iPadM1), ("iPad13,9", .iPadM1), ("iPad13,10", .iPadM1), ("iPad13,11", .iPadM1),
            ("iPad13,16", .iPadM1), ("iPad13,17", .iPadM1),
            ("iPad14,3", .iPadM2), ("iPad14,4", .iPadM2), ("iPad14,5", .iPadM2), ("iPad14,6", .iPadM2),
            ("iPad14,8", .iPadM2), ("iPad14,9", .iPadM2), ("iPad14,10", .iPadM2), ("iPad14,11", .iPadM2),
            ("iPad15,3", .iPadM3), ("iPad15,4", .iPadM3), ("iPad15,5", .iPadM3), ("iPad15,6", .iPadM3),
            ("iPad16,3", .iPadM4), ("iPad16,4", .iPadM4), ("iPad16,5", .iPadM4), ("iPad16,6", .iPadM4),
        ]
    )
    func iPadIdentifierMapsToChip(identifier: String, expected: DeviceClass) {
        #expect(
            DeviceCapability.deviceClass(forMachineIdentifier: identifier, totalRAMGB: 8, platform: .iOS)
                == expected
        )
    }

    @Test(
        "An A-series iPad is never mistaken for an M-series one",
        arguments: ["iPad13,1", "iPad13,2", "iPad13,18", "iPad13,19", "iPad14,1", "iPad14,2", "iPad15,7", "iPad16,1"]
    )
    func aSeriesIPadIsNotAnMChip(identifier: String) {
        let mClasses: Set<DeviceClass> = [.iPadM1, .iPadM2, .iPadM3, .iPadM4, .iPadM5]
        let measured = DeviceCapability.deviceClass(forMachineIdentifier: identifier, totalRAMGB: 4, platform: .iOS)
        #expect(!mClasses.contains(measured), "\(identifier) read as \(measured)")
    }

    @Test(
        "A Mac identifier maps to its class",
        arguments: [
            ("Mac13,1", DeviceClass.macM1),
            ("Mac14,2", .macM2),
            ("Mac15,3", .macM3),
            ("Mac16,1", .macM4),
            ("Mac17,1", .macM5),
            ("Mac18,1", .macM6),
            ("MacBookAir10,1", .macM1),
        ]
    )
    func macIdentifierMapsToClass(identifier: String, expected: DeviceClass) {
        #expect(
            DeviceCapability.deviceClass(
                forMachineIdentifier: identifier,
                totalRAMGB: 16,
                platform: .macOS
            ) == expected
        )
    }

    @Test("A prefix cannot be shadowed by a shorter one")
    func longestPrefixWins() {
        #expect(
            DeviceCapability.deviceClass(
                forMachineIdentifier: "MacBookAir10,1",
                totalRAMGB: 8,
                platform: .macOS
            ) == .macM1
        )
        #expect(
            DeviceCapability.deviceClass(
                forMachineIdentifier: "iPhone1,5",
                totalRAMGB: 4,
                platform: .iOS
            ) == .iPhoneA15
        )
        #expect(DeviceCapability.fallbackDeviceClass(totalRAMGB: 4, platform: .iOS) == .iPhoneA15)
        #expect(DeviceCapability.fallbackDeviceClass(totalRAMGB: 6, platform: .iOS) == .iPhoneA16)
    }

    @Test("An unknown identifier falls back within its platform")
    func fallbackStaysOnPlatform() {
        let unknownPhone = DeviceCapability.deviceClass(
            forMachineIdentifier: "iPhone99,9",
            totalRAMGB: 6,
            platform: .iOS
        )
        #expect(DeviceCapability.row(for: unknownPhone).platform == .iOS)

        #expect(
            DeviceCapability.deviceClass(forMachineIdentifier: "x86_64", totalRAMGB: 64, platform: .linux)
                == .linuxHost
        )
        #expect(
            DeviceCapability.deviceClass(forMachineIdentifier: "AMD64", totalRAMGB: 32, platform: .windows)
                == .windowsHost
        )
        #expect(
            DeviceCapability.row(
                for:
                    DeviceCapability.deviceClass(forMachineIdentifier: "", totalRAMGB: 8, platform: .other)
            ).videoCeiling == nil)
    }

    @Test("The RAM fallback separates a tablet from a phone")
    func fallbackUsesRAMBands() {
        let tablet = DeviceCapability.deviceClass(
            forMachineIdentifier: "iPad99,9",
            totalRAMGB: 16,
            platform: .iOS
        )
        let phone = DeviceCapability.deviceClass(
            forMachineIdentifier: "iPhone99,9",
            totalRAMGB: 6,
            platform: .iOS
        )
        #expect(tablet == .iPadM4)
        #expect(phone == .iPhoneA16)
    }

    @Test("HostPlatform.current names the platform this test is running on")
    func hostPlatformCurrent() {
        #if os(macOS)
            #expect(HostPlatform.current == .macOS)
        #elseif os(iOS) || targetEnvironment(macCatalyst)
            #expect(HostPlatform.current == .iOS)
        #elseif os(Linux)
            #expect(HostPlatform.current == .linux)
        #elseif os(Windows)
            #expect(HostPlatform.current == .windows)
        #endif
    }

    @Test("current() returns a capability with positive RAM")
    func currentReturnsValidCapability() {
        let capability = DeviceCapability.current()
        #expect(capability.totalRAMGB > 0)
        #expect(capability.availableRAMGB > 0)
        #expect(capability.availableRAMGB <= capability.totalRAMGB + 0.01)
    }

    @Test("current() reports a class belonging to this host")
    func currentReportsThisHostsFamily() {
        let capability = DeviceCapability.current()
        #expect(
            DeviceCapability.row(for: capability.deviceClass).platform == HostPlatform.current,
            "got \(capability.deviceClass.rawValue), which does not belong to \(HostPlatform.current.rawValue)"
        )
    }

    @Test("A device refuses a preset above its budget, and names the limit")
    func refusesAboveBudget() throws {
        let phone = DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6, availableRAMGB: 4)
        let tooMuch = MLXVideoPreset(resolution: .uhd4K, frameRate: .fps240)

        #expect(phone.supports(tooMuch) == false)
        let refusal = try #require(phone.refusal(for: tooMuch))
        guard case .throughput(let required, let ceiling, let deviceClass) = refusal else {
            Issue.record("expected a throughput refusal, got \(refusal)")
            return
        }
        #expect(required == tooMuch.pixelsPerSecond)
        #expect(ceiling == MLXVideoPreset(resolution: .hd720, frameRate: .fps30).pixelsPerSecond)
        #expect(deviceClass == .iPhoneA16)
        #expect(required > ceiling)
    }

    @Test("A device accepts the preset it is budgeted, and its own ceiling")
    func acceptsWithinBudget() throws {
        let phone = DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6, availableRAMGB: 4)
        #expect(phone.supports(MLXVideoPreset(resolution: .hd720, frameRate: .fps24)))
        let ceiling = try #require(phone.videoCeiling)
        #expect(phone.supports(ceiling))
    }

    @Test("Every class accepts its own ceiling and refuses one tier past it")
    func everyCeilingIsAttainable() throws {
        for deviceClass in DeviceClass.allCases {
            let device = DeviceCapability(deviceClass: deviceClass, totalRAMGB: 16, availableRAMGB: 12)
            guard let ceiling = device.videoCeiling else {
                #expect(device.supportedVideoPresets.isEmpty)
                let refusal = try #require(device.refusal(for: .compact))
                guard case .unsupportedPlatform(let platform) = refusal else {
                    Issue.record("\(deviceClass.rawValue) should refuse on platform, got \(refusal)")
                    continue
                }
                #expect(platform == DeviceCapability.row(for: deviceClass).platform)
                continue
            }
            #expect(device.supports(ceiling), "\(deviceClass.rawValue) refuses its own ceiling")
            #expect(
                device.supportedVideoPresets.isEmpty == false,
                "\(deviceClass.rawValue) has a ceiling but supports nothing"
            )
            #expect(
                device.supports(MLXVideoPreset(resolution: .uhd4K, frameRate: .fps240)) == false,
                "\(deviceClass.rawValue) claims to serve 4K240"
            )
        }
    }

    @Test("A Mac serves strictly more of the grid than a phone")
    func aMacOutranksAPhone() {
        let phone = DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6, availableRAMGB: 4)
        let mac = DeviceCapability(deviceClass: .macM6, totalRAMGB: 64, availableRAMGB: 48)

        let phonePresets = Set(phone.supportedVideoPresets)
        let macPresets = Set(mac.supportedVideoPresets)
        #expect(phonePresets.isSubset(of: macPresets))
        #expect(macPresets.count > phonePresets.count)
    }

    @Test("A host with no MLX refuses every preset on the grid")
    func noRuntimeRefusesEverything() {
        for deviceClass in [DeviceClass.linuxHost, .windowsHost] {
            let host = DeviceCapability(deviceClass: deviceClass, totalRAMGB: 64, availableRAMGB: 60)
            #expect(host.videoCeiling == nil)
            for preset in MLXVideoPreset.grid {
                #expect(host.supports(preset) == false, "\(deviceClass.rawValue) claims \(preset.displayName)")
            }
        }
    }

    // MARK: - The RAM queries W7 shipped, unchanged by W25

    // Incident 2026-11-13: the 8B was offered on an 8 GB iPad because the process
    // ceiling (increased-memory-limit) reads ~8 GB; the system killed the app.
    @Test("An 8 GB iPad with an 8 GB process ceiling refuses the 8B and allows the 3B")
    func eightGBiPadKeepsSystemHeadroom() {
        let available = DeviceCapability.systemSafeAvailableGB(
            processHeadroomGB: 8.0, residentGB: 0.1, physicalGB: 8
        )
        let device = DeviceCapability(deviceClass: .iPadM2, totalRAMGB: 8, availableRAMGB: available)
        #expect(device.canLoad(makeModel(minRAMGB: 6.5)) == false)
        #expect(device.canLoad(makeModel(minRAMGB: 3.2)) == true)
    }

    @Test("A 6 GB iPhone still runs the 3B")
    func sixGBPhoneStillRunsThe3B() {
        let available = DeviceCapability.systemSafeAvailableGB(
            processHeadroomGB: 4.0, residentGB: 0.1, physicalGB: 6
        )
        #expect(available >= 3.2)
    }

    @Test("A 16 GB device is unchanged: the process ceiling decides")
    func sixteenGBDeviceUnchanged() {
        let available = DeviceCapability.systemSafeAvailableGB(
            processHeadroomGB: 12.0, residentGB: 0.2, physicalGB: 16
        )
        #expect(available > 6.5)
        #expect(available <= 12.0)
        let tight = DeviceCapability.systemSafeAvailableGB(processHeadroomGB: 4.0, residentGB: 0, physicalGB: 16)
        #expect(tight == 4.0)
    }

    @Test("Headroom never goes negative")
    func headroomNeverNegative() {
        #expect(DeviceCapability.systemSafeAvailableGB(processHeadroomGB: 8, residentGB: 9, physicalGB: 8) == 0)
    }

    @Test("canLoad refuses a model needing more RAM than is free")
    func canLoadRefusesOversized() {
        let capability = DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6.0, availableRAMGB: 4.0)
        #expect(capability.canLoad(makeModel(minRAMGB: 12.0)) == false)
    }

    @Test("shortfall names both numbers, and is nil when the model fits")
    func shortfallNamesBothNumbers() {
        let capability = DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6.0, availableRAMGB: 4.0)

        let shortfall = capability.shortfall(for: makeModel(minRAMGB: 12.0))
        #expect(shortfall?.required == 12.0)
        #expect(shortfall?.available == 4.0)

        #expect(capability.shortfall(for: makeModel(minRAMGB: 3.2)) == nil)
        #expect(capability.shortfall(for: makeModel(minRAMGB: nil)) == nil)
    }

    @Test("estimatedTokPerSec reads this class, or falls back to the floor")
    func estimatedTokPerSecByClass() {
        let model = makeModel(estimatedTokPerSec: [.iPhoneA16: 20, .macM6: 90])
        #expect(
            DeviceCapability(deviceClass: .iPhoneA16, totalRAMGB: 6, availableRAMGB: 4)
                .estimatedTokPerSec(model) == 20
        )
        #expect(
            DeviceCapability(deviceClass: .macM6, totalRAMGB: 64, availableRAMGB: 48)
                .estimatedTokPerSec(model) == 90
        )
        #expect(
            DeviceCapability(deviceClass: .iPhoneDuo, totalRAMGB: 12, availableRAMGB: 8)
                .estimatedTokPerSec(model) == DeviceCapability.estimatedTokPerSecFloor
        )
    }

    private func makeModel(
        minRAMGB: Double? = nil,
        estimatedTokPerSec: [DeviceClass: Double] = [:]
    ) -> ModelDescriptor {
        ModelDescriptor(
            id: ModelIdentifier(provider: "test", modelId: "fixture"),
            name: "Fixture",
            author: "Test",
            description: "A descriptor built for this suite only",
            capabilities: .textGeneration,
            format: .mlx,
            parameters: "1B",
            quantization: "Q4",
            sizeBytes: 1_000_000,
            architecture: "fixture",
            domain: .llm,
            minRAMGB: minRAMGB,
            estimatedTokPerSec: estimatedTokPerSec
        )
    }
}

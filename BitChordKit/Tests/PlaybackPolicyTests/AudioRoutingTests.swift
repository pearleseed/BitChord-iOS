import Testing

@testable import PlaybackPolicy

/// Output route descriptors (ports AudioRouting's classification, dedupe and naming).
@Suite("Audio Routing")
struct AudioRoutingTests {
    @Test(
        "Lossless output verification uses wired/USB/HDMI connection types",
        arguments: [
            ([AudioRouting.Kind.usb, .bluetooth], true as Bool?),
            ([.hdmi, .bluetooth], true as Bool?),
            ([.wired, .bluetooth], true as Bool?),
            ([], nil),
            ([.bluetooth], nil),
            ([.airPlay], nil),
            ([.phone], false as Bool?)
        ]
    )
    func losslessOutputVerification(kinds: [AudioRouting.Kind], expected: Bool?) {
        #expect(AudioRouting.verifiedLosslessOutput(kinds) == expected)
    }

    @Test(
        "Port types map to discrete AudioRouting kinds",
        arguments: [
            (AudioRouting.PortType.builtInSpeaker, AudioRouting.Kind.phone),
            (.builtInReceiver, .phone),
            (.headphones, .wired),
            (.lineOut, .wired),
            (.usbAudio, .usb),
            (.bluetoothA2DP, .bluetooth),
            (.bluetoothLE, .bluetooth),
            (.bluetoothHFP, .bluetooth),
            (.hdmi, .hdmi),
            (.displayPort, .hdmi),
            (.airPlay, .airPlay),
            (.carAudio, .car),
            (.other("Thunderbolt"), .other)
        ]
    )
    func portTypeMapping(portType: AudioRouting.PortType, expectedKind: AudioRouting.Kind) {
        #expect(AudioRouting.kind(of: portType) == expectedKind)
    }

    @Test(
        "Bluetooth profile labels distinguish A2DP, LE Audio, and Hands-free",
        arguments: [
            (AudioRouting.PortType.bluetoothA2DP, "A2DP" as String?),
            (.bluetoothLE, "LE Audio"),
            (.bluetoothHFP, "Hands-free"),
            (.headphones, nil)
        ]
    )
    func bluetoothProfilesAreNamed(portType: AudioRouting.PortType, expected: String?) {
        #expect(AudioRouting.bluetoothProfile(of: portType) == expected)
    }

    @Test("One row per device preferring media A2DP profile")
    func oneRowPerDeviceWithMediaProfilePreferred() {
        let ports = [
            AudioRouting.Port(type: .bluetoothHFP, name: "AirPods Pro", uid: "hfp"),
            AudioRouting.Port(type: .bluetoothLE, name: "AirPods Pro", uid: "le"),
            AudioRouting.Port(type: .bluetoothA2DP, name: "AirPods Pro", uid: "a2dp")
        ]
        let devices = AudioRouting.devices(from: ports)
        #expect(devices.map(\.id) == ["a2dp"])
        #expect(devices.first?.bluetoothProfile == "A2DP")
    }

    @Test("Devices are listed in kind order and preserve trimmed active names")
    func devicesAreListedInKindOrder() {
        let ports = [
            AudioRouting.Port(type: .airPlay, name: "Living Room", uid: "air"),
            AudioRouting.Port(type: .usbAudio, name: " Qudelix-5K ", uid: "usb"),
            AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "spk"),
            AudioRouting.Port(type: .hdmi, name: "LG TV", uid: "hdmi")
        ]
        let devices = AudioRouting.devices(from: ports)
        #expect(devices.map(\.kind) == [.phone, .usb, .hdmi, .airPlay])
        #expect(devices.allSatisfy { $0.isActive })
        #expect(devices[1].name == "Qudelix-5K")
    }

    @Test("Unnamed outputs and owner names format display labels cleanly")
    func unnamedOutputsAndLabels() {
        let devices = AudioRouting.devices(from: [
            AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "spk"),
            AudioRouting.Port(type: .headphones, name: "Headphones", uid: "wired")
        ])
        #expect(devices.map(\.name) == ["", ""])
        #expect(AudioRouting.label(for: devices[0], accountName: "Kushagra Singh") == "Kushagra’s Phone")
        #expect(AudioRouting.label(for: devices[0], accountName: nil) == "This phone")
        #expect(AudioRouting.label(for: devices[0], accountName: "   ") == "This phone")
        #expect(AudioRouting.label(for: devices[1], accountName: "Kushagra") == "Wired headphones")

        let unnamedUSB = AudioRouting.Device(id: "u", portType: .usbAudio, name: "", kind: .usb)
        #expect(AudioRouting.label(for: unnamedUSB, accountName: nil) == "USB audio")
        let unnamedHDMI = AudioRouting.Device(id: "h", portType: .hdmi, name: "", kind: .hdmi)
        #expect(AudioRouting.label(for: unnamedHDMI, accountName: nil) == "HDMI")

        let airPods = AudioRouting.devices(from: [
            AudioRouting.Port(type: .bluetoothA2DP, name: "AirPods Max", uid: "bt")
        ])
        #expect(AudioRouting.outputName(of: airPods, accountName: "Alex") == "AirPods Max")
        #expect(AudioRouting.outputName(of: [], accountName: "Alex Doe") == "Alex’s Phone")
    }

    @Test("Route names match Android dialog contract")
    func routeNamesMatchAndroidDialog() {
        #expect(
            AudioRouting.Kind.allCases.map(\.routeName)
                == ["PHONE", "WIRED", "USB", "BLUETOOTH", "HDMI", "AIRPLAY", "CAR", "OTHER"]
        )
    }

    @Test("Spatial Audio, channel counts, and Hi-Res route flags propagate")
    func portDetailsAndHiResRoutes() {
        let devices = AudioRouting.devices(from: [
            AudioRouting.Port(
                type: .bluetoothA2DP, name: "AirPods Pro", uid: "bt", channelCount: 2, isSpatialAudioEnabled: true)
        ])
        #expect(devices.first?.channelCount == 2)
        #expect(devices.first?.isSpatialAudioEnabled == true)

        let status = AudioOutputStatus()
        status.publishRoute(
            ports: [
                AudioRouting.Port(type: .bluetoothA2DP, name: "AirPods Pro", uid: "bt", isSpatialAudioEnabled: true)
            ],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2,
            maximumOutputChannels: 2,
            ioBufferDuration: 0.005,
            outputLatency: 0.16
        )
        #expect(status.current.systemSpatialAudioEnabled)
        #expect(!status.current.routeCarriesHiRes)
        #expect(status.current.ioBufferDuration == 0.005)

        status.publishRoute(
            ports: [AudioRouting.Port(type: .headphones, name: "Headphones", uid: "w")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )
        #expect(status.current.routeCarriesHiRes)
        #expect(status.current.deviceName == "Wired headphones")

        status.publishRoute(
            ports: [AudioRouting.Port(type: .builtInSpeaker, name: "Speaker", uid: "s")],
            hardwareSampleRateHz: 48_000,
            outputChannels: 2
        )
        #expect(!status.current.routeCarriesHiRes)
    }
}

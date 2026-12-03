import Foundation
import IOKit.ps
import Testing

@testable import CadenzaHost

struct HostStatusSummaryTests {
    private func path(_ transport: String, state: String = "connected", rttMs: Int64?, loss: Double? = nil)
        -> TransportPathStatus
    {
        TransportPathStatus(
            transport: transport, state: state, rssiDbm: nil, rttMs: rttMs, lossPercent: loss,
            throughputKbps: nil, backlogBytes: nil)
    }

    @Test func linkQualityFollowsRoundTripTimeAndLoss() {
        #expect(RemoteStatusSummary.quality(rttMs: 10, lossPercent: nil) == "Excellent")
        #expect(RemoteStatusSummary.quality(rttMs: 40, lossPercent: 0) == "Good")
        #expect(RemoteStatusSummary.quality(rttMs: 90, lossPercent: nil) == "Fair")
        #expect(RemoteStatusSummary.quality(rttMs: 10, lossPercent: 6) == "Poor")
        #expect(RemoteStatusSummary.quality(rttMs: nil, lossPercent: nil) == "Connected")
    }

    @Test func aRemoteLineNamesItsBatteryAndTheConnectedPath() {
        let status = SessionStatus(
            reportedAtMs: 1, device: "remote",
            power: DevicePowerStatus(batteryPercent: 84, charging: true, source: "ac"),
            paths: [path("ble", state: "disconnected", rttMs: nil), path("lan", rttMs: 12)])
        #expect(RemoteStatusSummary.line(name: "Pixel", status: status) == "Pixel · 84% charging · Excellent · Wi-Fi")
    }

    @Test func aRemoteWithoutAConnectedPathIsNotConnected() {
        let status = SessionStatus(
            reportedAtMs: 1, device: "remote", paths: [path("lan", state: "disconnected", rttMs: nil)])
        #expect(RemoteStatusSummary.link(status) == "Not connected")
    }

    @Test func aBatteryReadingIsParsedAndOtherPowerSourcesAreIgnored() {
        let battery: [String: Any] = [
            kIOPSTypeKey: kIOPSInternalBatteryType,
            kIOPSCurrentCapacityKey: 42,
            kIOPSMaxCapacityKey: 100,
            kIOPSIsChargingKey: false,
            kIOPSPowerSourceStateKey: kIOPSBatteryPowerValue,
        ]
        #expect(HostPowerReader.parse(battery)?.batteryPercent == 42)
        #expect(HostPowerReader.parse(battery)?.source == "battery")
        #expect(HostPowerReader.parse([kIOPSTypeKey: "UPS"]) == nil)
    }

    @Test func thermalPressureUsesTheWireNameAndAReadableLabel() {
        #expect(HostThermalLevel.serious.wireName == "serious")
        #expect(RemoteStatusSummary.thermalLabel("critical") == "Critical")
        #expect(RemoteStatusSummary.hostLine(power: nil, thermal: "fair") == "Thermal pressure Fair")
    }

    @Test func singRuntimeStatusUsesTheProtocolKeysWithoutInventedMeasurements() throws {
        let status = SessionStatus(
            reportedAtMs: 1,
            device: "host",
            paths: [],
            singRuntimeStatus: SingRuntimeStatus(
                singState: .pausedThermal,
                singPauseReason: "thermal_pressure"))

        let object = try #require(try JSONSerialization.jsonObject(with: Wire.encode(status)) as? [String: Any])
        let runtime = try #require(object["sing_runtime_status"] as? [String: Any])
        #expect(runtime["sing_state"] as? String == "paused_thermal")
        #expect(runtime["sing_pause_reason"] as? String == "thermal_pressure")
        #expect(object["resources"] == nil)
    }
}

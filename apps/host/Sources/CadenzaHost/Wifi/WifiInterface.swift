import CoreLocation
import CoreWLAN
import Darwin
import Foundation

protocol WifiInterface: Sendable {
    func currentNetworkName() -> String?
    func hasIPv4Lease() -> Bool
    func associate(ssid: String, passphrase: String?) throws
}

struct CoreWlanInterface: WifiInterface {
    func currentNetworkName() -> String? {
        CWWiFiClient.shared().interface()?.ssid()
    }

    func hasIPv4Lease() -> Bool {
        guard let name = CWWiFiClient.shared().interface()?.interfaceName else { return false }
        return Self.hasRoutableIPv4(onInterface: name)
    }

    func associate(ssid: String, passphrase: String?) throws {
        guard let client = CWWiFiClient.shared().interface() else {
            throw CadenzaError.failure("wifi", "This Mac has no Wi-Fi interface.")
        }
        guard CLLocationManager().authorizationStatus == .authorizedAlways else {
            throw CadenzaError.failure(
                "wifi", "Allow Location Services for Cadenza Host in System Settings to join the shared Wi-Fi network.")
        }
        let networks = try client.scanForNetworks(withName: ssid)
        guard let network = networks.first else {
            throw CadenzaError.failure("wifi", "Cadenza Host cannot see the Wi-Fi network \(ssid).")
        }
        try client.associate(to: network, password: passphrase)
    }

    private static func hasRoutableIPv4(onInterface name: String) -> Bool {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let head = addresses else { return false }
        defer { freeifaddrs(addresses) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard String(cString: entry.ifa_name) == name, let address = entry.ifa_addr,
                address.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let first = UInt8(value & 0xff)
            let second = UInt8((value >> 8) & 0xff)
            if first != 0, !(first == 169 && second == 254) { return true }
        }
        return false
    }
}

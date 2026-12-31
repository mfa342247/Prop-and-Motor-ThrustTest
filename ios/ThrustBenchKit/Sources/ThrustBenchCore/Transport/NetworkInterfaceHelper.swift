import Darwin
import Foundation

public struct NetworkInterfaceAddress: Sendable, Equatable, Identifiable {
    public var id: String { "\(interfaceName)-\(address)" }
    public let interfaceName: String
    public let address: String
    public let isHotspot: Bool

    public init(interfaceName: String, address: String, isHotspot: Bool) {
        self.interfaceName = interfaceName
        self.address = address
        self.isHotspot = isHotspot
    }
}

public enum NetworkInterfaceHelper {
    /// Enumerates active non-loopback IPv4 interfaces, prioritizing Wi-Fi (`en0`)
    /// and iPhone Personal Hotspot (`bridge100`, `ap1`).
    public static func activeIPv4Addresses() -> [NetworkInterfaceAddress] {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return []
        }
        defer { freeifaddrs(ifaddrPtr) }

        var results: [NetworkInterfaceAddress] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr

        while let ptr = cursor {
            let interface = ptr.pointee
            cursor = interface.ifa_next

            let flags = Int32(interface.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = interface.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let name = String(cString: interface.ifa_name)
            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let status = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard status == 0 else { continue }

            let ip = hostname.withUnsafeBufferPointer { buf -> String in
                let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                return String(decoding: bytes, as: UTF8.self)
            }
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }

            let isHotspot = name == "bridge100" || name == "ap1"
            results.append(NetworkInterfaceAddress(interfaceName: name, address: ip, isHotspot: isHotspot))
        }

        let priority: (NetworkInterfaceAddress) -> Int = { entry in
            switch entry.interfaceName {
            case "en0": return 0
            case "bridge100": return 1
            case "ap1": return 2
            default: return entry.interfaceName.hasPrefix("en") ? 3 : 4
            }
        }

        return results.sorted { lhs, rhs in
            let pL = priority(lhs)
            let pR = priority(rhs)
            if pL != pR { return pL < pR }
            return lhs.interfaceName < rhs.interfaceName
        }
    }

    /// Formats `ws://<ip>:<port>/ws/device` URLs for all active interfaces.
    public static func deviceWebSocketURLs(port: UInt16) -> [String] {
        activeIPv4Addresses().map { "ws://\($0.address):\(port)/ws/device" }
    }
}

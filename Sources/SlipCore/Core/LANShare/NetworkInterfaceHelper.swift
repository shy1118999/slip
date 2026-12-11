import Foundation
import AppKit
import CoreImage
import Darwin

public struct NetworkInterfaceInfo: Identifiable, Equatable, Hashable, Sendable {
    public let name: String
    public let ipAddress: String
    public var id: String { "\(name):\(ipAddress)" }

    public var displayLabel: String {
        if name == "en0" {
            return "\(ipAddress) (Wi-Fi / Primary)"
        }
        return "\(ipAddress) (\(name))"
    }
}

public enum NetworkInterfaceHelper {
    private static let excludedPrefixes = [
        "lo", "utun", "awdl", "llw", "bridge", "docker", "veth", "gif", "stf", "anpi", "ap"
    ]

    public static func availableLANInterfaces() -> [NetworkInterfaceInfo] {
        var interfaces: [NetworkInterfaceInfo] = []
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return []
        }
        defer { freeifaddrs(ifaddrPointer) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if !isExcluded(interfaceName: name) {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let result = getnameinfo(
                        addr,
                        socklen_t(addr.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if result == 0 {
                        let ip = String(cString: hostname)
                        if !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.") {
                            interfaces.append(NetworkInterfaceInfo(name: name, ipAddress: ip))
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }

        return interfaces.sorted { lhs, rhs in
            priority(for: lhs.name) < priority(for: rhs.name)
        }
    }

    public static func isExcluded(interfaceName: String) -> Bool {
        let lower = interfaceName.lowercased()
        return excludedPrefixes.contains { lower.hasPrefix($0) }
    }

    private static func priority(for name: String) -> Int {
        if name == "en0" { return 0 }
        if name.hasPrefix("en") { return 1 }
        return 2
    }
}

public enum QRCodeGenerator {
    public static func generate(from string: String, scale: CGFloat = 8.0) -> NSImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let outputImage = filter.outputImage else { return nil }
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: transformed)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}

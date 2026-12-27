//
//  PacketTunnelProvider.swift
//  LoopbackVPN
//
//  Built-in loopback VPN for on-device RemotePairing (iOS 27+).
//  Gives the device a utun with 10.7.0.0/24 and rewrites 10.7.0.1 <-> 10.7.0.0,
//  so that connecting to 10.7.0.1 loops back to services listening on this device.
//

import Foundation
import Darwin
import NetworkExtension

final class PacketTunnelProvider: NEPacketTunnelProvider {
    private let deviceIP = "10.7.0.0"
    private let fakeIP = "10.7.0.1"
    private let subnetMask = "255.255.255.0"

    private var deviceValue: UInt32 = 0
    private var fakeValue: UInt32 = 0

    override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        deviceValue = Self.ipToUInt32(deviceIP)
        fakeValue = Self.ipToUInt32(fakeIP)

        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: deviceIP)
        let ipv4 = NEIPv4Settings(addresses: [deviceIP], subnetMasks: [subnetMask])
        ipv4.includedRoutes = [NEIPv4Route(destinationAddress: deviceIP, subnetMask: subnetMask)]
        ipv4.excludedRoutes = [.default()]
        settings.ipv4Settings = ipv4
        settings.mtu = 1500

        setTunnelNetworkSettings(settings) { [weak self] error in
            guard let self else { return completionHandler(error) }
            if let error { return completionHandler(error) }
            self.pump()
            completionHandler(nil)
        }
    }

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        completionHandler()
    }

    private func pump() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            var out: [Data] = []
            out.reserveCapacity(packets.count)
            for (index, packet) in packets.enumerated() {
                var bytes = [UInt8](packet)
                if protocols[index].int32Value == AF_INET, bytes.count >= 20 {
                    self.rewrite(&bytes)
                }
                out.append(Data(bytes))
            }
            self.packetFlow.writePackets(out, withProtocols: protocols)
            self.pump()
        }
    }

    /// Rewrites IPv4 addresses to emulate a loopback:
    /// dst 10.7.0.1 -> 10.7.0.0 (the interface address, delivered locally)
    /// src 10.7.0.0 -> 10.7.0.1 (so replies appear to come from the fake address)
    private func rewrite(_ bytes: inout [UInt8]) {
        let ihl = Int(bytes[0] & 0x0F) * 4
        guard ihl >= 20, bytes.count >= ihl else { return }

        let src = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
        let dst = (UInt32(bytes[16]) << 24) | (UInt32(bytes[17]) << 16) | (UInt32(bytes[18]) << 8) | UInt32(bytes[19])

        var changed = false
        if dst == fakeValue {
            writeUInt32(&bytes, at: 16, value: deviceValue)
            changed = true
        }
        if src == deviceValue {
            writeUInt32(&bytes, at: 12, value: fakeValue)
            changed = true
        }
        if changed { fixHeaderChecksum(&bytes, ihl: ihl) }
    }

    private func writeUInt32(_ bytes: inout [UInt8], at offset: Int, value: UInt32) {
        bytes[offset] = UInt8((value >> 24) & 0xFF)
        bytes[offset + 1] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 3] = UInt8(value & 0xFF)
    }

    private func fixHeaderChecksum(_ bytes: inout [UInt8], ihl: Int) {
        bytes[10] = 0
        bytes[11] = 0
        var sum: UInt32 = 0
        var i = 0
        while i < ihl {
            sum += (UInt32(bytes[i]) << 8) | UInt32(bytes[i + 1])
            i += 2
        }
        while sum >> 16 != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        let checksum = ~UInt16(sum & 0xFFFF)
        bytes[10] = UInt8((checksum >> 8) & 0xFF)
        bytes[11] = UInt8(checksum & 0xFF)
    }

    private static func ipToUInt32(_ string: String) -> UInt32 {
        let parts = string.split(separator: ".").compactMap { UInt32($0) }
        guard parts.count == 4 else { return 0 }
        return (parts[0] << 24) | (parts[1] << 16) | (parts[2] << 8) | parts[3]
    }
}

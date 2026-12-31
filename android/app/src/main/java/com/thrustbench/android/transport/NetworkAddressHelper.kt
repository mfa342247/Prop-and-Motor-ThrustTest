package com.thrustbench.android.transport

import java.net.Inet4Address
import java.net.NetworkInterface

object NetworkAddressHelper {
    fun getActiveIpv4Addresses(): List<String> {
        return try {
            val result = mutableListOf<String>()
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return emptyList()
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp || iface.isLoopback || iface.isVirtual) continue
                val addrs = iface.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is Inet4Address && !addr.isLoopbackAddress && !addr.isLinkLocalAddress) {
                        addr.hostAddress?.let { result.add(it) }
                    }
                }
            }
            result.distinct()
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun formatDeviceWsUrls(port: Int): List<String> =
        getActiveIpv4Addresses().map { ip -> "ws://$ip:$port/ws/device" }

    fun formatHttpBaseUrls(port: Int): List<String> =
        getActiveIpv4Addresses().map { ip -> "http://$ip:$port" }
}

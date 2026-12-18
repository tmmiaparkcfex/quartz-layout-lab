import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum AddressLookup {
    /// Inspect the whole answer, not just the first routable record. A tunnel's
    /// synthetic address is never a valid literal destination.
    static func validate(_ url: URL, answers: [String]) throws {
        guard SubscriptionHTTP.allowed(url), let host = url.host?.lowercased(), !answers.isEmpty else {
            throw SubscriptionNetworkIssue.resolution
        }
        let named = !host.contains(":") && host.split(separator:".").last?.first?.isLetter == true
        for ip in answers {
            if named && synthetic(ip) { continue }
            try SubscriptionHTTP.validateResolution(ip)
        }
    }
    static func synthetic(_ ip: String) -> Bool {
        let fields = ip.split(separator:".").compactMap { UInt8($0) }
        return fields.count == 4 && fields.map(String.init).joined(separator:".") == ip &&
            fields[0] == 198 && (fields[1] == 18 || fields[1] == 19)
    }
    static func preflight(_ url: URL) async throws {
        guard let name = url.host?.trimmingCharacters(in:CharacterSet(charactersIn:"[]")) else {
            throw SubscriptionNetworkIssue.resolution
        }
        let values = await withCheckedContinuation { completion in
            DispatchQueue.global(qos:.utility).async { completion.resume(returning:answers(name)) }
        }
        try Task.checkCancellation()
        try validate(url,answers:values)
    }
    static func answers(_ name: String) -> [String] {
        #if os(Windows)
        var info = WSADATA()
        guard WSAStartup(0x0202,&info) == 0 else { return [] }
        defer { WSACleanup() }
        #endif
        var list: UnsafeMutablePointer<addrinfo>?
        var hints = addrinfo()
        hints.ai_family = Int32(AF_UNSPEC)
        guard getaddrinfo(name,nil,&hints,&list) == 0, let list else { return [] }
        defer { freeaddrinfo(list) }
        var current: UnsafeMutablePointer<addrinfo>? = list
        var addresses = Set<String>()
        while let addr = current {
            defer { current = addr.pointee.ai_next }
            var buf = [CChar](repeating:0,count:1025)
            #if os(Windows)
            let status = getnameinfo(addr.pointee.ai_addr,Int32(addr.pointee.ai_addrlen),&buf,DWORD(buf.count),nil,0,Int32(NI_NUMERICHOST))
            #else
            let status = getnameinfo(addr.pointee.ai_addr,addr.pointee.ai_addrlen,&buf,socklen_t(buf.count),nil,0,NI_NUMERICHOST)
            #endif
            guard status == 0 else { return [] }
            addresses.insert(String(cString:buf))
        }
        return Array(addresses)
    }
}

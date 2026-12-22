import Foundation
import Network

// Trial only: one way to use the network for each argument.
let done = DispatchSemaphore(value: 0)
func address(_ ip: String, _ port: UInt16) -> sockaddr_in {
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr.s_addr = inet_addr(ip)
    return a
}
func with<T>(_ a: sockaddr_in, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var a = a
    return withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
}
let way = CommandLine.arguments[1]
let page = URL(string: "https://example.com/")!
switch way {
case "nothing": break
case "tcp", "loopback":
    let s = socket(AF_INET, SOCK_STREAM, 0)
    let r = with(address(way == "tcp" ? "192.0.2.1" : "127.0.0.1", 9)) { connect(s, $0, $1) }
    print("connect", r, errno)
case "udp":
    let s = socket(AF_INET, SOCK_DGRAM, 0)
    let r = with(address("192.0.2.1", 9)) { sendto(s, "x", 1, 0, $0, $1) }
    print("sendto", r, errno)
case "lookup":
    var found: UnsafeMutablePointer<addrinfo>?
    print("getaddrinfo", getaddrinfo("example.com", "443", nil, &found))
case "session", "ephemeral":
    let session = way == "session" ? URLSession.shared : URLSession(configuration: .ephemeral)
    session.dataTask(with: page) { _, r, e in print("session", r as Any, e as Any); done.signal() }.resume()
    _ = done.wait(timeout: .now() + 10)
case "background":
    let session = URLSession(configuration: .background(withIdentifier: "trial"), delegate: nil, delegateQueue: nil)
    session.downloadTask(with: page).resume()
    _ = done.wait(timeout: .now() + 5)
case "nwconnection":
    let c = NWConnection(host: "192.0.2.1", port: 9, using: .tcp)
    c.start(queue: .global())
    _ = done.wait(timeout: .now() + 5)
    print("state", c.state)
case "data": print("data", (try? Data(contentsOf: page))?.count as Any)
case "xml": print("xml", (try? XMLDocument(contentsOf: page)) as Any)
case "child":
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    p.arguments = ["-s", "-m", "5", "http://192.0.2.1/"]
    try! p.run()
    p.waitUntilExit()
    print("curl", p.terminationReason.rawValue, p.terminationStatus)
default: print("no such way")
}
print("end of \(way)")

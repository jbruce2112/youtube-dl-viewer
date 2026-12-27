#if os(macOS)
import Darwin
import TestGuard
import XCTest

/// The guard blocks real files and servers for the whole test process. These check that it really does.
final class TestGuardTests: XCTestCase {
    func testMountedDrivesAreOutOfReach() {
        XCTAssertEqual(test_guard_is_on(), 1)
        // Only the names of the drives would show if this got through.
        XCTAssertNil(opendir("/Volumes"))
        XCTAssertEqual(errno, EPERM)
    }

    func testAToolStartedByATestIsBlockedToo() throws {
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/bin/ls")
        list.arguments = ["/Volumes/"]
        list.standardOutput = FileHandle.nullDevice
        list.standardError = FileHandle.nullDevice
        try list.run()
        list.waitUntilExit()
        XCTAssertNotEqual(list.terminationStatus, 0)
    }

    func testOtherMachinesAreOutOfReach() {
        // An address set aside for documentation, so no real machine has it.
        XCTAssertEqual(connectError(to: "192.0.2.1"), EPERM)
        // Nothing listens on this port. Being refused means that the call got through.
        XCTAssertEqual(connectError(to: "127.0.0.1"), ECONNREFUSED)
    }

    private func connectError(to host: String) -> Int32 {
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(handle) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(1).bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(handle, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0 ? 0 : errno
    }
}
#endif

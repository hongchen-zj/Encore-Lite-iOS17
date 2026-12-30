import Foundation
import Darwin

@_silgen_name("minis_dyld_image_count")
func minisImageCount() -> UInt32

@_silgen_name("minis_dyld_get_image_name")
func minisImageName(_ i: UInt32) -> UnsafePointer<CChar>?

@_silgen_name("minis_dyld_get_image_header")
func minisImageHeader(_ i: UInt32) -> UnsafeRawPointer?

@_silgen_name("minis_main_thread_port")
func minisMainThreadPort() -> UInt32

private func minisHome() -> String {
    if let h = getenv("HOME") { return String(cString: h) }
    return NSHomeDirectory()
}

@_cdecl("minis_watchdog_start")
public func minis_watchdog_start() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
        let path = minisHome() + "/tmp/minis_watchdog.txt"
        var out = "watchdog start\n"
        let n = minisImageCount()
        for i in 0..<n {
            if let nm = minisImageName(i) {
                let h = minisImageHeader(i)
                out += String(format: "img %llx %s\n", UInt64(UInt(bitPattern: h)), String(cString: nm))
            }
        }
        out += "images \(n)\n"
        try? out.write(toFile: path, atomically: true, encoding: .utf8)

        let mainPort = minisMainThreadPort()
        var i = 0
        while i < 150 {
            var buf = [UInt64](repeating: 0, count: 34)
            var cnt: mach_msg_type_number_t = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / 4)
            let kr = buf.withUnsafeMutableBytes { p -> kern_return_t in
                thread_get_state(mainPort, 6,
                                 p.baseAddress!.assumingMemoryBound(to: natural_t.self), &cnt)
            }
            if kr == KERN_SUCCESS && buf.count >= 33 {
                out += String(format: "pc %llx lr %llx sp %llx fp %llx\n", buf[32], buf[30], buf[31], buf[29])
            } else {
                out += "err \(kr)\n"
            }
            i += 1
            if i % 5 == 0 { try? out.write(toFile: path, atomically: true, encoding: .utf8) }
            usleep(100_000)
        }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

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

@_silgen_name("minis_task_threads")
func minisTaskThreads(_ out: UnsafeMutablePointer<UInt32>, _ cap: Int32) -> Int32

@_silgen_name("minis_task_threads_release")
func minisTaskThreadsRelease()

private func minisHome() -> String {
    if let h = getenv("HOME") { return String(cString: h) }
    return NSHomeDirectory()
}

@_cdecl("minis_watchdog_start")
public func minis_watchdog_start() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
        let path = minisHome() + "/tmp/minis_watchdog.txt"
        var out = "watchdog start\n"
        let imgCount = minisImageCount()
        for i in 0..<imgCount {
            if let nm = minisImageName(i) {
                let h = minisImageHeader(i)
                out += "img " + String(UInt(bitPattern: h), radix: 16) + " " + String(cString: nm) + "\n"
            }
        }
        out += "images \(imgCount)\n"
        let mainPort = minisMainThreadPort()
        var ports = [UInt32](repeating: 0, count: 512)
        var i = 0
        while i < 200 {
            let n = minisTaskThreads(&ports, 512)
            out += "s \(i) n \(n)\n"
            if n > 0 {
                for j in 0..<Int(n) {
                    let port = ports[j]
                    var st = [UInt64](repeating: 0, count: 34)
                    var cnt: mach_msg_type_number_t = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / 4)
                    let kr = st.withUnsafeMutableBytes { p -> kern_return_t in
                        thread_get_state(port, 6, p.baseAddress!.assumingMemoryBound(to: natural_t.self), &cnt)
                    }
                    if kr == KERN_SUCCESS && st.count >= 33 {
                        let pc = st[32] & 0x0000FFFFFFFFFFFF
                        let lr = st[30] & 0x0000FFFFFFFFFFFF
                        let mark = port == mainPort ? "M" : ""
                        out += "T" + String(j) + mark + " " + String(pc, radix: 16) + " " + String(lr, radix: 16) + "\n"
                    }
                }
                minisTaskThreadsRelease()
            }
            i += 1
            if i % 5 == 0 { try? out.write(toFile: path, atomically: true, encoding: .utf8) }
            usleep(100_000)
        }
        try? out.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

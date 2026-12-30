import Foundation
import Darwin

@_cdecl("minis_watchdog_start")
public func minis_watchdog_start() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
        let path = NSHomeDirectory() + "/tmp/minis_watchdog.txt"
        var out = ""
        let n = _dyld_image_count()
        for i in 0..<n {
            if let nm = _dyld_get_image_name(i) {
                let h = _dyld_get_image_header(i)
                out += String(format: "img %llx %s\n", UInt64(UInt(bitPattern: h)), nm)
            }
        }
        let mainPort = pthread_mach_thread_np(pthread_main_thread_np())
        var i = 0
        while i < 800 {
            usleep(250_000)
            var buf = [UInt64](repeating: 0, count: 34)
            var cnt: mach_msg_type_number_t = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / 4)
            let kr = buf.withUnsafeMutableBytes { p -> kern_return_t in
                thread_get_state(mainPort, ARM_THREAD_STATE64,
                                 p.baseAddress!.assumingMemoryBound(to: natural_t.self), &cnt)
            }
            if kr == KERN_SUCCESS && buf.count >= 34 {
                out += String(format: "pc %llx lr %llx sp %llx fp %llx\n", buf[32], buf[30], buf[31], buf[29])
            } else {
                out += "err \(kr)\n"
            }
            i += 1
            if i % 20 == 0 { try? out.write(toFile: path, atomically: true, encoding: .utf8) }
        }
    }
}

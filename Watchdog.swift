import Foundation
import Darwin

private typealias CountFn = @convention(c) () -> UInt32
private typealias NameFn = @convention(c) (UInt32) -> UnsafePointer<CChar>?
private typealias HeaderFn = @convention(c) (UInt32) -> UnsafeRawPointer?
private typealias MainThreadFn = @convention(c) () -> UInt
private typealias MachThreadFn = @convention(c) (UInt) -> UInt32

private let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)

@_cdecl("minis_watchdog_start")
public func minis_watchdog_start() {
    guard let pc = dlsym(rtldDefault, "dyld_image_count") else { return }
    guard let pn = dlsym(rtldDefault, "dyld_get_image_name") else { return }
    guard let ph = dlsym(rtldDefault, "dyld_get_image_header") else { return }
    guard let pm = dlsym(rtldDefault, "pthread_main_thread_np") else { return }
    guard let ptn = dlsym(rtldDefault, "pthread_mach_thread_np") else { return }
    let fCount = unsafeBitCast(pc, to: CountFn.self)
    let fName = unsafeBitCast(pn, to: NameFn.self)
    let fHeader = unsafeBitCast(ph, to: HeaderFn.self)
    let fMain = unsafeBitCast(pm, to: MainThreadFn.self)
    let fMach = unsafeBitCast(ptn, to: MachThreadFn.self)

    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
        let path = NSHomeDirectory() + "/tmp/minis_watchdog.txt"
        var out = ""
        let n = fCount()
        for i in 0..<n {
            if let nm = fName(i) {
                let h = fHeader(i)
                out += String(format: "img %llx %s\n", UInt64(UInt(bitPattern: h)), String(cString: nm))
            }
        }
        let mainPort = fMach(fMain())
        var i = 0
        while i < 800 {
            usleep(250_000)
            var buf = [UInt64](repeating: 0, count: 34)
            var cnt: mach_msg_type_number_t = mach_msg_type_number_t(MemoryLayout<arm_thread_state64_t>.size / 4)
            let kr = buf.withUnsafeMutableBytes { p -> kern_return_t in
                thread_get_state(mainPort, 6,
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

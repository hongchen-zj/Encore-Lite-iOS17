import Foundation
import Metal

@_cdecl("minis_metal_probe")
public func minis_metal_probe() {
    // do not touch Metal during early dyld/constructor phase (deadlocks with UIScreen initialization)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { minis_metal_probe_run() }
}

func minis_metal_probe_run() {
    var log = ""
    func add(_ s: String) { log += s + "\n" }
    let home = NSHomeDirectory()
    let out = home + "/tmp/minis_metal_probe.txt"
    guard let dev = MTLCreateSystemDefaultDevice() else { add("no metal device"); try? log.write(toFile: out, atomically: true, encoding: .utf8); return }
    add("device: \(dev.name)")
    let bundlePath = Bundle.main.bundlePath
    let jobs: [(String, [String])] = [
        ("LeicaMobileImaging_TysonML.bundle", ["guideGrayscale", "clipDepth", "depthLRIntermediate", "rescaleDepthMap", "rescaleMonocularDepthMap"]),
    ]
    for (sub, fns) in jobs {
        let p = bundlePath + "/" + sub + "/default.metallib"
        add("load: " + p)
        do {
            let lib = try dev.makeLibrary(URL: URL(fileURLWithPath: p))
            add("  library ok; functions=\(lib.functionNames)")
            for name in fns {
                guard let f = lib.makeFunction(name: name) else { add("  \(name): makeFunction -> nil"); continue }
                do {
                    let st = try dev.makeComputePipelineState(function: f)
                    add("  \(name): pipeline OK (maxThreads=\(st.maxTotalThreadsPerThreadgroup))")
                } catch {
                    add("  \(name): pipeline ERR: \(error.localizedDescription)")
                }
                let d = MTLComputePipelineDescriptor()
                d.computeFunction = f
                d.label = name
                do {
                    let st = try dev.makeComputePipelineState(descriptor: d, options: [], reflection: nil)
                    add("  \(name): descriptor pipeline OK (maxThreads=\(st.maxTotalThreadsPerThreadgroup))")
                } catch {
                    add("  \(name): descriptor pipeline ERR: \(error.localizedDescription)")
                }
            }
        } catch {
            add("  library ERR: \(error.localizedDescription)")
        }
    }
    try? log.write(toFile: out, atomically: true, encoding: .utf8)
}

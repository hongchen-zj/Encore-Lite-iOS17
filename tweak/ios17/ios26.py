#!/usr/bin/env python3
"""iOS 26 extension for the iOS 17 compatibility library.

Swift 6.4 runtime shims (InlineArray, UTF8Span, OutputSpan, cvw witnesses, reflection) and the iOS 26
framework shims (shims/modern/swift/*), ported from the hongchen-zj fork's build_mobile_ios17.py --ios26.

  build(run, out, sdk) -> {name: object path}
"""
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
SHIMS = ROOT / 'shims'
sys.path.insert(0, str(ROOT / 'scripts'))
from apple_platform import target_platform  # noqa: E402

# Force-load markers for Swift 6.2 / iOS 26 runtime & overlay libraries absent on iOS 17.0.
IOS26_FORCE_LOAD_MARKERS = (
    '__swift_FORCE_LOAD_$_swift_Builtin_float',
    '__swift_FORCE_LOAD_$_swift_DarwinFoundation1',
    '__swift_FORCE_LOAD_$_swift_DarwinFoundation2',
    '__swift_FORCE_LOAD_$_swiftsys_time',
    '__swift_FORCE_LOAD_$_swift_math',
    '__swift_FORCE_LOAD_$_swift_time',
    '__swift_FORCE_LOAD_$_swift_unistd',
    '__swift_FORCE_LOAD_$_swiftCompatibilitySpan',
    '__swift_FORCE_LOAD_$_swiftIOKit',
)

# Standalone iOS 26 / 18.4+ framework shims from shims/modern/swift/ safe to export on iOS 17.0.
IOS26_STANDALONE_MODULES = (
    'CommunicationsUI', 'CoreText', 'DataDetection', 'FoundationModels', 'GenerativeModels', 'GeoServices',
    'IntelligenceFlow', 'IntelligenceFlowProto', 'IntelligencePlatform', 'JetEngine', 'MusicKit', 'PhotosIntelligence',
)

# ABI seam modules that extend existing iOS 17 frameworks with iOS 18/26 Swift entry points.
IOS26_ABI_SEAMS = {'AVFoundation': 'AVFoundation', 'os': 'os'}

UTF8SPAN_INTERNAL = ('18_unsafeBaseAddress', '14_countAndFlags', '9_asciiBit', '7_nfcBit', '10_countMask', '10_flagsMask')


def _check(run, label, args):
    _, code, error = run(label, args)
    if code:
        sys.exit('%s failed:\n%s' % (label, error[-3000:]))


def build(run, out, sdk):
    """Compile the iOS 26 extension objects into `out`. `run(name, args)` is build_compat.py's runner."""
    out = Path(out)
    proto = ROOT / 'scripts/modern/swiftrt/proto'
    rt = ROOT / 'build/modern/swiftrt/swift-6.4.2'
    core = rt / 'stdlib/public/core'
    if not core.is_dir():
        sys.exit('Missing swift-6.4.2 checkout: %s. Run scripts/modern/swiftrt/fetch_sources.sh first.' % core)
    sdk = str(sdk)

    # Standard calling convention for swift_retain/swift_release (iOS 17's libswiftCore does not use preserve_most).
    config = rt / 'include/swift/Runtime/Config.h'
    cfg_text = config.read_text()
    upstream = '#define SWIFT_REFCOUNT_CC SWIFT_CC_PreserveMost\n#define SWIFT_REFCOUNT_CC_PRESERVEMOST 1\n'
    if upstream in cfg_text:
        config.write_text(cfg_text.replace(upstream, '#define SWIFT_REFCOUNT_CC\n'))
    elif '#define SWIFT_REFCOUNT_CC SWIFT_CC_PreserveMost' in cfg_text:
        sys.exit('unexpected Config.h: cannot select the standard refcount convention')

    objects = {}
    desktop = ['-target', 'arm64-apple-macosx14.0']

    # 1. C runtime (swift_getFixedArrayTypeMetadata, swift_job_run_on_task_executor)
    objs = {}
    o = out / 'swiftrt26_runtime.o'
    _check(run, 'ios26_runtime', ['xcrun', 'clang', *desktop, '-mcpu=apple-a12', '-O2', '-DNDEBUG',
                                  '-ffile-prefix-map=%s/=' % ROOT, '-ffile-prefix-map=%s/=' % out,
                                  '-isysroot', sdk, '-c', proto / 'runtime.c', '-o', o])
    objects['swiftrt26_runtime'] = o

    # 2. C++ layout-string value witnesses (swift_cvw_*) & reflection helpers
    inc = ['-I', proto / 'gen', '-I', rt / 'include', '-I', rt / 'stdlib/public/SwiftShims',
           '-I', rt / 'stdlib/public/runtime', '-I', rt / 'stdlib/include']
    defs = ['-DSWIFT_RUNTIME_STDLIB_INTERNAL', '-DSWIFT_TARGET_LIBRARY_NAME=swiftRuntimeCore',
            '-D__SWIFT_CURRENT_DYLIB=swiftCore', '-DNDEBUG']
    cxx = ['xcrun', 'clang++', '-std=c++17', '-O2', '-fno-exceptions', '-fno-rtti', *desktop, '-mcpu=apple-a12',
           '-isysroot', sdk, *inc, *defs, '-ffile-prefix-map=%s/=' % ROOT, '-ffile-prefix-map=%s/=' % out,
           '-fvisibility=hidden', '-c']
    for src, name in ((rt / 'stdlib/public/runtime/BytecodeLayouts.cpp', 'swiftrt26_bytecode_layouts'),
                      (proto / 'cvw.cpp', 'swiftrt26_cvw'), (proto / 'reflection.cpp', 'swiftrt26_reflection')):
        o = out / (name + '.o')
        _check(run, name, cxx + [src, '-o', o])
        objects[name] = o

    # 3. Force-load markers for the iOS 26 Swift overlay / runtime libraries
    markers_s = out / 'swiftrt26_markers.s'
    markers_s.write_text('.data\n.p2align 3\n' + ''.join('.globl %s\n%s:\n    .quad 0\n' % (m, m) for m in IOS26_FORCE_LOAD_MARKERS))
    o = out / 'swiftrt26_markers.o'
    _check(run, 'swiftrt26_markers', ['xcrun', 'clang', *desktop, '-c', markers_s, '-o', o])
    objects['swiftrt26_markers'] = o

    # 4. Swift 6.2/6.4 stdlib types: InlineArray, UTF8Span, OutputSpan, UnownedTaskExecutor
    sdk_major = subprocess.check_output(['xcrun', '--show-sdk-version'], text=True).strip().split('.')[0]
    avail = []
    for v in ('6.0', '6.1', '6.2', '6.3', '6.4'):
        avail += ['-Xfrontend', '-define-availability', '-Xfrontend', 'SwiftStdlib %s:macOS 13.0, iOS 17.0' % v]
    swiftrt_files = [core / 'UTF8SpanIterators.swift', core / 'UTF8SpanFundamentals.swift',
                     proto / 'InlineArrayDecl.swift', proto / 'UTF8SpanDecl.swift', proto / 'UTF8SpanHelpers.swift',
                     proto / 'UTF8SpanStdlib.swift', proto / 'StdlibInternals.swift', proto / 'Misc.swift',
                     proto / 'TaskExecutorDecl.swift']
    swiftrt_src = out / 'swiftrt_src'
    swiftrt_src.mkdir(exist_ok=True)
    rel = []
    for src in swiftrt_files:
        (swiftrt_src / src.name).write_bytes(src.read_bytes())
        rel.append(Path('swiftrt_src') / src.name)
    swift_prefix = ['-file-prefix-map', '%s=encore' % ROOT, '-file-prefix-map', '%s=work' % out]
    o = out / 'swiftrt26_swift.o'
    _check(run, 'swiftrt26_swift', ['xcrun', 'swiftc', '-target', 'arm64-apple-macosx%s.0' % sdk_major,
                                    '-target-cpu', 'apple-a12', '-sdk', sdk, '-parse-as-library',
                                    '-module-name', 'EncoreSwiftRT26', '-module-abi-name', 'Swift', '-O', '-wmo',
                                    '-enable-library-evolution', '-enable-builtin-module', '-no-stdlib-rpath',
                                    '-suppress-warnings', *swift_prefix, '-enable-experimental-feature', 'AddressableTypes',
                                    '-enable-experimental-feature', 'LifetimeDependence', *avail,
                                    '-emit-object', *rel, '-o', o])
    objects['swiftrt26_swift'] = o

    # 5. iOS 26 framework shims (shims/modern/swift/*)
    ios = Path(sdk) / 'System/iOSSupport'
    frameworks = ios / 'System/Library/Frameworks'
    common = ['xcrun', 'swiftc', '-sdk', sdk, '-O', '-whole-module-optimization', '-enable-library-evolution',
              '-parse-as-library', '-D', 'ENCORE_MOBILE', '-D', 'ENCORE_IOS17', '-target-cpu', 'apple-a12',
              '-Xfrontend', '-disable-autolink-framework', '-Xfrontend', 'ActivityKit', '-D', 'ENCORE_IOS26']
    catalyst = ['-target', 'arm64-apple-ios17.0-macabi', '-F', frameworks, '-I', ios / 'usr/include']
    noauto = ['-Xfrontend', '-disable-autolink-frameworks']
    modern_swift_root = SHIMS / 'modern/swift'
    for mod in IOS26_STANDALONE_MODULES:
        files = sorted((modern_swift_root / mod).glob('*.swift'))
        if not files:
            continue
        o = out / ('ios26_%s.o' % mod)
        _check(run, 'ios26_' + mod, common + catalyst + noauto + swift_prefix +
               ['-I', out, '-module-name', mod, '-suppress-warnings', '-emit-object', *files, '-o', o])
        target_platform(o)
        objects['ios26_' + mod] = o
    for mod, abi in IOS26_ABI_SEAMS.items():
        files = sorted((modern_swift_root / mod).glob('*.swift'))
        if not files:
            continue
        o = out / ('ios26_seam_%s.o' % mod)
        _check(run, 'ios26_seam_' + mod, common + catalyst + noauto + swift_prefix +
               ['-I', out, '-module-name', 'Encore%sSeam26' % mod, '-module-abi-name', abi,
                '-suppress-warnings', '-emit-object', *files, '-o', o])
        target_platform(o)
        objects['ios26_seam_' + mod] = o
    return objects

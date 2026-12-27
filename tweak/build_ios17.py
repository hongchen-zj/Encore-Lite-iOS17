#!/usr/bin/env python3
"""Build the Sileo package for iOS 17.0 on Dopamine-RootHide (iphoneos-arm64e).

  python3 tweak/build_ios17.py          # Version 1: iOS 18 edition
  python3 tweak/build_ios17.py --ios26  # Version 2: iOS 18 + iOS 26 extended edition

Output:
  build/tweak-ios17/dev.px86.encore-lite_0.4.12-ios17.1_iphoneos-arm64e.deb
  build/tweak-ios17-ios26/dev.px86.encore-lite_0.4.14-ios17.2-ios26_iphoneos-arm64e.deb
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import io
import lzma
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tarfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent

os.environ.setdefault('ENCORE_IOS_MIN', '17.0')
os.environ.setdefault('ENCORE_HOST_IOS', '17')
os.environ.setdefault('ENCORE_IOS_TBDS', str(ROOT / 'build/ios17_tbds'))

sys.path.insert(0, str(ROOT / 'scripts'))
from apple_platform import target_platform  # noqa: E402

PATCHER = [HERE / 'patcher' / n for n in ('metallib.cpp', 'fixups.cpp', 'rewrite.cpp', 'exports.cpp', 'main.mm')]
BASE_FLAGS = ['-O2', '-Wall', '-Werror', '-Wno-missing-field-initializers', '-DENCORE_HOST_IOS=17', '-framework', 'Foundation']
SUPPORT = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip() + '/System/iOSSupport/'
UIKIT = ('-iframework', SUPPORT + 'System/Library/Frameworks', '-isystem', SUPPORT + 'usr/include', '-framework', 'UIKit')
TIME = 1797984000
COMPAT = '/usr/lib/EncoreApps17.dylib'
DATA = 'usr/share/encore-lite/'
TWEAKS = 'Library/MobileSubstrate/DynamicLibraries/'

# RootHide layout (matching tweak/build.py):
#   ENCORE_JAILBREAK = 2, root = '', embeds = True, system = '/rootfs'
ROOTHIDE = (2, '', True, '/rootfs')


def run(*args, env=None):
    merged = os.environ.copy()
    if env:
        merged.update(env)
    subprocess.run([str(a) for a in args], check=True, env=merged)


def device(out_dir, flags, sources, name, *extra_flags, entitlements=None, architectures=('arm64',)):
    out = out_dir / 'device' / name
    out.parent.mkdir(parents=True, exist_ok=True)
    sdk = subprocess.check_output(['xcrun', '--show-sdk-path'], text=True).strip()
    parts = []
    for architecture in architectures:
        part = out.with_name(out.name + '.' + architecture)
        compiler = 'clang++' if any(str(s).endswith(('.cpp', '.mm')) for s in sources) else 'clang'
        run(
            compiler, '-target', architecture + '-apple-ios17.0-macabi',
            '-isysroot', sdk, '-mcpu=apple-a12', '-fobjc-arc',
            *sources, *flags, *extra_flags, '-o', part,
        )
        target_platform(part, device=True)
        run('strip', '-x', part)
        parts.append(part)
    if len(parts) > 1:
        run('lipo', '-create', *parts, '-output', out)
    else:
        shutil.copy(parts[0], out)
    for part in parts:
        part.unlink()
    run('ldid', f'-S{entitlements or ""}', out)
    return out


def data_files(out_dir, ios26=False):
    data = out_dir / 'data'
    data.mkdir(parents=True, exist_ok=True)
    catalog_src = ROOT / ('build/sdk17-ios26/SDK16.tsv' if ios26 else 'build/sdk17/SDK16.tsv')
    if not catalog_src.is_file():
        raise FileNotFoundError(f'Missing iOS 17 SDK catalog: {catalog_src}')
    (data / 'catalog.tsv').write_bytes(catalog_src.read_bytes())
    (data / 'forced.txt').write_bytes((ROOT / 'shims/mobile/forced-ios17.txt').read_bytes())
    split = ('shims/swift-darwin/errno.txt', 'shims/swift-darwin/stdio.txt', 'shims/swift-signal/reexports.txt')
    (data / 'split-overlays.txt').write_bytes(b''.join((ROOT / p).read_bytes() for p in split))
    return data


def side_by_side(out_dir, library):
    out = out_dir / 'device/embedded' / library.name
    out.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy(library, out)
    if COMPAT in subprocess.check_output(['otool', '-L', library], text=True):
        run('install_name_tool', '-change', COMPAT, '@loader_path/EncoreApps17.dylib', out)
        run('codesign', '-f', '-s', '-', out)
    return out


def job(label, program, **more):
    return plistlib.dumps(dict(Label=label, ProgramArguments=program, RunAtLoad=True, UserName='root', **more))


def components(out_dir, patcher, installer, launch, store, data, ios26=False):
    _number, root, _embeds, system = ROOTHIDE
    build = ROOT / 'build'
    beside = 'usr/lib/encore-lite/'
    mobile_lib = build / ('mobile17-ios26/EncoreApps17.dylib' if ios26 else 'mobile17/EncoreApps17.dylib')
    libs = [
        mobile_lib,
        build / 'synchronization/libswiftSynchronization.dylib',
        build / 'swift-darwin/libswift_errno.dylib',
        build / 'swift-darwin/libswift_stdio.dylib',
        build / 'swift-signal/libswift_signal.dylib',
        build / 'image-playground/ImagePlayground',
        build / 'contacts/ContactProvider',
    ]
    libraries = {beside + p.name: side_by_side(out_dir, p) for p in libs}

    binaries = {
        **libraries,
        'usr/bin/encore-patch': patcher,
        'usr/libexec/encore-lite/decrypt': build / 'decrypt/ipadecrypt-helper-arm64',
        'usr/libexec/encore-lite/widget-memory': build / 'widget-memory/encore-widget-memory',
        TWEAKS + 'EncoreInstaller.dylib': installer,
        TWEAKS + 'EncoreLaunch.dylib': launch,
        TWEAKS + 'EncoreStore.dylib': store,
    }
    texts = {
        TWEAKS + 'EncoreInstaller.plist': HERE / 'installer/EncoreInstaller.plist',
        TWEAKS + 'EncoreLaunch.plist': HERE / 'launch/EncoreLaunch.plist',
        TWEAKS + 'EncoreStore.plist': HERE / 'store/EncoreStore.plist',
        'usr/share/doc/encore-lite/LICENSE': ROOT / 'LICENSE',
        'usr/share/doc/encore-lite/THIRD_PARTY_NOTICES.md': ROOT / 'THIRD_PARTY_NOTICES.md',
        'usr/share/doc/encore-lite/ipadecrypt-LICENSE': ROOT / 'third_party/ipadecrypt-helper/LICENSE',
        **{'usr/share/doc/encore-lite/' + p.name: p for p in sorted((ROOT / 'docs/licenses').iterdir())},
        **{DATA + p.name: p for p in sorted(data.iterdir())},
    }
    files = {k: (v.read_bytes(), 0o755) for k, v in binaries.items()}
    files.update({k: (v.read_bytes(), 0o644) for k, v in texts.items()})

    for name in (ROOT / 'shims/modern/show-jailbreak.txt').read_text().split():
        files[beside + 'encore27/show-jailbreak/' + name] = (b'', 0o644)

    appdir = ROOT / 'build/app/EncoreLite.app'
    for p in sorted(appdir.rglob('*')):
        if p.is_file() and not p.name.startswith('._'):
            files['Applications/EncoreLite.app/' + str(p.relative_to(appdir))] = (
                p.read_bytes(), 0o755 if p.name == 'EncoreLite' else 0o644
            )

    jobs = 'Library/LaunchDaemons/%s.plist'
    files[jobs % 'dev.encore.widget-memory'] = (
        job('dev.encore.widget-memory', [root + '/usr/libexec/encore-lite/widget-memory'], KeepAlive=True),
        0o644,
    )
    files[jobs % 'dev.encore.patch'] = (
        job(
            'dev.encore.patch',
            [root + '/usr/bin/encore-patch', 'auto'],
            WatchPaths=[system + '/var/containers/Bundle/Application', system + '/private/var/tmp/encore-choices'],
            StartInterval=1800,
            ProcessType='Interactive',
            EnablePressuredExit=False,
            StandardOutPath=root + '/var/log/encore-patch.log',
            StandardErrorPath=root + '/var/log/encore-patch.log',
            EnvironmentVariables={'PATH': '/usr/bin:/bin:/usr/sbin:/sbin'},
        ),
        0o644,
    )
    return files


def archive(files):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode='w', format=tarfile.GNU_FORMAT) as tar:
        def add(name, data=None, mode=0o755):
            entry = tarfile.TarInfo('./' + name if name else './')
            entry.mtime, entry.uname, entry.gname, entry.mode = TIME, 'root', 'wheel', mode
            entry.type = tarfile.DIRTYPE if data is None else tarfile.REGTYPE
            entry.size = len(data or b'')
            tar.addfile(entry, io.BytesIO(data) if data is not None else None)

        for folder in sorted({'/'.join(n.split('/')[:i]) for n in files for i in range(n.count('/') + 1)}):
            add(folder)
        for name, (data, mode) in sorted(files.items()):
            add(name, data, mode)
    return lzma.compress(raw.getvalue(), preset=9)


def package(out_dir, files, ios26=False):
    architecture = 'iphoneos-arm64e'
    root = ''
    fill = lambda name: (HERE / 'package' / name).read_text().replace('@ARCHITECTURE@', architecture).replace('@ROOT@', root).replace('@STATE@', '/var/lib/encore-lite')
    for name, (data, _mode) in files.items():
        assert not name.startswith('System/'), 'read-only on some phones: ' + name
        assert b'/Users/' not in data, 'local path in ' + name
    control = fill('control-ios17-ios26' if ios26 else 'control-ios17')
    size = sum(len(d) for d, _ in files.values()) // 1024
    meta = {
        'control': ((control.rstrip('\n') + f'\nInstalled-Size: {size}\n').encode(), 0o644),
        'md5sums': (''.join(f'{hashlib.md5(d).hexdigest()}  {n}\n' for n, (d, _) in sorted(files.items())).encode(), 0o644),
    }
    for script in ('preinst', 'postinst', 'prerm', 'postrm'):
        meta[script] = (fill(script).encode(), 0o755)
    fields = dict(line.split(': ', 1) for line in control.splitlines() if ': ' in line and line[0] != ' ')
    out = out_dir / f"{fields['Package']}_{fields['Version']}_{fields['Architecture']}.deb"
    deb = b'!<arch>\n'
    for name, data in (('debian-binary', b'2.0\n'), ('control.tar.xz', archive(meta)), ('data.tar.xz', archive(files))):
        deb += ('%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (name, TIME, 0, 0, '100644', len(data))).encode() + data + b'\n' * (len(data) % 2)
    out.write_bytes(deb)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--ios26', action='store_true',
                    help='package the iOS 18 + iOS 26 extended edition')
    args = ap.parse_args()

    out_dir = ROOT / ('build/tweak-ios17-ios26' if args.ios26 else 'build/tweak-ios17')
    flags = list(BASE_FLAGS)
    app_env = {'ENCORE_MAX_TARGET_IOS': '28'} if args.ios26 else {'ENCORE_MAX_TARGET_IOS': '26'}
    if args.ios26:
        flags += ['-DENCORE_MAX_TARGET_IOS=28', '-DENCORE_SPOOF_IOS26=1']

    out_dir.mkdir(parents=True, exist_ok=True)
    data = data_files(out_dir, ios26=args.ios26)
    run('bash', str(ROOT / 'scripts/build_decrypt_helper.sh'))
    run('python3', str(ROOT / 'scripts/build_widget_memory.py'))
    run('bash', str(HERE / 'app/build_app.sh'), env=app_env)

    with ThreadPoolExecutor() as pool:
        patcher_f = pool.submit(
            device, out_dir, flags, PATCHER, 'arm64e/encore-patch',
            '-std=c++17', '-DENCORE_JAILBREAK=2',
            entitlements=HERE / 'patcher/entitlements.plist',
            architectures=('arm64',),
        )
        tweak_fs = [
            pool.submit(
                device, out_dir, flags, [HERE / folder / f'{name}.m'], f'arm64e/{name}.dylib',
                '-dynamiclib', '-install_name', f'/{TWEAKS}{name}.dylib',
                *more, architectures=('arm64', 'arm64e'),
            )
            for folder, name, more in (
                ('installer', 'EncoreInstaller', ()),
                ('launch', 'EncoreLaunch', ()),
                ('store', 'EncoreStore', (*UIKIT, '-framework', 'QuartzCore')),
            )
        ]
        patcher = patcher_f.result()
        installer, launch, store = (f.result() for f in tweak_fs)

    files = components(out_dir, patcher, installer, launch, store, data, ios26=args.ios26)
    out = package(out_dir, files, ios26=args.ios26)
    print(f'{out}: {len(files)} files, {out.stat().st_size / 1e6:.2f} MB')


if __name__ == '__main__':
    main()

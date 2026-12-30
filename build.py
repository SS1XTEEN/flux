#!/usr/bin/env python3
"""构建 Flux。需要 macOS 14 或更新版本，以及 Xcode Command Line Tools。

  python3 build.py            测试，并生成 build/Flux.app
  python3 build.py --test     只跑测试
  python3 build.py --install  安装到 ~/Applications 并重启小组件
  python3 build.py --release  打包通用版（Apple 芯片和 Intel）：build/Flux.zip
  python3 build.py --hero     重新生成 README 配图

签名：钥匙串里有名为 Flux Local 的自签证书时用它，否则用 ad-hoc 签名。
"""
import platform
import plistlib
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

# 对外版本号，只在发布时改，平时提交不动它
VERSION = '0.1.0'
# 系统靠它判断小组件有没有更新，所以每次构建都要比上一次大，不能手写。主程序和小组件用同一个值
BUILD = time.strftime('%Y%m%d.%H%M%S', time.gmtime())

ROOT = Path(__file__).resolve().parent
RES = ROOT / 'resources'
OUT = ROOT / 'build'
APP = OUT / 'Flux.app'
APPEX = APP / 'Contents/PlugIns/UsageWidget.appex'
MIN_OS = plistlib.loads((RES / 'Info.plist').read_bytes())['LSMinimumSystemVersion']


def run(*args):
    subprocess.run([str(a) for a in args], check=True)


def swift(*folders, skip=()):
    return [f for d in folders for f in sorted((ROOT / 'src' / d).glob('*.swift')) if f.name not in skip]


def swiftc(output, *args, arch=platform.machine()):
    run('swiftc', '-target', f'{arch}-apple-macos{MIN_OS}', '-module-cache-path', OUT / '.swiftcache',
        *args, '-o', output)


def test():
    """各套测试并行编译运行。涉及数据的测试只写临时目录，不碰真实用量数据。"""
    core = swift('shared', 'app', skip=('main.swift', 'Settings.swift'))
    suites = {
        'TestParse': core,
        'TestData': core,
        'TestSync': core,
        'TestWidget': ['-D', 'TESTING', *swift('shared', 'widget')],
    }

    def one(name):
        swiftc(OUT / name, *suites[name], ROOT / f'tests/{name}.swift')
        run(OUT / name)

    with ThreadPoolExecutor() as pool:
        list(pool.map(one, suites))


def compile_app(archs):
    # 小组件必须保留 _NSExtensionMain 入口，否则系统加载不了它
    targets = {
        'Meter': swift('shared', 'app'),
        'UsageWidget': [*swift('shared', 'widget'), '-application-extension',
                        '-Xlinker', '-e', '-Xlinker', '_NSExtensionMain'],
    }

    def one(job):
        name, arch = job
        swiftc(OUT / f'{name}-{arch}', '-O', '-wmo', *targets[name], arch=arch)

    with ThreadPoolExecutor() as pool:
        list(pool.map(one, [(n, a) for n in targets for a in archs]))
    for name in targets:
        run('lipo', '-create', *[OUT / f'{name}-{a}' for a in archs], '-output', OUT / name)


def sign_identity():
    found = subprocess.run(['security', 'find-identity', '-v', '-p', 'codesigning'], capture_output=True, text=True)
    return 'Flux Local' if 'Flux Local' in found.stdout else '-'


def assemble():
    shutil.rmtree(APP, ignore_errors=True)
    for bundle, plist, binary in ((APP, 'Info.plist', 'Meter'), (APPEX, 'Widget-Info.plist', 'UsageWidget')):
        (bundle / 'Contents/MacOS').mkdir(parents=True)
        info = plistlib.loads((RES / plist).read_bytes())
        info.update(CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD)
        (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        shutil.copy2(OUT / binary, bundle / 'Contents/MacOS' / binary)
    (APP / 'Contents/Resources').mkdir()
    shutil.copy2(RES / 'AppIcon.icns', APP / 'Contents/Resources')
    identity = sign_identity()
    run('codesign', '-fs', identity, '--entitlements', RES / 'Widget.entitlements', APPEX)
    run('codesign', '-fs', identity, APP)
    run('codesign', '--verify', '--deep', '--strict', APP)
    print('build ok:', APP)


def install():
    dest = Path.home() / 'Applications/Flux.app'
    subprocess.run(['pkill', '-f', 'Flux.app/Contents/MacOS/Meter'])
    # 原地覆盖，不删掉重建：这样系统才会保留小组件的注册
    dest.mkdir(parents=True, exist_ok=True)
    # 清掉新版本已不含的旧文件，否则签名校验会因为多出文件而失败
    for p in dest.rglob('*'):
        if (p.is_file() or p.is_symlink()) and not (APP / p.relative_to(dest)).exists():
            p.unlink()
    shutil.copytree(APP, dest, dirs_exist_ok=True)
    run('codesign', '--verify', '--deep', '--strict', dest)
    # 结束还映射着旧版本的小组件进程并重启 chronod，否则卡片会变黑
    subprocess.run(['pkill', '-f', 'UsageWidget.appex/Contents/MacOS/UsageWidget'])
    subprocess.run(['killall', 'chronod'])
    # 重新注册小组件。要在 Flux 启动前做，否则「编辑小组件」里会搜不到
    services = '/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework'
    subprocess.run([services + '/Support/lsregister', '-f', str(dest)])
    subprocess.run(['pluginkit', '-a', str(dest / 'Contents/PlugIns/UsageWidget.appex')])
    subprocess.run(['killall', 'chronod'])
    time.sleep(1)
    subprocess.run(['open', str(dest)])
    print('installed:', dest)


def main():
    options = set(sys.argv[1:])
    if options - {'--test', '--install', '--release', '--hero'}:
        print(__doc__)
        sys.exit(0 if '--help' in options else 1)
    OUT.mkdir(exist_ok=True)
    if '--hero' in options:
        swiftc(OUT / 'hero', *swift('shared'), ROOT / 'src/widget/Card.swift', ROOT / 'assets/hero.swift')
        run(OUT / 'hero', ROOT / 'assets')
        return
    test()
    if '--test' in options:
        return
    compile_app(['arm64', 'x86_64'] if '--release' in options else [platform.machine()])
    assemble()
    if '--release' in options:
        run('ditto', '-c', '-k', '--keepParent', APP, OUT / 'Flux.zip')
        print('package:', OUT / 'Flux.zip')
    if '--install' in options:
        install()


if __name__ == '__main__':
    main()

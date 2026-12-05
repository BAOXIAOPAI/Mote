#!/usr/bin/env python3
"""Compile real app sources with SwiftPM; package an isolated local development app.
Requires Xcode, or Command Line Tools (with its macOS 26 SDK) plus Swift Playground's
Apple macro plugins. The normal release build remains the Xcode project. No source files are stubbed.
"""
import argparse, json, os, pathlib, plistlib, shutil, subprocess
ROOT = pathlib.Path(__file__).resolve().parents[1]
WORK = ROOT / 'work/build-validation'
# Separate from the Xcode build's com.baoxiaopai.LightAIBar, so the development app
# gets its own preferences, private development credentials and Application Support folder.
DEV_BUNDLE_ID = 'com.baoxiaopai.LightAIBar.dev'
def run(args, **kw):
    subprocess.run([str(a) for a in args], check=True, **kw)
def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--test', action='store_true')
    parser.add_argument('--package', action='store_true')
    args=parser.parse_args()
    WORK.mkdir(parents=True, exist_ok=True)
    dep=WORK/'Dependencies/KeyboardShortcuts'
    if not dep.exists():
        dep.parent.mkdir(parents=True, exist_ok=True)
        run(['git','clone','--depth','1','--branch','2.4.0','https://github.com/sindresorhus/KeyboardShortcuts.git',dep])
    revision=subprocess.check_output(['git','-C',dep,'rev-parse','HEAD'],text=True).strip()
    if revision != '1aef85578fdd4f9eaeeb8d53b7b4fc31bf08fe27':
        raise SystemExit('Unexpected KeyboardShortcuts revision; expected upstream 2.4.0.')
    # Start from clean copies so renamed or deleted source files never linger in the build.
    for stale in ('Sources', 'Tests'): shutil.rmtree(WORK/stale, ignore_errors=True)
    source=WORK/'Sources/LightAIBar'
    for file in (ROOT/'LightAIBar').rglob('*.swift'):
        dst=source/file.relative_to(ROOT/'LightAIBar'); dst.parent.mkdir(parents=True,exist_ok=True); shutil.copy2(file,dst)
    tests=WORK/'Tests/LightAIBarTests'
    tests.mkdir(parents=True,exist_ok=True)
    for file in (ROOT/'LightAIBarTests').glob('*.swift'):
        shutil.copy2(file,tests/file.name)
    (WORK/'Package.swift').write_text('''// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "LightAIBarValidation", platforms: [.macOS(.v15)],
    products: [.executable(name: "LightAIBar", targets: ["LightAIBar"])],
    dependencies: [.package(path: "Dependencies/KeyboardShortcuts")],
    targets: [.executableTarget(name: "LightAIBar", dependencies: [.product(name: "KeyboardShortcuts", package: "KeyboardShortcuts")],
                               swiftSettings: [.define("MOTE_LOCAL_DEVELOPMENT")]),
              .testTarget(name: "LightAIBarTests", dependencies: ["LightAIBar"])], swiftLanguageModes: [.v6])
''')
    environment=os.environ.copy()
    for name in ['CLANG_MODULE_CACHE_PATH','SWIFTPM_MODULECACHE_OVERRIDE']:
        environment[name]=str(WORK/'module-cache')
    command=['swift','test' if args.test else 'build','--package-path',WORK,'--disable-sandbox','--cache-path',WORK/'cache']
    if args.test: command+=['--disable-xctest','--no-parallel']
    developer=subprocess.check_output(['xcode-select','-p'],text=True).strip()
    if 'CommandLineTools' in developer:
        plugins=pathlib.Path('/Applications/Swift Playground.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins')
        for name in ['SwiftData','Previews','Foundation']:
            plugin=plugins/f'lib{name}Macros.dylib'
            if not plugin.exists(): raise SystemExit('Full app compilation requires Xcode or the Apple macros bundled in Swift Playground.')
            command+=['-Xswiftc','-load-plugin-library','-Xswiftc',plugin]
        # The macOS 27 SDK turns SwiftUI's @State (used by KeyboardShortcuts) into a macro whose
        # plugin ships only with Xcode, and Swift Playground 4.7's copy does not match it.
        # Command Line Tools still bundles the macOS 26 SDK, where @State is a property wrapper.
        sdk=pathlib.Path(developer)/'SDKs/MacOSX26.sdk'
        if not sdk.exists(): raise SystemExit(f'Command Line Tools builds need the macOS 26 SDK at {sdk}. Install Xcode instead.')
        # SwiftPM's default build system records the deployment target (15.0) as the SDK version
        # of Command Line Tools builds. macOS turns on newer system behavior, such as the macOS 26
        # control styling, based on that recorded version, so record the SDK actually used.
        sdk_version=plistlib.loads((sdk/'SDKSettings.plist').read_bytes())['Version']
        command+=['--sdk',sdk,'-Xlinker','-platform_version','-Xlinker','macos',
                  '-Xlinker','15.0','-Xlinker',sdk_version]
    if args.test and 'CommandLineTools' in developer:
        frameworks=pathlib.Path(developer)/'Library/Developer/Frameworks'
        libraries=pathlib.Path(developer)/'Library/Developer/usr/lib'
        command+=['-Xswiftc','-F','-Xswiftc',frameworks,
                  '-Xswiftc','-load-plugin-library','-Xswiftc',pathlib.Path(developer)/'usr/lib/swift/host/plugins/testing/libTestingMacros.dylib',
                  '-Xlinker','-F','-Xlinker',frameworks,
                  '-Xlinker','-rpath','-Xlinker',frameworks,
                  '-Xlinker','-L','-Xlinker',libraries,
                  '-Xlinker','-rpath','-Xlinker',libraries]
    run(command,env=environment)
    if args.package:
        binary=WORK/'.build/debug/LightAIBar'
        app=ROOT/'work/Mote Dev.app'
        # 不复用旧资源：严格签名也会封存残留文件，并不能证明包内容来自本次构建。
        if app.is_symlink(): raise SystemExit('Refusing to replace a symlinked development app.')
        if app.exists():
            previous=plistlib.loads((app/'Contents/Info.plist').read_bytes())
            if previous.get('CFBundleIdentifier') != DEV_BUNDLE_ID:
                raise SystemExit('Refusing to replace an app without the isolated development bundle ID.')
            shutil.rmtree(app)
        contents=app/'Contents'; resources=contents/'Resources'; macos=contents/'MacOS'
        resources.mkdir(parents=True,exist_ok=True); macos.mkdir(parents=True,exist_ok=True)
        shutil.copy2(binary,macos/'LightAIBar')
        info=plistlib.loads((ROOT/'LightAIBar/Info.plist').read_bytes())
        # Ad-hoc designated requirements contain the CDHash and cannot keep Keychain ACL
        # trust across changed builds. Opt in only this isolated package, never the Xcode app.
        info.update(MoteCredentialStorage='private-development-file-v1',
                    CFBundleExecutable='LightAIBar', CFBundleIdentifier=DEV_BUNDLE_ID,
                    CFBundleName='Mote', CFBundleDisplayName='Mote',
                    CFBundleShortVersionString='1.0.0', CFBundleVersion='2', LSMinimumSystemVersion='15.0',
                    CFBundleLocalizations=['en','zh-Hans'], CFBundleIconFile='LightAIBar')
        iconset=WORK/'LightAIBar.iconset'
        iconset.mkdir(exist_ok=True)
        for icon in (ROOT/'LightAIBar/Assets.xcassets/AppIcon.appiconset').glob('*.png'):
            shutil.copy2(icon,iconset/icon.name)
        run(['iconutil','-c','icns',iconset,'-o',resources/'LightAIBar.icns'])
        (contents/'Info.plist').write_bytes(plistlib.dumps(info))
        for catalog_name in ['Localizable', 'InfoPlist']:
            catalog=json.loads((ROOT/f'LightAIBar/{catalog_name}.xcstrings').read_text())
            for language in ['en','zh-Hans']:
                lines=[]
                for key,entry in catalog['strings'].items():
                    value=entry.get('localizations',{}).get(language,{}).get('stringUnit',{}).get('value',key)
                    lines.append(json.dumps(key,ensure_ascii=False)+' = '+json.dumps(value,ensure_ascii=False)+';')
                folder=resources/f'{language}.lproj'; folder.mkdir(exist_ok=True)
                (folder/f'{catalog_name}.strings').write_text('\n'.join(lines))
        for bundle in (WORK/'.build/debug').glob('*.bundle'):
            shutil.copytree(bundle,resources/bundle.name,dirs_exist_ok=True)
        shutil.copy2(ROOT/'LICENSE',resources/'LightAIBar-LICENSE.txt')
        shutil.copy2(dep/'license',resources/'KeyboardShortcuts-LICENSE.txt')
        run(['codesign','--force','--sign','-','--identifier',DEV_BUNDLE_ID,
             '--entitlements',ROOT/'LightAIBar/LightAIBar.entitlements',app])
        run(['codesign','--verify','--deep','--strict','--verbose=2',app])
        print('Development app:',app)
if __name__=='__main__': main()

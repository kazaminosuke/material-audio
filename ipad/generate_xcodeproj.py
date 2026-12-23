#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Write MaterialAudio.xcodeproj from the source folders.

The app compiles the core sources directly (no package resolution on the
build machine) and the receiver's sources except its own entry point. Run
again after adding or removing a file; `--check` fails when that was missed.
"""
import hashlib
import sys
from collections import Counter
from pathlib import Path

from fetch_fonts import FONTS

root = Path(__file__).resolve().parent
project = root / "MaterialAudio.xcodeproj"
KINDS = {".swift": "sourcecode.swift", ".metal": "sourcecode.metal", ".c": "sourcecode.c.c",
         ".cc": "sourcecode.cpp.cpp", ".ttf": "file", ".txt": "text", ".json": "text.json"}


def ident(name):
    return hashlib.sha256(name.encode()).hexdigest()[:24].upper()


def found(folder, *kinds):
    return [path.relative_to(root).as_posix() for path in sorted((root / folder).rglob("*")) if path.suffix in kinds]


sources = found("App", ".swift", ".metal") + found("Sources", ".swift", ".c", ".cc")
sources += [f"../receiver/{name}" for name in ("Clock.swift", "Pairing.swift", "SwiftifyReceiver.swift")]
twice = [name for name, count in Counter(Path(path).name for path in sources).items() if count > 1]
if twice:
    sys.exit(f"a module cannot have two files of one name: {twice}")
resources = [f"App/Fonts/{name}" for name in FONTS] + ["../translations/ja.json", "App/Strings/ja-ipad.json"]
assets = "../receiver/Assets.xcassets"
strings = {"Localizable.strings": ["en", "ja"], "InfoPlist.strings": ["ja"]}

objects = []


def add(name, body):
    objects.append(f"    {ident(name)} = {{{body}}};")
    return ident(name)


def listed(items):
    return "(" + "".join(f"{item}, " for item in items) + ")"


children, compiled, copied = [], [], []
folders = {}
for path in sources + resources:
    ref = add("file:" + path, f'isa = PBXFileReference; lastKnownFileType = {KINDS[Path(path).suffix]}; name = "{Path(path).name}"; path = "{path}"; sourceTree = SOURCE_ROOT;')
    folders.setdefault(Path(path).parent.as_posix(), []).append(ref)
    (compiled if path in sources else copied).append(add("build:" + path, f"isa = PBXBuildFile; fileRef = {ref};"))
for folder, files in folders.items():
    children.append(add("folder:" + folder, f'isa = PBXGroup; children = {listed(files)}; name = "{folder}"; sourceTree = "<group>";'))
ref = add("file:assets", f'isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = "{assets}"; sourceTree = SOURCE_ROOT;')
children.append(ref)
copied.append(add("build:assets", f"isa = PBXBuildFile; fileRef = {ref};"))
for name, languages in strings.items():
    variants = [add(f"strings:{language}:{name}", f'isa = PBXFileReference; lastKnownFileType = text.plist.strings; name = {language}; path = "App/{language}.lproj/{name}"; sourceTree = SOURCE_ROOT;')
                for language in languages]
    group = add("group:" + name, f"isa = PBXVariantGroup; children = {listed(variants)}; name = {name}; sourceTree = \"<group>\";")
    children.append(group)
    copied.append(add("build:" + name, f"isa = PBXBuildFile; fileRef = {group};"))

product = add("product", "isa = PBXFileReference; explicitFileType = wrapper.application; path = MaterialAudio.app; sourceTree = BUILT_PRODUCTS_DIR;")
products = add("products", f'isa = PBXGroup; children = {listed([product])}; name = Products; sourceTree = "<group>";')
main = add("main", f'isa = PBXGroup; children = {listed(children + [products])}; sourceTree = "<group>";')
phases = [
    add("phase:sources", f"isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = {listed(compiled)}; runOnlyForDeploymentPostprocessing = 0;"),
    add("phase:frameworks", "isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0;"),
    add("phase:resources", f"isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = {listed(copied)}; runOnlyForDeploymentPostprocessing = 0;"),
]


def configurations(owner, settings):
    ids = [add(f"{owner}:{mode}", f"isa = XCBuildConfiguration; buildSettings = {{{settings} SWIFT_OPTIMIZATION_LEVEL = \"{level}\"; }}; name = {mode};")
           for mode, level in (("Debug", "-Onone"), ("Release", "-O"))]
    return add(f"list:{owner}", f"isa = XCConfigurationList; buildConfigurations = {listed(ids)}; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;")


base = "ALWAYS_SEARCH_USER_PATHS = NO; SDKROOT = iphoneos; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0;"
target_settings = base + (" ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon; ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES = PulseDark;"
                          " CODE_SIGN_STYLE = Automatic; INFOPLIST_FILE = App/Info.plist; PRODUCT_NAME = MaterialAudio;"
                          " PRODUCT_BUNDLE_IDENTIFIER = org.swiftify.materialaudio; TARGETED_DEVICE_FAMILY = 2;")
# The Rust core is a static library built beforehand with cargo, for the device
# and for an Apple silicon simulator; its C header comes in as a module.
core = "$(SRCROOT)/../spotify-core/target"
target_settings += (
    ' CLANG_CXX_LANGUAGE_STANDARD = "c++20";'
    ' CLANG_CXX_LIBRARY = "libc++";'
    ' HEADER_SEARCH_PATHS = ("$(SRCROOT)/Sources/CMaterialColor/include", "$(SRCROOT)/../third_party/material-color-utilities", );'
    ' SWIFT_INCLUDE_PATHS = ("$(SRCROOT)/Sources/CSwiftifyCore", "$(SRCROOT)/Sources/CMaterialColor/include", );'
    f' "LIBRARY_SEARCH_PATHS[sdk=iphoneos*]" = "{core}/aarch64-apple-ios/release";'
    f' "LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*]" = "{core}/aarch64-apple-ios-sim/release";'
    ' "ARCHS[sdk=iphonesimulator*]" = arm64;'
    ' OTHER_LDFLAGS = "-lspotify_core -lc++ -framework AudioToolbox -framework CoreAudio'
    ' -framework CoreFoundation -framework Security -framework SystemConfiguration";')
target = ident("target")
project_list = configurations("project", base)
target_list = configurations("target", target_settings)
add("target", f"isa = PBXNativeTarget; buildConfigurationList = {target_list}; buildPhases = {listed(phases)}; buildRules = (); dependencies = (); name = MaterialAudio; productName = MaterialAudio; productReference = {product}; productType = \"com.apple.product-type.application\";")
root_object = add("project", f"isa = PBXProject; attributes = {{}}; buildConfigurationList = {project_list}; compatibilityVersion = \"Xcode 14.0\"; developmentRegion = en; knownRegions = (en, ja, Base, ); mainGroup = {main}; productRefGroup = {products}; projectDirPath = \"\"; projectRoot = \"\"; targets = ({target}, );")

pbxproj = ("// !$*UTF8*$!\n{\n  archiveVersion = 1;\n  classes = {};\n  objectVersion = 56;\n  objects = {\n"
           + "\n".join(objects) + f"\n  }};\n  rootObject = {root_object};\n}}\n")

reference = f'''<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}"
            BuildableName="MaterialAudio.app" BlueprintName="MaterialAudio"
            ReferencedContainer="container:MaterialAudio.xcodeproj"/>'''
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.7">
   <BuildAction parallelizeBuildables="NO" buildImplicitDependencies="NO">
      <BuildActionEntries>
         <BuildActionEntry buildForRunning="YES" buildForArchiving="YES" buildForTesting="YES">
            {reference}
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <LaunchAction buildConfiguration="Debug">
      <BuildableProductRunnable runnableDebuggingMode="0">
         {reference}
      </BuildableProductRunnable>
   </LaunchAction>
   <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
files = {project / "project.pbxproj": pbxproj,
         project / "xcshareddata/xcschemes/MaterialAudio.xcscheme": scheme}
if "--check" in sys.argv:
    stale = [str(path) for path, text in files.items() if not path.is_file() or path.read_text() != text]
    if stale:
        sys.exit(f"run ipad/generate_xcodeproj.py: {stale}")
else:
    for path, text in files.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

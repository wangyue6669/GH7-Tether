"""Deterministic standalone Xcode project; reads only this application's Swift files."""
import pathlib, hashlib
root = pathlib.Path(__file__).resolve().parents[1]
project = root / 'GH7TetherMobile.xcodeproj'
project.mkdir(exist_ok=True)
def uid(name): return hashlib.sha256(('gh7-tether-mobile:' + name).encode()).hexdigest()[:24].upper()
def q(value): return '"' + value.replace('"', '\\"') + '"'
files = sorted((root / 'GH7TetherMobile').rglob('*.swift'))
objects = []
for f in files:
    key = str(f.relative_to(root)); objects += [f'{uid(key)} = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {q(key)}; sourceTree = "<group>"; }};',
        f'{uid(key+":build")} = {{isa = PBXBuildFile; fileRef = {uid(key)}; }};']
plist = root / 'GH7TetherMobile/Info.plist'
objects.append(f'{uid("plist")} = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; path = "GH7TetherMobile/Info.plist"; sourceTree = "<group>"; }};')
objects.append(f'{uid("product")} = {{isa = PBXFileReference; explicitFileType = wrapper.application; path = GH7TetherMobile.app; sourceTree = BUILT_PRODUCTS_DIR; }};')
objects.append(f'{uid("group")} = {{isa = PBXGroup; children = ({", ".join(uid(str(f.relative_to(root))) for f in files)}, {uid("plist")}, {uid("products")}); sourceTree = "<group>"; }};')
objects.append(f'{uid("products")} = {{isa = PBXGroup; children = ({uid("product")}); name = Products; sourceTree = "<group>"; }};')
objects.append(f'{uid("sources")} = {{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({", ".join(uid(str(f.relative_to(root))+":build") for f in files)}); runOnlyForDeploymentPostprocessing = 0; }};')
for phase, typ in [('frameworks','PBXFrameworksBuildPhase'),('resources','PBXResourcesBuildPhase')]:
    objects.append(f'{uid(phase)} = {{isa = {typ}; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; }};')
objects.append(f'{uid("target")} = {{isa = PBXNativeTarget; buildConfigurationList = {uid("target-configs")}; buildPhases = ({uid("sources")},{uid("frameworks")},{uid("resources")}); buildRules = (); dependencies = (); name = GH7TetherMobile; productName = GH7TetherMobile; productReference = {uid("product")}; productType = "com.apple.product-type.application"; }};')
objects.append(f'{uid("project")} = {{isa = PBXProject; attributes = {{LastUpgradeCheck = 2700; BuildIndependentTargetsInParallel = 1; }}; buildConfigurationList = {uid("project-configs")}; compatibilityVersion = "Xcode 15.0"; developmentRegion = en; knownRegions = (en, Base, "zh-Hans"); mainGroup = {uid("group")}; productRefGroup = {uid("products")}; projectDirPath = ""; projectRoot = ""; targets = ({uid("target")}); }};')
for scope in ['project','target']:
    for configuration in ['Debug','Release']:
        settings = 'IPHONEOS_DEPLOYMENT_TARGET = 17.0; SDKROOT = iphoneos; SWIFT_VERSION = 5.0; CLANG_ENABLE_MODULES = YES; CLANG_ENABLE_OBJC_ARC = YES;'
        if scope == 'target': settings += ' PRODUCT_BUNDLE_IDENTIFIER = com.seven.gh7tether.mobile; PRODUCT_NAME = "$(TARGET_NAME)"; TARGETED_DEVICE_FAMILY = "1,2"; SUPPORTED_PLATFORMS = "iphoneos iphonesimulator"; CODE_SIGN_STYLE = Automatic; GENERATE_INFOPLIST_FILE = NO; INFOPLIST_FILE = GH7TetherMobile/Info.plist; MARKETING_VERSION = 0.1; CURRENT_PROJECT_VERSION = 1; LD_RUNPATH_SEARCH_PATHS = "$(inherited) @executable_path/Frameworks"; ENABLE_PREVIEWS = YES; SUPPORTS_MACCATALYST = NO; SWIFT_STRICT_CONCURRENCY = targeted;'
        settings += ' SWIFT_OPTIMIZATION_LEVEL = "-Onone"; DEBUG_INFORMATION_FORMAT = dwarf; SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG; ENABLE_TESTABILITY = YES;' if configuration=='Debug' else ' SWIFT_OPTIMIZATION_LEVEL = "-O"; DEBUG_INFORMATION_FORMAT = "dwarf-with-dsym"; VALIDATE_PRODUCT = YES;'
        objects.append(f'{uid(scope+configuration)} = {{isa = XCBuildConfiguration; buildSettings = {{{settings}}}; name = {configuration}; }};')
    objects.append(f'{uid(scope+"-configs")} = {{isa = XCConfigurationList; buildConfigurations = ({uid(scope+"Debug")},{uid(scope+"Release")}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release; }};')
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 60; objects = {\n'+'\n'.join(objects)+'\n}; rootObject = '+uid('project')+'; }\n')
schemes = project/'xcshareddata/xcschemes'; schemes.mkdir(parents=True,exist_ok=True)
ref=f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid("target")}" BuildableName="GH7TetherMobile.app" BlueprintName="GH7TetherMobile" ReferencedContainer="container:GH7TetherMobile.xcodeproj"/>'
(schemes/'GH7TetherMobile.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref}</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"/><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref}</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>''')
print('Generated standalone project:',len(files),'Swift source files')

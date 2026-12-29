// Run tests/installer/mfxswitch/test.sh with the path to a built installer app.
import Foundation
import MetalFX
import Darwin

let home = URL(fileURLWithPath: CommandLine.arguments[1])
let root = URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath()
let provider = MFXSwitch(support: home.appendingPathComponent("Library/Application Support"), runtime: root, directory: home.appendingPathComponent("Library/Application Support/MFXSwitch"))
let mode = NativeMode(rawValue: CommandLine.arguments[3])!
precondition(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path, "Home mismatch: \(NSHomeDirectory()) vs \(home.path)")
precondition(getenv("FSR4_ROOT") == nil)
try provider.registerOnInstall()
let lib = provider.selection.appendingPathComponent("lib/libMFXSwitchRuntime.dylib")
precondition(lib.resolvingSymlinksInPath() == root.deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Frameworks/libMFXSwitchRuntime.dylib").resolvingSymlinksInPath())
if let route = ProcessInfo.processInfo.environment["TEST_STEAM_ROUTE"] {
    let plugin = route != "native"
    if route == "plugin" { setenv("MFXSWITCH_NOTPROTON", "1", 1) }
    if route == "builtin" { setenv("NOTPROTON_GAME_CWD", home.path, 1) }
    if plugin { setenv("STEAM_COMPAT_APP_ID", "1903340", 1) }
    else { setenv("FSR4_STEAM_NATIVE", "1", 1); setenv("SteamAppId", "1091500", 1) }
    guard dlopen(lib.path, RTLD_NOW | RTLD_LOCAL) != nil
    else { fatalError(String(cString: dlerror())) }
    let host = HookActivity.snapshot().first { $0.id == getpid() }
    precondition(host?.indicator == .loaded)
    precondition(host?.steamRoute == (plugin ? .notProton : .native))
    precondition(host?.steamID == (plugin ? 1903340 : 1091500))
    print("Verified Steam hook identity: " + route)
    exit(0)
}
let metadata = provider.selection.appendingPathComponent("manifest.json")
let data = try Data(contentsOf: metadata)
let manifest = try JSONSerialization.jsonObject(with: data) as! [String: Any]
precondition(manifest["kind"] as? String == "manager")
precondition(manifest["overrides"] as? [String] == ["temporal-upscaling", "frame-generation"])
let fg = provider.support.appendingPathComponent(ProviderChannels.root)
let settings = fg.appendingPathComponent("dist/crossover/fg-settings.conf")
enum Payload { static var installRoot: URL { fatalError("tests pass the store") } }
let withFG = CommandLine.arguments.contains("--fg")
if withFG {
    // Exercise routing only. No game frames or model data are needed.
    let runtime = home.appendingPathComponent("anr-runtime")
    try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: runtime.appendingPathComponent("manifest.json"))
    try ANRPlugin.assemble(from: runtime, template: root.deletingLastPathComponent().appendingPathComponent("ANRPlugin"),
                           in: fg.appendingPathComponent("FrameGenerators"))
    precondition(provider.hasANR)
    try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("mode=anr3x\n".utf8).write(to: settings)
}
let updated = try Data(contentsOf: metadata)
precondition(updated == data)
precondition(provider.current == .ours && provider.registration == .ours)
if CommandLine.arguments.contains("--default") {
    precondition(provider.mode == .lite && mode == .lite)
} else {
    try provider.setMode(mode)
}
precondition(provider.mode == mode)
precondition(manifest["schemaVersion"] as? Int == 2 && manifest["api"] == nil)
let factory = class_getInstanceMethod(MTLFXTemporalScalerDescriptor.self, NSSelectorFromString("newTemporalScalerWithDevice:"))!
let original = method_getImplementation(factory)
let providerLibrary = provider.selection.appendingPathComponent("lib/libMFXSwitchProvider.dylib")
guard let handle = dlopen(providerLibrary.path, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST) else { fatalError(String(cString: dlerror())) }
precondition(dlsym(handle, "mfxswitch_get_provider") != nil && dlsym(handle, "mfxswitch_get_api") == nil)
let standalone = method_getImplementation(factory)
precondition(original != standalone, "standalone provider must own hooks")
guard dlopen(lib.path, RTLD_NOW | RTLD_LOCAL) != nil else { fatalError(String(cString: dlerror())) }
precondition(standalone == method_getImplementation(factory), "loader must preserve provider hooks")
precondition(getenv("FSR4_ROOT") == nil && getenv("FSR4_PROFILE") == nil)
try provider.unregister()
print("MFXSwitch: \(mode.rawValue) passed")

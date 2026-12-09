import AppKit
import Darwin

private struct SkyLightAppearance {
    // Private ABI reference: https://raw.githubusercontent.com/FisiFla/FBD/main/Sources/CPrivateAPI/fbd_appearance.c
    private typealias GetTheme = @convention(c) () -> Bool
    private typealias SetThemeNotifying = @convention(c) (Bool, Bool) -> Void

    private enum LoadError: LocalizedError {
        case library(String)
        case symbol(String)

        var errorDescription: String? {
            switch self {
            case let .library(detail): return "Could not load SkyLight: \(detail)"
            case let .symbol(name): return "SkyLight does not provide \(name) on this version of macOS."
            }
        }
    }

    private let getTheme: GetTheme
    private let setThemeNotifying: SetThemeNotifying

    init() throws {
        // Resolve at runtime so an OS update can produce a clear error instead of preventing launch.
        // Keep SkyLight loaded for the lifetime of the resident app's function pointers.
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else {
            throw LoadError.library(dlerror().map { String(cString: $0) } ?? "Unknown loader error")
        }

        let getter = "SLSGetAppearanceThemeLegacy"
        let setter = "SLSSetAppearanceThemeNotifying"
        guard let get = dlsym(library, getter) else { throw LoadError.symbol(getter) }
        guard let set = dlsym(library, setter) else { throw LoadError.symbol(setter) }
        getTheme = unsafeBitCast(get, to: GetTheme.self)
        setThemeNotifying = unsafeBitCast(set, to: SetThemeNotifying.self)
    }

    func toggle() {
        // This switches the effective theme and notifies the system without changing Auto.
        setThemeNotifying(!getTheme(), true)
    }
}

@MainActor
private final class AppearanceDelegate: NSObject, NSApplicationDelegate {
    private var appearance: SkyLightAppearance?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let appearance = try SkyLightAppearance()
            self.appearance = appearance
            appearance.toggle()
        } catch {
            let app = NSApplication.shared
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = "Could not toggle appearance"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Quit")
            if #available(macOS 14, *) {
                app.activate()
            } else {
                app.activate(ignoringOtherApps: true)
            }
            alert.runModal()
            app.terminate(nil)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        appearance?.toggle()
        return false
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppearanceDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}

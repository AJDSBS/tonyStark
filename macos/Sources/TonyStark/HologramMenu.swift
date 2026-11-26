import AppKit
import HologramUI
import Intent
import Plugins
import Settings

/// Persists what each plugin may do.
struct PluginGrantStore {
    static let key = "pluginGrants"
    var store: KeyValueStore = UserDefaults.standard

    func load() -> PluginGrants {
        guard let data = store.data(forKey: Self.key) else { return PluginGrants() }
        return (try? JSONDecoder().decode(PluginGrants.self, from: data)) ?? PluginGrants()
    }

    func save(_ grants: PluginGrants) {
        if let data = try? JSONEncoder().encode(grants) { store.set(data, forKey: Self.key) }
    }
}

/// Carries out the effects a plugin asked for and the user allowed. Called on the plugin queue, so each one hops to the main thread.
final class AppPluginEffects: PluginEffectHandler {
    private let status: () -> NSTextField

    init(status: @escaping () -> NSTextField) { self.status = status }

    func perform(_ effect: PluginEffect, from pluginID: String) -> Bool {
        var done = false
        DispatchQueue.main.sync {
            switch effect.type {
            case "notify":
                status().stringValue = "\(pluginID): \(effect.text ?? "")"; done = true
            case "openURL":
                if let url = effect.url.flatMap(URL.init(string:)) { done = NSWorkspace.shared.open(url) }
            case "openApp":
                let name = effect.name ?? ""
                let candidates = ["/Applications/\(name).app", "/System/Applications/\(name).app", "/System/Applications/Utilities/\(name).app"]
                if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
                    done = true
                }
            case "clipboard":
                NSPasteboard.general.clearContents()
                done = NSPasteboard.general.setString(effect.text ?? "", forType: .string)
            default: break
            }
        }
        return done
    }
}

extension AppDelegate {
    static var pluginsFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("TonyStark/Plugins")
    }

    func makeHologramMenu() -> NSMenu {
        let menu = NSMenu(title: "Hologram")
        menu.delegate = self
        for (title, action) in [("Holographic HUD", #selector(toggleHologramHUD)), ("Hologram sound", #selector(toggleHologramSound)),
                                ("Window thumbnails (needs Screen Recording)", #selector(toggleHologramThumbnails)), ("Preview the hologram", #selector(previewHologram))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        return menu
    }

    func makePluginsMenu() -> NSMenu {
        let menu = NSMenu(title: "Plugins")
        menu.delegate = self
        return menu
    }

    func applyHologramSettings() {
        holo.isEnabled = hologramSettings.hudEnabled
        holo.soundEnabled = hologramSettings.soundEnabled
        holo.thumbnailsEnabled = hologramSettings.thumbnailsEnabled
        HologramSettingsStore().save(hologramSettings)
    }

    @objc func toggleHologramHUD() { hologramSettings.hudEnabled.toggle(); applyHologramSettings() }
    @objc func toggleHologramSound() { hologramSettings.soundEnabled.toggle(); applyHologramSettings() }

    @objc func toggleHologramThumbnails() {
        hologramSettings.thumbnailsEnabled.toggle()
        if hologramSettings.thumbnailsEnabled, !holo.thumbnails.isAuthorized { holo.thumbnails.requestAccess() }
        applyHologramSettings()
    }

    /// Plays a radial menu through the real renderer and sound, so the hologram can be checked without making a gesture.
    @objc func previewHologram() {
        let items = radialMenuItems
        let main = CGDisplayBounds(CGMainDisplayID())
        let center = CGPoint(x: main.midX, y: main.midY)
        holo.handle(.recognized("radialMenu"))
        holo.handle(.radialOpened(center: center, items: items))
        for step in 0..<items.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8 + 0.35 * Double(step)) { [weak self] in self?.holo.handle(.radialHighlighted(step)) }
        }
        let end = 0.8 + 0.35 * Double(items.count)
        DispatchQueue.main.asyncAfter(deadline: .now() + end) { [weak self] in
            self?.holo.handle(.radialConfirmed(items.count - 1)); self?.holo.handle(.radialClosed)
        }
    }

    @objc func openPluginsFolder() {
        try? FileManager.default.createDirectory(at: Self.pluginsFolder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.pluginsFolder)
    }

    @objc func togglePluginPermission(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2, let permission = PluginPermission(rawValue: pair[1]) else { return }
        var grants = pluginRegistry.grants
        var allowed = grants.permissions(for: pair[0])
        if allowed.contains(permission) { allowed.remove(permission) } else { allowed.insert(permission) }
        grants.allowed[pair[0]] = allowed
        pluginRegistry.grants = grants
        PluginGrantStore().save(grants)
        voice.refreshGrammar()
    }

    func refreshHologramMenu(_ menu: NSMenu) {
        for item in menu.items {
            switch item.action {
            case #selector(toggleHologramHUD): item.state = hologramSettings.hudEnabled ? .on : .off
            case #selector(toggleHologramSound): item.state = hologramSettings.soundEnabled ? .on : .off
            case #selector(toggleHologramThumbnails): item.state = hologramSettings.thumbnailsEnabled ? .on : .off
            default: break
            }
        }
    }

    func refreshPluginsMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let installed = pluginRegistry.installedPluginIDs
        if installed.isEmpty { menu.addItem(NSMenuItem(title: "No plugins installed", action: nil, keyEquivalent: "")) }
        for id in installed {
            let commands = pluginRegistry.commands(ofPlugin: id)
            let item = NSMenuItem(title: commands.first?.manifest.name ?? id, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: id)
            let declared = Set(commands.flatMap { $0.permissions }).sorted()
            if declared.isEmpty { submenu.addItem(NSMenuItem(title: "Needs no permissions", action: nil, keyEquivalent: "")) }
            for permission in declared {
                let toggle = NSMenuItem(title: "Allow \(permission.rawValue)", action: #selector(togglePluginPermission(_:)), keyEquivalent: "")
                toggle.target = self; toggle.representedObject = [id, permission.rawValue]
                toggle.state = pluginRegistry.grants.permissions(for: id).contains(permission) ? .on : .off
                submenu.addItem(toggle)
            }
            item.submenu = submenu
            menu.addItem(item)
        }
        for rejection in pluginRegistry.rejections { menu.addItem(NSMenuItem(title: "Not loaded: \(rejection.source)", action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open plugins folder", action: #selector(openPluginsFolder), keyEquivalent: "")
        open.target = self; menu.addItem(open)
    }
}

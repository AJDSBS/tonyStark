import AppKit
import Updates

/// The update items in the app menu: Check for Updates…, the channel, and the automatic-check choice.
/// Automatic checks stay unanswered until the user decides; Sparkle asks on the second launch.
final class UpdatesMenu: NSObject, NSMenuItemValidation {
    private let updater: AppUpdater

    init(updater: AppUpdater = UpdaterFactory.make()) { self.updater = updater }

    func insertItems(into menu: NSMenu, at index: Int) {
        let check = item("Check for Updates…", #selector(checkNow))
        let automatic = item("Check for Updates Automatically", #selector(toggleAutomatic))
        let channelItem = NSMenuItem(title: "Update Channel", action: nil, keyEquivalent: "")
        let channels = NSMenu(title: "Update Channel")
        for channel in UpdateChannel.allCases {
            let entry = item(channel.title, #selector(selectChannel(_:)))
            entry.representedObject = channel.rawValue
            channels.addItem(entry)
        }
        channelItem.submenu = channels
        var position = index
        for entry in [NSMenuItem.separator(), check, automatic, channelItem] {
            menu.insertItem(entry, at: position)
            position += 1
        }
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        return entry
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard updater.availability.isReady else {
            if case .unavailable(let reason) = updater.availability { item.toolTip = reason }
            return false
        }
        switch item.action {
        case #selector(toggleAutomatic): item.state = updater.automaticChecks == .enabled ? .on : .off
        case #selector(selectChannel(_:)): item.state = (item.representedObject as? String) == updater.channel.rawValue ? .on : .off
        default: break
        }
        return true
    }

    @objc private func checkNow() { updater.checkForUpdates() }

    @objc private func toggleAutomatic() { updater.setAutomaticChecks(updater.automaticChecks != .enabled) }

    @objc private func selectChannel(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let channel = UpdateChannel(rawValue: raw) else { return }
        updater.channel = channel
    }
}

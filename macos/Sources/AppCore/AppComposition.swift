import Foundation
import Intent
import Plugins
import Settings
import Spatial
import Voice

/// Everything the running app builds from the portable modules, in one place, so the app and the headless test run the same
/// wiring: the plugin registry and host behind the command executor, the gesture engine, and the session that joins setup,
/// spatial pointing, voice presence and the confirm gesture to it.
///
/// What it takes from outside is what only a Mac can supply: the context (live control, routes), the executor that really
/// moves the cursor, the presenter that draws, the screens, the settings store and the effects a plugin may ask for.
public final class AppComposition {
    public let registry: PluginRegistry
    public let pluginHost: PluginHost
    public let executor: PluginDispatchingExecutor
    /// The voice pipeline's narrow executor protocol, backed by exactly the same dispatching executor as the hand.
    public let voiceExecutor: VoiceCommandExecutorAdapter
    /// Held here because the engine does not own its presenter.
    public let presenter: IntentPresenter
    public let engine: IntentEngine
    public let session: AppSession
    /// Whether the voice controller is set up; the help text says how to turn it on when it is not.
    public var voiceEnabled = false

    public init(context: IntentContext, commands: CommandExecutor, presenter: IntentPresenter, layout: DisplayLayout, displays: DisplaySizeProviding,
                store: KeyValueStore, effects: PluginEffectHandler?, desktopSignature: @escaping () -> String) {
        registry = PluginRegistry()
        pluginHost = PluginHost(registry: registry, effects: effects)
        executor = PluginDispatchingExecutor(wrapping: commands, host: pluginHost)
        voiceExecutor = VoiceCommandExecutorAdapter(executor)
        self.presenter = presenter
        engine = IntentEngine(context: context, executor: executor, presenter: presenter, layout: layout)
        session = AppSession(engine: engine, displays: displays, store: store, desktopSignature: desktopSignature)
    }

    /// The radial menu: the built-in wedges, Help, then the plugins' commands.
    public var radialMenuItems: [RadialMenuItem] { RadialMenuItem.defaults + [.help] + registry.radialItems }

    /// One voice rule for each phrase of each plugin command the user has allowed, for `CommandGrammar`.
    public var pluginGrammarRules: [GrammarRule] {
        registry.voicePhrases.compactMap { GrammarRule.plugin(commandID: $0.commandID, phrase: $0.phrase) }
    }

    public func helpLines() -> [String] {
        HelpCatalog.lines(options: engine.profile.gestureOptions, radialItems: radialMenuItems, voiceEnabled: voiceEnabled,
                          spatial: engine.aimResolver != nil)
    }
}

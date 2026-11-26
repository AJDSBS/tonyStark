# Plugins

A plugin adds commands to Tony Stark without touching the gesture engine. Each command becomes one wedge in the radial menu (hold an open palm, point at the wedge, make a fist) and can also be spoken. A plugin never adds a gesture, so it cannot cause a misfire.

## Install

Put a folder in `~/Library/Application Support/TonyStark/Plugins/`. The **Plugins** menu has "Open plugins folder". The folder holds a `plugin.json` and, for an external plugin, the executable it names. Plugins are read once at launch. Three examples are in `macos/Examples/Plugins`.

A plugin does nothing until you allow it. The Plugins menu lists every installed plugin with a switch for each permission it declares. A command whose permissions are not all allowed stays out of the radial menu and does not run.

## Manifest

```json
{
  "id": "com.example.hello",
  "name": "Hello",
  "version": "1.0.0",
  "run": { "executable": "run.sh", "arguments": [], "timeoutSeconds": 5 },
  "commands": [
    { "id": "greet", "title": "Say hello", "symbol": "hand.wave", "phrases": ["say hello"], "permissions": ["notify"] }
  ]
}
```

| Field | Rule |
| --- | --- |
| `id` | Lowercase dotted segments of letters, digits and hyphens, at least two segments, at most 80 characters. Unique across plugins. |
| `name`, `version` | Name is 1 to 60 characters. Version looks like `1`, `1.2` or `1.2.3`, with an optional suffix. |
| `run.executable` | A relative path inside the plugin folder. Absolute paths, `~`, `..` and symlinks that leave the folder are rejected, and the file must be executable. Leave `run` out for an in-process plugin. |
| `run.timeoutSeconds` | Default 5, at most 30. |
| `commands` | 1 to 8. Each has an `id` (lowercase letters, digits, hyphens, at most 40), a `title` (1 to 32 characters), an SF Symbol name, up to 5 voice `phrases` and the `permissions` it needs. |

The full command id is `<plugin id>.<command id>`. A plugin is rejected, and listed in the Plugins menu as "Not loaded", when its id or a command id or phrase collides with a built-in command, a gesture grammar name, a built-in radial wedge, or another plugin. A manifest over 64 KiB is rejected. At most 6 plugin wedges reach the radial menu, in install order, after the 6 built-in ones.

## Wire protocol

The host starts the executable in its own folder, writes one JSON object to stdin and closes it, then reads one JSON object from stdout.

```json
{ "protocol": 1, "plugin": "com.example.hello", "command": "greet", "argument": null }
```

```json
{ "ok": true, "message": "Hello", "effects": [ { "type": "notify", "text": "Hello from the plugin" } ] }
```

`ok: false` reports an error, with `message` as the reason. A reply has at most 8 effects. `message` is shortened to 200 characters.

| Effect | Fields | Needs permission | Limits |
| --- | --- | --- | --- |
| `notify` | `text` | `notify` | 1 to 2000 characters, shown in the status line. |
| `openURL` | `url` | `openURL` | `http` or `https` with a host, at most 2048 characters. |
| `openApp` | `name` | `openApp` | An app name, no slashes, found in /Applications or /System/Applications. |
| `clipboard` | `text` | `clipboard` | 1 to 2000 characters. |

An effect the plugin did not declare, the user did not allow, or that is malformed is dropped. The report still says the command ran.

## Lifecycle and limits

- The command runs on a background queue, so the gesture stream never waits for it. A plugin runs one request at a time: a second request while it runs is ignored. At most 4 plugins run at once; more are refused.
- The environment holds only `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`), `HOME` (the plugin folder), `TMPDIR`, `LANG` and `TONYSTARK_PLUGIN_PROTOCOL`. Tokens and keys in the app's environment are not passed on.
- At the timeout the process gets SIGTERM, then SIGKILL 0.1 s later. Output over 256 KiB stops the process. A crash, non-zero exit, invalid JSON or launch failure is reported in the status line and goes no further.
- A plugin is a program that runs as you. The permissions control which effects *the host performs for it*; they do not stop the program from reading your files or using the network itself. Install only plugins you trust. A sandbox would need an App Sandbox helper or a code-signing policy that this version does not have.

## In-process plugins

Code that links against the `Plugins` module can implement `StarkPlugin` (a `manifest` and `run(_:)`) and register it with the registry. It runs on its own thread with a 2 s limit. One that does not return is marked busy until it does, so a wedged plugin holds one thread and never more.

## Worked example

`Examples/Plugins/com.example.timestamp` copies the time to the clipboard:

```sh
#!/bin/sh
cat > /dev/null
now=$(date '+%Y-%m-%d %H:%M:%S')
echo "{\"ok\":true,\"message\":\"Copied the time\",\"effects\":[{\"type\":\"clipboard\",\"text\":\"$now\"}]}"
```

1. Copy the folder into the plugins folder and `chmod +x run.sh`.
2. Restart the app. Open Plugins, then "Copy the time" switch the `clipboard` and `notify` permissions on.
3. Open the radial menu: a "Copy the time" wedge follows the built-in ones. Or use **Hologram, Preview the hologram** to see it without a gesture.

## What the tests prove

`Tests/PluginsTests` and the hologram scorecard run real executables for a plugin that hangs, ignores SIGTERM, crashes, exits non-zero, floods output, prints garbage, tries to read the app's secret environment variable, asks for effects it did not declare, and asks for more than 8. Each is contained, the healthy command next to it keeps running, and 1000s of other commands pass through the dispatching executor with a p99 under a microsecond.

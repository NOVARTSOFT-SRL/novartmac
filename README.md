<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/novartsoft-logo-dark.png">
  <img src="Resources/novartsoft-logo-light.png" alt="NOVARTSOFT" width="230">
</picture>

# NovartMac

A Mac utility that lives in the menu bar and around the notch. It backs up your folders to iCloud Drive, keeps the Mac awake, and puts your battery, system, Docker, audio, clipboard, notes, meetings and Claude usage in one place.

This README covers the essentials. The full documentation is at [novartsoft-srl.github.io/novartmac](https://novartsoft-srl.github.io/novartmac/).

## What it does

| Feature | In short |
| --- | --- |
| **Backup** | Mirrors chosen folders to iCloud Drive, by hand or once a day, after you approve a preview |
| **Keep Awake** | Stops the Mac from sleeping, for some hours or until you turn it off, also with the lid closed |
| **Battery & Power** | Real charging watts, battery health, a button for Low Power Mode, and an alert when an app drains the battery |
| **Dev Services** | Switches for Docker projects, containers and Homebrew services |
| **Audio Router** | Output, volume and mute for each app |
| **System Usage** | Processor, graphics, memory, swap, storage, network and fan speed. Shows which apps use the memory, with a button to quit them |
| **Temperature** | The hottest point of the processor |
| **Claude Usage** | Limits of your Claude plan and when they reset |
| **Clipboard History** | The last things you copied |
| **Notes** | Write something down from any app and find it again |
| **Calendar** | Your next meetings, with a button to join the call |

Each feature has its own switch in **Settings › Features**. One that is off does no work and disappears from the app.

Point to the notch to open it, or choose in **Settings › Appearance** to open it only with a click. The **Home** tab shows everything at a glance, and each feature with more to show has a tab of its own. Small signs beside the notch show what is going on, such as charging watts, temperature or the minutes until your next meeting.

## Requirements

- macOS 14 or newer. Volume and output for each app need macOS 14.2.
- An Apple silicon Mac for the ready-made app in this repository. Intel is not tested.
- A display with a notch for the Dynamic Island, the clipboard history and the notifications. Other Macs get the menu bar icon and the settings window.
- To build it: Xcode 16.3 or newer.

## Install

```sh
git clone https://github.com/NOVARTSOFT-SRL/novartmac.git
cd novartmac
```

Then use the app that is already in the repository, or build it yourself. The script only creates `NovartMac.app` in this folder; it does not install or open it.

```sh
./build.sh
```

Drag `NovartMac.app` to **Applications** and open it. On first launch the settings window opens by itself.

If macOS blocks the app, it was probably downloaded with a browser. The app is not notarized by Apple, so allow it once in **System Settings › Privacy & Security › Open Anyway**.

**To update:** quit NovartMac, get or build the new version, and replace the app in Applications. Your settings and notes are kept. If you built it yourself before, run `git checkout -- NovartMac.app` before `git pull`.

## First backup

1. In **Settings › Folders**, add a folder.
2. Click **Preview…** and check what will be copied, excluded and deleted. Nothing is copied yet.
3. Click **Back Up Now**. The copy goes to `iCloud Drive/Mac Backup/<folder>`.
4. For a daily backup, turn on **Back up automatically every day** in **Settings › Schedule**. It is off at first.

> [!WARNING]
> - The backup is a mirror, not a history. A file you delete on the Mac is also deleted from the backup the next time it runs.
> - `.git` folders are never copied. Push your repositories somewhere else.
> - `.env` files and other secrets **are** copied to iCloud, unless you add them in **Settings › Exclusions**.

## Shortcuts

Hold <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> and press:

| Key | Action | Key | Action |
| --- | --- | --- | --- |
| <kbd>K</kbd> | Keep Awake on or off | <kbd>D</kbd> | Dev Services |
| <kbd>Space</kbd> | Write a note | <kbd>A</kbd> | Audio Router |
| <kbd>V</kbd> | Clipboard history | <kbd>P</kbd> | Battery |
| <kbd>J</kbd> | Join the meeting | <kbd>N</kbd> | Open the notch |
| <kbd>B</kbd> | Back up now | <kbd>,</kbd> | Settings |

Hold the three keys for a moment to see this list on screen. You can change or remove them in **Settings › Shortcuts**. Right-clicking the menu bar icon or the notch also turns Keep Awake on or off.

## Privacy

The app has no network code and no analytics. The clipboard history stays in memory and is erased when you quit. Notes stay in a file on this Mac, which is not encrypted. Calendars are only read. App sound passes through NovartMac only to change its volume or output, and is never recorded. Settings are saved in `~/Library/Application Support/Backup2iCloud`.

The rest is done by tools you already have: macOS uploads iCloud Drive, and the app runs `docker`, `brew` and `claude` if they are installed.

## Development

```sh
swift test      # tests for the logic in SyncEngine
./build.sh      # release build of NovartMac.app
```

| Path | Contents |
| --- | --- |
| `Sources/SyncEngine` | Logic without interface: backup, rules, schedule, battery, Docker, audio, notes, meetings, notices |
| `Sources/AppSound` | The C code that moves the sound of apps |
| `Sources/Backup2iCloud` | The app: menu bar, notch, settings and monitors |
| `Tests/SyncEngineTests` | Tests |
| `build.sh` | Builds and signs the app; the version number is set here |

"Backup2iCloud" was the app's first name. The Swift package, the settings folder and the bundle identifier still use it, so existing settings and backups keep working.

## Documentation site

The pages in `docs/` are plain HTML. GitHub Pages publishes them from `main`, folder `/docs`, after each push.

---

Created by [NOVARTSOFT SRL](https://novartsoft.com)

<p align="center">
  <strong>Overview</strong> &nbsp;·&nbsp;
  <a href="https://novartsoft-srl.github.io/novartmac/install.html">Install</a> &nbsp;·&nbsp;
  <a href="https://novartsoft-srl.github.io/novartmac/features.html">Features</a> &nbsp;·&nbsp;
  <a href="https://novartsoft-srl.github.io/novartmac/how-it-works.html">How it works</a> &nbsp;·&nbsp;
  <a href="https://novartsoft-srl.github.io/novartmac/development.html">Development</a>
</p>

<img src="docs/assets/readme/icon.png" width="96" align="left" alt="">

# NovartMac

A Mac utility that lives in the menu bar and around the notch. It backs up folders to iCloud Drive, keeps the Mac awake, and puts your battery, system, Docker, sound, clipboard, notes, meetings and Claude usage in one place.

[Install it](#install) or [set up the first backup](#first-backup).

<br clear="left">

<p align="center">
  <img src="docs/assets/readme/home.png" alt="The open notch with the Home tab: buttons, next meeting, clipboard, a note, battery, system usage, Claude limits and Docker containers"><br>
  <sub>The Home tab, drawn with sample values.</sub>
</p>

## How to use it

NovartMac has no Dock icon until you open its settings. You reach it in two places:

- **The notch.** Point to it to open it, and move away to close it. If it opens when you don't want it to, turn on **Open only with a click** in **Settings › Appearance**. The app calls this the Dynamic Island.
- **The menu bar icon.** Click it for the menu. On a display without a notch, this is the only place.

Right-click either one to turn Keep Awake on or off. Keyboard shortcuts work in every app; hold <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> for a moment to see them, or read the [list of shortcuts](#shortcuts).

## The Home tab

The open notch has a row of tabs, one for each feature with more to show. Home is the first and brings everything together:

- **Buttons.** Backup starts a backup at once, the leaf turns Low Power Mode on or off, Keep Awake does the same for sleep, and the gear opens the settings.
- **What matters now.** Your next meeting, what is on the clipboard, notes you pinned and messages you missed. Each appears only when there is something to show.
- **Graphs** show the last three minutes: processor, graphics, network, and the fan together with the temperature.
- **Rings** show how high the temperature is, and how much memory, storage and swap are in use. Click RAM or Swap to see [which apps use the memory](https://novartsoft-srl.github.io/novartmac/features.html#system).
- **Bars** show the battery and your Claude limits. The white mark on a Claude bar is the time that has passed. If the bar is past the mark, at this rate you reach the limit before it resets.
- **Docker.** The containers that are running. Click one to open it in the browser.

## What the signs mean

Small signs beside the notch show what is going on. They stay in the same place while the notch is open. Click one to open its tab.

| Sign | Meaning |
| --- | --- |
| <img src="docs/assets/readme/sign-battery.png" height="25" align="absmiddle" alt="Battery, 41W"> | Battery level, and the watts going into or out of the battery. Yellow in Low Power Mode |
| <img src="docs/assets/readme/sign-usage.png" height="25" align="absmiddle" alt="RAM 62%"> | Whichever of processor, memory or graphics is used most now |
| <img src="docs/assets/readme/sign-temperature.png" height="25" align="absmiddle" alt="48°"> | The hottest point of the processor. Orange from 80 °C, red from 95 °C |
| <img src="docs/assets/readme/sign-backup.png" height="25" align="absmiddle" alt="Arrow up"> | A backup is running. The ring around the arrow is its progress |
| <img src="docs/assets/readme/sign-done.png" height="25" align="absmiddle" alt="Green check mark"> | The backup has just finished |
| <img src="docs/assets/readme/sign-problem.png" height="25" align="absmiddle" alt="Red warning triangle"> | The last backup had a problem. Open the Backup tab to read it |
| <img src="docs/assets/readme/sign-awake.png" height="25" align="absmiddle" alt="Orange cup"> | Keep Awake is on |
| <img src="docs/assets/readme/sign-meeting.png" height="25" align="absmiddle" alt="12 in a blue ring"> | Minutes until your next meeting, from 15 minutes before |
| <img src="docs/assets/readme/sign-energy.png" height="25" align="absmiddle" alt="Orange flame"> | An app is using a lot of battery |
| <img src="docs/assets/readme/sign-missed.png" height="25" align="absmiddle" alt="Red bell"> | You missed a message. It waits on the Home tab |

If the signs cover icons in your menu bar, turn some off in **Settings › Appearance**.

## What it can do

<table>
  <tr>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#backup">Backup</a></strong><br>Mirrors your folders to iCloud Drive, by hand or once a day.</td>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#awake">Keep Awake</a></strong><br>Stops the Mac from sleeping, also with the lid closed.</td>
  </tr>
  <tr>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#battery">Battery &amp; Power</a></strong><br>Real charging watts, battery health and energy alerts.</td>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#dev">Dev Services</a></strong><br>Switches for Docker projects and Homebrew services.</td>
  </tr>
  <tr>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#audio">Audio Router</a></strong><br>Output, volume and mute for each app.</td>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#system">System Usage and Temperature</a></strong><br>Processor, graphics, memory and the apps that use it, storage, network, fan and heat.</td>
  </tr>
  <tr>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#claude">Claude Usage</a></strong><br>Limits of your Claude plan and when they reset.</td>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#clipboard">Clipboard History</a></strong><br>The last things you copied, ready to use again.</td>
  </tr>
  <tr>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#notes">Notes</a></strong><br>Write something down from any app and find it again.</td>
    <td width="50%" valign="top"><strong><a href="https://novartsoft-srl.github.io/novartmac/features.html#calendar">Calendar</a></strong><br>Your next meetings, with a button to join the call.</td>
  </tr>
</table>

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

The full documentation is at [novartsoft-srl.github.io/novartmac](https://novartsoft-srl.github.io/novartmac/). Its pages in `docs/` are plain HTML, and GitHub Pages publishes them from `main`, folder `/docs`, after each push. The first part of this README repeats the Overview page.

---

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Resources/novartsoft-logo-dark.png">
  <img src="Resources/novartsoft-logo-light.png" alt="NOVARTSOFT" width="180">
</picture>

NovartMac 1.21. Created by [NOVARTSOFT SRL](https://novartsoft.com).

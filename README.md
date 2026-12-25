<p align="center"><img src="docs/icon.png" width="128" alt="MoveOut icon: an app rising out of an open moving box"></p>

<h1 align="center">MoveOut</h1>

<p align="center">Remove a Mac app together with the files it leaves behind.<br>You see every file first, and nothing is removed until you say so.</p>

![Home screen: a grid of installed apps with a search field](docs/home.png)

Dragging an app to the Trash leaves its caches, settings and background items on your Mac. MoveOut finds them, sorts them by how sure it is, and removes the ones you choose.

- **Undo:** files go to the Trash by default, and **Put Back** returns them.
- **Careful:** files that might belong to another app are listed separately and start unticked.
- **Honest:** if macOS blocks a folder, MoveOut tells you instead of saying everything is clean.
- **Private:** it works offline, never asks for your password, and uses no third-party code.

## Install

You need macOS 14 or later and the full [Xcode](https://apps.apple.com/app/xcode/id497799835) app, version 16 or later. You don't need an Apple developer account.

```sh
git clone https://github.com/shubh0614/MoveOut.git
cd MoveOut
xcodebuild -project MoveOut.xcodeproj -scheme MoveOut -configuration Release -derivedDataPath build build
cp -R build/Build/Products/Release/MoveOut.app /Applications/
open /Applications/MoveOut.app
```

If Terminal says that `xcodebuild` requires Xcode, run `sudo xcode-select -s /Applications/Xcode.app` once and try again.

To work on the code, open `MoveOut.xcodeproj` in Xcode and press ⌘R. Don't give that developer build Full Disk Access: Xcode lets other programs attach to it. Use the steps above for the copy you keep.

### Turn on Full Disk Access

macOS hides some folders from apps. To let MoveOut check them, open **System Settings > Privacy & Security > Full Disk Access**, turn on MoveOut, then reopen it. If you build a new version later, you may need to remove MoveOut from that list and add it again.

## How to use

**1. Pick an app.** Click it, search for it, or drop it on the window. Use **Browse** for an app stored somewhere else.

**2. Check the files.** They come in up to three groups:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/review-dark.png">
  <img src="docs/review.png" alt="Review screen with files grouped by whether they belong to the app">
</picture>

| Group | What it means |
|---|---|
| **Belongs to the app** | Matched by the app's own ID. Already ticked. |
| **Might Belong to Another App** | Only the name or part of the ID matches, or other apps may share it. Tick only what you recognize. |
| **Remove in Finder** | System files that need your password. Show each one in Finder and delete it there. |

The magnifying glass shows a file in Finder.

**3. Remove them.** Choose **Move to Trash**, or **Delete Permanently** if you are sure. If the app is open, MoveOut asks to quit it first.

**4. See what's left.** Press **Put Back** if you change your mind. Empty the Trash to free the space.

![Result screen showing what was removed, what is left, and the Put Back button](docs/result.png)

### Shortcuts

| Keys | Action |
|---|---|
| ⌘O | Choose an app |
| ⌘R | Rescan |
| ⌘⌫ | Move the ticked files to the Trash |
| Esc | Close the review and pick another app |

## Security

- MoveOut has no network code, never runs as root and never asks for your password.
- It runs only two macOS tools, `pkgutil` and `launchctl`, and never through a shell.
- Every path is checked again right before it is removed. System folders are always blocked.
- The installed build uses Apple's hardened runtime and does not let other programs attach to it. To check your copy, run the command below. The result must not mention `get-task-allow`.

```sh
codesign -d --entitlements - /Applications/MoveOut.app
```

An app can claim another app's ID. MoveOut leaves files unticked when an app's signature can't be verified, but always read the list before you remove anything. Get MoveOut only from this page.

## Questions

**Can MoveOut remove itself?** No. It isn't in its own list, and dropping it on the window shows "MoveOut cannot uninstall itself." To remove it, quit it and drag it from Applications to the Trash. Its settings are in `~/Library/Preferences/io.github.shubh0614.MoveOut.plist`.

**Can it remove Safari or other built-in apps?** No. Apps that are part of macOS are blocked.

**Can it clean up after an app I already deleted?** No. It reads the app to know what to look for, so remove apps with MoveOut instead of dragging them to the Trash first.

**What doesn't it find?** Hidden folders in your home folder, such as `~/.vscode`. It also handles one app at a time.

## Develop

```sh
xcodebuild -project MoveOut.xcodeproj -scheme MoveOut test
```

Tests use a throwaway home folder, `/tmp/MoveOutTestHome`, and delete nothing. They do not cover the step that moves files to the Trash, so try that by hand on an app you don't need before each release.

The rules for what may be deleted are in `MoveOut/Services/SafetyGuard.swift`. Change them only together with a test.

To publish a signed copy that others can download, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, then run `scripts/release.sh`. It needs a paid Apple Developer account; the setup is described at the top of that file.

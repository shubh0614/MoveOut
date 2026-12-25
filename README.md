# MoveOut

Uninstalls Mac apps together with the files they leave behind. Needs macOS 14 or later. No third-party dependencies, no network access.

## Use

1. Pick an app, drop one on the window, or press ⌘O.
2. Check the list. Files that belong to the app are ticked. Files that might belong to another app are listed separately and start unticked.
3. Press **Move to Trash**. **Put Back** undoes it.

Turn on Full Disk Access (System Settings > Privacy & Security) so every folder can be checked. If something could not be checked, MoveOut says so.

Files in `/Library` need an administrator password. MoveOut never runs as root, so it shows you those files in Finder instead.

## Known limits

- One app at a time.
- It does not search for hidden folders in your home folder, such as `~/.vscode`.

## Develop

    xcodebuild -project MoveOut.xcodeproj -scheme MoveOut test

Tests use a throwaway home folder, `/tmp/MoveOutTestHome`, and delete nothing. They do not cover the step that moves files to the Trash, so try that by hand on an app you don't need before each release.

Deletion rules live in `MoveOut/Services/SafetyGuard.swift`. Change them only together with a test.

## Release

Raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, then run `scripts/release.sh`. The one-time setup is described at the top of that file.

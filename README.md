# a turtle

<img width="2400" height="1350" alt="image" src="https://github.com/user-attachments/assets/32fe1f6a-1386-4724-9c0e-666bd4dbe191" />

A local app and file launcher for macOS 14 and later, built with Swift and AppKit. Press **⌘ Space** to search or click the pixel turtle in the menu bar. Choose pure black, pure white, or the system appearance.

## Build and run

Install the Xcode Command Line Tools if needed, then run these commands from the repository directory.

```sh
./build.sh
open "a turtle.app"
```

The build produces a locally signed app for your Mac. It needs no third-party packages or accounts. Quit any running copy before opening a new build.

Right-click the turtle to change the shortcut or turn on **Start at Login**. At login, the app registers its shortcut and stays in the menu bar until you need it.

If ⌘ Space is taken, choose another shortcut or free it in the app using it. For Spotlight, go to **System Settings → Keyboard → Keyboard Shortcuts → Spotlight** and turn off **Show Spotlight Search**. Then select ⌘ Space again in the turtle menu. Quitting releases the shortcut.

## Keyboard controls

| Keys | Action |
| --- | --- |
| ⌘ Space | Show or hide the launcher |
| ↑ / ↓ | Select a result |
| Return | Launch an app, open a folder, reveal a file, or run the selected command |
| Tab / Shift + Tab | Cycle through search filters |
| ⌘ K | Show actions for the selection |
| ⌘ R | Reveal the selection in Finder |
| ⇧ ⌘ C | Copy the selected path |
| ⌘ T | Toggle dark and light |
| ⌘ , | Open settings |
| Escape | Dismiss and clear the search |
| ⌘ Q | Quit while the launcher is focused |

## Search and privacy

The five app suggestions come from usage counts in the Mac’s local Spotlight index. Ties favor more recent use, then running apps, then alphabetical order. If counts are unavailable, the same tie breakers apply. The launcher refreshes suggestions when opened and keeps them in memory. It does not create an activity log.

Typing searches installed apps by name. After two characters the launcher also asks Spotlight for matching file and folder names in your home directory. Results depend on indexing and permissions. The launcher displays up to 100 matches from the first 2,000 candidates and excludes dot-prefixed paths, the home Library, and app bundles.

File results open in Finder with the item selected. Pressing Return on a file won't execute a script. Only applications from the app list are launched directly. The built-in commands open Spotlight settings, switch appearance, or show launcher settings.

The app reads no document contents, saves no search history, and makes no network requests. It runs with normal user permissions and does not request Accessibility or Input Monitoring access. Appearance and shortcut preferences stay local. Copy Path writes to the system clipboard only when requested.

## Tests

Run `./test.sh` to check app discovery, frequency ranking, search, navigation, and appearance. For local screenshots, run `./test.sh --previews`. These can show personal app suggestions. Git ignores the generated `.build/` directory and the compiled app. Check screenshots for private information before sharing them.

## License

[MIT](LICENSE)

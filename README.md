# Turtle

<img width="2400" height="1350" alt="image" src="https://github.com/user-attachments/assets/32fe1f6a-1386-4724-9c0e-666bd4dbe191" />

Press **⌘ Space** to launch apps and find files on macOS 14+. Press **⌘ P** on an app or folder to pin it to the home screen. Pins stay on your Mac. No search or launch history is saved.

## Build and run

Install the Xcode Command Line Tools, then run these commands from the repo folder.

```sh
./build.sh
open "Turtle.app"
```

Right-click the menu bar turtle to change the theme, enable **Start at Login**, or choose another shortcut if Spotlight uses **⌘ Space**.

## Shortcuts

| Keys | Action |
| --- | --- |
| `"` | Start a file and folder search, e.g. `"invoice` |
| `/` | Browse a folder with `"downloads/` or search inside it with `"downloads/invoice` |
| ↑ ↓ | Select a result |
| Return | Open an app or folder, or reveal a file in Finder |
| Tab | Complete the selected folder and add `/`, or switch filters |
| Shift Tab | Cycle filters backward |
| ⌘ P | Pin or unpin the selected app or folder |
| ⌘ K | Show actions |
| Esc | Close search |

[MIT License](LICENSE)

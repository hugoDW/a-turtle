# Turtle

<img width="2400" height="1350" alt="image" src="https://github.com/user-attachments/assets/32fe1f6a-1386-4724-9c0e-666bd4dbe191" />

Press **⌘ Space** to launch apps and find files on macOS 14+. Press **⌘ P** on an app or folder to pin it to the home screen. Pins stay on your Mac. No search or launch history is saved.

Hold **⌘** on the home screen to reveal pinned apps, four per row. When you open Turtle with **⌘ Space**, the icons stay hidden for the first 0.3 seconds. Number shortcuts work immediately. Keep **⌘** held while dragging an icon to rearrange the grid. Turtle saves the new order and updates the shortcuts. Hold **⌘** and type the number beside an icon to open it. For app 12, hold **⌘** while typing **1** then **2**. Release **⌘** to finish a shorter number.

## Clipboard History

Press **⌘ Shift V** from any app while Turtle is running in the menu bar, or right-click its menu bar icon and choose **Clipboard History**. This shortcut takes precedence over other apps’ paste shortcuts. Select **Enable Clipboard History** to start with your next copy. If macOS asks for clipboard access, allow it for Turtle to record new copies.

Type to find copied text, links, email addresses, hex colors, images, and file names. You can also search by source app when available. Choose **All Types** or press **⌘ P** to filter. Use **↑ ↓** to preview an entry and **Return** to copy it back to the clipboard. Press **⌘ Delete** to remove an entry, **⌘ K** for actions including clear and disable, or **Esc** to go back. When opened directly, **Esc** or **⌘ Shift V** closes history.

History is off by default. Turtle remembers the enable setting and keeps entries in memory only, up to 100 copies or 24 MiB of payload. Quitting or disabling clears them. The system clipboard is unchanged when you clear history. Turtle checks for changes every 0.4 seconds, so rapid copies can be missed. It skips marked confidential, temporary and automatically generated items, but unmarked secrets can still be recorded. Images are limited to 8 MiB and 40 megapixels, and text to 128 KiB. File entries keep references to the original files.

## Build and run

Install the Xcode Command Line Tools, then run these commands from the repo folder.

```sh
./build.sh
open "Turtle.app"
```

Right-click the menu bar turtle to change the theme, enable **Start at Login**, or choose another shortcut if Spotlight uses **⌘ Space**.

## Tests and performance

Run `./test.sh --require-spotlight` for the functional checks. Run `./benchmark.sh` for median timings in an optimized build. To compare revisions, pass the other revision's source directory to the same benchmark script, e.g. `./benchmark.sh /path/to/older/Turtle/Sources`.

Each benchmark warms up before sampling. The typing tests enter `c`, `ca`, `cal`, and `calc` with and without offscreen drawing. Other tests cover pinned apps, scrolling, 10,000 searchable entries, and a private pasteboard with 100 sample clips. Timings exclude Spotlight and display latency.

The disk tests use temporary files under `.build` and measure both listing and navigating into a large folder. The app scan tests separate full scans from reopening Turtle with an unchanged catalog. Turtle checks the scanned directories on reopen and runs a full scan if they changed or the catalog is at least a minute old.

## Shortcuts

| Keys | Action |
| --- | --- |
| `"` | Start a file and folder search, e.g. `"invoice` |
| `/` | Browse a folder with `"downloads/` or search inside it with `"downloads/invoice` |
| ⌘ + number | Open a numbered app on the home screen |
| ← → ↑ ↓ | Move through pinned apps, or use ↑ ↓ to select a list result |
| Return | Open an app or folder, or reveal a file in Finder |
| ⌘ Return | Reveal the selected app in Finder |
| Tab | Complete the selected folder and add `/`, or switch filters |
| Shift Tab | Cycle filters backward |
| ⌘ P | Pin or unpin the selected app or folder |
| ⌘ Shift V | Toggle Clipboard History globally |
| ⌘ K | Show actions |
| Esc | Close search |

[MIT License](LICENSE)

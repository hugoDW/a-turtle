# Turtle

<img width="2400" height="1350" alt="image" src="https://github.com/user-attachments/assets/32fe1f6a-1386-4724-9c0e-666bd4dbe191" />

Press **⌘ Space** to launch apps and find files on macOS 14+. Press **⌘ P** on an app or folder to pin it to the home screen. Pins stay on your Mac. No search or launch history is saved.

Pinned apps appear four per row. Drag an icon to rearrange the grid. Turtle saves the new order and updates the shortcuts. Hold **⌘** and type the number beside an icon to open it. For app 12, hold **⌘** while typing **1** then **2**. Release **⌘** to finish a shorter number.

## Build and run

Install the Xcode Command Line Tools, then run these commands from the repo folder.

```sh
./build.sh
open "Turtle.app"
```

Right-click the menu bar turtle to change the theme, enable **Start at Login**, or choose another shortcut if Spotlight uses **⌘ Space**.

## Tests and performance

Run `./test.sh --require-spotlight` for the functional checks. Run `./benchmark.sh` for median timings in an optimized build. To compare revisions, pass the other revision's source directory to the same benchmark script, e.g. `./benchmark.sh /path/to/older/Turtle/Sources`.

The typing benchmark enters `c`, `ca`, `cal`, and `calc` in sequence. It measures synchronous panel updates both with and without drawing into a bitmap. Each benchmark runs once before sampling to warm up caches. The timings exclude Spotlight and display latency. The suite also measures reopening the pinned grid, dragging across 15 slots, scrolling 100 rows, and searching 10,000 in-memory entries with both ASCII and multilingual names. Disk tests read 1,000 temporary files under `.build`, first alone and then alongside 250 folders.

## Shortcuts

| Keys | Action |
| --- | --- |
| `"` | Start a file and folder search, e.g. `"invoice` |
| `/` | Browse a folder with `"downloads/` or search inside it with `"downloads/invoice` |
| ⌘ + number | Open a numbered app on the home screen |
| ← → ↑ ↓ | Move through pinned apps, or use ↑ ↓ to select a list result |
| Return | Open an app or folder, or reveal a file in Finder |
| Tab | Complete the selected folder and add `/`, or switch filters |
| Shift Tab | Cycle filters backward |
| ⌘ P | Pin or unpin the selected app or folder |
| ⌘ K | Show actions |
| Esc | Close search |

[MIT License](LICENSE)

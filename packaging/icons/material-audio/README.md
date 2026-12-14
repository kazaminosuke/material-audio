# Material Audio icons

- Default: **V5 I04, sleeve light** (盤ののぞくジャケット).
- Alternate: **V4 08, Pulse Disc dark** (盤のパルス).
- `default.svg` and `alternate.svg` are the selected source artwork.
- `../swiftify-*.png` and `../swiftify.ico` keep their original path so package
  integrations and the macOS fallback can use the new default without an ID migration.
- Linux installs the RGBA assets in `linux/`, including the compatible `swiftify.png`
  alias, without relying on a launcher mask. Regenerate with
  `python3 tools/render-linux-icons.py` (Inkscape needed only for generation).
  The 256 px Linux assets also provide the window, tray and in-app icon resources.
- Variants are manual choices, not linked to the system dark theme.

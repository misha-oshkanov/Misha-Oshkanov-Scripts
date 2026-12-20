# Misha: Track selection follows item selection (extension)

Native C++ port of the fixed Lua logic:

`../misha - Track selection follows item selection (Lokasenna mod) - fixed.lua`

Supported platforms: Windows (x64), macOS (Intel and Apple Silicon), Linux (x86_64).

## Behavior

- When selected items change, selects the tracks containing those items, sets the first selected track as last touched, and scrolls the mixer to it.
- Manual track selection changes (for example clicking below all tracks in the TCP) are kept.
- A left mouse-button release inside the arrange area re-syncs track selection to the selected items even when the item selection set itself did not change (for example marquee-dragging already-selected items again after deselecting tracks in the TCP).

## Usage

1. Install the extension from ReaPack (category `Extensions`), or build it and copy the binary into REAPER's `UserPlugins` folder, then restart REAPER.
2. In the Actions list search for `Misha: Track selection follows item selection (extension)`.
3. Run it (it is a toggle action; bind a shortcut or toolbar button if desired). Stop the old Lua version so both don't run together.

The on/off state is saved persistently (REAPER extended state, section `MishaTrackSelFollowsItemExt`, key `enabled`), so it is restored automatically the next time REAPER starts.

No SWS or js_ReaScriptAPI dependency is required.

## Platform code

- Windows: `GetAsyncKeyState` / `GetForegroundWindow` in `src/main.cpp`.
- macOS: `src/platform_mac.mm` (CoreGraphics mouse button state, `NSRunningApplication` active state).
- Linux: `src/platform_linux.cpp` (Xlib `XQueryPointer` button mask, `XGetInputFocus` + `_NET_WM_PID`).

On macOS and Linux, `reaper_plugin.h` pulls in the WDL/SWELL headers, which are vendored under `WDL/swell/` (from Cockos WDL, zlib license).

## Build

### Windows (local)

Run `build.bat`. It builds with MSVC Build Tools (static runtime, x64) and copies the DLL to `%APPDATA%\REAPER\UserPlugins`.

### CMake (any platform)

```sh
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release
```

- Windows: `reaper_track_selection_follows_item_selection.dll`
- macOS: `reaper_track_selection_follows_item_selection.dylib` (add `-DCMAKE_OSX_ARCHITECTURES="x86_64;arm64"` for a universal binary)
- Linux: `reaper_track_selection_follows_item_selection.so` (needs `libx11-dev`)

## Releasing via ReaPack

The repository `Extensions/misha - Track selection follows item selection (extension).ext` points to binaries attached to GitHub releases tagged `ext-v<version>`. Pushing changes to `extension-src/` or the `.ext` file to `master` runs the `extension` workflow, which builds all platforms and publishes/updates the release, after which `deploy` regenerates `index.xml`. Bump `@version` in the `.ext` file for every new release.

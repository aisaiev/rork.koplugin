# Rork — KOReader Plugin

Ukrainian reading tracker sync for KOReader. Track books from your [Rork](https://rork.ua) library, log reading sessions, and stay in sync with the server.

## Features

- **Toggle reading** — single Start/Stop action from menu, dispatcher, or Zen UI button
- **Recording dot** — black dot at top-right when reading is active (configurable)
- **Zen UI integration** — quick settings button auto-registers on first load
- **Book matching** — matches currently open book to your Rork library by ISBN or title
- **Two-phase sync** — pull snapshot on start, push tick on end with server acknowledgement

## Installation

Copy the `rork.koplugin` directory to KOReader's `plugins/` folder:

```sh
cp -r koreader-plugin-rork /path/to/koreader/plugins/rork.koplugin
```

## Usage

1. Open any book in KOReader
2. Open the top menu → Tools → Rork → **Login** (enter your Rork credentials)
3. Start reading — **Rork → Start Reading** or assign to a gesture via dispatcher
4. Stop reading — **Rork → Stop Reading** or same gesture toggles
5. Sync happens automatically on stop

### Dispatcher (gesture/button mapping)

Action name: `rork_toggle_reading` — appears in the "Reader" section of the action picker.

### Zen UI quick settings

If Zen UI is installed, a Rork button auto-appears in the quick settings panel. Toggle reading directly from there.

### Recording dot

A small dot appears at the top-right of the screen while a reading session is active. Toggle it off under **Rork → Settings → Show recording dot**.

## Development

Run tests:

```sh
cd koreader-plugin-rork
busted spec/
```

## Files

| File | Purpose |
|------|---------|
| `main.lua` | Plugin entry, session lifecycle, dispatcher, Zen UI integration, recording dot |
| `ui.lua` | Menu builder, login dialog, notifications |
| `auth.lua` | Authentication (login, reauth, token storage) |
| `sync.lua` | Server sync (pull snapshot, push tick, book matching, change tracking) |
| `_meta.lua` | Plugin metadata (title, version, requirements) |

## Requirements

- KOReader v2024+ (tested on v2026.03)
- A Rork account (https://rork.ua)
- Optional: Zen UI plugin for quick settings button

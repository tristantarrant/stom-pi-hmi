# Stom-Pi HMI

Flutter-based HMI (Human-Machine Interface) for MOD Audio's mod-ui system, designed for Raspberry Pi.

## Project Structure

```
lib/
├── main.dart                  # App entry point, navigation, drawer
├── home.dart                  # Split Home screen (1-3 panes), pane composition
├── pane_layout.dart           # PaneMode (1/2/3 panes) + ui.json persistence
├── player_pane.dart           # Compact player pane for Home
├── clock_pane.dart            # Clock / CPU+memory pane for Home (tap cycles)
├── system_stats.dart          # /proc/stat + /proc/meminfo sampler (CPU/memory)
├── hmi_server.dart            # TCP HMI server (mod-ui connects as client)
├── hmi_protocol.dart          # Protocol constants mirroring mod-ui's mod_protocol.py
├── pedalboards.dart           # Pedalboard list/switcher widget
├── pedalboard.dart            # Pedalboard model (parses TTL: plugins + cables)
├── pedalboard_graph.dart      # PortRef / PedalConnection / PedalboardGraph
├── pedalboard_edit.dart       # Editable draft + change log (transport-agnostic)
├── pedal.dart                 # Pedal/plugin model, LV2PluginCache, FileParameter
├── pedal_editor.dart          # Parameter editor for pedals
├── program_slots.dart         # Five numbered MIDI-program boxes (1-5 blocks)
├── file_types.dart            # File type configurations for user files
├── file_parameter_widget.dart # File parameter picker widget
├── bank.dart                  # Bank model (loads from banks.json)
├── banks.dart                 # Bank selection widget
├── bank_editor.dart           # Bank contents editor (add/remove/reorder/merge)
├── tuner.dart                 # Chromatic tuner widget
├── information.dart           # Information panel (version/build/card/CPU/RAM)
├── player.dart                # Backing-track player page
├── track_player.dart          # GStreamer pipeline: play/count-in/outputs
├── track.dart                 # Track scan, BPM tags, container duration
├── count_in.dart              # 4-beat click WAV generator
├── gst.dart                   # Minimal GStreamer FFI bindings
├── snapshots.dart             # Snapshot management widget
├── transport.dart             # Tempo/transport control widget
├── bypass.dart                # Quick bypass and channel bypass widget
├── midi_settings.dart         # MIDI clock source/send settings widget
├── profiles.dart              # User profiles widget
├── network.dart               # Network page: web URL/QR + Wi-Fi access point
├── access_point.dart          # AccessPointClient over sudo + status parser
├── settings.dart              # Settings page (pedalboard background picker)
├── backgrounds.dart           # AppBackground list + background.json store
├── qr.dart                    # QR card widget (light background, quiet zone)
└── gpio_client.dart           # GPIO client for hardware buttons
```

## Architecture

### HMI Protocol
- Bidirectional TCP communication on port **9898** (`MOD_HMI_TCP_PORT` in
  `/etc/default/stom-pi` must match; mod-ui's own fallback is 5000)
- Flutter app runs as **server**, mod-ui connects as **client**
- Commands are null-terminated UTF-8 strings (e.g., `pb 1 2\x00`); mod-ui
  encodes/decodes the stream as UTF-8 (`hmi.py`), and the firmware passes the
  bytes through, so file paths and names must not be treated as Latin-1
- Protocol constants in `hmi_protocol.dart` mirror `mod-ui/mod/mod_protocol.py`
  and the reference firmware's `mod-protocol.h` (mod-controller-proto); the
  conformance table is enforced by `make test`
- Every host command is answered with exactly one message: normally
  `r <status> [data]`, `not found` for an unregistered command (the firmware's
  `RESP_ERR_COMMAND_NOT_FOUND`, which mod-ui's `Protocol.RESPONSES` accepts),
  and an echo for `say`. The app queues its own requests FIFO (`_pending` in
  `hmi_server.dart`) and routes the reply by command, so `b`/`p`/`ssg`
  listings can be consumed
- Reply status for app → host commands: **`1` = done, `0` = refused**, and a
  negative number for a real error code. mod-ui formats the result of its HMI
  callbacks with `%d` (`mod/hmi.py`, `_callback`) and those callbacks are
  Python booleans, so a success goes out as `r 1 …` (with the payload after it
  for listings) and `callback(False)` as a bare `r 0`. `HmiReply.ok` is
  therefore `status > 0`; treating `0` as success hides every refusal. This is
  the opposite polarity from the acknowledgements the app itself sends for
  host → device commands (`r 0`, like the reference firmware), which mod-ui
  only reads for `boolean` commands it does not act on
- Free-text fields are wrapped in double quotes by mod-ui's `normalize_for_hw()`
  (ascii, upper case, 31 chars), so payloads must be split with
  `tokenizeHmi()`, never `split(' ')`
- Listings are paged: `b`, `p` and `ssg` return `<count> <start> <end>` plus the
  nine (or fewer) entries of that window, so the app walks them with
  `FLAG_PAGINATION_PAGE_UP` and accumulates
- `b <dir> <bank>` takes a *direction* (`0` prev, `1` next, `2` absolute;
  `PAGE_DIR_*` in the firmware's `mode_navigation.c`), not the pagination
  bitmask. The first/refresh request is `b 2 <current bank>`
  (`BANK_DIR_INIT`); `p`/`ssg` do use the bitmask (`4` = initial request)
- Bank/pedalboard indices are the host's, not ours: `pb <bank> <index>` refers
  to mod-ui's own bank layout (`bank 0` = all pedalboards, or `bank 1` = all
  user pedalboards when the host was built with factory banks). The `is`
  current-pedalboard index and the `pb` argument are positions in that bank's
  array, while the per-entry index in a `p` listing is offset by one when the
  host has no factory banks (`pedalboard_index_offset` in `mod/host.py`), so
  the app follows positions and does not forward the listed entry index.
  `is`/`b`/`p` are the only source of truth
- Host→app commands that only make sense on the Dwarf hardware (`l`,
  `displ_bright`, `glcd_*`, `a`/`d`/`s`/`g`/`pa`, `restore`, `reset_eeprom`,
  `screenshot`) are acknowledged with `r 0` and otherwise ignored; the
  reference replies `r 0` too, and replying anything else would make mod-ui
  report the action as failed

### Custom Protocol Extensions
These live on the mod-ui fork's canonical `stom-pi-ui` branch (they were lost
when the old `pi-ede` branch was retired, and restored on top of it):
- `cps` (CMD_CONTROL_PARAM_SET): set a plugin control port by name
  - Format: `cps <instance> <port_symbol> <value>`
  - mod-ui resolves the block name as the pedalboard writes it (`ratatouille`),
    also accepting `/graph/…`, `<…>` and resolved file URIs, then hands off to
    its own `param_set`, so the web UI sees the change too
  - `:bypass` is the virtual port every instance has and mod-ui special-cases it
    into `Host.bypass()` (`1` = bypassed). That is what the pedal editor's power
    button sends: it goes through mod-host's `bypass` command, updates
    `pluginData['bypassed']` (the value the saved board writes as
    `ingen:enabled`) and notifies the web UI. A raw `param_set … :bypass` would
    only mute the plugin for the current session and leave the saved state
    stale, so keep routing it through `bypass()`
- `fps` (CMD_FILE_PARAM_SET): load a file into a plugin parameter
  - Format: `fps <instance> <param_uri> <file_path>`
  - For atom:Path parameters (samples, IRs, neural models); paths with spaces
    are fine (the path is the last argument)
- `fpc` (CMD_FILE_PARAM_CURRENT): host → app, reports the value that actually
  got loaded (`fpc <instance> <param_uri> <path>`), pushed whenever the audio
  host reports state after a load or a `patch_set`

### Data Paths
- `MOD_DATA_DIR` environment variable (fallback: `$HOME/data`)
- Pedalboards: `$MOD_DATA_DIR/pedalboards/`
- Banks: `$MOD_DATA_DIR/banks.json`
- LV2 plugins: `/usr/lib/lv2/`, `~/.lv2/`
- User files: `$MOD_USER_FILES_DIR` or `/data/user-files/`
  - Audio Samples, Speaker Cabinets IRs, Reverb IRs, SF2/SFZ Instruments, Aida DSP Models, NAM Models

## Key Classes

### HMIServer (hmi_server.dart)
Event streams:
- `onInitialState` - the `is` message: bank, current pedalboard index and the
  visible window (sent on every (re)initialisation and UI connect)
- `onBoot` - the `boot` message: brightness, quick-bypass mode, tuner mute and
  the current profile index (1–4, `Profile.NUM_PROFILES`)
- `onBankList` / `onPedalboardList` - replies to `b` / `p`
- `onPedalboardChange` - pedalboard switch events (MIDI program change)
- `onPedalboardLoad` - pedalboard load events (the host never sends `pb`; kept
  for protocol completeness)
- `onPedalboardClear` - pedalboard clear events (`pcl` command)
- `onFileParam` - file parameter value events (instance, paramUri, path)
- `onTuner` - tuner frequency/note/cents data
- `onSnapshots` - snapshot list updates
- `onMenuItem` - menu item value changes (tempo, bypass, MIDI settings). mod-ui
  packs eight id/value pairs into one `c` message on profile apply, so all
  pairs must be read, not just the first two. The last value per id is cached
  (`menuItemValue(id)`), because settings pages are rebuilt when the drawer
  opens them: the MIDI page seeds its clock/program-change controls from the
  cache instead of showing defaults. The values the HMI sends itself are
  announced (cached) too, since mod-ui does not echo them. The mod-ui fork also
  pushes `set_profile_values` after every HMI (re)connect — at boot
  `profile_apply` runs before the companion app is connected.

Outgoing commands:
- `loadPedalboard(index, {bankId})` - load pedalboard (`pb <bank> <index>`);
  the index is the 0-based `PedalboardEntry.position`
- `getBanks()`, `getPedalboards(bankId, {makeCurrent})`, `getSnapshots()` - paged
  listings; `listPedalboards(bankId)` fetches one bank's list without the push
  event (used by the bank editor)
- `createBank(title)` (`bn`), `deleteBank(id)` (`bd`)
- `addPedalboardsToBank(dst, src, positions)` (`ba dst src …`),
  `mergeBanksIntoBank(dst, ids)` (`ba dst -1 …`)
- `removePedalboardFromBank(bank, position)` (`pbd`),
  `reorderPedalboardInBank(bank, from, to)` (`br`)
- `setParameter(instance, portSymbol, value)` - set plugin control parameter
- `setFileParameter(instance, paramUri, path)` - set plugin file parameter
- `savePedalboard()` - save current pedalboard (`Future<bool>`; await it before
  re-reading the TTL). `savePedalboardAs(title)` for `psa`
- `tunerOn/Off()`, `setTunerInput()`, `setTunerRefFreq()`
- `loadSnapshot()`, `saveSnapshot()`, `saveSnapshotAs()`, `deleteSnapshot()`
  (`sss` takes no index: it saves into the host's current snapshot)
- `setTempo()`, `setBeatsPerBar()`, `setPlayStatus()`
- `setMasterBypass()`, `setBypass1()`, `setBypass2()` (`c 11`/`c 12`; menu item
  3 is only the footswitch's bypass *mode*, never an on/off state)
- `setMidiClockSource()`, `setMidiClockSend()`
- `loadProfile()`, `storeProfile()`

### LV2PluginCache (pedal.dart)
- Singleton that scans LV2 plugin directories
- Parses `manifest.ttl` and `modgui.ttl` for plugin metadata
- Caches `LV2PluginInfo` with control ports, file parameters, thumbnails, screenshots, etc.
- `modgui:screenshot` (245-452px) preferred over `modgui:thumbnail` (36-67px) for display
- File parameters: Parses `patch:writable` declarations with `rdfs:range atom:Path`
- Cache stored at `~/.cache/stom-pi-hmi/lv2_cache.json` - must be cleared when adding new cached fields

### Pedalboard (pedalboard.dart)
- Parses pedalboard TTL files using rdflib
- `getPedals()` extracts plugin instances with current parameter values
- `getGraph()` parses the whole bundle once: plugins (URI, number, enabled,
  `ingen:canvasX/Y`, `pedal:instanceLabel`) plus cables (`ingen:tail` →
  `ingen:head`, `instance/port`, system ports without an instance)
- `invalidate()` drops the cached parse; mod-ui rewrites the TTL when it saves
  (and the web UI can edit the same file), so anything that displays a board
  must re-read after a save/load
- `PortRef`/`PedalConnection` live in `pedalboard_graph.dart`; `PortRef.graphId`
  produces mod-ui's `/graph/<instance>/<port>` form for a transport
- Sorting by path matches mod-ui's Lilv enumeration order

### Pedalboard editing (pedalboard_edit.dart) — model only, no wire
- `PedalboardEditSession` is a mutable copy of a parsed [PedalboardGraph]:
  add/remove plugin, connect/disconnect ports, move, label, enable, with
  validation (instance names as mod-ui generates them, unknown instances,
  duplicate/self cables) and an ordered `changes` log of `PedalboardChange`
  (`AddPluginChange`, `RemovePluginChange`, `ConnectChange`,
  `DisconnectChange`, `PositionChange`, `LabelChange`, `EnabledChange`)
- The log is transport-agnostic: the future HMI-command or web-API transport
  replays it in order. `markSaved()` sets the revert baseline; `revert()` undoes
  everything since; `clearChanges()` drops the log without moving the baseline
- `suggestInstanceName(uri, preferred:)` mirrors the web UI's `generateInstance`
  (last alnum URI segment, non-alnum → `_`, leading digit → `_` prefix, unique)
- `LV2PluginCache.listPlugins()` / `searchPlugins()` feed the "add plugin"
  picker (unparsed bundles are read in one background isolate, then cached)

## Bank contents editor (banks.dart + bank_editor.dart)
The reference HMI can manage the *contents* of user banks (not bank order):
- `br <bank> <from> <to>` reorders pedalboards inside a user bank (0-based
  positions, what `PedalboardEntry.position` carries).
- `pbd <bank> <position>` removes a pedalboard's membership; the bundle stays in
  All Pedalboards.
- `ba <dst> <src> <positions…>` appends copies from the All bank or another user
  bank; `ba <dst> -1 <bank ids…>` merges whole banks. A "move" is add + `pbd`.
- `bn <title>` / `bd <id>` create/delete banks.

`BanksWidget` lists the banks and offers "New bank" and, for `Bank.canEditContents`
(real user banks: not divider/read-only/factory/All), "Edit contents", which
pushes `BankEditorPage`: reorderable pedalboard list (drag handle), remove,
"Add pedalboards" (pick a source bank, multi-select; optional move when the
source is editable) and "Merge banks"/"Delete bank". The All bank is a valid
copy source (`Bank.canBeSource`) but not editable. Factory banks are neither.

Two host behaviours the UI accounts for:
- Bank ids are list positions, so deleting shifts them; `main.dart` re-resolves
  the selected bank by title on every `b` listing and falls back to the first
  real bank if it is gone.
- `hmi_bank_reorder_pedalboards` does **not** call `save_banks()` (upstream
  behaviour), so a reorder is in host memory only until the next bank operation
  that saves `banks.json`. The UI shows the new order immediately; a reboot
  right after a reorder loses it.

## MIDI program changes
- **Pedalboard PC**: mod-ui loads the board, then sends `pchng <0-based index>`
  (it never depends on a descriptor flag). `main.dart` forwards it to the
  pedalboard view with an incrementing `pedalboardChangeSerial`, so the page
  changes even when the index equals the one the parent already had (which
  happens after a local swipe; `onPageChanged` feeds swipes back to the parent
  so its index is accurate). If the index is beyond the loaded list, the view
  re-requests the bank.
- **Snapshot PC**: the host does **not** send anything to the HMI by default;
  the only notification is `sn <index> <name>` from
  `midi_program_change`/`hmi_load_bank_pedalboard`, gated by the descriptor's
  `hmi_set_ss_name`. `hmi_set_pb_name` additionally makes mod-ui send `pn`
  after pedalboard loads (and is required for the `pn`→`sn` load chain).
  Both flags are on in `stom-pi/etc/mod-hardware-descriptor.json`; the
  `stom-pi-ui` package must be reinstalled for the installed descriptor to
  change. Without `hmi_set_ss_name` a snapshot program change is silent to the
  HMI and the app cannot detect it (there is no query command).
- The app stores the `sn` index in `HMIServer` (`_currentSnapshotIndex`) and
  re-emits the snapshot list, so a later `ssg` reply lands on the right entry.
- `lib/appliance.dart` logs the effective setup at startup and on `boot`: the
  descriptor path and its `hmi_set_ss_name`/`hmi_set_pb_name` flags, plus the
  MIDI program-change channels from the active `profileN.json`. If a snapshot
  channel is configured while `hmi_set_ss_name` is off, it logs a warning that
  the HMI cannot see snapshot changes. Check `journalctl -u stom-pi-hmi` when
  MIDI behaves unexpectedly.
- The descriptor is installed by **`stom-pi-ui`**, not by the HMI package;
  installing a new `stom-pi-hmi` deb alone never changes it.

## State resync after edits
The app reads boards from disk, so after mod-ui has written a board the model is
stale. `PedalboardsWidget.resync()` rescans, re-applies the host's ordering with
the locally active page preserved, and reloads an open editor; it is called
after a successful save (see below) and is the hook the structural editor will
use. `Pedalboard.invalidate()` is what makes the re-read happen; entering edit
mode always re-parses the bundle.
`HMIServer.savePedalboard()` / `savePedalboardAs()` return a future that
completes on the host's `r` reply, which is the point where the bundle is on
disk (`HmiReply.notConnected` / `HmiReply.lost` mean it was not saved). Save-as
additionally needs `resync(refreshHostListing: true)` because the title/path and
the bank entry change.

## Widget Index

The drawer order is: **Home** (index 10), Snapshots, Banks, Tuner, Player,
MIDI, Bypass, Profiles, Network, Settings, Power (with dividers after Banks,
after Player and before Settings). Index 0 is not in the drawer: it is the
full-width pedalboard page opened from the Home pane (tap the artwork or the
expand button), which keeps Home selected in the drawer.

| Index | Widget | Icon | Description |
|-------|--------|------|-------------|
| 0 | PedalboardsWidget | — | Full-width pedalboard page (opened from the Home pane, not the drawer) |
| 1 | BanksWidget | folder | Bank selection |
| 2 | NetworkPage | wifi | Web UI address/QR and the Wi-Fi access point |
| 3 | TunerWidget | tune | Chromatic tuner |
| 4 | SnapshotsWidget | camera | Snapshot management |
| 5 | TransportWidget | speed | Tempo/transport control |
| 6 | BypassWidget | volume_off | Quick/channel bypass |
| 7 | MIDISettingsWidget | piano | MIDI clock settings |
| 8 | ProfilesWidget | person | User profiles |
| 9 | PlayerWidget | library_music | Backing-track player (outside the pedalboard) |
| 10 | HomeWidget | home | Split Home screen, 1–3 panes (startup page); the drawer entry's subtitle shows the current layout |
| 11 | SettingsPage | settings | Settings: pedalboard background picker |

## Home / split pane layout
The startup page is a split Home screen (`home.dart`) in the style of Android
Auto: up to three side-by-side panes. An AppBar icon cycles the layout
1 → 2 → 3 and the choice persists in `~/.config/stom-pi-hmi/ui.json`
(`{"panes": 2}`; `PaneLayoutStore.loadSync()` in `main.dart`'s `initState`, so
the first frame already has it). The icon is shown on Home **and** on the
full-screen pedalboard page (index 0), because in one-pane mode that page looks
identical to Home: tapping a pane (or a program change from another page) moves
there, which used to look like the icon had vanished. On the full page the icon
is drawn as the **1-pane** icon (that screen has a single pane); tapping it
returns to Home with the stored split layout, without cycling, so peeking at the
full page cannot discard a 2/3-pane choice. The drawer has a single **Home**
entry (Home icon) whose subtitle is `_paneMode.tooltip` ("Layout: 2 panes"); the
layout is cycled only with the toolbar icon on Home. The redundant "Pedalboards"
drawer entry is gone — the full pedalboard page is opened from the Home pane.

- **Fixed priority** (`PaneMode.panes`): the pedalboard is always pane 1; the
  player joins in 2-pane mode and the clock only in 3-pane mode (the clock is
  dropped first as the screen gets narrower).
- **Geometry** (`HomeWidget.build`): one pane fills the screen; two and three
  panes give the pedalboard **60 % of the width** (`Expanded(flex: 3)` vs
  `flex: 2`). In three-pane mode the right 40 % stacks player over clock, so the
  main pane keeps ~480 px and the right column ~320 px. The divider is 1 px.
- **Pedalboard pane** = `PedalboardsWidget(compact: mode != PaneMode.one)`. Every
  page shows the name/snapshot in its upper half and the five numbered MIDI
  program boxes in its lower half (see PedalboardsWidget below). In the split
  layouts `compact` scales the name/snapshot overlay with a `FittedBox`,
  reduces the transport bar to BPM + beat dots
  (`_buildCompactTransportBar`, sized for pane widths rather than the full
  page), disables the transport editor and replaces the edit FAB with an "open
  full page" button. A tap on the pane (artwork or bar) opens the full
  pedalboard page; a horizontal drag still swipes the `PageView` and so still
  sends `pb` to the host. Alone, the pane is the old full-screen page. The old
  corner MEM overlay is gone (CPU/memory moved into the clock pane below).
- **Player pane** (`player_pane.dart`) binds to the `TrackPlayer` singleton:
  title, BPM/count-in, progress, play/pause, stop and (only at ≥300 px) volume.
  Tapping it opens the full player page. Because of the pane, the AppBar
  now-playing strip is hidden whenever the player pane is visible.
- **Clock pane** (`clock_pane.dart`) cycles two faces on tap (session state,
  not persisted): **clock+date** → **CPU/memory** → back. The clock is 24-hour
  `HH:mm` + weekday/date in local system time (no `intl` dependency, no
  seconds) and redraws only when the minute or the day changes; the CPU/memory
  face polls `system_stats.dart` once a second (green/orange/red bars, CPU from
  the `/proc/stat` tick delta, memory used from `MemAvailable`).
  `system_stats.dart` exposes `parseProcStat`/`parseProcMeminfo` and an
  injectable reader, so the meters are tested without a Pi.
- MIDI `pchng`/pedalboard loads and bank picks no longer navigate away when
  the user is on Home: the pane follows via `pedalboardChangeSerial`. From any
  other page they still jump to the full pedalboard page as before.
- The Pi needs a configured timezone and NTP for the clock to be correct (no
  RTC on a bare Pi).
- Tests: `test/pane_layout_test.dart` (mode cycle, fixed priority, ui.json
  round-trip/fallback, clock formatting), `test/system_stats_test.dart`
  (/proc/stat and /proc/meminfo parsing, CPU delta, missing files),
  `test/clock_pane_test.dart` (three-face cycle, whole pane tap target, minute
  rollover, live meters), `test/program_slots_test.dart` (block alignment,
  fixed 1–5 numbers, per-slot accent colours and highlight, empty slots, tap),
  `test/home_widget_test.dart` (pane composition, the compact flag per mode,
  and the 1/2/3 geometry: 60 % main pane, player over clock on the right).

## Network page and Wi-Fi access point
The drawer's **Network** page (`network.dart`, index 2) shows the web-UI address
as a QR and can turn the Pi into a WPA2 access point for venues with no Wi-Fi.
On the 800 px screen the page is two columns (web address | access point).

- **System side** (Pi package only): `/usr/libexec/stom-pi-ap` implements
  `status|start|stop` and is the only privileged part. The sudoers drop-in
  (`debian/stom-pi-hmi.sudoers`) allows exactly that path, so the HMI runs
  `sudo -n /usr/libexec/stom-pi-ap …`, like shutdown/reboot.
- **NetworkManager shared mode**: `start` creates/updates the `stom-pi-ap`
  profile (`wifi.mode ap`, WPA2, `ipv4.method shared`, `ipv6.method ignore`,
  `connection.autoconnect no`) and brings it up. NM then provides DHCP/DNS for
  the clients (10.42.0.0/24, Pi at 10.42.0.1) and NATs them through Ethernet
  when it is connected. The AP is **exclusive**: starting it disconnects the
  station Wi-Fi (the helper records the previous connection and restores it on
  stop or on a failed start). `autoconnect no` means a reboot returns to the
  normal Wi-Fi.
- **Credentials**: the SSID comes from `/etc/stom-pi/ap.conf`
  (`STOM_PI_AP_SSID`, default `Stom-Pi`; also `STOM_PI_AP_DEVICE` and
  `STOM_PI_AP_BAND`). The WPA2 password is generated on first start (16 hex
  characters) into `/etc/stom-pi/ap.pass` (0600) and only reaches the HMI
  through `sudo -n … status`; delete the file to rotate it. `status`/`start`
  return `supported=`, `active=`, `ssid=`, `password=`, `ip=` and `url=` lines
  which `access_point.dart` parses; the page shows the join QR
  (`WIFI:T:WPA;S:…;P:…;;`) and the URL once active.
- **Web port**: `network.dart` reads `MOD_DEVICE_WEBSERVER_PORT` from
  `/etc/default/stom-pi` (default 80) so the QR/URL match the launcher; this
  also replaces the old hardcoded `:8888` in the Wi-Fi QR.
- **Activation is manual only** (no boot fallback), and the station+AP
  combination is not attempted: the single `wlan0` is either a client or an AP.
- **Packaging**: the Pi package Depends on `network-manager`, `dnsmasq-base`
  (NM's shared mode) and `wpasupplicant`; `debian/rules` and
  `debian/build-deb.sh` install the helper and `/etc/stom-pi/ap.conf`, and the
  hand-staged path declares `ap.conf` in `DEBIAN/conffiles` (the pre-existing
  sudoers/ld.so files stay plain so this upgrade cannot turn into a conffile
  prompt that keeps an old sudoers). Purge removes the generated password and
  NM profile.
- **Tests**: `test/access_point_test.dart` (status parsing, QR escaping, the
  sudo invocation, error mapping, conffile port) and
  `test/network_page_test.dart` (idle → start, active → stop, unsupported
  device, helper error) with an injected runner. The helper is `sh -n` and
  shellcheck clean; verify on the Pi with
  `sudo /usr/libexec/stom-pi-ap status|start|stop` and
  `journalctl -u stom-pi-hmi`.

## Settings page and pedalboard backgrounds
The drawer's **Settings** page (index 11, `settings.dart`) is where app options
live; today it only picks the background drawn behind the pedalboards.

- **Assets**: `assets/rust.jpg`, `wood.jpg`, `black-diamond.jpg`, `tweed.jpg`
  (1200 px wide, JPEG q85; the sources are the workspace-root `background-*.jpg`
  photos). `rust.jpg` was `pedalboard.jpg` and `wood.jpg` was `pedalboard.png`
  (the old PNG was the same dark wood planks as `background-wood.jpg`); the
  files are now named by content and all JPEG. `background.jpg` duplicates
  `background-wood.jpg`, so it is not shipped twice.
- **Model/store**: `backgrounds.dart` holds `appBackgrounds` (id, asset, label;
  default id `rust`), `backgroundForId()` and `BackgroundStore`, which persists
  `{"id": …}` in `~/.config/stom-pi-hmi/background.json` (separate from the pane
  layout's `ui.json`; corrupt or unknown ids fall back to `rust`).
- **Propagation**: `main.dart` owns `_backgroundId` (sync load in `initState`),
  passes `backgroundAsset` through `HomeWidget` into `PedalboardsWidget` (page
  artwork and loading placeholder) and gives the same asset to the full
  pedalboard page (index 0). `_onBackgroundSelected` setState()s and saves, so
  the Home pane picks the new background up on the next build.
- **UI**: a `GridView` of cover-cropped thumbnails with the label on a scrim;
  the current one has an orange border and a check. Tapping only calls back —
  the parent owns persistence.
- **Tests**: `test/backgrounds_test.dart` (the four assets load from the
  bundle, id fallback, store round-trip/corrupt), `test/settings_page_test.dart`
  (labels, selected marker, tap callback) and a `home_widget_test.dart` case
  asserting the chosen asset reaches the background `Image`.

## Backing-track player (player.dart + track_player.dart)
A practice/backing-track player that is **orthogonal to the pedalboard**: it
does not go through mod-host, so switching pedalboards, editing parameters or
reloading a board cannot stop or glitch it. The AppBar strip (play/pause/stop)
stays reachable from every page.

- **Audio path**: a GStreamer pipeline built and driven over Dart FFI
  (`gst.dart`). flutter-pi already links libgstreamer (it implements the
  `audioplayers`/`video_player` plugins with it), so no rebuild is needed — but
  the `audioplayers` plugin itself is not used: it hardcodes `playbin` +
  `autoaudiosink`, which gives no way to pick the sink's ports or to make the
  count-in seamless.
- **Outputs**: `jackaudiosink name=jacksink client-name="stom-pi-player"
  connect=none`; the player then rewires
  `stom-pi-player:out_jacksink_1|2` with `jack_connect`: it first drops the
  client's existing connections (`jack_lsp -c` → `jack_disconnect`) so a
  selection is applied exactly and toggling is idempotent, then connects every
  selected `system:playback_*` pair (fan-out when several are on) and logs the
  resulting routing at INFO. Pairs are enumerated from `jack_lsp` at runtime
  (`1+2`, `3+4`, …), so a 4-out interface exposes both pairs and a 2-out one
  only `1+2`; the interface must be opened with enough JACK playback channels
  for the second pair to exist (`hw_params` shows 4 for the UMC204HD).
  Selection and volume persist in `~/.config/stom-pi-hmi/player.json`.
- **Count-in**: when the track has a BPM, `count_in.dart` generates a bar of
  four clicks (accent on 1) as a 48 kHz stereo WAV exactly four beats long, and
  the pipeline joins it to the track with `concat` — one stream, so the track
  starts on the next downbeat with no gap. No BPM → straight playback.
- **BPM sources**: `<file>.bpm` sidecar, ID3v2 `TBPM` (MP3), the `BPM`/`TBPM`
  Vorbis comment of FLAC and of Ogg (Opus `OpusTags` and Vorbis
  `\x03vorbis`), integer or float ("87.50"), then the file name (`[120]`,
  `120bpm`, `_120_`).
- **Host tempo**: with the page's "Set host BPM from the track" switch on
  (default), starting a track calls `c <MENU_ID_TEMPO> <bpm>`, i.e. mod-ui's
  `set_transport_bpm`, so tempo-synced effects follow the backing track. The
  player itself stays transport-agnostic: `main.dart` injects
  `TrackPlayer.onBpm`, and `applyTrackBpm()` only fires for a track that has a
  BPM. mod-ui does **not** echo a tempo change that came from the HMI
  (`hmi_menu_set_tempo_bpm` passes `sendHMI=False`), so `HMIServer.setTempo`
  announces the new value through `onMenuItem` itself (same for beats-per-bar
  and play status, and only when the command was actually queued) — otherwise
  the pedalboard BPM chip and the transport page keep the old number.
- **Position/duration**: `concat` reports the *current segment* position and
  duration, so the player keeps its own `Stopwatch` for the progress bar and
  probes the track's duration once with a short `fakesink` preroll.
- Tracks are browsed read-only from `$MOD_USER_FILES_DIR/Audio Tracks`
  (`track.dart`, recursive; the web UI's file picker uses the same folder).
- Runtime deps in the Pi package: `gstreamer1.0-plugins-base/-good/-ugly`
  (jack sink, FLAC, MP3) and `jack-example-tools` (`jack_connect` /
  `jack_disconnect`). The unit sets `LimitMEMLOCK=infinity` and
  `LimitRTPRIO=95`: without them the JACK client that `jack_connect` opens
  prints "Cannot lock down ... memory area" and connections can be refused.
- Tests: `test/count_in_test.dart`, `test/track_meta_test.dart`,
  `test/track_player_test.dart`, and `test/gst_pipeline_smoke_test.dart` (which
  runs the real pipeline into `fakesink` when libgstreamer is present).

## Information panel (information.dart)
The AppBar's info button opens a data-driven dialog (`InformationPanel`, also
constructible with a `SystemInfo` for tests) listing, with monochrome icons:
version, build date, detected soundcard, CPU and RAM. Everything is read from
files — no platform plugins:

- **version / build date**: `/usr/lib/stom-pi-hmi/build-info`, written by
  `debian/build-deb.sh` at package time (`version`, UTC `date`, `commit` from
  git when the tree has it); falls back to `lib/version.dart` and the binary's
  directory.
- **soundcard**: jackd's `ALSA_DEVICE` from `/etc/jackd/jackd.conf` matched
  against `/proc/asound/cards`, plus the channel counts — `hw_params` of
  `pcm0p`/`pcm0c` while the device is open, falling back to the interface
  capabilities in `stream0` (`UMC204HD 192k · 2 in / 4 out`). The ALSA device
  name itself is not shown.
- **CPU**: `/sys/firmware/devicetree/base/model` plus `Platform.numberOfProcessors`
  (falls back to `/proc/cpuinfo`).
- **RAM**: `MemTotal`/`MemAvailable` from `/proc/meminfo`.

## Dependencies

Key packages:
- `rdflib` - RDF/Turtle parsing for pedalboard/plugin TTL files
- `dart_periphery` - GPIO access for hardware buttons
- `ffi` - FFI for system calls (shutdown)
- `network_info_plus` - Network info for QR widget
- `qr_flutter` - QR code generation
- `ffi` - GStreamer bindings for the backing-track player

### PedalboardsWidget (pedalboards.dart)
- Pedalboard switcher with PageView (swipe to change pedalboard)
- Each page is split in half: the loaded pedalboard/snapshot names in the upper
  half, and five numbered MIDI-program boxes (`program_slots.dart`) in the lower
  half. The boxes show the block of five pedalboard positions (1-based 1–5,
  6–10, …) that contains the current page, so a 5-pedal footswitch's PC 1–5
  maps to the names on screen; the box numbers are always 1–5, and each slot has
  its own accent colour (orange, green, blue, red, silver — `programSlotColors`)
  used for the number and, when loaded, the border/background highlight. The
  boxes stay **square** (side capped by the slot width, e.g. ~87 px in the
  60 % pane and ~152 px on the full page) and are centred in the lower half, so
  the split layouts do not stretch them into tall columns; names are two lines
  below 110 px and three above. Tapping a box animates the PageView to that
  pedalboard, which sends the same `pb` load as a swipe. The transport bar
  overlays the bottom and the page content stops above it.
- Edit mode: horizontal scrolling list of pedal cards with screenshots
- Pedal editor: opens PedalEditorWidget for parameter editing
- Listens to `onPedalboardLoad` and `onPedalboardClear` HMI events
- Parent (`main.dart`) listens to `onPedalboardChange`/`onPedalboardLoad` and passes `activePedalboardIndex` to switch view even when widget is not mounted
- File parameter values received from HMI are stored and applied when pedals load

## Related Project

mod-ui repository at `../mod-ui`:
- `mod/mod_protocol.py` - HMI protocol definitions
- `mod/host.py` - HMI command handlers
- `mod/hmi.py` - TcpHMI class with auto-reconnect support
- Custom `cps` command added for parameter setting
- Custom `fps` command added for file parameter setting
- Bypass state is reported on menu items 11/12 (`MENU_ID_BYPASS1/2`)

## Build & Run

`make` on its own lists every target; the Makefile is the entry point for all
of the below (`make help` is the same thing).

```bash
make            # target list
make deps       # flutter pub get
make analyze    # flutter analyze lib (warnings reported, only errors fail)
make test       # protocol conformance tests in test/ (flutter test)
make run        # run on this machine (GTK window)
make bundle     # Dart kernel only (build/flutter_assets) - fast compile check
make linux      # desktop release build (MODE=debug for a debug build)
make deb        # desktop package -> ../stom-pi-hmi-desktop_<version>_<arch>.deb
make pi         # cross-build the arm64 flutter-pi bundle (build/flutter-pi/aarch64-generic)
make deb-pi     # arm64 package from that bundle -> build/stom-pi-hmi_<version>_arm64.deb
make clean      # flutter clean
make distclean  # clean + drop the debian staging trees and dpkg scratch
```

`make deb` goes through `dpkg-buildpackage` with `DEB_BUILD_PROFILES=desktop`.
`make deb-pi` uses `debian/build-deb.sh`, which stages the cross-built arm64
bundle by hand because `dpkg-buildpackage` builds for the host architecture and
`debian/control` pins the Pi package to arm64; it derives the control file from
the `Package: stom-pi-hmi` stanza in `debian/control`, so both paths agree.

The Pi package's maintainer scripts are copied **verbatim** by that script (it
does not run debhelper), so they must stay self-contained — do not add
`#DEBHELPER#` markers. `postinst` enables the unit with `deb-systemd-helper`
(works in image builds) and, when `$2` is set (an upgrade), restarts
`stom-pi-hmi.service`; a fresh install only starts it. Without the restart the
old Flutter bundle keeps running, because `systemctl start` on an active unit is
a no-op. `prerm` only stops the service on remove/deconfigure, so an upgrade
restarts once the new files are in place.
If a desktop build fails in CMake with "file INSTALL cannot find
build/native_assets/linux", the build tree is stale after a Flutter upgrade:
`make clean` first.

### Deployment to Raspberry Pi

The app runs on a Raspberry Pi named `tatooine` via `flutter-pi`:

```bash
make deploy           # kill any running instance, build and deploy (PI_HOST=pi@other to override)
make restart          # sudo systemctl restart stom-pi-hmi on the Pi
flutterpi_tool run --release          # equivalent raw command
ssh pi@tatooine "killall flutter-pi"  # Kill running instance (needed before redeploy if port 9898 conflict)
```

- Display: 800x480, 34px app bar, ~446px available body height
- `flutter-pi` device pixel ratio: 1.367054
- GPIO errors on startup are expected when running remotely (no GPIO access)
- Port 9898 "address already in use" error means previous instance still running - kill it first

### mod-ui Configuration (on Pi)

mod-ui runs as systemd service `mod-ui.service`. Config in `/home/pi/src/mod-ui/mod-ui.sh`:
- `MOD_HMI_TRANSPORT=tcp` (required, defaults to serial otherwise)
- `MOD_HMI_TCP_PORT=9898`

```bash
ssh pi@tatooine "sudo systemctl restart mod-ui"  # Restart mod-ui
ssh pi@tatooine "journalctl -u mod-ui -f"        # Check mod-ui logs
```

## Logging / diagnostics
- `_setupLogging()` writes every record to **stdout** (journald:
  `journalctl -u stom-pi-hmi -f`) as `[timestamp] LEVEL Logger: message`, and
  also to `dart:developer` for DevTools. The old setup only used
  `dart:developer`, which is invisible on flutter-pi.
- `HMIServer` logs the wire: `RX: <line>` for every message from mod-ui (the
  high-rate tuner `ts` stream is FINE unless tracing), `TX: <line>` only with
  tracing. Set `Environment=MOD_HMI_TRACE=1` via `systemctl edit stom-pi-hmi`
  to see both directions and `ts`.
- Startup logs the build, the hardware descriptor flags and the MIDI
  program-change channels from the active profile (`lib/appliance.dart`). A
  snapshot channel with `hmi_set_ss_name` off produces an explicit warning.

## Notes

- Pedalboards sorted by path to match Lilv enumeration order
- Parameter changes via `cps` are volatile (mark pedalboard modified but don't auto-save)
- Tuner auto-disables on widget dispose
- Some HMI features are firmware-level only (noise gate, compressor, system info)
- Clear plugin cache after updating: `ssh pi@tatooine "rm -f ~/.cache/stom-pi-hmi/lv2_cache.json"`
- mod-ui auto-reconnects to stom-pi-hmi when the TCP connection drops (via `set_close_callback` in `TcpHMI`)
- Handled host→app commands: `pi`, `uc`, `ud`, `pcl`, `pchng`, `pb`, `pn`,
  `sn`, `ts`, `ti`, `tr`, `c`, `is`, `boot`, `fpc`, `ssg`, `r`. `pb`/`ssg`
  are really app → host (the host never sends them); they are answered for
  protocol completeness. `ti`/`tr` are also pushed by the host at boot when
  the descriptor enables `hmi_set_tuner_input`/`hmi_set_tuner_ref_freq` (the
  Dwarf does, Stom-Pi has no descriptor), so they update the stored tuner
  settings. The rest of the firmware's host→HMI set is acknowledged with
  `r 0` (see the protocol section) and an unregistered command gets
  `not found`. `b`, `p`, `upr`, `ups`, `ssl`, `sss`, `ssa`, `ssd`, `cps`,
  `fps`, `ps`, `tn`, `tf` go the other way (app → host)
- Tuner lifecycle: opening the tuner screen sends `tn` (mod-ui adds its tuner
  plugin, wires it to `current_tuner_port` and starts streaming
  `ts <hz> <note> <cents>`), leaving it sends `tf` (removes the plugin and
  unmutes the outputs when the tuner-mute setting is on). This is host state
  that survives an HMI reconnect and even an app crash, so `HMIServer` keeps
  the desired state and reconciles it on every connect: it re-sends `tn` if
  the screen is open, replays a `tf` that could not be delivered, and sends a
  cleanup `tf` on a fresh start. `ti`/`tr`/`c 2` changes made while
  disconnected are replayed the same way. `ti`/`tr` are validated against the
  firmware/gxtuner range (input 1|2, 427–453 Hz). The page exposes the three
  settings the Dwarf has in its tuner menu: INPUT (1↔2), REFERENCE
  (427–453 Hz, default 440) and OUTPUT mute (`c <MENU_ID_TUNER_MUTE>`).
  Their initial values come from the host: `boot` carries the mute and
  `/etc/mod-hardware-descriptor.json` sets `hmi_set_tuner_input` and
  `hmi_set_tuner_ref_freq`, which make mod-ui push `ti`/`tr` right after
  `boot`; `tuner_input_save` persists the input choice. Without that
  descriptor the page would fall back to input 1 / 440 Hz.
- If the tuner shows nothing: the page prints "Waiting for tuner data from the
  host" after 3 s without a `ts`, and "Tuner unavailable on the host" when the
  `tn` reply is a refusal (status `0`). `tn` failures are logged too. `RX: ts …`
  is sampled once per second in the journal (`MOD_HMI_TRACE=1` logs every one).
  `effect_9994:in` must exist and be connected from the selected
  `system:capture_1|2`; the INPUT button selects the raw input, so a guitar on
  input 2 with the default IN 1 shows nothing.
- The `tn` switch is mod-ui's `TUNER_URI`, which upstream is `urn:mod:gxtuner`
  (`urn:mod:tuna` with `MOD_TUNER_PLUGIN=tuna`). Those URIs only exist on MOD
  hardware, whose build renames the bundle; a distribution with the upstream
  bundles installed has just `http://guitarix.sourceforge.net/plugins/gxtuner#tuner`
  (`http://gareus.org/oss/lv2/tuna#mod`). `mod/host.py` therefore resolves the
  URI against what is installed (`get_installed_uri()`, same `in`/`FREQ` port
  symbols) and logs an INFO line when it falls back, otherwise `add` fails with
  mod-host's *can't get plugin* (visible in `journalctl -u jackd-modhost`) and
  the page stays empty. Check with `LV2_PATH=… lv2ls | grep -i -E 'gxtuner|tuna'`
- The same resolver covers the MIDI clock sender: the HMI's "send MIDI clock"
  adds `urn:mod:mclk` (instance 9993), which resolves to x42's
  `http://gareus.org/oss/lv2/mclk` — same atom MIDI output port `mclk`. Beyond
  the URI, the upstream build free-runs at its `bpm` port (`sync` 0), so
  `hmi_menu_set_send_midi_clk_on` also sends `param_set 9993 sync 1`: mod-host
  is the JACK timebase master and feeds `time:Position` to plug-ins that
  support it, so the outgoing clock follows the pedalboard tempo/transport
  instead of a fixed 120 BPM. The journal logs `[host] MIDI clock sender: …`
  when the menu item is switched on; a refused add is logged too.
- Snapshots, banks and pedalboard lists are never pushed by mod-ui: they are
  request/response (`ssg`/`b`/`p` + the `r` payload). The app also reads
  `snapshots.json` and `banks.json` from disk for content (names, bundles), but
  the order and indices always come from the host's listing
- Tuner display uses `FittedBox(fit: BoxFit.scaleDown)` to prevent overflow on 480px height

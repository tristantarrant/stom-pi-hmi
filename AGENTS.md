# Stom-Pi HMI

Flutter-based HMI (Human-Machine Interface) for MOD Audio's mod-ui system, designed for Raspberry Pi.

## Project Structure

```
lib/
├── main.dart                  # App entry point, navigation, drawer
├── hmi_server.dart            # TCP HMI server (mod-ui connects as client)
├── hmi_protocol.dart          # Protocol constants mirroring mod-ui's mod_protocol.py
├── pedalboards.dart           # Pedalboard list/switcher widget
├── pedalboard.dart            # Pedalboard model (parses TTL files)
├── pedal.dart                 # Pedal/plugin model, LV2PluginCache, FileParameter
├── pedal_editor.dart          # Parameter editor for pedals
├── file_types.dart            # File type configurations for user files
├── file_parameter_widget.dart # File parameter picker widget
├── bank.dart                  # Bank model (loads from banks.json)
├── banks.dart                 # Bank selection widget
├── tuner.dart                 # Chromatic tuner widget
├── snapshots.dart             # Snapshot management widget
├── transport.dart             # Tempo/transport control widget
├── bypass.dart                # Quick bypass and channel bypass widget
├── midi_settings.dart         # MIDI clock source/send settings widget
├── profiles.dart              # User profiles widget
├── qr.dart                    # Wi-Fi QR code widget
└── gpio_client.dart           # GPIO client for hardware buttons
```

## Architecture

### HMI Protocol
- Bidirectional TCP communication on port **9898** (`MOD_HMI_TCP_PORT` in
  `/etc/default/stom-pi` must match; mod-ui's own fallback is 5000)
- Flutter app runs as **server**, mod-ui connects as **client**
- Commands are null-terminated strings (e.g., `pb 1 2\x00`)
- Protocol constants in `hmi_protocol.dart` mirror `mod-ui/mod/mod_protocol.py`
- Every command is answered with exactly one `r <status> [data]`; the app
  queues its requests FIFO (`_pending` in `hmi_server.dart`) and routes the
  reply by command, so `b`/`p`/`ssg` listings can be consumed
- Free-text fields are wrapped in double quotes by mod-ui's `normalize_for_hw()`
  (ascii, upper case, 31 chars), so payloads must be split with
  `tokenizeHmi()`, never `split(' ')`
- Listings are paged: `b`, `p` and `ssg` return `<count> <start> <end>` plus the
  nine (or fewer) entries of that window, so the app walks them with
  `FLAG_PAGINATION_PAGE_UP` and accumulates
- Bank/pedalboard indices are the host's, not ours: `pb <bank> <index>` refers
  to mod-ui's own bank layout (`bank 0` = all pedalboards, or `bank 1` = all
  user pedalboards when the host was built with factory banks) and to lilv's
  enumeration order inside a bank. `is`/`b`/`p` are the only source of truth

### Custom Protocol Extensions
These live on the mod-ui fork's canonical `stom-pi-ui` branch (they were lost
when the old `pi-ede` branch was retired, and restored on top of it):
- `cps` (CMD_CONTROL_PARAM_SET): set a plugin control port by name
  - Format: `cps <instance> <port_symbol> <value>`
  - mod-ui resolves the block name as the pedalboard writes it (`ratatouille`),
    also accepting `/graph/…`, `<…>` and resolved file URIs, then hands off to
    its own `param_set`, so the web UI sees the change too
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
  pairs must be read, not just the first two

Outgoing commands:
- `loadPedalboard(index, {bankId})` - load pedalboard (`pb <bank> <index>`)
- `getBanks()`, `getPedalboards(bankId)`, `getSnapshots()` - paged listings
- `setParameter(instance, portSymbol, value)` - set plugin control parameter
- `setFileParameter(instance, paramUri, path)` - set plugin file parameter
- `savePedalboard()` - save current pedalboard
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
- Sorting by path matches mod-ui's Lilv enumeration order

## Widget Index (drawer order)

| Index | Widget | Icon | Description |
|-------|--------|------|-------------|
| 0 | PedalboardsWidget | music_note | Pedalboard list/switcher |
| 1 | BanksWidget | folder | Bank selection |
| 2 | qrWidget | wifi | Wi-Fi QR code |
| 3 | TunerWidget | tune | Chromatic tuner |
| 4 | SnapshotsWidget | camera | Snapshot management |
| 5 | TransportWidget | speed | Tempo/transport control |
| 6 | BypassWidget | volume_off | Quick/channel bypass |
| 7 | MIDISettingsWidget | piano | MIDI clock settings |
| 8 | ProfilesWidget | person | User profiles |

## Dependencies

Key packages:
- `rdflib` - RDF/Turtle parsing for pedalboard/plugin TTL files
- `dart_periphery` - GPIO access for hardware buttons
- `ffi` - FFI for system calls (shutdown)
- `network_info_plus` - Network info for QR widget
- `qr_flutter` - QR code generation

### PedalboardsWidget (pedalboards.dart)
- Pedalboard switcher with PageView (swipe to change pedalboard)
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

## Notes

- Pedalboards sorted by path to match Lilv enumeration order
- Parameter changes via `cps` are volatile (mark pedalboard modified but don't auto-save)
- Tuner auto-disables on widget dispose
- Some HMI features are firmware-level only (noise gate, compressor, system info)
- Clear plugin cache after updating: `ssh pi@tatooine "rm -f ~/.cache/stom-pi-hmi/lv2_cache.json"`
- mod-ui auto-reconnects to stom-pi-hmi when the TCP connection drops (via `set_close_callback` in `TcpHMI`)
- Handled host→app commands: `pi`, `uc`, `ud`, `pcl`, `pchng`, `pn`, `sn`, `ts`,
  `c`, `is`, `boot`, `fpc`, `r`. `bchng` and `prl` are handled but mod-ui has no
  such commands (nothing sends them); `pb`, `b`, `p`, `ssg`, `upr`, `ups`, `ssl`,
  `sss`, `ssa`, `ssd`, `cps`, `fps`, `ps`, `tn`, `tf`, `ti`, `tr` go the other
  way (app → host) and are *not* handled here
- Snapshots, banks and pedalboard lists are never pushed by mod-ui: they are
  request/response (`ssg`/`b`/`p` + the `r` payload). The app also reads
  `snapshots.json` and `banks.json` from disk for content (names, bundles), but
  the order and indices always come from the host's listing
- Tuner display uses `FittedBox(fit: BoxFit.scaleDown)` to prevent overflow on 480px height

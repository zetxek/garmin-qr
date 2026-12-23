# Garmin QR + Barcode Generator

⌚️ A Connect IQ watch app for Garmin devices that allows you to generate and display QR codes and barcodes directly on your watch.
Using https://github.com/zetxek/qr-generator to generate QR codes and barcodes ☁️

![2025-05-17 22 21 58](https://github.com/user-attachments/assets/e23133ed-530a-461c-838f-a75362b8f734)


## Features

- QR codes and Code 128 barcodes **generated on the watch** — no network, no waiting
- Store multiple codes for quick access
- View codes in both full app and glance view
- Edit or remove existing codes
- Sort stored codes by date added, title or code, right from the watch
- Support for various Garmin devices (Fenix, Epix, Edge, etc.)

## Supported Devices

- **Fenix**: 7, 8, 9 series, Fenix E
- **Forerunner**: 70, 165, 170, 255, 265, 570, 955, 965, 970
- **Edge**: 540, 550, 840, 850, 1040, 1050, Explore 2, MTB
- **Venu**: 2, 3, 4, Sq 2, X1
- **Epix**: 2 series (incl. Pro)
- **Instinct**: 3, Instinct E, Crossover
- **Enduro**: 3
- **Descent**: G2, Mk3
- **D2**: Air X10, Mach 1, Mach 2
- **MARQ**: 2
- **Approach**: S50, S70
- **vivoactive**: 5, 6
- **Other**: eTrex Touch, GPSMAP handhelds

See [manifest.xml](manifest.xml) for the full list of supported device variants.

## Usage

1. Edit the app settings from Garmin Connect IQ app or Garmin Express
2. Open the app on your watch
3. The code will be generated and displayed
4. Use up/down keys to navigate between stored codes, in the order set by the **Sort by** setting (Date added by default)
5. Press enter to access options

## Managing Codes

You can manage your QR and barcode entries using the Garmin Connect IQ app or Garmin Express on your phone or computer:

- **Add a Code:**
  1. Open the app settings from the Connect IQ app or Garmin Express.
  2. Go to the first empty "Code" entry. There are ten; codes 11 to 20 can only be added and
     edited on the watch.
  3. Enter the text or number to encode and, if you like, a title. Choose the type (QR or Barcode).
  4. Save your changes and sync with your device.

- **Edit a Code:**
  1. In the app settings, find the code's entry.
  2. Change the title, type, or text as needed.
  3. Save and sync.

- **Remove a Code:**
  1. In the app settings, clear the code's text.
  2. Save and sync. At least one of the ten entries has to keep a code: if all of them are
     empty, nothing is deleted. Delete the last one on the watch.

- **Refresh Codes on Device:**
  - On your watch, open the app and press the menu button (key 4) to access the code menu.
  - Select 'Refresh Codes' to reload the latest codes from storage.

- **Code Info Menu (on Device):**
  - The menu button (key 4) opens the **Code Info** menu.
  - When a code is on screen, it also shows **Type** (QR Code or Barcode), **Title** (or
    "N/A" if the code has none), **Text** (the encoded text, or "N/A") and **Delete Code**.
    Select **Type**, **Title** or **Text** to edit the code.
  - Below that are **Add Code**, **Refresh Codes**, **Sync Now** (only shown while downloads
    are pending, with the pending count as its sublabel), **Settings** and **About the app**.
  - Every entry has an icon on its left. **Add Code** is green and **Delete Code** is red, so the
    two are easy to tell apart.

- **Add a Code (on Device):**
  - From the Code Info menu, select **Add Code**.
  - Enter a title and the text to encode, choose the type (QR Code or Barcode), then select
    **Save**.

- **Edit a Code (on Device):**
  - From the Code Info menu, select **Type**, **Title** or **Text**.
  - Change any of them, then select **Save**. The edited code replaces the original; it is not added
    a second time. If you sort by title, a new title can move it in the list.
  - If the code was changed from the phone while you were editing, the watch asks you to reopen it
    instead of overwriting the newer version.

- **Delete a Code (on Device):**
  - From the Code Info menu, select **Delete Code**.
  - Confirm with **Delete**, or choose **Keep** to cancel.

- **Settings (on Device):**
  - From the Code Info menu, select **Settings**. **Thicker bars** and **Sort by** are
    watch-only settings; **Keep Screen On** is also available in the phone settings editor.
  - **Keep Screen On** — Enabled or Disabled.
  - **Thicker bars** — Enabled or Disabled. Turn this on if a code won't scan; it widens the
    bars at the cost of a smaller quiet zone, so it's off by default.
  - **Sort by** — opens a submenu to choose **Date added** (the order codes were added; the
    default), **Title** (case-insensitive, untitled codes last) or **Code** (the encoded text).
    The current choice is marked **Selected**.

- **Navigate Codes:**
  - Use the up/down keys to switch between your saved codes.

- **About Screen:**
  - In the code menu, select 'About the app' to view app info and toggle between about text and a QR code for the GitHub repository by tapping the screen or pressing the start button.

## Development

### Prerequisites

- Garmin Connect IQ SDK
- VS Code with Connect IQ plugin (recommended)

### Building

1. Clone the repository
2. Open the project in VS Code
3. Build using the Connect IQ SDK

Build with type checking on — `monkeyc -w -l 2` — and treat its output as part of the build.
Level 2 is what reports a symbol that is missing from the glance process; without it a broken
glance compiles cleanly and only shows up as a blank widget on a watch.

### Testing

```bash
./scripts/run-tests.sh fenix7pro
```

Compiles the `(:test)` functions under `source/tests/`, runs them in the Connect IQ simulator
and reports the result. `monkeydo` exits 1 whether tests pass or fail, so the script reads its
summary line rather than the exit code.

The same script runs in the CI container image, which is the most reliable way to reproduce a
CI result locally:

```bash
docker run --rm --entrypoint bash -v "$PWD:/src" -w /src \
  -e DEVELOPER_KEY=developer_key.der ghcr.io/zetxek/connectiq-tester:latest \
  -c './scripts/run-tests.sh fenix7pro'
```

CI runs the same script. One thing to know if you touch that workflow: the job must pin
`HOME`. Hosted runners override it per step, and the simulator keeps its state under `$HOME` —
with the overridden value it starts and listens on its port but never answers `monkeydo`, and
the job produces no output at all.

Two kinds of test live there:

- **Unit tests** for the pure logic — URL encoding, code-type normalisation, cache validity,
  slot lifecycle, the settings round-trip, queue backoff.
- **App-flow tests** (`AppFlowTest.mc`) that boot the real `AppView` and drive the real
  download queue. Only the radio call is stubbed, via the `ImageService.transmit()` seam, so
  queueing, dispatch order, callback routing and caching are all production code. Tests must
  not use the real radio: in the simulator `makeImageRequest` calls back *synchronously* with
  `-101` when the phone data channel is unavailable.

### Verifying a generated code actually scans

Matching a reference encoder proves the bits are right. This proves the pixels a scanner sees
are right too — capture a frame with the simulator's **File > Save Screen Capture** while a code
is on screen, then:

```bash
./scripts/verify-generated-codes.sh qr.png 'https://example.com/pass?id=42&type=member'
```

Needs `brew install zbar imagemagick`.

### End-to-end check against the live service

```bash
./scripts/simulator-test.sh fenix7pro
```

Seeds two codes, runs the real app so it downloads them over HTTP, then verifies what was
cached. This is the only layer that touches the network, so it is a manual pre-release check
rather than part of CI. Its fixtures live in `integration/` and are compiled only by
`monkey-integration.jungle`.

**The simulator will not carry app traffic until you sign it in to Garmin Connect.** Until you
do, it puts up a "Your Garmin Connect credentials are required" prompt for every outbound
request and the app sees `-101`. If the check fails with "the download never completed", run
the diagnostic and look at `lastError`:

```bash
monkeydo bin/integration.prg fenix7pro -t integrationDump
```

To inspect the screen without any network at all, seed codes that already have cached images:

```bash
monkeydo bin/integration.prg fenix7pro -t integrationSeedRendered
```

### Project Structure

| Path | Responsibility |
| --- | --- |
| `source/App.mc` | Entry point: lifecycle and view wiring, nothing else |
| `source/CodeStore.mc` | The only code that knows Storage keys and the settings schema |
| `source/ImageService.mc` | URL building, the download queue, retries, image cache |
| `source/Connectivity.mc` | Phone reachability, and the heartbeat that retries downloads |
| `source/Backlight.mc` | The "keep screen on" setting |
| `source/Haptics.mc` | Vibration, guarded for devices without a motor |
| `source/Log.mc` | Logging, compiled out of release builds |
| `source/views/` | `AppView`, `GlanceView`, `AboutView` |
| `source/menus/` | Menu construction and input delegates |
| `source/tests/` | Unit tests, excluded from normal builds |
| `resources/` | UI resources, strings and the settings schema |
| `manifest.xml` | App configuration and device support |

Four rules are worth knowing before changing anything:

- **Compare Strings with `.equals()`, never `==`.** In Monkey C `==` on Strings compares
  references, so two equal strings read from storage are never `==`. This caused the image cache
  to be discarded on every load.
- **The phone settings are plain fields, never an array or a group.** Garmin's phone app
  [loses array settings](https://forums.garmin.com/developer/connect-iq/i/bug-reports/array-settings-still-cannot-be-saved-from-garmin-connect-mobile-corrupts-saving-of-all-app-settings-store-released-data-field)
  while telling the user they were saved. Most of the app's one-star reviews came from that.
- **No slice of work may grow with the size of a code.** Connect IQ kills an app that runs too long
  without returning to the system: after 240,000 bytecodes on most watches, 120,000 on the
  Forerunner 255 and 255S. The simulator does not enforce this in unit tests, so
  `scripts/watchdog-test.sh` runs the real app with the longest code.
- **The glance process only links `(:glance)` symbols.** `GlanceView` and `CodeStore` carry that
  annotation. Anything the glance needs must have it too, and anything it does not need should
  not, because the glance has a much smaller memory budget than the app.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.

## Contributing

Contributions are welcome! Please feel free to submit a Pull Request. For major changes, please open an issue first to discuss what you would like to change.

### Issues

If you find a bug or have a feature request, please open an issue in the [GitHub issue tracker](https://github.com/zetxek/garmin-qr/issues).

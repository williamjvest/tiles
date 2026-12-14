# Feature gaps, camera by camera

What each camera lets a remote do that Tiles doesn't yet, what the camera itself won't allow, and what's built but
has never been on a real camera. Update it when a gap
closes or a camera session proves something. The details live in each camera's own doc (`*-controls.md`,
`venice.md`, `arri.md`).

## ALEXA Mini & ALEXA Mini LF (`alexa-mini-controls.md`, `arri.md`)

**ALEXA Mini LF (SUP 7.3.2) verified live over Wi-Fi + HaLow on 2026-12-13:**
REC start/stop (0.7–0.85 s), Codex 960 GB media readout, SUP 7.3 Playback (Review/Play/Pause/Live + `GuiMode NORMAL` + Clip Skip + real clip names from `ClipTableCardB`), `SDI1Gamma`/`SDI2Gamma` per-output LUT switches, Clean Feed, SDI 2 Clone toggle, Zebra vs False Color (`…ExposureTool` + `…ExposureToolIsOn`), Color Bars, Sensor Flip, De-squeeze (`1.00` normalized to `"Off"`), AutoWB (`_OE9DCsnPEeWyY9WK027__sQ`), Look slot switching (`LookActiveSlot`) + loading installed Looks (`LookLoad` `_YHSc0AYxEempiIbrRT__HvA`), 4-channel audio meters & inputs, Grab Still to USB1 (`StillCapture` `_O_7PB58DEeO3soDVkHUpEQ`), TC Offset & TC Sync (`TCSet` `_v66coBD__EemDIpu2By7vHQ`), ProRes codec switching (0.3 s, no reload), and 4 software-reloading ARRIRAW/sensor-format switches (all reconnected cleanly in 6–9 s over HaLow).

**CAP (port 5055, `_cap._tcp` Bonjour) verified live on Mini LF 2026-12-13:**
Challenge-response auth (`0x0081`/`0x0082`, `MD5(password + challenge)`), `AddLookFile` (`0x00F0`, auto-appends `.AML`), `RenameLookFile` (`0x00F1`), `LoadLookFile` (`0x00B1`), and `GetLookFile` (`0x00F3`). Wired into Tiles' Look Files sheet (`LUTImportView` / `ArriCameraBackend: LUTImportCapable`) for uploading `.cube` (converted to ALF-2 `.aml`) or `.aml` files and renaming installed Looks.

The camera offers it, Tiles doesn't:

- **Test image per output.** The EVF, Monitor and SDI 2 have their own. The camera's own Color bars, and Tiles', use
  SDI 1's.
- **CAP live frame grab preview (`0x0088`).** Captured in `cap-5055.pcap` on 2026-12-13, not yet wired into a preview UI.

Built, still needing a body with the hardware:

- **LDS/LPL lens iris readout** (no LDS lens on either the 10/29 Mini or 12/13 Mini LF).
- **Multi-body Record All across 2–3 Mini LFs over HaLow** (idle measured ~8.7 kbit/s per camera).
- **`.cube → ALF-2 .aml` & `.cube → ALF-4 .alf4` conversion upload** (raw `.aml` CAP upload & rename verified live on Mini LF 12/13; both encoders verified byte-for-byte with 0 differing bytes against real ARRI `.aml` and official ARRI Look Library LogC4 `.alf4` files, not yet uploaded to a body from a `.cube`).
- **ALEXA 35**: untried on a real body (`SystemCameraType` int not yet confirmed; `.alf4` look encoding & auto-detection wired).

## VENICE (`venice.md`)

The camera offers it, Tiles doesn't:

- **AXS card slot change.** It's only an assignable function (`AXSSlotChange`). From Tiles it would mean borrowing one
  of the camera's assignable buttons: assign, press, then put the button back.
- **Auto white balance.** It's only an assignable function, and `Camera.AutoWhiteBalance` reads Locked.
- **Saving or deleting the camera's white balance presets.** Tiles can only read them.

Untried (the 11/14 sweep): in ECS the shutter mode isn't Speed, so the tile reads it as an angle; a VENICE on DC with no
battery may show no battery reading at all.

Built, never on a camera:

- The Camera Menu keys, user frame lines and audio meters tile.
- Frame Lines (Line A | B) and Audio Meters per output.
- The Clips window (`Next` / `Prev` a clip at a time by `AllClipPosition`, as a VENICE 2 did driven by its
  own page), and the Playback tile's clip number, which a VENICE 2 sends as `{"main": 6}` and Tiles read as nothing.
- Both cards on the Media tile (`Storage.Drive.Status`, `Storage.Media.AvailableTime`, `System.Storage.recorder`,
  and `Storage.Media.Recording`), showing both AXS/SxS slots and which is active/recording.
- Camera warnings (`Camcorder.Status.Temperture.Error`, `Battery.Volume.Error`, `ExtIF.Error`,
  `Firmware.MismatchError`, `Clip.Name.MismatchError`, `Warning`, and `Storage.Media.File.Status` / `WriteProtected`)
  wired to `CameraState.alerts`, plus DC power source (`System.Battery.Active.Type`) wired to `CameraState.powerSource`.

## FX6 (`fx6-controls.md`)

The camera offers it, Tiles doesn't:

- Push autofocus: it doesn't list Push Auto Focus (`0xD05E`). An assignable button set to Push AF would do it.
- Touch focus (`0xD2E4`, though there's no picture to touch).
- Scene files.

The camera won't allow it remotely:

- Its output display (not in its 192 properties), so a clean SDI or HDMI is set in the camera menu.
- Live view.
- Tally, CALL and the camera buttons.
- A clip list: it gives no take number (no `0xD09E`/`0xD09F`, unlike an FX5), so there's no Clips window; Prev and
  Next only. A BURANO and an FX3 the same.

Built, never on a camera:

- Slow shutter (`0xD014` on/off and `0xD015` accumulated frames 2–64, Slow Shutter tile + `SLS` readout on Shutter tile).
- Setting AF / MF (`0xD007`). With the 24 mm AF lens it read MF and display-only (the lens's own switch, most
  likely), so the AF / MF tile shows it grayed.
- The AF Settings window (`0xD060`–`0xD062`, `0xE084`, area `0xD22C` display-only with that lens).
- Power zoom.
- The Gain tile's base sensitivity write on an FX6. The same write, from the ISO tile, ran on an FX5 (2026-11-14).

Suspected, not seen on one:

- Review opening an older take. An FX5's Prev opens the take before the one Playback was last on, and Tiles steps on
  with Next by the take number it gives (`fx5-controls.md`). An FX6 gives no take number; its Review was only tried
  with Playback on the last take.

## FX5 (`fx5-controls.md`)

First session 2026-11-14, over Wi-Fi. It lists the FX6's own codes and Tiles reads it as one.

The camera offers it, Tiles doesn't:

- File transfer: Network → File Transfer → Server Settings 1–3, FTP or FTPES servers clips upload to (the VENICE has
  its own).
- Its clips by name: Monitor & Control browses the FX5's clips. Tiles' Clips window lists them by
  number in Playback only, the open take named. `scripts/sony-recorder.py` stands in for the camera and records what
  the app sends, to see how. Which of its ~70 unnamed codes hold it isn't known.
- The Dual Gain bases (Low (Dual Gain), ISO 800 (Dual Gain)) in Sony's guide. This camera didn't list them.
- Pressing assignable buttons other than Base ISO/Sens. and False Color: the FX5 numbers the functions differently,
  so the FX6's checked S&Q Motion and Rec Review aren't pressable on it until checked on an FX5 that has them
  assigned.
- The Flexible Spot's position (`0xE079`; without a picture there's nothing to aim it by) and Auto Focus Hold
  (`0xD091`).
- Touch focus and scene files, as on the FX6.
- About 70 codes not yet named (`fixtures/fx5-dump-2026-11-14.txt`).

The camera won't allow it remotely:

- The project frame rate: it lists only the rate it's on and ignores a write of another (answers OK, stays on 23.98).
  Sony's Monitor & Control can't change it either, only S&Q. Set it on the body ([Project] → [Rec
  Format] → [Project Frame Rate], which may reboot it).
- Live view over Camera Remote (no Live View Status), as on the FX6. Tiles takes it from the camera's stream instead
  (below).
- Auto iris, display-only with this lens while S&Q is on (enabled with S&Q off).
- USB control while the network's Camera Remote Control is on, and the other way round: one remote at a time.

Built, never on a camera:

- Review's second Prev, for a camera that ignores the first just after a cut (seen once, before the fix).
- The Clips window: a take picked by its number, stepped to with Prev and Next as Review steps to the last.
- Live view through its own stream: an RTMP destination set to Tiles, started and stopped over the session
  (`fx5-controls.md`). Needs Network → Stream → Setting → On (not available in all shooting modes); off in the app
  (`SonyBackendConfig.streamLiveView`) until it's worked on a camera that can enable it.
- USB: after one session, every command failed with `0xe0004051`, through a replug and a power cycle.

## BURANO (`burano-controls.md`)

The camera offers it, Tiles doesn't:

- The assignable buttons.
- ECS.
- Stabiliser settings.
- Touch operation.
- Autofocus: AF / MF (`0xD007`) read MF and display-only with the lens it had, and it lists no push. Untried with an
  autofocus lens.
- FTP upload settings.

The camera won't allow it remotely:

- Its output display.
- Live view.
- Writing OSD Image Mode. Never do it: it kills the session until the camera is power-cycled.

Built, never on a camera:

- The battery in minutes when Battery Remain Display Unit `0xD037` is set to minutes (Battery Remaining in Minutes
  `0xD038`; a BURANO and an FX6 list it, an FX5 doesn't).
- Slow shutter (`0xD014` on/off and `0xD015` accumulated frames 2–64).

## FX3 (`fx3-controls.md`)

Nothing it allows remotely is missing. Zebra, peaking and frame markers are the camera's limit. Clean HDMI is the
HDMI Info tile.

Built, never on a camera:

- The AF Settings window: Face/Eye Priority AF on or off, seven focus areas, transition speed, shift
  sensitivity, AF Assist. Its codes were in the 10/09 capture all along.

The camera offers it, Tiles doesn't: **Grab Still.** The FX3 shoots stills, and the camera's remote control has the shutter
(S1/S2, `0xD2C1`/`0xD2C2`), but in movie mode it takes none; switching it to stills remotely isn't worked out.

## PYXIS and other Blackmagic cameras (`pyxis-controls.md`, `ursa-cine-controls.md`, `blackmagic-bluetooth.md`)

Nothing is missing on the PYXIS.

Built, needing a camera to prove:

- **The Clips window**: the playback list named from `/clips`, a pick seeking to the clip's start.
- **The iPhone on USB-C**, through Personal Hotspot.
- **An electronic lens's** iris and one-shot autofocus.
- **Grab Still**: `POST /transports/0/doStillCapture` (REST API 10.1), a still to the card, and what the camera
  answered on the tile. Offered on every Blackmagic camera until one answers 404; a PYXIS on 10.2 is reported to
  refuse it while its own still button works, in which case the tile says the camera's reason.
- **The URSA Cine** (12K LF, 17K 65, Immersive): built from Blackmagic's REST document, never on one.
- **Blackmagic over Bluetooth**: built from the published Camera Control protocol, never run against a camera.

## Across every camera

- **The camera's own warnings** (`CameraState.alerts`, red on the Label tile): a Sony PTP's overheating
  (`0xD251`) and cards in trouble; a VENICE's temperature (`Camcorder.Status.Temperture.Error`), battery/voltage
  (`Battery.Volume.Error`), AXS-R7 interface/firmware errors, mounted card trouble (`Storage.Media.File.Status` /
  `WriteProtected`), clip-name mismatch, and generic warning; a Blackmagic's battery `statusFlags` ("Battery Is
  Critically Low" → "Battery critical", "Battery Percentage Is Low" / "Battery Voltage Is Low" → "Low battery",
  suppressed while charging); and an ALEXA Mini's temperature, recording/media failure `MessageEvent…`, low battery
  (`Bat…State`), card trouble (`Card…Status` / EOL), and high fan noise warnings.
- **What powers the camera** (`CameraState.powerSource` on the Battery tile): a Sony PTP's USB, dummy battery, DC and PoE;
  a VENICE's DC (`System.Battery.Active.Type`, untried on a body without a battery); a Blackmagic's DC input, USB, PoE
  and fiber; an ALEXA's DC reads as its volts.
- **Media from both cards** (`CameraState.mediaSlots`, shown on `MediaTile`): Sony PTP (A/B via `0xD248`/`0xD24A` and
  `0xD256`/`0xD258`), VENICE 2 (AXS A/B & SxS via `Storage.Drive.Status`, `Storage.Media.AvailableTime`,
  `System.Storage`, `Storage.Media.Recording`), ALEXA (A/B + `CardBIsSelected`), and Blackmagic REST (`/media/workingset`
  with `activeDisk`). Active and recording slots are highlighted on the tile (Sony PTP does not report which of two
  inserted slots is active).

- **Autofocus** (push AF and switching autofocus on, on every camera that has autofocus). Push where
  the camera has one: a Blackmagic camera's one-shot (its REST API has no continuous autofocus, only `doAutoFocus`) and
  the FX5's Push AF. AF / MF where it reads: the FX3 (AF-C \| MF), and the FX5, FX6 and BURANO (Focus Mode Setting,
  display-only on the last two as found). The Autofocus tile has both where both exist, and the AF Settings window the
  rest of a Sony's autofocus menu; all of it checked on the FX5 (11/14). ALEXA and VENICE have none.

- **Finding cameras on the network** (one list across makers). Add Camera's On This Network lists the
  Sony cameras with Camera Remote Control on (SSDP, and each address asked for its description on 64321; checked on the
  FX5) and the Blackmagic cameras by their Bonjour adverts (never yet on a camera on Wi-Fi), on any network this device
  is on (`NetworkCameras`, `camctl find`). Cameras on a cable and over Bluetooth have their own lists, and on the HaLow
  mesh every device the nodes leased an address to. ARRI and VENICE cameras announce nothing to find (an ALEXA's
  `mini-<serial>.local` is a name, not an advert), so their addresses are typed.
- **White balance presets.** They're the same six everywhere (`WhiteBalancePresets`). Change the list
  there, and only there.
- **Timecode.** A tile that sets every camera to time of day at once (see ALEXA Mini).

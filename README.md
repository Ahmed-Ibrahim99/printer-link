# LaserLink

Print photos, PDFs and notes from an Android phone to a USB printer over a USB OTG
cable — no Wi‑Fi, no PC, no drivers. Scan with Canon PIXMA multifunction printers.
Light and dark mode.

Design: Figma file "LaserLink – USB Print for HP LaserJet P1102"
(https://www.figma.com/design/R8qCVcw4UfHsS2RLmXj0uo), including dark variants.

## Supported printers

The app reads the printer's IEEE‑1284 device id and USB interfaces and picks a driver
automatically (it can be changed in Settings › Printer language):

| Driver | Printers | Status |
|---|---|---|
| HP ZjStream (JBIG) | HP LaserJet Pro P1102 / P1102w / P1106 / P1108 / P1566 / P1606dn | Tested on a real P1102 |
| Canon PIXMA BJ raster | Canon PIXMA MP140 / MP150 / MP160 / MP180, iP1800 family (colour + black) | From Gutenprint's MP150-family protocol; to be verified on hardware |
| PCL 5 raster | HP LaserJets with PCL, Brother / Samsung / Kyocera / Ricoh / Lexmark lasers with PCL | Unit tested |
| PostScript | Any PostScript printer | Unit tested |
| Driverless IPP over USB (PWG raster / JPEG) | IPP Everywhere / Mopria / AirPrint printers (most models since ~2015) | Unit tested |

Host-based printers with other proprietary languages (e.g. Canon CAPT lasers, Brother
HBP, Samsung SPL/QPDL, Epson ESC/P‑R inkjets without IPP) are not supported.

## Scanning

Canon PIXMA generation‑2 scanners (MP140 and siblings) are driven directly over USB with
the PIXMA protocol (as documented by SANE's pixma backend): colour or grey, 150/300/600
dpi, A4 or Letter. Scans can be printed, saved to Downloads/LaserLink or shared.

## How it works

The P1102 is a *host-based* printer: it does not understand PDF or PCL. The computer (here:
the phone) must send a finished 600 dpi bitmap in HP's **ZjStream** language, compressed with
**JBIG** (ITU‑T T.82). LaserLink does this entirely on the phone:

```
PDF / photo / note ──► PageComposer (dart:ui, 300 dpi) ──► grey ──► halftone (600 dpi, 1 bit)
      ──► JBIG encoder ──► ZjStream writer (PJL + chunks) ──► Android USB host bulk transfer
```

| Layer | File |
|---|---|
| USB host (permission, IEEE‑1284 device id, bulk OUT, PJL status back channel, Smart Install eject) | `android/app/src/main/kotlin/.../UsbPrinterPlugin.kt` |
| Dart USB API (+ fake printer for emulators) | `lib/printer/usb_printer.dart`, `lib/printer/fake_usb_printer.dart` |
| Connection state machine | `lib/printer/printer_controller.dart` |
| JBIG1 encoder (port of JBIG‑KIT's encoder for the foo2zjs option set) | `lib/printer/jbig_encoder.dart` |
| ZjStream job writer (foo2zjs `-z2 -P` protocol for P1102/P1566/P1606dn) | `lib/printer/zjs_writer.dart` |
| Halftoning (text: ordered 2×2 cells; photo: Floyd–Steinberg) | `lib/printer/mono_bitmap.dart` |
| Page sources (images, PDF via Android PdfRenderer, text notes, test page) | `lib/print/print_source.dart` |
| Layout on paper, rotation, fit/fill | `lib/print/page_composer.dart` |
| Job runner (render next page while sending the current one, copies, cancel) | `lib/print/print_job.dart` |
| Screens (Home, Connect, Preview, Printing, Quick note, Printer, Help) | `lib/ui/` |

## Using it

1. Install `build/app/outputs/flutter-apk/app-release.apk` on the phone.
2. Turn the printer on, connect it with the printer USB cable + an OTG adapter.
3. Android asks to open LaserLink / allow USB access — tap OK.
4. Pick Photos, Documents (PDF), Quick note or Scan & print, check the preview, tap **Print**.

You can also *Share → LaserLink* from any app (PDFs and pictures).

If the phone sees a CD‑ROM instead of a printer (HP Smart Install), use **Switch to printer
mode** on the Connect screen, or disable Smart Install once from a Windows PC with HP's
SIUtility.

## Development

```powershell
flutter test                     # protocol, rendering, controller and widget tests
flutter build apk --release
flutter run --dart-define=LASERLINK_FAKE_PRINTER=true   # emulator, simulated P1102
dart run tool/zjs_to_png.dart job.zjs out/              # decode a job back to PNG pages
dart run tool/gen_samples.dart build/samples            # sample PBM + ZJS for comparison with foo2zjs
```

With the fake printer, every job is written to the app's documents folder
(`/data/data/com.laserlink.laserlink/app_flutter/fake_printer/job_N.zjs`).

Comparing with the reference Linux driver (on a Linux box with `printer-driver-foo2zjs`):

```sh
foo2zjs -r600x600 -P -z2 -L0 -p9 < build/samples/a4.pbm > ref.zjs
# identical except the 14-digit JOBATTR time stamp:
cmp <(sed 's/JobAttr4=[0-9]*/JobAttr4=X/' ref.zjs) <(sed 's/JobAttr4=[0-9]*/JobAttr4=X/' build/samples/a4.zjs)
```

## Protocol references

The ZjStream and JBIG details follow the open-source foo2zjs driver (`zjs.h`, `foo2zjs.c`
model 2) and JBIG‑KIT; LaserLink contains an independent Dart implementation.

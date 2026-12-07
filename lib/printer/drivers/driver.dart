import 'dart:typed_data';

import '../device_id.dart';
import '../mono_bitmap.dart';
import '../zjs_writer.dart';
import 'canon_bj_driver.dart';
import 'pcl_driver.dart';
import 'ps_driver.dart';
import 'pwg_driver.dart';
import 'raster_util.dart';
import 'zjs_driver.dart';

/// How job bytes reach the printer.
enum PrintTransport {
  /// Raw bytes on the USB printer-class bulk OUT endpoint.
  raw,

  /// IPP requests over HTTP on an IPP-over-USB interface (driverless).
  ipp,
}

/// Everything a driver needs to know about the job. Plain data so it can be
/// handed to a background isolate.
class JobConfig {
  const JobConfig({
    required this.paper,
    this.color = false,
    this.tonerSave = false,
    this.density = 3,
    this.halftone = HalftoneMode.document,
    this.darkness = 0,
    this.autoLevels = false,
    this.jobName = 'PrintLink',
    this.timestamp,
    this.pjl = true,
    this.ippFormat = 'image/pwg-raster',
    this.ippDpi = 300,
    this.duplex = false,
  });

  final PaperSize paper;

  /// Print in colour (only honoured by colour-capable drivers).
  final bool color;
  final bool tonerSave;

  /// 1 (light) .. 5 (dark), printer-side density where supported.
  final int density;
  final HalftoneMode halftone;

  /// Software darkening in -1..1.
  final double darkness;
  final bool autoLevels;
  final String jobName;
  final DateTime? timestamp;

  /// Wrap the job in PJL (UEL / ENTER LANGUAGE) for printers that speak it.
  final bool pjl;

  /// Document format used with the IPP transport.
  final String ippFormat;

  /// Raster resolution for the IPP transport (PWG / Apple raster / JPEG).
  final int ippDpi;

  /// Print on both sides (IPP printers that support it).
  final bool duplex;
}

/// A printer language. Implementations must be stateless: [encodePage] runs
/// on a background isolate and is called once per printed sheet.
abstract class PrinterDriver {
  const PrinterDriver();

  String get id;
  String get name;

  /// One line shown in settings ("HP host-based lasers: P1102, P1566…").
  String get description;
  bool get supportsColor;
  PrintTransport get transport => PrintTransport.raw;

  /// Resolution the page is rendered at before [encodePage] (≤ 300 keeps
  /// memory low; drivers resample to their own device resolution).
  double renderDpi(JobConfig c) => 300;

  Uint8List beginJob(JobConfig c);
  Uint8List encodePage(PageRaster page, JobConfig c, int pageIndex);
  Uint8List endJob(JobConfig c, int pageCount);
}

/// All drivers, in the order shown to the user.
const List<PrinterDriver> allDrivers = [
  ZjsDriver(),
  CanonBjDriver(),
  PclDriver(),
  PostScriptDriver(),
  PwgIppDriver(),
];

PrinterDriver driverById(String? id) =>
    allDrivers.firstWhere((d) => d.id == id, orElse: () => const PclDriver());

/// Facts about the attached device used to pick a driver.
class DeviceFacts {
  const DeviceFacts({required this.deviceId, required this.vendorId, this.hasIppUsb = false});
  final DeviceId deviceId;
  final int vendorId;
  final bool hasIppUsb;
}

/// Picks the best driver for a device, or returns null when the language is
/// unknown (the UI then asks the user and falls back to PCL).
String? detectDriver(DeviceFacts f) {
  final id = f.deviceId;
  final cmd = id.commandSets.map((c) => c.toUpperCase()).toList();
  bool has(bool Function(String c) test) => cmd.any(test);
  final mfg = (id.manufacturer ?? '').toLowerCase();
  final model = '${id.model ?? ''} ${id.description ?? ''}';

  // Device-specific languages first: they are what the printer needs.
  if (id.support == PrinterSupport.supported || has((c) => c == 'ZJS' || c.startsWith('ZJS'))) return 'zjs';
  if ((mfg.contains('canon') || f.vendorId == 0x04a9) &&
      (has((c) => c.startsWith('BJ')) || RegExp(r'\b(MP|iP|MG|MX|TS|E)\s?\d', caseSensitive: false).hasMatch(model))) {
    return 'canon_bj';
  }
  // Driverless IPP over USB works for most printers made since ~2015.
  if (f.hasIppUsb) return 'ipp';
  if (has((c) => c == 'PCL' || c.startsWith('PCL5') || c == 'PCL6' || c == 'PCLXL' || c.startsWith('PCL 5'))) {
    return 'pcl';
  }
  if (has((c) => c.contains('POSTSCRIPT') || c == 'PS' || c.contains('BR-SCRIPT') || c.startsWith('PS3'))) {
    return 'ps';
  }
  if (f.vendorId == 0x03f0 && has((c) => c.contains('PCL'))) return 'pcl';
  return null;
}

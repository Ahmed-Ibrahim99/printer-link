import 'package:flutter/widgets.dart';

import 'data/app_store.dart';
import 'printer/printer_controller.dart';

/// Makes the printer controller and the store available to every screen.
class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.printer, required this.store, required super.child});

  final PrinterController printer;
  final AppStore store;

  static AppScope of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(s != null, 'AppScope missing');
    return s!;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => printer != oldWidget.printer || store != oldWidget.store;
}

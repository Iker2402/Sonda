import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'settings_service.dart';

/// Android: if Sonda closed by itself last time (an error, Android's «no
/// responde», or killed for memory while playing), says so once at start,
/// with a button that copies the report to send it. See CrashReport.kt.
class CrashReport {
  static Future<void> tellIfClosed(
    SettingsService settings,
    GlobalKey<ScaffoldMessengerState> messenger,
  ) async {
    if (!Platform.isAndroid) return;
    Map<Object?, Object?>? last;
    try {
      last = await const MethodChannel('sonda/device')
          .invokeMapMethod<Object?, Object?>('lastClose');
    } catch (_) {
      return;
    }
    final when = (last?['when'] as num?)?.toInt() ?? 0;
    if (last == null || when <= settings.lastCloseSeen) return;
    final first = settings.lastCloseSeen == 0;
    settings.lastCloseSeen = when;
    // The very first time, only closes from the last two days count (the
    // history Android keeps can be old).
    final age = DateTime.now().difference(
      DateTime.fromMillisecondsSinceEpoch(when),
    );
    if (first && age > const Duration(days: 2)) return;
    final reason = last['reason'] as String? ?? 'un fallo';
    final text = last['text'] as String? ?? '';
    messenger.currentState?.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 30),
        showCloseIcon: true,
        content: Text(
          'La última vez Sonda se cerró sola por $reason. '
          'Copia el informe y pásaselo a Claude para arreglarlo.',
        ),
        action: SnackBarAction(
          label: 'Copiar informe',
          onPressed: () => Clipboard.setData(ClipboardData(text: text)),
        ),
      ),
    );
  }
}

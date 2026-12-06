import 'package:flutter/material.dart';

const Duration kAppSnackBarDuration = Duration(seconds: 3);
const Duration kAppSnackBarLongDuration = Duration(seconds: 4);

SnackBar appSnackBar({
  required Widget content,
  SnackBarAction? action,
  Duration? duration,
}) {
  return SnackBar(
    content: content,
    action: action,
    duration: duration ?? kAppSnackBarDuration,
    persist: false,
  );
}

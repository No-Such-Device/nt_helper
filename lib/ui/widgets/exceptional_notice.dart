import 'package:material_ui/material_ui.dart';

enum ExceptionalNoticeKind { error, exceptionalWarning, invalidAction }

final class ExceptionalNotice {
  const ExceptionalNotice.error(this.message)
    : kind = ExceptionalNoticeKind.error;
  const ExceptionalNotice.warning(this.message)
    : kind = ExceptionalNoticeKind.exceptionalWarning;
  const ExceptionalNotice.invalidAction(this.message)
    : kind = ExceptionalNoticeKind.invalidAction;

  final ExceptionalNoticeKind kind;
  final String message;
}

void showExceptionalNotice(
  ScaffoldMessengerState messenger,
  ExceptionalNotice notice, {
  Color? backgroundColor,
  Duration duration = const Duration(seconds: 4),
}) {
  messenger.showSnackBar(
    SnackBar(
      content: Semantics(liveRegion: true, child: Text(notice.message)),
      backgroundColor: backgroundColor,
      duration: duration,
    ),
  );
}

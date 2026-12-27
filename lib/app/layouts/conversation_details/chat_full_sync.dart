import 'package:bluebubbles/app/layouts/conversation_details/dialogs/chat_sync_dialog.dart';
import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter/material.dart';

/// Brings all of [chat] onto this device: its whole message history, then every photo, video and file in it. Other
/// chats aren't touched. Files already here are skipped, so running it again picks up where a cancelled run stopped.
Future<void> syncEntireChat(BuildContext context, Chat chat) async {
  final synced = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ChatSyncDialog(
      chat: chat,
      initialMessage: "Syncing messages...",
      start: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      end: DateTime.now().toUtc(),
    ),
  );
  if (!context.mounted) return;
  if (synced != true) {
    showSnackbar("Error", "The chat's full history didn't sync", type: SnackbarType.error);
    return;
  }

  final missing = <Attachment>[];
  for (final attachment in await chat.getAttachmentsAsync()) {
    if (attachment.guid != null && !await attachment.existsOnDiskAsync) missing.add(attachment);
  }
  if (!context.mounted) return;
  if (missing.isEmpty) {
    showSnackbar("Synced", "Every message and file in this chat is on this device");
    return;
  }

  final navigator = Navigator.of(context, rootNavigator: true);
  final size = missing.fold<double>(0, (total, a) => total + (a.totalBytes ?? 0)).getFriendlySize();
  final download = await showBBDialog<bool>(
    context: context,
    title: "Download ${missing.length} files?",
    body: "All messages are synced. The photos, videos and files that aren't on this device yet take about $size.",
    actions: [
      BBDialogAction(text: "Not Now", onPressed: () => navigator.pop(false)),
      BBDialogAction(text: "Download", isDefault: true, onPressed: () => navigator.pop(true)),
    ],
  );
  if (download != true || !context.mounted) return;

  final done = ValueNotifier<int>(0);
  bool dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ValueListenableBuilder<int>(
      valueListenable: done,
      builder: (_, count, _) => BBProgressDialog(
        title: "Downloaded $count of ${missing.length} files...",
        progress: count / missing.length,
        actions: [BBDialogAction(text: "Stop", onPressed: () => navigator.pop())],
      ),
    ),
  ).whenComplete(() => dialogOpen = false);

  int next = 0;
  int failed = 0;
  // As many at a time as the download queue runs, so stopping doesn't leave the rest of the chat queued
  Future<void> worker() async {
    while (dialogOpen && next < missing.length) {
      final attachment = missing[next++];
      try {
        if (await AttachmentsSvc.resolveFile(attachment) == null) failed++;
      } catch (e, s) {
        failed++;
        Logger.warn("Failed to download ${attachment.guid}", error: e, trace: s, tag: "ChatFullSync");
      }
      done.value++;
    }
  }

  final workers = SettingsSvc.settings.maxConcurrentDownloads.value.clamp(1, 10).toInt();
  await Future.wait([for (int i = 0; i < workers; i++) worker()]);

  final stopped = !dialogOpen;
  if (dialogOpen) navigator.pop();
  final saved = done.value - failed;
  if (stopped) {
    showSnackbar("Stopped", "Downloaded $saved of ${missing.length} files. Sync again to get the rest.");
  } else if (failed > 0) {
    showSnackbar("Finished", "Downloaded $saved files. $failed couldn't be downloaded; they may not be on the Mac.",
        type: SnackbarType.info, durationMs: 6000);
  } else {
    showSnackbar("Synced", "Every message and file in this chat is on this device");
  }
}

import 'dart:convert';

import 'package:bluebubbles/app/layouts/conversation_details/dialogs/chat_sync_dialog.dart';
import 'package:bluebubbles/database/models.dart';
import 'package:bluebubbles/helpers/helpers.dart';
import 'package:bluebubbles/services/services.dart';
import 'package:bluebubbles/utils/logger/logger.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:path/path.dart' as p;
import 'package:universal_io/io.dart';

const _style = '''
body{font:15px/1.4 "Segoe UI",system-ui,sans-serif;max-width:760px;margin:0 auto;padding:24px;background:#fff;color:#111}
h2{font-size:13px;color:#666;text-align:center;margin:28px 0 12px}
.m{max-width:75%;margin:8px 0}.me{margin-left:auto;text-align:right}
.b{display:inline-block;text-align:left;padding:8px 12px;border-radius:16px;background:#e9e9eb;white-space:pre-wrap;overflow-wrap:anywhere}
.me .b{background:#0b67d0;color:#fff}.s{font-size:12px;color:#666}
.n{text-align:center;font-size:12px;color:#666;margin:8px 0}
img,video{display:block;max-width:100%;max-height:480px;border-radius:12px;margin:4px 0}
.me img,.me video{margin-left:auto}
''';

/// Asks whether a transcript should come with its photos and videos. Null when dismissed.
Future<bool?> askIncludeMedia(BuildContext context) => showBBListSelector<bool>(
      context: context,
      title: "What to save",
      options: const [
        BBListSelectorOption(label: "Text only", value: false),
        BBListSelectorOption(label: "Text with photos and videos", value: true),
      ],
    );

/// Syncs [chat]'s history from the server, all of it or back to [since], then writes it to the save folder as a web page
/// and a text file with its media beside them. Nothing is written when the sync fails, so an archive is never silently
/// cut short.
Future<void> exportChatArchive(BuildContext context, Chat chat, {DateTime? since}) async {
  final downloadMissing = await showBBListSelector<bool>(
    context: context,
    title: "Photos and videos to include",
    options: const [
      BBListSelectorOption(label: "Everything (download what's missing)", value: true),
      BBListSelectorOption(label: "Only what's on this device", value: false),
    ],
  );
  if (downloadMissing == null || !context.mounted) return;

  final synced = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ChatSyncDialog(
      chat: chat,
      initialMessage: "Syncing messages...",
      start: (since ?? DateTime.fromMillisecondsSinceEpoch(0)).toUtc(),
      end: DateTime.now().toUtc(),
    ),
  );
  if (!context.mounted) return;
  if (synced != true) {
    showSnackbar("Error", "The messages didn't all sync, so nothing was saved", type: SnackbarType.error);
    return;
  }

  final navigator = Navigator.of(context, rootNavigator: true);
  final status = ValueNotifier<String>("Creating archive...");
  bool cancelled = false;
  bool dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ValueListenableBuilder<String>(
      valueListenable: status,
      builder: (_, title, _) => BBProgressDialog(
        title: title,
        actions: [BBDialogAction(text: "Cancel", onPressed: () => navigator.pop())],
      ),
    ),
  ).whenComplete(() {
    dialogOpen = false;
    cancelled = true;
  });

  try {
    final result = await _writeArchive(
      chat,
      since: since,
      downloadMissing: downloadMissing,
      onProgress: (text) {
        if (dialogOpen) status.value = text;
      },
      isCancelled: () => cancelled,
    );
    if (dialogOpen) navigator.pop();
    if (result == null) {
      showSnackbar("Cancelled", "The archive wasn't finished");
    } else {
      final missing = result.missing == 0 ? "" : " ${result.missing} attachment(s) couldn't be included.";
      showSnackbar("Success", "Saved ${result.messages} messages to ${result.directory}.$missing",
          type: SnackbarType.success);
    }
  } catch (e, s) {
    Logger.error("Failed to export chat archive", error: e, trace: s);
    if (dialogOpen) navigator.pop();
    showSnackbar("Error", "Failed to create the archive: $e", type: SnackbarType.error);
  }
}

/// Null when cancelled, in which case the partial folder is removed.
Future<({int messages, int missing, String directory})?> _writeArchive(
  Chat chat, {
  DateTime? since,
  required bool downloadMissing,
  required void Function(String) onProgress,
  required bool Function() isCancelled,
}) async {
  final messages = (await Chat.getMessagesAsync(chat, limit: 0, includeDeleted: true))
      .where((m) => m.dateCreated != null && (since == null || m.dateCreated!.isAfter(since)))
      .toList()
    ..sort((a, b) => a.dateCreated!.compareTo(b.dateCreated!));

  final title = chat.getTitle();
  final stamp = DateFormat("yyyyMMdd-HHmmss").format(DateTime.now());
  final directory = Directory(p.join(await FilesystemSvc.downloadsDirectory, "${_safeName(title)}-archive-$stamp"));
  final media = Directory(p.join(directory.path, "media"));
  await media.create(recursive: true);

  final sink = File(p.join(directory.path, "index.html")).openWrite();
  final text = File(p.join(directory.path, "transcript.txt")).openWrite();
  int missing = 0;
  int mediaIndex = 0;
  bool finished = false;
  try {
    sink.write('<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">'
        '<meta name="viewport" content="width=device-width"><title>${_escape(title)}</title>'
        '<style>$_style</style></head><body><h1>${_escape(title)}</h1><p class="s">${messages.length} messages</p>\n');

    String? day;
    for (int i = 0; i < messages.length; i++) {
      if (isCancelled()) return null;
      if (i % 100 == 0) {
        onProgress("Writing message ${i + 1} of ${messages.length}...");
        await sink.flush();
        await text.flush();
        await Future<void>.delayed(Duration.zero);
      }

      final m = messages[i];
      final date = m.dateCreated!.toLocal();
      final messageDay = DateFormat("EEEE, MMMM d, y").format(date);
      if (messageDay != day) {
        day = messageDay;
        sink.write("<h2>$day</h2>\n");
      }

      final time = DateFormat.jm().format(date);
      final stampText = DateFormat("yyyy-MM-dd h:mm a").format(date);
      if (m.isGroupEvent || m.isReaction) {
        sink.write('<div class="n">${_escape(m.getNotificationText(withSender: true))} · $time</div>\n');
        text.writeln("[$stampText] ${m.getNotificationText(withSender: true)}");
        continue;
      }

      final fromMe = m.isFromMe ?? false;
      final sender = fromMe ? "You" : (m.getHandle()?.displayName ?? "Unknown sender");
      sink.write('<div class="m${fromMe ? " me" : ""}"><div class="s">${_escape(sender)} · $time</div>');

      for (final attachment in m.dbAttachments) {
        final local = AttachmentsSvc.getContent(attachment, autoDownload: false);
        final file = local is PlatformFile
            ? local
            : downloadMissing
                ? await AttachmentsSvc.resolveFile(attachment)
                : null;
        final name = attachment.transferName ?? "attachment";
        if (file?.path == null || !await File(file!.path!).exists()) {
          missing++;
          sink.write('<div class="s">[Not included: ${_escape(name)}]</div>');
          text.writeln("[$stampText] $sender: [not included: $name]");
          continue;
        }
        final fileName = "${(++mediaIndex).toString().padLeft(6, "0")}_${_safeName(name)}";
        await File(file.path!).copy(p.join(media.path, fileName));
        text.writeln("[$stampText] $sender: [media/$fileName]");

        // Browsers can't show HEIC or TIFF, so when the app has a converted copy the page shows that one instead
        String shown = fileName;
        final converted = File(attachment.convertedPath);
        if (attachment.mimeStart == "image" && await converted.exists()) {
          shown = "$fileName.${attachment.convertedExtension}";
          await converted.copy(p.join(media.path, shown));
        }
        sink.write(_mediaTag(attachment.mimeStart, "media/${Uri.encodeComponent(shown)}",
            "media/${Uri.encodeComponent(fileName)}", name));
      }

      String body = m.fullText.replaceAll("\uFFFC", "").trim();
      if (body.isEmpty && m.dbAttachments.isEmpty) body = m.getNotificationText();
      if (body.isNotEmpty) {
        sink.write('<div class="b">${_escape(body)}</div>');
        text.writeln("[$stampText] $sender: $body");
      }
      sink.write("</div>\n");
    }
    sink.write("</body></html>");
    finished = true;
  } finally {
    await sink.close();
    await text.close();
    if (!finished) await directory.delete(recursive: true);
  }
  return (messages: messages.length, missing: missing, directory: directory.path);
}

String _mediaTag(String? type, String source, String original, String name) => switch (type) {
      "image" => '<a href="$original"><img loading="lazy" src="$source" alt="${_escape(name)}"></a>',
      "video" => '<video controls preload="none" src="$source"></video>'
          '<a class="s" href="$original">${_escape(name)}</a>',
      "audio" => '<audio controls preload="none" src="$source"></audio>',
      _ => '<div><a href="$original">${_escape(name)}</a></div>',
    };

String _escape(String text) => const HtmlEscape().convert(text);

/// A name Windows accepts: no reserved characters, no trailing dot or space, and short enough to leave room for the
/// rest of the path. Keeps the extension.
String _safeName(String name) {
  final clean = name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), "_");
  final extension = p.extension(clean);
  final keep = extension.length > 10 ? "" : extension;
  final stem = clean.substring(0, clean.length - keep.length).characters.take(60).toString();
  final result = "$stem$keep".replaceAll(RegExp(r"[. ]+$"), "").trim();
  return result.isEmpty ? "chat" : result;
}

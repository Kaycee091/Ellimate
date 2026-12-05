import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/errors/app_exception.dart';
import '../../../shared/models/chat_message.dart';
import '../data/chat_repository.dart';
import '../../../core/security/app_lock_controller.dart';

/// Opens chat attachments with the apps installed on the device (PDF
/// readers, Office apps, video and music players, …). Files are fetched
/// with the user's own session and kept in the app's private cache only.
class AttachmentOpener {
  AttachmentOpener(this._repo);

  final ChatRepository _repo;

  static String _safeName(String name) =>
      name.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_');

  bool _isLegacy(ChatMessage m) =>
      (m.attachmentPath == null || m.attachmentPath!.isEmpty) &&
      m.imagePath != null;

  /// Downloads the file into the private cache (re-used on later opens).
  Future<File> _cachedFile(ChatMessage m) async {
    final dir = Directory(
        '${(await getTemporaryDirectory()).path}/chat_attachments/${m.id}');
    final name = _safeName(
        m.attachmentName ?? m.effectiveAttachmentPath!.split('/').last);
    final file = File('${dir.path}/$name');
    if (await file.exists() && await file.length() > 0) return file;
    await dir.create(recursive: true);
    final bytes = await _repo.downloadAttachment(
      m.effectiveAttachmentPath!,
      isLegacyImageBucket: _isLegacy(m),
    );
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// Asks before opening programs and scripts.
  static Future<bool> confirmRisky(BuildContext context, ChatMessage m) async {
    if (!ChatRepository.isRiskyFile(m.attachmentName)) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Open this file?'),
        content: Text(
          '"${m.attachmentName}" is a program or script. Only open it '
          'if you trust ${m.senderName ?? 'the sender'} and expected it.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Open anyway'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  void _snack(BuildContext context, String text) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  /// Opens the file in a suitable app (the system lets the user choose
  /// when several can open it).
  Future<void> open(
    BuildContext context,
    ChatMessage m, {
    Future<String>? signedUrl,
  }) async {
    if (!await confirmRisky(context, m)) return;
    if (!context.mounted) return;

    if (kIsWeb) {
      final url = signedUrl == null ? null : await signedUrl;
      final uri = url == null ? null : Uri.tryParse(url);
      final ok = uri != null &&
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!ok && context.mounted) _snack(context, 'Unable to open attachment.');
      return;
    }

    _snack(context, 'Opening ${m.attachmentName ?? 'attachment'}…');
    try {
      final file = await _cachedFile(m);
      final result =
          await AppLockController.whileSuspended(() => OpenFilex.open(
                file.path,
                type: m.attachmentMime,
              ));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      switch (result.type) {
        case ResultType.done:
          break;
        case ResultType.noAppToOpen:
          _snack(
            context,
            'No app on this device can open this type of file. '
            'Use "Share or save" to send it to another app.',
          );
        case ResultType.permissionDenied:
          _snack(context, 'Permission denied while opening the file.');
        case ResultType.fileNotFound:
        case ResultType.error:
          _snack(context, 'Unable to open the file: ${result.message}');
      }
    } on AppException catch (e) {
      _snack(context, e.message);
    } catch (_) {
      _snack(context, 'Unable to open the attachment. Please try again.');
    }
  }

  /// Share sheet: save to Files / Downloads or send to another app.
  Future<void> share(BuildContext context, ChatMessage m,
      {Future<String>? signedUrl}) async {
    if (kIsWeb) {
      await open(context, m, signedUrl: signedUrl);
      return;
    }
    try {
      final file = await _cachedFile(m);
      final box = context.mounted ? context.findRenderObject() : null;
      await AppLockController.whileSuspended(
          () => SharePlus.instance.share(ShareParams(
                files: [XFile(file.path, mimeType: m.attachmentMime)],
                sharePositionOrigin: box is RenderBox
                    ? box.localToGlobal(Offset.zero) & box.size
                    : null,
              )));
    } on AppException catch (e) {
      if (context.mounted) _snack(context, e.message);
    } catch (_) {
      if (context.mounted) {
        _snack(context, 'Unable to share the attachment.');
      }
    }
  }
}

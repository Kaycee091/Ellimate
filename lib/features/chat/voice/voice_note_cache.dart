import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Voice notes kept on the phone after the first play (and the sender's own
/// recordings), so replaying never downloads the file again.
///
/// Files live in the app's private cache folder (other apps cannot read it;
/// the OS may clear it when space runs low). Names are a hash of the
/// storage path, so they reveal nothing about the apartment or the sender.
/// Old files are pruned: older than [maxAge], or beyond [maxBytes] in total.
final voiceNoteCacheProvider =
    Provider<VoiceNoteCache>((ref) => VoiceNoteCache());

class VoiceNoteCache {
  VoiceNoteCache({
    Future<Directory> Function()? baseDirectory,
    this.maxAge = const Duration(days: 30),
    this.maxBytes = 100 * 1024 * 1024,
  }) : _baseDirectory = baseDirectory ?? getApplicationCacheDirectory;

  final Future<Directory> Function() _baseDirectory;
  final Duration maxAge;
  final int maxBytes;
  Future<Directory?>? _dir;

  bool get _supported => !kIsWeb;

  Future<Directory?> get _directory => _dir ??= _open();

  Future<Directory?> _open() async {
    if (!_supported) return null;
    try {
      final base = await _baseDirectory();
      final dir = Directory('${base.path}/voice_notes');
      await dir.create(recursive: true);
      unawaited(prune(dir));
      return dir;
    } catch (_) {
      return null;
    }
  }

  /// The cache file name for a storage path.
  static String keyFor(String storagePath) {
    final dot = storagePath.lastIndexOf('.');
    final ext = dot > storagePath.lastIndexOf('/') && dot >= 0
        ? storagePath.substring(dot).toLowerCase()
        : '';
    final safeExt = RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext) ? ext : '';
    return sha256.convert(utf8.encode(storagePath)).toString() + safeExt;
  }

  Future<File?> _fileFor(String storagePath) async {
    final dir = await _directory;
    return dir == null ? null : File('${dir.path}/${keyFor(storagePath)}');
  }

  /// The cached file for [storagePath], if it is complete on the phone.
  Future<File?> get(String storagePath) async {
    final f = await _fileFor(storagePath);
    if (f == null) return null;
    try {
      if (await f.exists() && await f.length() > 0) return f;
    } catch (_) {}
    return null;
  }

  /// Where [storagePath] should be cached while it streams for the first
  /// time (null when caching is not available).
  Future<File?> target(String storagePath) => _fileFor(storagePath);

  /// Stores [bytes] (the sender's own recording). Written to a temporary
  /// name first, so a half-written file is never played.
  Future<void> put(String storagePath, Uint8List bytes) async {
    final f = await _fileFor(storagePath);
    if (f == null || bytes.isEmpty) return;
    try {
      final tmp = File('${f.path}.part');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  /// Forgets a voice note (removed for everyone or for me).
  Future<void> remove(String storagePath) async {
    final f = await _fileFor(storagePath);
    if (f == null) return;
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// Deletes files older than [maxAge], then the oldest ones until the
  /// folder is under [maxBytes].
  @visibleForTesting
  Future<void> prune(Directory dir, {DateTime? now}) async {
    try {
      final clock = now ?? DateTime.now();
      final files = <(File, FileStat)>[];
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final stat = await e.stat();
        if (clock.difference(stat.modified) > maxAge) {
          await e.delete();
        } else {
          files.add((e, stat));
        }
      }
      var total = files.fold<int>(0, (s, f) => s + f.$2.size);
      if (total <= maxBytes) return;
      files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (file, stat) in files) {
        if (total <= maxBytes) break;
        await file.delete();
        total -= stat.size;
      }
    } catch (_) {}
  }
}

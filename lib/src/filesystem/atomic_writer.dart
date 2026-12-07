import 'dart:convert';
import 'dart:io';

import '../exceptions/dyuti_db_exception.dart';
import '../utils/id_generator.dart';

/// Performs crash-safe atomic file replacements via write-flush-rename.
///
/// The destination file is never modified in place; if a crash happens at any
/// point before `rename`, the previous intact file remains untouched and the
/// leftover `.tmp.*` file is cleaned up on the next recovery pass.
class AtomicWriter {
  AtomicWriter._();

  /// Atomically writes UTF-8 [content] to [targetPath].
  static Future<void> writeStringAtomic(
    String targetPath,
    String content,
  ) async {
    await writeBytesAtomic(targetPath, utf8.encode(content));
  }

  /// Atomically writes raw [bytes] to [targetPath].
  static Future<void> writeBytesAtomic(
    String targetPath,
    List<int> bytes,
  ) async {
    final targetFile = File(targetPath);
    final parent = targetFile.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }

    final tempPath = '$targetPath.tmp.$pid.${IdGenerator.randomHex(6)}';
    final tempFile = File(tempPath);
    RandomAccessFile? raf;

    try {
      raf = await tempFile.open(mode: FileMode.writeOnly);
      await raf.writeFrom(bytes);
      await raf.flush();
      await raf.close();
      raf = null;

      await tempFile.rename(targetPath);
    } on FileSystemException catch (e) {
      throw StorageException(
        'Atomic write failed for "$targetPath".',
        cause: e,
      );
    } finally {
      if (raf != null) {
        try {
          await raf.close();
        } catch (_) {}
      }
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
    }
  }
}

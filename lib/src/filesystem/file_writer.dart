import 'dart:convert';
import 'dart:io';

import '../exceptions/dyuti_db_exception.dart';

/// Asynchronous file writing and append-flush operations for WAL persistence.
class FileWriter {
  FileWriter._();

  /// Appends [lines] (each terminated with `\n`) to [path] and flushes to storage.
  static Future<void> appendLinesAndFlush(
    String path,
    List<String> lines,
  ) async {
    if (lines.isEmpty) return;
    RandomAccessFile? raf;
    try {
      final file = File(path);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      raf = await file.open(mode: FileMode.append);
      final buffer = StringBuffer();
      for (final line in lines) {
        buffer.write(line);
        if (!line.endsWith('\n')) {
          buffer.write('\n');
        }
      }
      await raf.writeString(buffer.toString(), encoding: utf8);
      await raf.flush();
    } on FileSystemException catch (e) {
      throw StorageException(
        'Failed to append WAL entries to "$path".',
        cause: e,
      );
    } finally {
      await raf?.close();
    }
  }

  /// Truncates [path] to [length] bytes and flushes, used by crash recovery
  /// to trim incomplete tail frames.
  static Future<void> truncateAndFlush(String path, int length) async {
    RandomAccessFile? raf;
    try {
      final file = File(path);
      if (!await file.exists()) return;
      raf = await file.open(mode: FileMode.writeOnlyAppend);
      await raf.truncate(length);
      await raf.flush();
    } on FileSystemException catch (e) {
      throw StorageException('Failed to truncate file at "$path".', cause: e);
    } finally {
      await raf?.close();
    }
  }
}

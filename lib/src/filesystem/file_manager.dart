import 'dart:io';

import '../exceptions/dyuti_db_exception.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import 'atomic_writer.dart';
import 'database_files.dart';
import 'file_reader.dart';

/// Manages database directory creation, advisory locking, and stale temp cleanup.
class FileManager {
  FileManager._();

  /// Ensures all structural directories of a database exist.
  static Future<void> ensureDatabaseDirectories(DatabaseFiles files) async {
    try {
      await Directory(files.databaseDir).create(recursive: true);
      await Directory(files.collectionsDir).create(recursive: true);
      await Directory(files.indexesDir).create(recursive: true);
      await Directory(files.journalDir).create(recursive: true);
      await Directory(files.backupsDir).create(recursive: true);
    } on FileSystemException catch (e) {
      throw StorageException(
        'Failed to create database directories for "${files.databaseName}".',
        cause: e,
      );
    }
  }

  /// Removes stale `*.tmp.*` files left behind by interrupted atomic writes.
  static Future<int> cleanStaleTempFiles(String directoryPath) async {
    final dir = Directory(directoryPath);
    if (!await dir.exists()) return 0;

    var cleaned = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File && entity.path.contains('.tmp.')) {
          await entity.delete();
          cleaned++;
        }
      }
    } on FileSystemException catch (e) {
      throw StorageException(
        'Failed while cleaning temporary files in "$directoryPath".',
        cause: e,
      );
    }
    return cleaned;
  }

  /// Writes an advisory lock file containing process & timestamp metadata.
  static Future<void> writeLockFile(DatabaseFiles files) async {
    final payload = DyutiJsonEncoder.encodePretty({
      'pid': pid,
      'databaseName': files.databaseName,
      'lockedAt': DateTime.now().toUtc().toIso8601String(),
    });
    await AtomicWriter.writeStringAtomic(files.lockFile, payload);
  }

  /// Removes the advisory lock file if present.
  static Future<void> releaseLockFile(DatabaseFiles files) async {
    final file = File(files.lockFile);
    if (await file.exists()) {
      try {
        await file.delete();
      } on FileSystemException catch (e) {
        throw StorageException(
          'Failed to remove advisory lock file.',
          cause: e,
        );
      }
    }
  }

  /// Reads the advisory lock file if present (for diagnostics).
  static Future<Map<String, dynamic>?> readLockInfo(DatabaseFiles files) async {
    if (!await FileReader.exists(files.lockFile)) return null;
    try {
      final content = await FileReader.readString(files.lockFile);
      return DyutiJsonDecoder.decodeMap(content, context: 'db.lock');
    } catch (_) {
      return null;
    }
  }

  /// Recursively copies a directory using atomic file writes at destination.
  static Future<void> copyDirectoryAtomic(
    String sourceDirPath,
    String destinationDirPath,
  ) async {
    final sourceDir = Directory(sourceDirPath);
    if (!await sourceDir.exists()) {
      throw StorageException(
        'Source directory "$sourceDirPath" does not exist.',
      );
    }
    final destDir = Directory(destinationDirPath);
    await destDir.create(recursive: true);

    await for (final entity in sourceDir.list(
      recursive: false,
      followLinks: false,
    )) {
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (name.contains('.tmp.') || name == 'db.lock') continue;
      final destPath = '$destinationDirPath${Platform.pathSeparator}$name';
      if (entity is Directory) {
        await copyDirectoryAtomic(entity.path, destPath);
      } else if (entity is File) {
        final bytes = await entity.readAsBytes();
        await AtomicWriter.writeBytesAtomic(destPath, bytes);
      }
    }
  }
}

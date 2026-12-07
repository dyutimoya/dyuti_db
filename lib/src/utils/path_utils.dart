import 'dart:io';

import '../exceptions/dyuti_db_exception.dart';

/// Utilities for safe filesystem path construction and containment checks.
class PathUtils {
  PathUtils._();

  /// Joins path segments using the host platform separator and normalizes away
  /// redundant separators.
  static String join(String base, [String? p1, String? p2, String? p3]) {
    final parts = <String>[base];
    if (p1 != null) parts.add(p1);
    if (p2 != null) parts.add(p2);
    if (p3 != null) parts.add(p3);

    final sep = Platform.pathSeparator;
    final buffer = StringBuffer();
    for (var i = 0; i < parts.length; i++) {
      var seg = parts[i];
      if (seg.isEmpty) continue;
      if (i == 0) {
        while (seg.length > 1 && (seg.endsWith('/') || seg.endsWith('\\'))) {
          seg = seg.substring(0, seg.length - 1);
        }
        buffer.write(seg);
      } else {
        while (seg.startsWith('/') || seg.startsWith('\\')) {
          seg = seg.substring(1);
        }
        while (seg.endsWith('/') || seg.endsWith('\\')) {
          seg = seg.substring(0, seg.length - 1);
        }
        if (seg.isEmpty) continue;
        if (buffer.isNotEmpty && !buffer.toString().endsWith(sep)) {
          buffer.write(sep);
        }
        buffer.write(seg);
      }
    }
    return buffer.toString();
  }

  /// Returns the parent directory path of [filePath].
  static String dirname(String filePath) {
    final file = File(filePath);
    return file.parent.path;
  }

  /// Ensures [candidatePath] resolves inside [rootDir] to guard against traversal.
  static String ensureContained(String rootDir, String candidatePath) {
    final rootUri = Directory(rootDir).absolute.uri;
    final candidateUri = File(candidatePath).absolute.uri;
    final rootStr = rootUri.normalizePath().toFilePath();
    final candidateStr = candidateUri.normalizePath().toFilePath();
    if (candidateStr != rootStr && !candidateStr.startsWith(rootStr)) {
      throw StorageException('Path escapes database root boundary.');
    }
    return candidateStr;
  }
}

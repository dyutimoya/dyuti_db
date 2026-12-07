import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../exceptions/dyuti_db_exception.dart';

/// Asynchronous file reading helpers with structured [StorageException] handling.
class FileReader {
  FileReader._();

  static Future<bool> exists(String path) => File(path).exists();

  static Future<String> readString(String path) async {
    try {
      return await File(path).readAsString(encoding: utf8);
    } on FileSystemException catch (e) {
      throw StorageException('Failed to read file at "$path".', cause: e);
    }
  }

  static Future<Uint8List> readBytes(String path) async {
    try {
      return await File(path).readAsBytes();
    } on FileSystemException catch (e) {
      throw StorageException('Failed to read bytes from "$path".', cause: e);
    }
  }

  static Future<int> fileSize(String path) async {
    final file = File(path);
    if (!await file.exists()) return 0;
    try {
      return await file.length();
    } on FileSystemException catch (e) {
      throw StorageException('Failed to stat file at "$path".', cause: e);
    }
  }
}

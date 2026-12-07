import 'dart:async';
import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

void main() {
  runApp(const DyutiDbExampleApp());
}

class DyutiDbExampleApp extends StatelessWidget {
  const DyutiDbExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DyutiDB Demo',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const NotesHomePage(),
    );
  }
}

class NotesHomePage extends StatefulWidget {
  const NotesHomePage({super.key});

  @override
  State<NotesHomePage> createState() => _NotesHomePageState();
}

class _NotesHomePageState extends State<NotesHomePage> {
  DyutiDatabase? _db;
  List<DocumentSnapshot> _notes = const [];
  String _status = 'Initializing DyutiDB...';
  bool _encrypted = false;
  final TextEditingController _titleController = TextEditingController();
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_initDatabase());
  }

  @override
  void dispose() {
    _titleController.dispose();
    _searchController.dispose();
    unawaited(_db?.close());
    super.dispose();
  }

  Future<void> _initDatabase() async {
    try {
      final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
      final db = await DyutiDB.open(
        name: 'example_notes_db',
        directory: isMobile
            ? null
            : Directory.systemTemp.createTempSync('dyuti_ex_').path,
        encryption: isMobile
            ? EncryptionConfig.enabled()
            : EncryptionConfig.disabled(),
      );

      final notes = db.collection('notes');
      final existingIndexes = await notes.listIndexes();
      if (existingIndexes.every((i) => i.name != 'priority_idx')) {
        await notes.createIndex(name: 'priority_idx', field: 'priority');
      }

      if (!mounted) {
        await db.close();
        return;
      }

      setState(() {
        _db = db;
        _encrypted = db.metadata.encryptionEnabled;
        _status =
            'Opened "${db.metadata.name}" (${_encrypted ? 'AES-256-GCM Encrypted' : 'Unencrypted Mode'})';
      });
      await _refreshNotes();
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = 'Init error: $e');
    }
  }

  Future<void> _refreshNotes() async {
    final db = _db;
    if (db == null) return;
    final notesCol = db.collection('notes');
    final queryText = _searchController.text.trim();

    final list = queryText.isEmpty
        ? await notesCol.query().orderBy('priority', descending: true).get()
        : await notesCol
              .where('title')
              .contains(queryText)
              .orderBy('priority', descending: true)
              .get();

    if (!mounted) return;
    setState(() => _notes = list);
  }

  Future<void> _addNote() async {
    final db = _db;
    final title = _titleController.text.trim();
    if (db == null || title.isEmpty) return;

    await db.transaction((tx) async {
      await tx.collection('notes').insert({
        'title': title,
        'priority': 1,
        'done': false,
        'tags': ['local', 'offline'],
      });
      await tx.collection('audit_logs').insert({
        'event': 'note_created',
        'title': title,
      });
    });

    _titleController.clear();
    await _refreshNotes();
  }

  Future<void> _toggleDone(DocumentSnapshot doc) async {
    final db = _db;
    if (db == null) return;
    final current = doc['done'] as bool? ?? false;
    await db.collection('notes').doc(doc.id).update({'done': !current});
    await _refreshNotes();
  }

  Future<void> _deleteNote(String id) async {
    final db = _db;
    if (db == null) return;
    await db.collection('notes').doc(id).delete();
    await _refreshNotes();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('DyutiDB Offline Demo'),
        actions: [
          IconButton(
            tooltip: 'Verify Integrity',
            icon: const Icon(Icons.verified_user),
            onPressed: _db == null
                ? null
                : () async {
                    await _db!.verifyIntegrity();
                    if (!mounted) return;
                    setState(() => _status = 'Integrity verification passed.');
                  },
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(_status, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _titleController,
                    decoration: const InputDecoration(
                      labelText: 'New note title',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _db == null ? null : _addNote,
                  child: const Text('Add'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _searchController,
              onChanged: (_) => unawaited(_refreshNotes()),
              decoration: const InputDecoration(
                labelText: 'Query filter (title contains...)',
                prefixIcon: Icon(Icons.search),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: ListView.builder(
                itemCount: _notes.length,
                itemBuilder: (context, index) {
                  final doc = _notes[index];
                  final done = doc['done'] as bool? ?? false;
                  return ListTile(
                    leading: Checkbox(
                      value: done,
                      onChanged: (_) => _toggleDone(doc),
                    ),
                    title: Text(doc['title'] as String? ?? ''),
                    subtitle: Text('id: ${doc.id} • v${doc.version}'),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteNote(doc.id),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

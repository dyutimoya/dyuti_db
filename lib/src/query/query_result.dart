import '../models/document_metadata.dart';

/// Optional structured wrapper when metadata about a query execution is desired.
class QueryResult {
  final List<DocumentSnapshot> documents;
  final int totalMatchedBeforePagination;

  const QueryResult({
    required this.documents,
    required this.totalMatchedBeforePagination,
  });

  bool get isEmpty => documents.isEmpty;
  bool get isNotEmpty => documents.isNotEmpty;
  int get length => documents.length;
}

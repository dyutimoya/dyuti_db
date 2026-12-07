import '../exceptions/dyuti_db_exception.dart';
import '../models/document_metadata.dart';
import '../query/query_filter.dart';
import 'index_engine.dart';

/// Evaluates [QuerySpec] against collection documents, leveraging secondary
/// indexes when available and enforcing deterministic type/null/missing rules.
class QueryEngine {
  QueryEngine._();

  /// Executes [spec] over [documents] using optional [indexes] for acceleration.
  static List<DocumentSnapshot> execute({
    required QuerySpec spec,
    required Map<String, DocumentRecord> documents,
    Map<String, CollectionIndex> indexes = const {},
  }) {
    if (spec.offset < 0) {
      throw const InvalidQueryException('Query offset must be >= 0.');
    }
    if (spec.limit != null && spec.limit! < 0) {
      throw const InvalidQueryException('Query limit must be >= 0.');
    }

    // 1. Candidate selection (use index if available for top-level / AND clauses).
    Iterable<DocumentRecord> candidates;
    final indexedIds = _tryResolveCandidateIds(spec.filter, indexes);
    if (indexedIds != null) {
      final list = <DocumentRecord>[];
      for (final id in indexedIds) {
        final rec = documents[id];
        if (rec != null) list.add(rec);
      }
      candidates = list;
    } else {
      candidates = documents.values;
    }

    // 2. Filter evaluation.
    final matched = <DocumentRecord>[];
    final filter = spec.filter;
    for (final record in candidates) {
      if (filter == null || matchesPredicate(record.data, filter)) {
        matched.add(record);
      }
    }

    // 3. Deterministic sorting.
    if (spec.orderBy.isNotEmpty) {
      matched.sort((a, b) => _compareRecords(a, b, spec.orderBy));
    }

    // 4. Pagination (offset + limit).
    if (spec.offset >= matched.length) {
      return const [];
    }
    final start = spec.offset;
    final end = spec.limit == null
        ? matched.length
        : (start + spec.limit!).clamp(0, matched.length);

    final results = <DocumentSnapshot>[];
    for (var i = start; i < end; i++) {
      results.add(matched[i].toSnapshot());
    }
    return results;
  }

  /// Counts matching documents without cloning payloads or sorting.
  static int count({
    required QueryPredicate? filter,
    required Map<String, DocumentRecord> documents,
    Map<String, CollectionIndex> indexes = const {},
  }) {
    Iterable<DocumentRecord> candidates;
    final indexedIds = _tryResolveCandidateIds(filter, indexes);
    if (indexedIds != null) {
      final list = <DocumentRecord>[];
      for (final id in indexedIds) {
        final rec = documents[id];
        if (rec != null) list.add(rec);
      }
      candidates = list;
    } else {
      candidates = documents.values;
    }

    if (filter == null) return candidates.length;

    var count = 0;
    for (final record in candidates) {
      if (matchesPredicate(record.data, filter)) {
        count++;
      }
    }
    return count;
  }

  static Set<String>? _tryResolveCandidateIds(
    QueryPredicate? predicate,
    Map<String, CollectionIndex> indexes,
  ) {
    if (predicate == null || indexes.isEmpty) return null;

    if (predicate is FieldPredicate) {
      final index = _findIndexForField(predicate.field, indexes);
      if (index == null) return null;
      return switch (predicate.operator) {
        QueryOperator.equals => index.lookupEquals(predicate.value),
        QueryOperator.inList =>
          predicate.value is List
              ? index.lookupIn(predicate.value as List)
              : null,
        QueryOperator.greaterThan => index.lookupRange(
          operator: 'gt',
          value: predicate.value,
        ),
        QueryOperator.greaterThanOrEqual => index.lookupRange(
          operator: 'gte',
          value: predicate.value,
        ),
        QueryOperator.lessThan => index.lookupRange(
          operator: 'lt',
          value: predicate.value,
        ),
        QueryOperator.lessThanOrEqual => index.lookupRange(
          operator: 'lte',
          value: predicate.value,
        ),
        _ => null,
      };
    }

    if (predicate is AndPredicate) {
      Set<String>? intersection;
      for (final child in predicate.children) {
        final childIds = _tryResolveCandidateIds(child, indexes);
        if (childIds != null) {
          if (intersection == null) {
            intersection = childIds;
          } else {
            intersection = intersection.intersection(childIds);
          }
          if (intersection.isEmpty) return const {};
        }
      }
      return intersection;
    }

    if (predicate is OrPredicate) {
      final union = <String>{};
      for (final child in predicate.children) {
        final childIds = _tryResolveCandidateIds(child, indexes);
        if (childIds == null) return null; // One unindexed branch => full scan.
        union.addAll(childIds);
      }
      return union;
    }

    return null;
  }

  static CollectionIndex? _findIndexForField(
    String field,
    Map<String, CollectionIndex> indexes,
  ) {
    for (final idx in indexes.values) {
      if (idx.definition.field == field) return idx;
    }
    return null;
  }

  /// Evaluates whether [data] satisfies [predicate].
  static bool matchesPredicate(
    Map<String, dynamic> data,
    QueryPredicate predicate,
  ) {
    switch (predicate) {
      case FieldPredicate():
        return _matchesField(data, predicate);
      case AndPredicate():
        for (final child in predicate.children) {
          if (!matchesPredicate(data, child)) return false;
        }
        return true;
      case OrPredicate():
        for (final child in predicate.children) {
          if (matchesPredicate(data, child)) return true;
        }
        return false;
    }
  }

  static bool _matchesField(
    Map<String, dynamic> data,
    FieldPredicate predicate,
  ) {
    final lookup = lookupFieldPath(data, predicate.segments);
    final present = lookup.present;
    final actual = lookup.value;
    final target = predicate.value;

    switch (predicate.operator) {
      case QueryOperator.isNull:
        return present && actual == null;
      case QueryOperator.isNotNull:
        return present && actual != null;
      case QueryOperator.isMissing:
        return !present;
      case QueryOperator.isPresent:
        return present;
      case QueryOperator.isNullOrMissing:
        return !present || actual == null;
      case QueryOperator.equals:
        if (!present) return false;
        return deepEquals(actual, target);
      case QueryOperator.notEquals:
        if (!present) return false;
        return !deepEquals(actual, target);
      case QueryOperator.greaterThan:
        if (!present || actual == null || target == null) return false;
        final cmp = _compareCompatible(actual, target);
        return cmp != null && cmp > 0;
      case QueryOperator.greaterThanOrEqual:
        if (!present || actual == null || target == null) return false;
        final cmp = _compareCompatible(actual, target);
        return cmp != null && cmp >= 0;
      case QueryOperator.lessThan:
        if (!present || actual == null || target == null) return false;
        final cmp = _compareCompatible(actual, target);
        return cmp != null && cmp < 0;
      case QueryOperator.lessThanOrEqual:
        if (!present || actual == null || target == null) return false;
        final cmp = _compareCompatible(actual, target);
        return cmp != null && cmp <= 0;
      case QueryOperator.contains:
        if (!present || actual is! String || target is! String) return false;
        return actual.contains(target);
      case QueryOperator.startsWith:
        if (!present || actual is! String || target is! String) return false;
        return actual.startsWith(target);
      case QueryOperator.endsWith:
        if (!present || actual is! String || target is! String) return false;
        return actual.endsWith(target);
      case QueryOperator.arrayContains:
        if (!present || actual is! List) return false;
        for (final item in actual) {
          if (deepEquals(item, target)) return true;
        }
        return false;
      case QueryOperator.inList:
        if (!present || target is! List) return false;
        for (final candidate in target) {
          if (deepEquals(actual, candidate)) return true;
        }
        return false;
      case QueryOperator.notInList:
        if (!present || target is! List) return false;
        for (final candidate in target) {
          if (deepEquals(actual, candidate)) return false;
        }
        return true;
    }
  }

  /// Deep JSON value equality with cross-numeric (`25 == 25.0`) consistency.
  static bool deepEquals(dynamic a, dynamic b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return a == null && b == null;
    if (a is num && b is num) return a == b;
    if (a is String && b is String) return a == b;
    if (a is bool && b is bool) return a == b;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!deepEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final key in a.keys) {
        if (!b.containsKey(key)) return false;
        if (!deepEquals(a[key], b[key])) return false;
      }
      return true;
    }
    return false;
  }

  static int? _compareCompatible(dynamic a, dynamic b) {
    if (a is num && b is num) return a.compareTo(b);
    if (a is String && b is String) return a.compareTo(b);
    return null;
  }

  static int _compareRecords(
    DocumentRecord a,
    DocumentRecord b,
    List<OrderByClause> clauses,
  ) {
    for (final clause in clauses) {
      final la = lookupFieldPath(a.data, clause.segments);
      final lb = lookupFieldPath(b.data, clause.segments);
      final cmp = _totalOrderCompare(la, lb);
      if (cmp != 0) {
        return clause.descending ? -cmp : cmp;
      }
    }
    return a.id.compareTo(b.id);
  }

  /// Total deterministic order across types:
  /// `missing < null < bool < num < String < List < Map`.
  static int _totalOrderCompare(
    ({bool present, dynamic value}) a,
    ({bool present, dynamic value}) b,
  ) {
    final ra = _typeRank(a);
    final rb = _typeRank(b);
    if (ra != rb) return ra.compareTo(rb);

    final va = a.value;
    final vb = b.value;
    if (va == null && vb == null) return 0;
    if (va is bool && vb is bool) {
      return (va ? 1 : 0).compareTo(vb ? 1 : 0);
    }
    if (va is num && vb is num) return va.compareTo(vb);
    if (va is String && vb is String) return va.compareTo(vb);
    if (va is List && vb is List) return va.length.compareTo(vb.length);
    if (va is Map && vb is Map) return va.length.compareTo(vb.length);
    return 0;
  }

  static int _typeRank(({bool present, dynamic value}) lookup) {
    if (!lookup.present) return 0;
    final v = lookup.value;
    if (v == null) return 1;
    if (v is bool) return 2;
    if (v is num) return 3;
    if (v is String) return 4;
    if (v is List) return 5;
    if (v is Map) return 6;
    return 7;
  }
}

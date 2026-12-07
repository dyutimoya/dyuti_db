import '../exceptions/dyuti_db_exception.dart';
import '../models/document_metadata.dart';
import '../utils/validators.dart';
import 'query_filter.dart';

/// Callback signature used to execute a built [QuerySpec].
typedef QueryExecutor = Future<List<DocumentSnapshot>> Function(QuerySpec spec);

/// Callback signature used to execute a count query.
typedef QueryCountExecutor = Future<int> Function(QueryPredicate? filter);

/// Fluent field-condition builder returned by `collection.where(field)`.
class FieldConditionBuilder {
  final QueryBuilder _builder;
  final String _field;
  final bool _asOr;

  FieldConditionBuilder(this._builder, this._field, {this._asOr = false}) {
    Validators.validateFieldPath(_field);
  }

  QueryBuilder _apply(QueryOperator op, [dynamic value]) {
    final pred = FieldPredicate(field: _field, operator: op, value: value);
    return _asOr
        ? _builder._withOrPredicate(pred)
        : _builder._withAndPredicate(pred);
  }

  QueryBuilder equals(dynamic value) => _apply(QueryOperator.equals, value);

  QueryBuilder notEquals(dynamic value) =>
      _apply(QueryOperator.notEquals, value);

  QueryBuilder greaterThan(dynamic value) {
    _validateComparableValue(value, 'greaterThan');
    return _apply(QueryOperator.greaterThan, value);
  }

  QueryBuilder greaterThanOrEqual(dynamic value) {
    _validateComparableValue(value, 'greaterThanOrEqual');
    return _apply(QueryOperator.greaterThanOrEqual, value);
  }

  QueryBuilder lessThan(dynamic value) {
    _validateComparableValue(value, 'lessThan');
    return _apply(QueryOperator.lessThan, value);
  }

  QueryBuilder lessThanOrEqual(dynamic value) {
    _validateComparableValue(value, 'lessThanOrEqual');
    return _apply(QueryOperator.lessThanOrEqual, value);
  }

  QueryBuilder contains(String substring) =>
      _apply(QueryOperator.contains, substring);

  QueryBuilder startsWith(String prefix) =>
      _apply(QueryOperator.startsWith, prefix);

  QueryBuilder endsWith(String suffix) =>
      _apply(QueryOperator.endsWith, suffix);

  QueryBuilder isNull() => _apply(QueryOperator.isNull);

  QueryBuilder isNotNull() => _apply(QueryOperator.isNotNull);

  QueryBuilder isMissing() => _apply(QueryOperator.isMissing);

  QueryBuilder isPresent() => _apply(QueryOperator.isPresent);

  QueryBuilder isNullOrMissing() => _apply(QueryOperator.isNullOrMissing);

  QueryBuilder arrayContains(dynamic value) =>
      _apply(QueryOperator.arrayContains, value);

  QueryBuilder inList(List<dynamic> values) =>
      _apply(QueryOperator.inList, List<dynamic>.unmodifiable(values));

  QueryBuilder notInList(List<dynamic> values) =>
      _apply(QueryOperator.notInList, List<dynamic>.unmodifiable(values));

  static void _validateComparableValue(dynamic value, String operatorName) {
    if (value is num) {
      if (value is double && (value.isNaN || value.isInfinite)) {
        throw InvalidQueryException(
          'Invalid numeric bound for $operatorName: NaN/Infinity not allowed.',
        );
      }
      return;
    }
    if (value is String) return;
    throw InvalidQueryException(
      '$operatorName requires a num or String bound, got ${value.runtimeType}.',
    );
  }
}

/// Fluent query builder supporting `AND`/`OR` conditions, nested fields,
/// sorting, pagination, counting, and first-match retrieval.
class QueryBuilder {
  final QueryExecutor _executor;
  final QueryCountExecutor _countExecutor;
  final QueryPredicate? _filter;
  final List<OrderByClause> _orderBy;
  final int? _limit;
  final int _offset;

  const QueryBuilder({
    required this._executor,
    required this._countExecutor,
    this._filter,
    this._orderBy = const [],
    this._limit,
    this._offset = 0,
  });

  /// Creates a standalone sub-query builder for composing grouped `and` / `or` clauses.
  factory QueryBuilder.subQuery() {
    return QueryBuilder(
      executor: (_) async => const [],
      countExecutor: (_) async => 0,
    );
  }

  QueryBuilder _copyWith({
    QueryPredicate? filter,
    List<OrderByClause>? orderBy,
    int? limit,
    int? offset,
  }) {
    return QueryBuilder(
      executor: _executor,
      countExecutor: _countExecutor,
      filter: filter ?? _filter,
      orderBy: orderBy ?? _orderBy,
      limit: limit ?? _limit,
      offset: offset ?? _offset,
    );
  }

  QueryBuilder _withAndPredicate(QueryPredicate next) {
    final current = _filter;
    final combined = switch (current) {
      null => next,
      AndPredicate() => AndPredicate([...current.children, next]),
      _ => AndPredicate([current, next]),
    };
    return _copyWith(filter: combined);
  }

  QueryBuilder _withOrPredicate(QueryPredicate next) {
    final current = _filter;
    if (current == null) {
      return _copyWith(filter: next);
    }
    final combined = switch (current) {
      OrPredicate() => OrPredicate([...current.children, next]),
      _ => OrPredicate([current, next]),
    };
    return _copyWith(filter: combined);
  }

  /// Adds an `AND` field condition.
  FieldConditionBuilder where(String field) =>
      FieldConditionBuilder(this, field);

  /// Adds an `OR` field condition against the current accumulated filter.
  FieldConditionBuilder orWhere(String field) =>
      FieldConditionBuilder(this, field, asOr: true);

  /// Adds a grouped `AND` clause built via [groupBuilder].
  QueryBuilder and(QueryBuilder Function(QueryBuilder q) groupBuilder) {
    final sub = groupBuilder(QueryBuilder.subQuery());
    final subFilter = sub._filter;
    if (subFilter == null) {
      throw const InvalidQueryException('Empty AND group in query.');
    }
    return _withAndPredicate(subFilter);
  }

  /// Adds a grouped `OR` clause built via [groupBuilder].
  QueryBuilder or(QueryBuilder Function(QueryBuilder q) groupBuilder) {
    final sub = groupBuilder(QueryBuilder.subQuery());
    final subFilter = sub._filter;
    if (subFilter == null) {
      throw const InvalidQueryException('Empty OR group in query.');
    }
    return _withOrPredicate(subFilter);
  }

  /// Appends a sort clause on [field].
  QueryBuilder orderBy(String field, {bool descending = false}) {
    final clause = OrderByClause(field: field, descending: descending);
    return _copyWith(orderBy: [..._orderBy, clause]);
  }

  /// Limits the maximum number of returned documents.
  QueryBuilder limit(int count) {
    if (count < 0) {
      throw const InvalidQueryException('Query limit must be >= 0.');
    }
    return _copyWith(limit: count);
  }

  /// Skips the first [count] matched/sorted documents.
  QueryBuilder offset(int count) {
    if (count < 0) {
      throw const InvalidQueryException('Query offset must be >= 0.');
    }
    return _copyWith(offset: count);
  }

  /// Builds the immutable [QuerySpec] represented by this builder.
  QuerySpec buildSpec() => QuerySpec(
    filter: _filter,
    orderBy: _orderBy,
    limit: _limit,
    offset: _offset,
  );

  /// Executes the query and returns matching [DocumentSnapshot]s.
  Future<List<DocumentSnapshot>> get() => _executor(buildSpec());

  /// Executes the query and returns the first matching [DocumentSnapshot], or `null`.
  Future<DocumentSnapshot?> first() async {
    final results = await limit(1).get();
    return results.isEmpty ? null : results.first;
  }

  /// Returns the count of documents matching the filter (ignoring `limit`/`offset`).
  Future<int> count() => _countExecutor(_filter);
}

import '../utils/validators.dart';

/// Supported comparison, string, null, and array operators.
enum QueryOperator {
  equals,
  notEquals,
  greaterThan,
  greaterThanOrEqual,
  lessThan,
  lessThanOrEqual,
  contains,
  startsWith,
  endsWith,
  isNull,
  isNotNull,
  isMissing,
  isPresent,
  isNullOrMissing,
  arrayContains,
  inList,
  notInList,
}

/// Abstract node in a boolean query filter tree.
sealed class QueryPredicate {
  const QueryPredicate();
}

/// Leaf predicate matching a single field (or dotted nested field path).
class FieldPredicate extends QueryPredicate {
  final String field;
  final List<String> segments;
  final QueryOperator operator;
  final dynamic value;

  FieldPredicate({required this.field, required this.operator, this.value})
    : segments = Validators.validateFieldPath(field);
}

/// Logical conjunction (`AND`) of child predicates.
class AndPredicate extends QueryPredicate {
  final List<QueryPredicate> children;

  const AndPredicate(this.children);
}

/// Logical disjunction (`OR`) of child predicates.
class OrPredicate extends QueryPredicate {
  final List<QueryPredicate> children;

  const OrPredicate(this.children);
}

/// Sort directive for query results.
class OrderByClause {
  final String field;
  final List<String> segments;
  final bool descending;

  OrderByClause({required this.field, this.descending = false})
    : segments = Validators.validateFieldPath(field);
}

/// Immutable specification of a query executed by [QueryEngine].
class QuerySpec {
  final QueryPredicate? filter;
  final List<OrderByClause> orderBy;
  final int? limit;
  final int offset;

  const QuerySpec({
    this.filter,
    this.orderBy = const [],
    this.limit,
    this.offset = 0,
  });
}

import 'dart:convert';
import 'package:shelf/shelf.dart';

/// Paging for list endpoints that used to stop silently at a fixed cap.
///
/// The request may carry `?limit=&offset=`. The answer is still a plain
/// JSON array (so apps that don't know about paging keep working and
/// simply get the first page, as before), plus two headers:
///
///   X-Total-Count  how many rows match in all
///   X-Has-More     1 if there are rows after this page, else 0
///
/// The app shows "Load more" while X-Has-More is 1.
class Paging {
  final int limit;
  final int offset;
  const Paging(this.limit, this.offset);

  /// [defaultLimit] is what an app that sends no `limit` gets (the old
  /// cap, so older apps see what they saw before); [maxLimit] stops one
  /// request from asking for everything at once.
  static Paging of(Request request, {required int defaultLimit, int maxLimit = 500}) {
    final q = request.url.queryParameters;
    final limit = (int.tryParse(q['limit'] ?? '') ?? defaultLimit).clamp(1, maxLimit);
    final offset = (int.tryParse(q['offset'] ?? '') ?? 0).clamp(0, 1 << 31);
    return Paging(limit, offset);
  }

  /// `LIMIT ? OFFSET ?` with [args] for it, to append to a query.
  String get sql => 'LIMIT ? OFFSET ?';
  List<Object> get args => [limit, offset];

  /// The JSON array answer with the paging headers.
  Response respond(List<Object?> items, int total, {Map<String, String> headers = const {}}) {
    final hasMore = offset + items.length < total;
    return Response.ok(jsonEncode(items), headers: {
      'content-type': 'application/json',
      ...headers,
      'x-total-count': '$total',
      'x-has-more': hasMore ? '1' : '0',
      'access-control-expose-headers': 'x-total-count, x-has-more',
    });
  }
}

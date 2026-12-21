import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';

/// 1.24.1: saves from different PCs and phones run one at a time.
///
/// The server answers every device from one thread, but a save that
/// reads the database, then waits (for its request body, for the
/// approval check), then writes, could have another device's save run
/// in that gap. Two cashiers taking the same invoice's balance at the
/// same moment were both accepted (the invoice paid twice); the same
/// gap let two stations issue one blood unit, cancel one Rx twice, or
/// have the approval check's undo take back another device's save.
///
/// Every change (anything but GET/HEAD/OPTIONS) now waits for the one
/// before it to answer. Its body is read in full first, outside the
/// queue, so a slow phone uploading a scan doesn't hold up the others.
/// Sign-in and password changes stay outside (their slow part is the
/// password hash, and they need no ordering), and so does "Back up now".
Middleware serializeWrites({int maxBodyBytes = 25 * 1024 * 1024}) {
  Future<void> tail = Future.value();
  return (Handler inner) {
    return (Request request) async {
      if (const {'GET', 'HEAD', 'OPTIONS'}.contains(request.method)) return inner(request);
      final path = request.url.path;
      if (path == 'api/login' || path.startsWith('api/users')) return inner(request);
      // 1.35.0: a backup takes its copy in one step (VACUUM INTO, a
      // consistent snapshot that nothing can interleave with), then
      // checks, encrypts and verifies that copy for a few seconds. Saves
      // need not wait for that part, as with the automatic backups.
      if (path == 'api/backup/create') return inner(request);

      // The body first, outside the queue.
      final builder = BytesBuilder(copy: false);
      await for (final chunk in request.read()) {
        builder.add(chunk);
        if (builder.length > maxBodyBytes) {
          return Response(413,
              body: jsonEncode({
                'error': 'Files must be 20 MB or smaller',
                'code': 'file_too_large',
                'params': {'mb': 20},
              }),
              headers: {'content-type': 'application/json'});
        }
      }
      final Uint8List body = builder.takeBytes();

      final previous = tail;
      final done = Completer<void>();
      tail = done.future;
      await previous;
      try {
        return await inner(request.change(body: body));
      } finally {
        done.complete();
      }
    };
  };
}

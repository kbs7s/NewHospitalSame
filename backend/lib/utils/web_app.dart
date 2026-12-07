import 'dart:io';

import 'package:shelf/shelf.dart';

/// The browser version (1.26.0): the `web` folder of the server package,
/// handed out on every path that is not /api. Staff open the server's
/// address in Chrome or Edge, with nothing installed on their PC.
///
/// * Only files inside the folder are served (no `..`, no encoded
///   slashes, no hidden files); anything else is 404.
/// * `/` is index.html. Paths without a file extension that are not
///   found also get index.html, so a reload on any page works.
/// * Every answer carries Last-Modified and "no-cache": the browser asks
///   again each time and gets 304 when nothing changed, so after an
///   update the new version is used without Ctrl+F5.
class WebApp {
  WebApp(this.root);

  /// The folder, absolute.
  final Directory root;

  static const _types = {
    'html': 'text/html; charset=utf-8',
    'js': 'text/javascript; charset=utf-8',
    'mjs': 'text/javascript; charset=utf-8',
    'css': 'text/css; charset=utf-8',
    'json': 'application/json; charset=utf-8',
    'svg': 'image/svg+xml',
    'png': 'image/png',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'gif': 'image/gif',
    'webp': 'image/webp',
    'ico': 'image/x-icon',
    'ttf': 'font/ttf',
    'otf': 'font/otf',
    'woff': 'font/woff',
    'woff2': 'font/woff2',
    'txt': 'text/plain; charset=utf-8',
    'webmanifest': 'application/manifest+json',
  };

  static const securityHeaders = {
    'x-content-type-options': 'nosniff',
    'x-frame-options': 'SAMEORIGIN',
    'referrer-policy': 'same-origin',
  };

  /// The folder to use: [explicit] (--web-dir) when given, else `web`
  /// next to the program, else `web` in the working folder. Null when
  /// none has an index.html.
  static WebApp? locate({String? explicit}) {
    final candidates = <String>[
      if (explicit != null && explicit.trim().isNotEmpty) explicit.trim(),
      if (explicit == null) ...[
        '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}web',
        // 1.34.0: the program is in bin\ (next to lib\ with SQLite).
        '${File(Platform.resolvedExecutable).parent.parent.path}${Platform.pathSeparator}web',
        '${Directory.current.path}${Platform.pathSeparator}web',
      ],
    ];
    for (final c in candidates) {
      final dir = Directory(c).absolute;
      if (File('${dir.path}${Platform.pathSeparator}index.html').existsSync()) return WebApp(dir);
    }
    return null;
  }

  /// The shelf handler for every non-/api request.
  Future<Response> call(Request request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return Response(405, headers: {'allow': 'GET, HEAD', ...securityHeaders});
    }
    final file = _resolve(request.url.path);
    if (file == null) return Response.notFound('Not found', headers: securityHeaders);
    final stat = file.statSync();
    final modified = stat.modified.toUtc();
    final lastModified = HttpDate.format(modified);
    final since = request.headers['if-modified-since'];
    if (since != null) {
      try {
        // HTTP dates have whole seconds.
        if (!modified.isAfter(HttpDate.parse(since).add(const Duration(milliseconds: 999)))) {
          return Response.notModified(headers: {'last-modified': lastModified, 'cache-control': 'no-cache', ...securityHeaders});
        }
      } catch (_) {/* a bad date: send the file */}
    }
    final ext = file.path.contains('.') ? file.path.split('.').last.toLowerCase() : '';
    final headers = {
      'content-type': _types[ext] ?? 'application/octet-stream',
      'content-length': '${stat.size}',
      'last-modified': lastModified,
      'cache-control': 'no-cache',
      ...securityHeaders,
    };
    return Response.ok(request.method == 'HEAD' ? null : file.openRead(), headers: headers);
  }

  /// The file for a URL path, or null when it is outside the folder or missing.
  File? _resolve(String urlPath) {
    final raw = urlPath;
    // request.url.path is already decoded once; refuse what could walk out.
    if (raw.contains('\\') || raw.contains('\u0000') || raw.contains('%')) return null;
    final parts = raw.split('/').where((p) => p.isNotEmpty).toList();
    if (parts.any((p) => p == '..' || p == '.' || p.startsWith('.'))) return null;
    final sep = Platform.pathSeparator;
    final rootPath = root.path.endsWith(sep) ? root.path : '${root.path}$sep';
    File inRoot(List<String> segs) => File('$rootPath${segs.join(sep)}');

    var file = parts.isEmpty ? inRoot(['index.html']) : inRoot(parts);
    if (FileSystemEntity.isDirectorySync(file.path)) file = inRoot([...parts, 'index.html']);
    if (!file.existsSync()) {
      // A page address (no extension) reloaded in the browser: the program.
      final last = parts.isEmpty ? '' : parts.last;
      if (last.contains('.')) return null;
      file = inRoot(['index.html']);
      if (!file.existsSync()) return null;
    }
    // Belt and braces: the real path must still be inside the folder.
    final real = file.resolveSymbolicLinksSync();
    final realRoot = root.resolveSymbolicLinksSync();
    final realRootSep = realRoot.endsWith(sep) ? realRoot : '$realRoot$sep';
    if (!real.startsWith(realRootSep)) return null;
    return file;
  }
}

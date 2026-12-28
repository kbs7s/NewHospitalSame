import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'error_log.dart';

/// The server's log: every line goes to the console and, once
/// [ServerLog.open] has been called (bin/server.dart does), to rotating
/// files — `server.log`, then `server.1.log` … `server.4.log` for older
/// lines, each up to about 5 MB. So the folder never grows past ~25 MB,
/// and when the server runs as a background task (no console) there is
/// still a record of errors to look at.
///
/// Tests don't open a folder, so they only print.
class ServerLog {
  static RotatingLogFile? _file;

  /// Starts writing to [dir] (created if needed). Returns the folder.
  static String open(String dir, {int maxBytes = 5 * 1024 * 1024, int maxFiles = 5}) {
    _file = RotatingLogFile(Directory(dir), maxBytes: maxBytes, maxFiles: maxFiles);
    return _file!.dir.absolute.path;
  }

  /// The log folder, or null when logging only to the console.
  static Directory? get dir => _file?.dir;

  static void close() {
    _file?.close();
    _file = null;
  }

  static void info(String message) => _write('INFO', message, stdout);

  static void warn(String message) => _write('WARN', message, stderr);

  /// Writes the error to the log files and (1.17.0) saves it in the
  /// error log Admin sees in the app.
  static void error(String message, [Object? error, StackTrace? stack]) {
    logOnly(message, error, stack);
    ErrorLog.record(source: 'server', message: message, detail: error, stack: stack);
  }

  /// To the log files only (the caller saves it in the error log itself,
  /// with the request's details).
  static void logOnly(String message, [Object? error, StackTrace? stack]) => _write(
      'ERROR',
      [message, if (error != null) '$error', if (stack != null) '$stack'.trimRight()].join('\n'),
      stderr);

  static void _write(String level, String message, IOSink console) {
    final line = '${DateTime.now().toIso8601String()} [$level] $message';
    console.writeln(line);
    try {
      _file?.write(line, flush: level == 'ERROR');
    } catch (e) {
      // A full or unplugged disk must never take the server down.
      stderr.writeln('[log] could not write log file: $e');
    }
  }
}

/// Appends lines to `<dir>/server.log`, moving it to `server.1.log`
/// (and older ones up by one, dropping the oldest) when it would pass
/// [maxBytes]. Keeps at most [maxFiles] files.
class RotatingLogFile {
  final Directory dir;
  final int maxBytes;
  final int maxFiles;

  RotatingLogFile(this.dir, {this.maxBytes = 5 * 1024 * 1024, this.maxFiles = 5}) {
    dir.createSync(recursive: true);
  }

  File _file(int n) => File('${dir.path}${Platform.pathSeparator}server${n == 0 ? '' : '.$n'}.log');

  File get current => _file(0);

  // 1.24.1: the file stays open between lines. Opening, appending and
  // forcing each line to disk took about 8 ms on Windows, on the one
  // thread that answers every device: with 40 phones and PCs refreshing
  // that alone made each refresh wait close to a second. A line written
  // to an open file is safe if the server stops; only error lines are
  // forced to disk at once.
  RandomAccessFile? _open;
  int _length = 0;

  void write(String line, {bool flush = false}) {
    final text = '$line\n';
    final size = utf8.encode(text).length;
    var raf = _open;
    if (raf == null) {
      final f = current;
      _length = f.existsSync() ? f.lengthSync() : 0;
      raf = _open = f.openSync(mode: FileMode.append);
    }
    if (_length > 0 && _length + size > maxBytes) {
      close();
      _rotate();
      raf = _open = current.openSync(mode: FileMode.append);
      _length = 0;
    }
    raf.writeStringSync(text);
    _length += size;
    if (flush) raf.flushSync();
  }

  /// Closes the open file (the next line opens it again).
  void close() {
    try {
      _open?.closeSync();
    } catch (_) {}
    _open = null;
  }

  void _rotate() {
    final oldest = _file(maxFiles - 1);
    if (oldest.existsSync()) oldest.deleteSync();
    for (var n = maxFiles - 2; n >= 0; n--) {
      final f = _file(n);
      if (f.existsSync()) f.renameSync(_file(n + 1).path);
    }
  }
}

/// One log line per request: method, path, status and time taken. The
/// query string is left out on purpose — it can hold search text such
/// as patient names.
Middleware logRequestsToServerLog() => (Handler inner) => (Request request) async {
      final watch = Stopwatch()..start();
      final response = await inner(request);
      final line = '${request.method} /${request.url.path} ${response.statusCode} ${watch.elapsedMilliseconds}ms';
      if (response.statusCode >= 500) {
        ServerLog.warn(line);
      } else {
        ServerLog.info(line);
      }
      return response;
    };

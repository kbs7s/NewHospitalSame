// 1.34.0: the Windows program's entry point. `dart build cli` names the
// program after this file (hospital_server.exe) and puts SQLite next to
// it (bin\hospital_server.exe + lib\sqlite3.dll). Same as bin/server.dart.
import 'server.dart' as server;

void main(List<String> arguments) => server.main(arguments);

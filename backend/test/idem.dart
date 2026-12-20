// The browser sends an Idempotency-Key with every change; the tests do
// the same, so money requests are accepted as the browser's are.
int _seq = 0;

/// The key header for a [method] that changes something (none for GET).
Map<String, String> idem(String method) =>
    method == 'GET' ? const {} : {'idempotency-key': 'test-${DateTime.now().microsecondsSinceEpoch}-${++_seq}'};

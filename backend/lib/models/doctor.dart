class Doctor {
  final int id;
  final String name;
  final String type; // 'surgeon' | 'anesthesia' | 'both'
  final bool active;

  /// The doctor's sign-in, for their notifications (1.10.0).
  final String? username;

  /// WhatsApp number with country code, digits only (1.32.0).
  final String? whatsapp;

  Doctor({required this.id, required this.name, required this.type, this.active = true, this.username, this.whatsapp});

  factory Doctor.fromRow(Map<String, dynamic> row) => Doctor(
        id: row['id'] as int,
        name: row['name'] as String,
        type: row['type'] as String,
        active: (row['active'] as int? ?? 1) == 1,
        username: row['username'] as String?,
        whatsapp: row['whatsapp'] as String?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type,
        'active': active,
        'username': username,
        'whatsapp': whatsapp,
      };
}

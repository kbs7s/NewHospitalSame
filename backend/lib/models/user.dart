class AppUser {
  final int id;
  final String username;
  final String role; // 'Admin' | 'Reception' | 'Nurse' | 'Doctor' | 'Member'

  /// True until the user replaces a default or Admin-reset password.
  final bool mustChangePassword;

  /// An Admin looking at the app as [role] (1.12.0): read only.
  final bool preview;

  /// 1.38.0: the maintenance account. An Admin that the other Admins
  /// cannot see, change or sign out, with its own maintenance page.
  final bool maintenance;

  AppUser({
    required this.id,
    required this.username,
    required this.role,
    this.mustChangePassword = false,
    this.preview = false,
    this.maintenance = false,
  });

  factory AppUser.fromRow(Map<String, dynamic> row) => AppUser(
        id: row['id'] as int,
        username: row['username'] as String,
        role: row['role'] as String,
        mustChangePassword: (row['must_change_password'] as int? ?? 0) == 1,
        maintenance: row.containsKey('maintenance') && row['maintenance'] == 1,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'role': role,
        'mustChangePassword': mustChangePassword,
        if (preview) 'preview': true,
        if (maintenance) 'maintenance': true,
      };
}

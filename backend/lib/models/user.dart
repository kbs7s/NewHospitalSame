class AppUser {
  final int id;
  final String username;
  final String role; // 'Admin' | 'Reception' | 'Nurse' | 'Doctor' | 'Member'

  /// True until the user replaces a default or Admin-reset password.
  final bool mustChangePassword;

  /// An Admin looking at the app as [role] (1.12.0): read only.
  final bool preview;

  AppUser({
    required this.id,
    required this.username,
    required this.role,
    this.mustChangePassword = false,
    this.preview = false,
  });

  factory AppUser.fromRow(Map<String, dynamic> row) => AppUser(
        id: row['id'] as int,
        username: row['username'] as String,
        role: row['role'] as String,
        mustChangePassword: (row['must_change_password'] as int? ?? 0) == 1,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'role': role,
        'mustChangePassword': mustChangePassword,
        if (preview) 'preview': true,
      };
}

class Room {
  final int id;
  final String roomNumber;
  final String floor;
  final int bedCount;
  final bool active;
  final int occupied; // computed, not stored

  /// Charged per night on the stay invoice (whole IQD); null = not charged.
  final int? dailyRate;

  Room({
    required this.id,
    required this.roomNumber,
    required this.floor,
    required this.bedCount,
    this.active = true,
    this.occupied = 0,
    this.dailyRate,
  });

  factory Room.fromRow(Map<String, dynamic> row, {int occupied = 0}) => Room(
        id: row['id'] as int,
        roomNumber: row['room_number'] as String,
        floor: row['floor'] as String,
        bedCount: row['bed_count'] as int,
        active: (row['active'] as int? ?? 1) == 1,
        occupied: occupied,
        dailyRate: row['daily_rate'] as int?,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'roomNumber': roomNumber,
        'floor': floor,
        'bedCount': bedCount,
        'active': active,
        'occupied': occupied,
        'dailyRate': dailyRate,
        'available': (bedCount - occupied).clamp(0, bedCount),
      };
}

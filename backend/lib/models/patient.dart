class Patient {
  final String pid;
  final String? pName;
  final String? healthNumber;
  final String? dt;
  final String? pSex;
  final String? pAge;
  final String? phone;
  final String? momName;
  final String? location;
  final String? doctorName;
  final String? drAnest;
  final String? surgType;
  final String? enteredByUser;
  final String? state;
  final String? timeIn;
  final String? timeInSurgery;
  final String? timeOutSurgery;
  final String? timeOut;
  final String? pWork;
  final String? summary1;
  final String? summary2;
  final String? nurseName;
  final String? roomNumber;
  final String? floor;
  final String? notes;
  final bool hidden;
  final String? type;
  final String stage; // kept for backward compatibility, no longer used to gate visibility
  final bool inSurgery; // true = actively shown in the Surgery tab
  final String? floorEntryTime; // stamped automatically when room/floor saved
  final String? consentSurgeryText;
  final String? consentFamilyText;
  final String? conditionDescription;
  final String? alerts;

  /// ABO/Rh group (1.11.0), set by the Doctor or the Lab (blood bank).
  final String? bloodGroup;
  final bool discharged;

  /// When the record was last saved (server time). The app sends it
  /// back with an edit so the server can spot a conflicting change.
  final String? updatedAt;

  Patient({
    required this.pid,
    this.pName,
    this.healthNumber,
    this.dt,
    this.pSex,
    this.pAge,
    this.phone,
    this.momName,
    this.location,
    this.doctorName,
    this.drAnest,
    this.surgType,
    this.enteredByUser,
    this.state,
    this.timeIn,
    this.timeInSurgery,
    this.timeOutSurgery,
    this.timeOut,
    this.pWork,
    this.summary1,
    this.summary2,
    this.nurseName,
    this.roomNumber,
    this.floor,
    this.notes,
    this.hidden = false,
    this.type,
    this.stage = 'active',
    this.inSurgery = true,
    this.floorEntryTime,
    this.consentSurgeryText,
    this.consentFamilyText,
    this.conditionDescription,
    this.alerts,
    this.bloodGroup,
    this.discharged = false,
    this.updatedAt,
  });

  factory Patient.fromRow(Map<String, dynamic> row) {
    return Patient(
      pid: row['pid'] as String,
      pName: row['p_name'] as String?,
      healthNumber: row['health_number'] as String?,
      dt: row['dt'] as String?,
      pSex: row['p_sex'] as String?,
      pAge: row['p_age'] as String?,
      phone: row['phone'] as String?,
      momName: row['mom_name'] as String?,
      location: row['location'] as String?,
      doctorName: row['doctor_name'] as String?,
      drAnest: row['dr_anest'] as String?,
      surgType: row['surg_type'] as String?,
      enteredByUser: row['entered_by_user'] as String?,
      state: row['state'] as String?,
      timeIn: row['time_in'] as String?,
      timeInSurgery: row['time_in_surgery'] as String?,
      timeOutSurgery: row['time_out_surgery'] as String?,
      timeOut: row['time_out'] as String?,
      pWork: row['p_work'] as String?,
      summary1: row['summary1'] as String?,
      summary2: row['summary2'] as String?,
      nurseName: row['nurse_name'] as String?,
      roomNumber: row['room_number'] as String?,
      floor: row['floor'] as String?,
      notes: row['notes'] as String?,
      hidden: (row['hidden'] as int? ?? 0) == 1,
      type: row['type'] as String?,
      stage: row['stage'] as String? ?? 'active',
      inSurgery: (row['in_surgery'] as int? ?? 1) == 1,
      floorEntryTime: row['floor_entry_time'] as String?,
      consentSurgeryText: row['consent_surgery_text'] as String?,
      consentFamilyText: row['consent_family_text'] as String?,
      conditionDescription: row['condition_description'] as String?,
      alerts: row['alerts'] as String?,
      bloodGroup: row['blood_group'] as String?,
      discharged: (row['discharged'] as int? ?? 0) == 1,
      updatedAt: row['updated_at'] as String?,
    );
  }

  factory Patient.fromJson(Map<String, dynamic> json) {
    return Patient(
      pid: json['pid'] as String,
      pName: json['pName'] as String?,
      healthNumber: json['healthNumber'] as String?,
      dt: json['dt'] as String?,
      pSex: json['pSex'] as String?,
      pAge: json['pAge'] as String?,
      phone: json['phone'] as String?,
      momName: json['momName'] as String?,
      location: json['location'] as String?,
      doctorName: json['doctorName'] as String?,
      drAnest: json['drAnest'] as String?,
      surgType: json['surgType'] as String?,
      enteredByUser: json['enteredByUser'] as String?,
      state: json['state'] as String?,
      timeIn: json['timeIn'] as String?,
      timeInSurgery: json['timeInSurgery'] as String?,
      timeOutSurgery: json['timeOutSurgery'] as String?,
      timeOut: json['timeOut'] as String?,
      pWork: json['pWork'] as String?,
      summary1: json['summary1'] as String?,
      summary2: json['summary2'] as String?,
      nurseName: json['nurseName'] as String?,
      roomNumber: json['roomNumber'] as String?,
      floor: json['floor'] as String?,
      notes: json['notes'] as String?,
      hidden: json['hidden'] as bool? ?? false,
      type: json['type'] as String?,
      stage: json['stage'] as String? ?? 'active',
      inSurgery: json['inSurgery'] as bool? ?? true,
      floorEntryTime: json['floorEntryTime'] as String?,
      consentSurgeryText: json['consentSurgeryText'] as String?,
      consentFamilyText: json['consentFamilyText'] as String?,
      conditionDescription: json['conditionDescription'] as String?,
      alerts: json['alerts'] as String?,
      bloodGroup: json['bloodGroup'] as String?,
      discharged: json['discharged'] as bool? ?? false,
      updatedAt: json['updatedAt'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        'pid': pid,
        'pName': pName,
        'healthNumber': healthNumber,
        'dt': dt,
        'pSex': pSex,
        'pAge': pAge,
        'phone': phone,
        'momName': momName,
        'location': location,
        'doctorName': doctorName,
        'drAnest': drAnest,
        'surgType': surgType,
        'enteredByUser': enteredByUser,
        'state': state,
        'timeIn': timeIn,
        'timeInSurgery': timeInSurgery,
        'timeOutSurgery': timeOutSurgery,
        'timeOut': timeOut,
        'pWork': pWork,
        'summary1': summary1,
        'summary2': summary2,
        'nurseName': nurseName,
        'roomNumber': roomNumber,
        'floor': floor,
        'notes': notes,
        'hidden': hidden,
        'type': type,
        'stage': stage,
        'inSurgery': inSurgery,
        'floorEntryTime': floorEntryTime,
        'consentSurgeryText': consentSurgeryText,
        'consentFamilyText': consentFamilyText,
        'conditionDescription': conditionDescription,
        'alerts': alerts,
        'bloodGroup': bloodGroup,
        'discharged': discharged,
        'updatedAt': updatedAt,
      };
}

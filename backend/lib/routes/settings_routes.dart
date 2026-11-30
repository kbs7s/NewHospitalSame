import 'dart:convert';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:sqlite3/sqlite3.dart';
import '../models/user.dart';
import '../utils/retention.dart';
import '../utils/sessions.dart';

const _json = {'content-type': 'application/json'};

/// Printed at the bottom left of outgoing letters until Admin changes it
/// (as on the hospital's old Access letters).
const defaultSignatureLines = ['الأستاذ الدكتور', 'جليل حسين العبيدي', 'مدير مستشفى الشفاء الأهلي الاستثماري'];

/// The slogan line at the bottom of outgoing letters.
const defaultLetterSlogan = 'كوادرنا الطبية ثروة علمية وانسانية حافظوا عليها';

/// The letterhead's top line, department line and closing line (1.13.0,
/// as in the hospital's official letters program).
const defaultLetterTopLine = 'جمهورية العراق';
const defaultLetterDept = 'الشؤون الإدارية / الأرشيف';
const defaultLetterClosing = 'للتفضل بالاطلاع مع الاحترام .....';

/// Brand colour presets the app knows how to theme (light + dark).
const brandColors = ['clinic', 'insurance', 'teal', 'blue', 'green', 'indigo', 'maroon', 'slate', 'royal'];

/// 1.20: the band's and side panel's gradient, on top of the colour.
const headerGradients = ['default', 'ocean'];

/// Logos are stored inside the database (so backups include them) and
/// sent to every device, so keep them small.
const maxLogoBytes = 300 * 1024;
const _logoMimes = ['image/png', 'image/jpeg'];

/// Hospital branding: name (English + Arabic), logo and brand colour.
/// This is what makes one build of the app usable by any hospital —
/// nothing about a specific hospital is hard-coded.
///
///   GET    /api/settings/branding   (public — shown on the login screen)
///   PUT    /api/settings/branding   (Admin)  { nameEn?, nameAr?, brandColor?,
///                                              currency?, currencyDecimals? }
///   PUT    /api/settings/logo       (Admin)  { mime, dataBase64 }
///   DELETE /api/settings/logo       (Admin)
///   GET    /api/settings/retention  (Admin) how long logs are kept
///   PUT    /api/settings/retention  (Admin) { loginAudit: 365, ... } days, 0 = forever
///   POST   /api/settings/retention/run (Admin) clean up now
///   GET    /api/settings/letters    (Writer, Admin) signature lines, slogan, footer image
///   PUT    /api/settings/letters    (Admin) { signatureLines?, slogan? }
///   PUT    /api/settings/letters/footer-image (Admin) { mime, dataBase64 }; DELETE removes it
Router settingsRoutes(Database db) {
  final router = Router();

  String? get(String key) {
    final rows = db.select('SELECT value FROM app_settings WHERE key = ?;', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  void put(String key, String? value) {
    if (value == null) {
      db.execute('DELETE FROM app_settings WHERE key = ?;', [key]);
    } else {
      db.execute(
        'INSERT INTO app_settings (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value;',
        [key, value],
      );
    }
  }

  Map<String, dynamic> branding() => {
        'nameEn': get('hospital_name_en') ?? 'Hospital',
        'nameAr': get('hospital_name_ar') ?? 'المستشفى',
        // 1.15.0: "Clinic" is the default look (1.13 Insurance blue and
        // the others stay selectable); 1.17.0: the app draws it in teal.
        'brandColor': get('brand_color') ?? 'clinic',
        'headerGradient': get('header_gradient') ?? 'default',
        'logoMime': get('logo_mime'),
        'logoBase64': get('logo_base64'),
        // Billing currency. Amounts are stored as whole numbers in the
        // smallest unit, so `currencyDecimals` says how to show them
        // (IQD: 0 → 25000 shows as "25,000 IQD").
        'currency': get('currency') ?? 'IQD',
        'currencyDecimals': int.tryParse(get('currency_decimals') ?? '') ?? 0,
        // Printed at the bottom of every letter and patient document:
        // address, phone, email.
        'footerText': get('letter_footer') ?? '',
      };

  router.get('/branding', (Request request) {
    return Response.ok(jsonEncode(branding()), headers: _json);
  });

  router.put('/branding', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final nameEn = (body['nameEn'] as String?)?.trim();
    final nameAr = (body['nameAr'] as String?)?.trim();
    final color = body['brandColor'] as String?;

    if (nameEn != null && (nameEn.isEmpty || nameEn.length > 80)) {
      return badRequest('English name must be 1–80 characters', code: 'hospital_name_invalid');
    }
    if (nameAr != null && (nameAr.isEmpty || nameAr.length > 80)) {
      return badRequest('Arabic name must be 1–80 characters', code: 'hospital_name_invalid');
    }
    if (color != null && !brandColors.contains(color)) {
      return badRequest('brandColor must be one of: ${brandColors.join(', ')}');
    }
    final gradient = body['headerGradient'];
    if (gradient != null && (gradient is! String || !headerGradients.contains(gradient))) {
      return badRequest('headerGradient must be one of: ${headerGradients.join(', ')}');
    }
    final currency = (body['currency'] as String?)?.trim();
    final decimals = body['currencyDecimals'];
    if (currency != null && (currency.isEmpty || currency.length > 8)) {
      return badRequest('Currency must be 1–8 characters', code: 'currency_invalid');
    }
    if (decimals != null && (decimals is! int || decimals < 0 || decimals > 3)) {
      return badRequest('currencyDecimals must be 0–3', code: 'currency_invalid');
    }
    final footer = body['footerText'];
    if (footer != null && (footer is! String || footer.trim().length > 500)) {
      return badRequest('Footer must be up to 500 characters', code: 'footer_invalid');
    }
    if (footer is String) put('letter_footer', footer.trim().isEmpty ? null : footer.trim());
    if (currency != null) put('currency', currency);
    if (decimals != null) put('currency_decimals', '$decimals');
    if (nameEn != null) put('hospital_name_en', nameEn);
    if (nameAr != null) put('hospital_name_ar', nameAr);
    if (color != null) put('brand_color', color);
    if (gradient is String) put('header_gradient', gradient);
    return Response.ok(jsonEncode(branding()), headers: _json);
  });

  router.put('/logo', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();

    final body = jsonDecode(await request.readAsString()) as Map;
    final mime = body['mime'] as String? ?? '';
    final data = body['dataBase64'] as String? ?? '';
    if (!_logoMimes.contains(mime)) return badRequest('Logo must be a PNG or JPEG image', code: 'logo_invalid');

    final List<int> bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      return badRequest('Logo data is not valid base64', code: 'logo_invalid');
    }
    if (bytes.isEmpty) return badRequest('Logo is empty', code: 'logo_invalid');
    if (bytes.length > maxLogoBytes) {
      return badRequest('Logo is too large (max ${maxLogoBytes ~/ 1024} KB)',
          code: 'logo_too_large', params: {'kb': maxLogoBytes ~/ 1024});
    }
    put('logo_mime', mime);
    put('logo_base64', data);
    return Response.ok(jsonEncode(branding()), headers: _json);
  });

  router.delete('/logo', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    put('logo_mime', null);
    put('logo_base64', null);
    return Response.ok(jsonEncode(branding()), headers: _json);
  });

  // ------------------------------------------------ outgoing letters
  // What is printed on every outgoing letter: the signature block (bottom
  // left), the slogan line and an optional footer image (bottom). Writer
  // and Admin read it (to print); Admin changes it.
  Map<String, dynamic> lettersJson() {
    List<String> lines;
    try {
      lines = (jsonDecode(get('letter_signature') ?? '') as List).cast<String>();
    } catch (_) {
      lines = defaultSignatureLines;
    }
    return {
      'signatureLines': lines,
      'slogan': get('letter_slogan') ?? defaultLetterSlogan,
      'footerImageMime': get('letter_footer_image_mime'),
      'footerImageBase64': get('letter_footer_image'),
      // 1.13.0: the letterhead of the official letters program.
      'topLine': get('letter_top') ?? defaultLetterTopLine,
      'org': get('letter_org') ?? '',
      'dept': get('letter_dept') ?? defaultLetterDept,
      'contact': get('letter_contact') ?? '',
      'closing': get('letter_closing') ?? defaultLetterClosing,
      'headerImageMime': get('letter_header_image_mime'),
      'headerImageBase64': get('letter_header_image'),
      'logoImageMime': get('letter_logo_mime'),
      'logoImageBase64': get('letter_logo'),
      // Print options (the Writer may change these too).
      'fontSize': int.tryParse(get('letter_font_size') ?? '') ?? 16,
      'plainTop': int.tryParse(get('letter_plain_top') ?? '') ?? 45,
      'printWriter': get('letter_print_writer') != '0',
      // 1.17.0: the stamp printed over the signature, the QR check code
      // shown by default, and the line spacing (narrow / normal / wide).
      'stampImageMime': get('letter_stamp_mime'),
      'stampImageBase64': get('letter_stamp'),
      'qrDefault': get('letter_qr') == '1',
      'lineSpacing': get('letter_line_spacing') ?? 'normal',
      // 1.18.0: the letters' font, Amiri (the letters program's) or Noto.
      'fontName': get('letter_font') ?? 'amiri',
    };
  }

  router.get('/letters', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Writer'].contains(user.role)) return forbidden();
    return Response.ok(jsonEncode(lettersJson()), headers: _json);
  });

  router.put('/letters', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (!['Admin', 'Writer'].contains(user.role)) return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    // The Writer changes only the print options; the letterhead, the
    // signature and the footer are Admin's.
    const printOptions = {'fontSize', 'plainTop', 'printWriter', 'qrDefault', 'lineSpacing', 'fontName'};
    if (user.role == 'Writer' && body.keys.any((k) => !printOptions.contains(k))) return forbidden();
    final size = body['fontSize'];
    if (size != null && (size is! int || size < 10 || size > 24)) {
      return badRequest('The font size must be 10 to 24', code: 'invalid_input');
    }
    final top = body['plainTop'];
    if (top != null && (top is! int || top < 0 || top > 120)) {
      return badRequest('The top margin must be 0 to 120 mm', code: 'invalid_input');
    }
    if (body.containsKey('qrDefault') && body['qrDefault'] is! bool) {
      return badRequest('qrDefault must be true or false', code: 'invalid_input');
    }
    final spacing = body['lineSpacing'];
    if (spacing != null && !const ['narrow', 'normal', 'wide'].contains(spacing)) {
      return badRequest('lineSpacing must be narrow, normal or wide', code: 'invalid_input');
    }
    final fontName = body['fontName'];
    if (fontName != null && !const ['amiri', 'noto'].contains(fontName)) {
      return badRequest('fontName must be amiri or noto', code: 'invalid_input');
    }
    if (fontName is String) put('letter_font', fontName);
    if (body['qrDefault'] is bool) put('letter_qr', body['qrDefault'] == true ? '1' : '0');
    if (spacing is String) put('letter_line_spacing', spacing);
    if (body.containsKey('printWriter') && body['printWriter'] is! bool) {
      return badRequest('printWriter must be true or false', code: 'invalid_input');
    }
    for (final (k, max) in [('topLine', 200), ('org', 200), ('dept', 200), ('contact', 600), ('closing', 300)]) {
      final v = body[k];
      if (v != null && (v is! String || v.trim().length > max)) {
        return badRequest('$k is too long', code: 'invalid_input');
      }
    }
    if (size is int) put('letter_font_size', '$size');
    if (top is int) put('letter_plain_top', '$top');
    if (body['printWriter'] is bool) put('letter_print_writer', body['printWriter'] == true ? '1' : '0');
    for (final (k, key) in [('topLine', 'letter_top'), ('org', 'letter_org'), ('dept', 'letter_dept'), //
      ('contact', 'letter_contact'), ('closing', 'letter_closing')]) {
      if (body[k] is String) put(key, (body[k] as String).trim());
    }
    final lines = body['signatureLines'];
    if (lines != null) {
      if (lines is! List || lines.length > 4 || lines.any((l) => l is! String || l.trim().length > 120)) {
        return badRequest('Up to 4 signature lines of 120 characters', code: 'signature_invalid');
      }
    }
    final slogan = body['slogan'];
    if (slogan != null && (slogan is! String || slogan.trim().length > 300)) {
      return badRequest('The slogan must be up to 300 characters', code: 'footer_invalid');
    }
    if (lines is List) put('letter_signature', jsonEncode([for (final l in lines) (l as String).trim()]));
    if (slogan is String) put('letter_slogan', slogan.trim());
    return Response.ok(jsonEncode(lettersJson()), headers: _json);
  });

  router.put('/letters/footer-image', (Request request) async {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    final body = jsonDecode(await request.readAsString()) as Map;
    final mime = body['mime'] as String? ?? '';
    final data = body['dataBase64'] as String? ?? '';
    if (!_logoMimes.contains(mime)) return badRequest('The image must be PNG or JPEG', code: 'logo_invalid');
    final List<int> bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      return badRequest('Image data is not valid base64', code: 'logo_invalid');
    }
    if (bytes.isEmpty) return badRequest('The image is empty', code: 'logo_invalid');
    if (bytes.length > maxLogoBytes) {
      return badRequest('The image is too large (max ${maxLogoBytes ~/ 1024} KB)',
          code: 'logo_too_large', params: {'kb': maxLogoBytes ~/ 1024});
    }
    put('letter_footer_image_mime', mime);
    put('letter_footer_image', data);
    return Response.ok(jsonEncode(lettersJson()), headers: _json);
  });

  // 1.13.0: the letterhead image (replaces the text letterhead) and the
  // letters' own logo (else the hospital's).
  for (final (path, key) in [
    ('header-image', 'letter_header_image'),
    ('logo-image', 'letter_logo'),
    // 1.17.0: the stamp (ختم) printed over the signature.
    ('stamp-image', 'letter_stamp'),
  ]) {
    router.put('/letters/$path', (Request request) async {
      final user = request.context['user'] as AppUser?;
      if (user == null) return unauthorized();
      if (user.role != 'Admin') return forbidden();
      final body = jsonDecode(await request.readAsString()) as Map;
      final mime = body['mime'] as String? ?? '';
      final data = body['dataBase64'] as String? ?? '';
      if (!_logoMimes.contains(mime)) return badRequest('The image must be PNG or JPEG', code: 'logo_invalid');
      final List<int> bytes;
      try {
        bytes = base64Decode(data);
      } on FormatException {
        return badRequest('Image data is not valid base64', code: 'logo_invalid');
      }
      if (bytes.isEmpty) return badRequest('The image is empty', code: 'logo_invalid');
      if (bytes.length > maxLogoBytes) {
        return badRequest('The image is too large (max ${maxLogoBytes ~/ 1024} KB)',
            code: 'logo_too_large', params: {'kb': maxLogoBytes ~/ 1024});
      }
      put('${key}_mime', mime);
      put(key, data);
      return Response.ok(jsonEncode(lettersJson()), headers: _json);
    });
    router.delete('/letters/$path', (Request request) {
      final user = request.context['user'] as AppUser?;
      if (user == null) return unauthorized();
      if (user.role != 'Admin') return forbidden();
      put('${key}_mime', null);
      put(key, null);
      return Response.ok(jsonEncode(lettersJson()), headers: _json);
    });
  }

  router.delete('/letters/footer-image', (Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    put('letter_footer_image_mime', null);
    put('letter_footer_image', null);
    return Response.ok(jsonEncode(lettersJson()), headers: _json);
  });

  Map<String, dynamic> retentionJson() => {
        'rules': [
          for (final r in Retention.rules)
            {'key': r.key, 'days': Retention.days(db, r), 'defaultDays': r.defaultDays},
        ],
        'lastRun': Retention.lastRun(db),
      };

  Response? adminOnly(Request request) {
    final user = request.context['user'] as AppUser?;
    if (user == null) return unauthorized();
    if (user.role != 'Admin') return forbidden();
    return null;
  }

  router.get('/retention', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    return Response.ok(jsonEncode(retentionJson()), headers: _json);
  });

  router.put('/retention', (Request request) async {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    final body = jsonDecode(await request.readAsString());
    if (body is! Map) return badRequest('Send the settings as an object', code: 'invalid_input');
    // Check everything first, so a bad value changes nothing.
    final changes = <(RetentionRule, int)>[];
    for (final MapEntry(:key, :value) in body.entries) {
      final rule = Retention.rule('$key');
      if (rule == null) return badRequest('Unknown setting $key', code: 'invalid_input');
      if (value is! int || value < 0 || value > Retention.maxDays) {
        return apiError(400, 'invalid_days', 'Days must be a whole number from 0 to ${Retention.maxDays}',
            {'max': Retention.maxDays});
      }
      changes.add((rule, value));
    }
    for (final (rule, days) in changes) {
      Retention.setDays(db, rule, days);
    }
    return Response.ok(jsonEncode(retentionJson()), headers: _json);
  });

  router.post('/retention/run', (Request request) {
    final denied = adminOnly(request);
    if (denied != null) return denied;
    Retention.run(db);
    return Response.ok(jsonEncode(retentionJson()), headers: _json);
  });

  return router;
}

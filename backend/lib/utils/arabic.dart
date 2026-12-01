/// Arabic text as people search it (1.27.0, the letters program v4):
/// lower case, no diacritics or tatweel, أ/إ/آ/ٱ = ا, ة = ه, ى = ي,
/// ؤ = و, ئ = ي, Arabic and Persian digits = 0-9, single spaces.
String normalizeArabic(String v) {
  final out = StringBuffer();
  var space = false;
  for (final rune in v.toLowerCase().runes) {
    var c = rune;
    if ((c >= 0x064B && c <= 0x065F) || c == 0x0670 || c == 0x0640) continue; // diacritics, tatweel
    if (c == 0x0623 || c == 0x0625 || c == 0x0622 || c == 0x0671) c = 0x0627; // أ إ آ ٱ → ا
    if (c == 0x0629) c = 0x0647; // ة → ه
    if (c == 0x0649 || c == 0x0626) c = 0x064A; // ى ئ → ي
    if (c == 0x0624) c = 0x0648; // ؤ → و
    if (c >= 0x0660 && c <= 0x0669) c = 0x30 + c - 0x0660; // ٠-٩
    if (c >= 0x06F0 && c <= 0x06F9) c = 0x30 + c - 0x06F0; // ۰-۹
    final isSpace = c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0xA0;
    if (isSpace) {
      if (!space) out.write(' ');
      space = true;
      continue;
    }
    space = false;
    out.writeCharCode(c);
  }
  return out.toString();
}

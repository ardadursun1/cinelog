/// Turkish-aware and accent-folding search normalization utilities.
///
/// Maps `İ`/`I`/`ı` -> `i`, `Ş`/`ş` -> `s`, `Ğ`/`ğ` -> `g`, `Ü`/`ü` -> `u`,
/// `Ö`/`ö` -> `o`, `Ç`/`ç` -> `c`, and common Latin diacritics (`é`, `á`, `ñ`,
/// `ß`, `æ`, `œ`, etc.) to ASCII equivalents so searches match regardless of
/// locale casing or accent entry.
String normalizeSearchText(String input) {
  if (input.isEmpty) return '';
  final buf = StringBuffer();
  var lastWasSpace = true;

  for (final rune in input.runes) {
    final mapped = _foldRune(rune);
    if (mapped == ' ') {
      if (!lastWasSpace) {
        buf.write(' ');
        lastWasSpace = true;
      }
      continue;
    }
    buf.write(mapped);
    lastWasSpace = false;
  }

  final out = buf.toString();
  return out.endsWith(' ') ? out.substring(0, out.length - 1) : out;
}

/// Stricter title comparison key: folds Turkish/Latin accents, replaces `&`
/// with ` and `, and collapses punctuation into single spaces.
String normalizeTitleKey(String input) {
  if (input.isEmpty) return '';
  final folded = normalizeSearchText(input).replaceAll('&', ' and ');
  return folded
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
}

String _foldRune(int rune) {
  // Handle Turkish dotted/dotless I explicitly before general lowercasing.
  switch (rune) {
    case 0x0130: // İ
    case 0x0131: // ı
    case 0x0049: // I
    case 0x0069: // i
      return 'i';
    case 0x015E: // Ş
    case 0x015F: // ş
      return 's';
    case 0x011E: // Ğ
    case 0x011F: // ğ
      return 'g';
    case 0x00DC: // Ü
    case 0x00FC: // ü
    case 0x00D9: // Ù
    case 0x00DA: // Ú
    case 0x00DB: // Û
    case 0x00F9: // ù
    case 0x00FA: // ú
    case 0x00FB: // û
      return 'u';
    case 0x00D6: // Ö
    case 0x00F6: // ö
    case 0x00D2: // Ò
    case 0x00D3: // Ó
    case 0x00D4: // Ô
    case 0x00D5: // Õ
    case 0x00D8: // Ø
    case 0x00F2: // ò
    case 0x00F3: // ó
    case 0x00F4: // ô
    case 0x00F5: // õ
    case 0x00F8: // ø
      return 'o';
    case 0x00C7: // Ç
    case 0x00E7: // ç
      return 'c';
    case 0x00C0: // À
    case 0x00C1: // Á
    case 0x00C2: // Â
    case 0x00C3: // Ã
    case 0x00C4: // Ä
    case 0x00C5: // Å
    case 0x00E0: // à
    case 0x00E1: // á
    case 0x00E2: // â
    case 0x00E3: // ã
    case 0x00E4: // ä
    case 0x00E5: // å
      return 'a';
    case 0x00C8: // È
    case 0x00C9: // É
    case 0x00CA: // Ê
    case 0x00CB: // Ë
    case 0x00E8: // è
    case 0x00E9: // é
    case 0x00EA: // ê
    case 0x00EB: // ë
      return 'e';
    case 0x00CC: // Ì
    case 0x00CD: // Í
    case 0x00CE: // Î
    case 0x00CF: // Ï
    case 0x00EC: // ì
    case 0x00ED: // í
    case 0x00EE: // î
    case 0x00EF: // ï
      return 'i';
    case 0x00D1: // Ñ
    case 0x00F1: // ñ
      return 'n';
    case 0x00DD: // Ý
    case 0x00FD: // ý
    case 0x00FF: // ÿ
      return 'y';
    case 0x00C6: // Æ
    case 0x00E6: // æ
      return 'ae';
    case 0x0152: // Œ
    case 0x0153: // œ
      return 'oe';
    case 0x00DF: // ß
      return 'ss';
    case 0x0307: // combining dot above (left over from İ in some NFD strings)
      return '';
  }

  final ch = String.fromCharCode(rune);
  if (ch.trim().isEmpty) return ' ';
  return ch.toLowerCase();
}

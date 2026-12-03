import 'dart:convert';

int displayDecimalPlaces = 3;

void setDisplayDecimalPlaces(dynamic value) {
  displayDecimalPlaces = value is int && value >= 0 && value <= 9 ? value : 3;
}

final _decimal = RegExp(r'^(-?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$');
final _tokens = RegExp(r'"(?:\\.|[^"\\])*"|-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?');

// Keep fractional JSON tokens intact until a chart explicitly needs a double.
dynamic decodeApiJson(String source) => jsonDecode(
  source.replaceAllMapped(_tokens, (match) {
    final token = match[0]!;
    return !token.startsWith('"') && token.contains(RegExp('[.eE]'))
        ? '"$token"'
        : token;
  }),
);

String amountText(dynamic value, {bool group = true}) {
  final source = value?.toString() ?? '';
  final match = _decimal.firstMatch(source.replaceAll(',', ''));
  if (match == null) return source;
  final integer = match[2]!, digits = integer + (match[3] ?? '');
  final shift = int.tryParse(match[4] ?? '0');
  if (shift == null || shift.abs() > 308) return source;
  final cut = integer.length + shift + displayDecimalPlaces;
  var scaled = cut <= 0
      ? BigInt.zero
      : BigInt.parse(digits.padRight(cut, '0').substring(0, cut));
  if (cut >= 0 && cut < digits.length && digits.codeUnitAt(cut) >= 53) {
    scaled += BigInt.one;
  }
  final rounded = scaled.toString().padLeft(displayDecimalPlaces + 1, '0');
  final point = rounded.length - displayDecimalPlaces;
  var whole = rounded.substring(0, point);
  if (group) {
    whole = whole.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  }
  final part = rounded.substring(point).replaceFirst(RegExp(r'0+$'), '');
  final sign = scaled == BigInt.zero ? '' : match[1]!;
  return part.isEmpty ? '$sign$whole' : '$sign$whole.$part';
}

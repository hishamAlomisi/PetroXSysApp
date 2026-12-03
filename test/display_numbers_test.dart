import 'package:flutter_test/flutter_test.dart';
import 'package:petrox_app/display_numbers.dart';

void main() {
  test(
    'formats base-ten ties, carries and zeros without losing monetary digits',
    () {
      setDisplayDecimalPlaces(3);
      expect(amountText('600.000000000'), '600');
      expect(amountText('600.250000000'), '600.25');
      expect(amountText('-0.0004'), '0');
      expect(amountText('-0.0005'), '-0.001');
      expect(amountText('999.9995'), '1,000');
      final row = decodeApiJson(
        '{"amount":9007199254740997.1235,"id":10,"note":"0.5000"}',
      );
      expect(row['id'], 10);
      expect(row['note'], '0.5000');
      expect(amountText(row['amount']), '9,007,199,254,740,997.124');
      setDisplayDecimalPlaces(0);
      expect(amountText('600.5'), '601');
      setDisplayDecimalPlaces(9);
      expect(amountText('1e-9'), '0.000000001');
      setDisplayDecimalPlaces(3);
    },
  );
}

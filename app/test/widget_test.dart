import 'package:flutter_test/flutter_test.dart';

import 'package:upsglam/servicios/api.dart';

// Pruebas de las funciones de formato (no necesitan red ni Supabase).
void main() {
  test('formato de miles', () {
    expect(fmtMiles(36000000), '36.000.000');
    expect(fmtMiles(852), '852');
  });

  test('formato de parámetros', () {
    expect(fmtParametros({'k': 9}), '9×9');
    expect(fmtParametros({'intensidad': 0.6}), 'intensidad 0.6');
  });
}

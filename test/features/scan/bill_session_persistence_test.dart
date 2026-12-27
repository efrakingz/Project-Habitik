import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:habitik/features/scan/scan_screen.dart';
import 'package:habitik/core/services/api_client.dart';
import 'package:habitik/core/services/bill_service.dart';
import 'package:habitik/core/services/session_service.dart';
import 'package:habitik/data/models/bill_record.dart';
import 'package:habitik/data/models/user.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class _BillApi implements ApiClient {
  final sent = <String?>[];
  final payloads = <Map<String, dynamic>>[];
  Future<http.Response> Function(String?) fetch = (_) async =>
      http.Response('[]', 200);
  Future<http.Response> Function() submit = () async =>
      http.Response('{"id":123}', 201);

  @override
  Future<http.Response> get(
    String path, {
    bool isRetry = false,
    String? token,
  }) {
    expect(path, '/bills');
    expect(token, isNotEmpty);
    return fetch(token);
  }

  @override
  Future<http.Response> post(
    String path,
    Map<String, dynamic> body, {
    String? token,
    bool isRetry = false,
    bool allowAutoRetry = false,
  }) {
    expect(path, '/bills');
    expect(allowAutoRetry, isFalse);
    expect(isRetry, isFalse);
    payloads.add(body);
    sent.add(token);
    return submit();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BillRecord _draft({String id = 'draft'}) => BillRecord.empty.copyWith(
  id: id,
  proveedor: 'Enel Distribución',
  consumo: 42,
  monto: 3000,
  periodoDesde: DateTime(2026, 10, 1),
  periodoHasta: DateTime(2026, 10, 31),
  fechaVencimiento: DateTime(2026, 11, 15),
  documentName: 'fixture.pdf',
  documentType: 'pdf',
  hasDocumentBackup: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _BillApi api;
  late BillService service;
  final session = SessionService();
  const legacyKey = 'habitik_bills_history';
  final legacy = jsonEncode([_draft(id: 'unknown-owner').toJson()]);

  Future<void> login(String id) => session.saveSession(
    token: 'test-$id',
    profile: UserProfile(id: id, nombre: 'Cuenta de prueba'),
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({legacyKey: legacy});
    await session.init();
    await login('A');
    api = _BillApi();
    service = BillService.testing(api);
  });

  tearDown(() => service.dispose());

  test(
    '201 con ID confirma, conserva el documento y deduplica el GET',
    () async {
      final result = await service.registerBill(_draft());
      expect(result.syncStatus, BillSyncStatus.confirmed);
      expect(result.serverId, '123');
      expect(result.documentName, 'fixture.pdf');
      api.fetch = (_) async => http.Response('[{"id":123}]', 200);
      expect(await service.loadBills(), hasLength(1));
      expect(api.sent, ['test-A']);
      expect(api.payloads.single, _draft().toBackendPayload());
    },
  );

  for (final (name, response, expected) in [
    (
      'rechazo HTTP 422',
      () async => throw ServerException('inválida', statusCode: 422),
      BillSyncStatus.local,
    ),
    (
      'HTTP 500',
      () async => throw ServerException('fallo', statusCode: 500),
      BillSyncStatus.uncertain,
    ),
    (
      'timeout',
      () async => throw NetworkTimeoutException('timeout'),
      BillSyncStatus.uncertain,
    ),
    (
      'conexión interrumpida',
      () async => throw NetworkConnectionException('interrumpida'),
      BillSyncStatus.uncertain,
    ),
    (
      'conexión rechazada antes del envío',
      () async => throw NetworkConnectionException(
        'sin red',
        isDefinitelyNotSent: true,
      ),
      BillSyncStatus.local,
    ),
    (
      'respuesta sin identificador',
      () async => http.Response('{"ok":true}', 200),
      BillSyncStatus.uncertain,
    ),
    (
      'respuesta con error explícito',
      () async => http.Response('{"id":"123","success":false}', 201),
      BillSyncStatus.uncertain,
    ),
  ]) {
    test('$name preserva el registro y su estado al recargar', () async {
      api.submit = response;
      final result = await service.registerBill(_draft());
      expect(result.syncStatus, expected);
      expect((await service.loadBills()).single.syncStatus, expected);
      expect(result.serverId, isNull);
      expect(api.sent, ['test-A']);
    });
  }

  test(
    'impide otro POST concurrente o posterior con la misma boleta incierta',
    () async {
      final started = Completer<void>();
      final pending = Completer<http.Response>();
      api.submit = () {
        started.complete();
        return pending.future;
      };
      final first = service.registerBill(_draft());
      await started.future;
      final duplicate = await service.registerBill(_draft(id: 'new-draft'));
      expect(duplicate.id, 'draft');
      expect(duplicate.syncStatus, BillSyncStatus.uncertain);
      pending.completeError(NetworkTimeoutException('timeout'));
      await first;
      final reopened = BillService.testing(api);
      addTearDown(reopened.dispose);
      expect((await reopened.registerBill(_draft(id: 'another'))).id, 'draft');
      expect(api.sent, ['test-A']);
      expect(await reopened.loadBills(), hasLength(1));
    },
  );

  test(
    'A, cierre, B y retorno a A aíslan memoria, caché y datos legados',
    () async {
      api.submit = () async => throw NetworkConnectionException(
        'sin red',
        isDefinitelyNotSent: true,
      );
      await service.registerBill(_draft(id: 'account-A'));
      final closing = session.clearSession();
      expect(service.bills, isEmpty);
      await closing;
      expect(await service.loadBills(), isEmpty);
      await expectLater(service.registerBill(_draft()), throwsStateError);

      await login('B');
      expect(await service.loadBills(), isEmpty);
      await service.registerBill(_draft(id: 'account-B'));
      expect(service.bills.single.id, 'account-B');
      await session.clearSession();
      await login('A');
      expect((await service.loadBills()).single.id, 'account-A');
      expect(
        (await SharedPreferences.getInstance()).getString(legacyKey),
        legacy,
      );
      expect(api.sent, ['test-A', 'test-B']);
    },
  );

  test('una respuesta tardía de A no aparece en la sesión B', () async {
    final getA = Completer<http.Response>();
    final getStarted = Completer<void>();
    api.fetch = (token) {
      if (token == 'test-A') {
        if (!getStarted.isCompleted) getStarted.complete();
        return getA.future;
      }
      return Future.value(http.Response('[]', 200));
    };
    final postA = Completer<http.Response>();
    final postStarted = Completer<void>();
    api.submit = () {
      postStarted.complete();
      return postA.future;
    };
    final loading = service.loadBills();
    final sending = service.registerBill(_draft(id: 'account-A'));
    await Future.wait([getStarted.future, postStarted.future]);
    await session.clearSession();
    await login('B');
    getA.complete(http.Response('[{"id":"private-A"}]', 200));
    postA.complete(http.Response('{"id":"saved-A"}', 201));
    expect(await loading, isEmpty);
    expect((await sending).syncStatus, BillSyncStatus.confirmed);
    expect(await service.loadBills(), isEmpty);
    await session.clearSession();
    await login('A');
    api.fetch = (_) async => http.Response('[]', 200);
    expect((await service.loadBills()).single.serverId, 'saved-A');
  });

  test(
    'valida consumo, monto y orden de fechas antes de escribir o enviar',
    () async {
      for (final bill in [
        _draft().copyWith(consumo: double.nan),
        _draft().copyWith(consumo: -1),
        _draft().copyWith(monto: 0),
        _draft().copyWith(periodoHasta: DateTime(2026, 9, 30)),
      ]) {
        await expectLater(service.registerBill(bill), throwsFormatException);
      }
      expect(await service.loadBills(), isEmpty);
      expect(api.sent, isEmpty);
    },
  );

  for (final status in BillSyncStatus.values) {
    testWidgets('Formulario manual muestra el aviso de ${status.name}', (
      tester,
    ) async {
      api.submit = switch (status) {
        BillSyncStatus.confirmed => () async => http.Response(
          '{"id":"remote-id"}',
          201,
        ),
        BillSyncStatus.local => () async => throw NetworkConnectionException(
          'sin red',
          isDefinitelyNotSent: true,
        ),
        BillSyncStatus.uncertain => () async => throw NetworkTimeoutException(
          'timeout',
        ),
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ScanScreen(billService: service)),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('Ingresar manual'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final consumption = find.byKey(const Key('bill_consumption_input'));
      final amount = find.byKey(const Key('bill_amount_input'));
      final confirm = find.byKey(const Key('bill_confirm_button'));
      await tester.ensureVisible(consumption);
      await tester.enterText(consumption, '42');
      await tester.ensureVisible(amount);
      await tester.enterText(amount, '3000');
      await tester.ensureVisible(confirm);
      await tester.tap(confirm);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final notice = find.descendant(
        of: find.byType(SnackBar),
        matching: find.text(status.message),
      );
      expect(
        notice,
        findsOneWidget,
        reason:
            'POST: ${api.sent.length}, guardadas: ${service.bills.length}, avisos: ${tester.widgetList<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text))).map((text) => text.data).join(" / ")}',
      );
      expect(service.bills.single.syncStatus, status);
      expect(api.sent, ['test-A']);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 7));
    });
  }
}

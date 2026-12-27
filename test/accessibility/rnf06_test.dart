import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:habitik/core/constants/nav_items.dart';
import 'package:habitik/core/theme/theme.dart';
import 'package:habitik/data/models/user.dart';
import 'package:habitik/data/models/bill_record.dart';
import 'package:habitik/features/scan/widgets/bill_form_view.dart';
import 'package:habitik/data/models/achievement.dart';
import 'package:habitik/features/challenges/services/challenge_sync_service.dart';
import 'package:habitik/features/challenges/widgets/challenge_sync_card.dart';
import 'package:habitik/features/onboarding/widgets/onboarding_progress_header.dart';
import 'package:habitik/features/profile/trophy_showcase_screen.dart';
import 'package:habitik/shared/widgets/buttons/buttons.dart';
import 'package:habitik/shared/widgets/feedback/error_view.dart';
import 'package:habitik/shared/widgets/modals/confirm_dialog.dart';

void main() {
  Future<void> render(WidgetTester tester, Widget body, double scale) async {
    tester.view.physicalSize = const Size(320, 560);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Scaffold(body: body),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }

  void expectTarget(WidgetTester tester, Finder finder) {
    final size = tester.getSize(finder);
    expect(size.width, greaterThanOrEqualTo(48));
    expect(size.height, greaterThanOrEqualTo(48));
  }

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets('Sincronización a ${scale}x conserva acciones y se adapta', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();

      var status = ChallengeSyncStatus.notSent;
      var submitting = false;
      var retries = 0;
      var exits = 0;
      late StateSetter change;
      await render(
        tester,
        SingleChildScrollView(
          child: StatefulBuilder(
            builder: (context, setState) {
              change = setState;
              return ChallengeSyncCard(
                syncResult: ChallengeSyncResult(
                  status: status,
                  xpGanada: 1234,
                  monedasGanadas: 1234,
                ),
                isSubmitting: submitting,
                onRetry: () {
                  retries++;
                  change(() => submitting = true);
                },
                onSafeExit: () => exits++,
                onExitWithoutSaving: () => exits++,
              );
            },
          ),
        ),
        scale,
      );

      final retry = find.widgetWithText(FilledButton, 'Reintentar conexión');
      await tester.ensureVisible(retry);
      await tester.pump();
      expectTarget(tester, retry);
      expect(find.bySemanticsLabel('Reintentar conexión'), findsOneWidget);
      await tester.tapAt(
        tester.getRect(retry).bottomCenter - const Offset(0, 2),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(retries, 1);
      expect(retry, findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      change(() {
        status = ChallengeSyncStatus.uncertain;
        submitting = false;
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expectTarget(
        tester,
        find.widgetWithText(FilledButton, 'Consultar perfil en servidor'),
      );
      final exit = find.widgetWithText(TextButton, 'Volver al mapa de retos');
      expectTarget(tester, exit);
      await tester.ensureVisible(exit);
      await tester.tap(exit);
      expect(exits, 1);

      change(() => status = ChallengeSyncStatus.confirmed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('+1234 Monedas'), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  testWidgets('Confirmación a 2x permite desplazar y cancelar', (tester) async {
    var cancels = 0;
    var confirms = 0;
    await render(
      tester,
      HabitikConfirmDialog(
        title: 'Confirmar la acción solicitada',
        description: List.filled(
          12,
          'Lee la información antes de continuar.',
        ).join(' '),
        onConfirm: () => confirms++,
        onCancel: () => cancels++,
      ),
      2,
    );
    final cancel = find.widgetWithText(TextButton, 'CANCELAR');
    final confirm = find.widgetWithText(FilledButton, 'CONFIRMAR');
    expectTarget(tester, cancel);
    expectTarget(tester, confirm);
    await tester.ensureVisible(cancel);
    await tester.tap(cancel);
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    expect(cancels, 1);
    expect(confirms, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Navegación y control de icono con objetivo efectivo y semántica',
    (tester) async {
      final semantics = tester.ensureSemantics();

      var nav = -1;
      var backs = 0;
      var infos = 0;
      await render(
        tester,
        Column(
          children: [
            OnboardingProgressHeader(
              currentStep: 1,
              totalSteps: 5,
              onPrev: () => backs++,
            ),
            IconActionButton(
              icon: Icons.info,
              tooltip: 'Información de prueba',
              onTap: () => infos++,
            ),
            BottomNavHabitik(
              currentIndex: 0,
              isJefe: true,
              onTap: (index) => nav = index,
            ),
          ],
        ),
        2,
      );
      final back = find.byTooltip('Volver al paso anterior');
      final info = find.byTooltip('Información de prueba');
      expectTarget(tester, back);
      expectTarget(tester, info);
      await tester.tapAt(tester.getRect(back).centerLeft + const Offset(2, 0));
      await tester.tapAt(tester.getRect(info).centerRight - const Offset(2, 0));
      final home = find.bySemanticsLabel('Inicio');
      final scan = find.bySemanticsLabel('Scan');
      expect(
        tester.getSemantics(home).getSemanticsData().flagsCollection.isSelected,
        Tristate.isTrue,
      );
      final scanBounds = tester.getSemantics(scan).rect;
      expect(scanBounds.width, greaterThanOrEqualTo(48));
      expect(scanBounds.height, greaterThanOrEqualTo(48));
      await tester.tap(find.text('Scan'));
      expect([backs, infos, nav], [1, 1, 2]);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets('La barra inferior no ocupa el cuerpo del Scaffold al 200 %', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var tab = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          extendBody: true,
          body: const Center(child: Text('Contenido')),
          bottomNavigationBar: BottomNavHabitik(
            currentIndex: 0,
            isJefe: true,
            onTap: (index) => tab = index,
          ),
        ),
      ),
    );
    final bar = tester.getRect(find.byType(BottomNavHabitik));
    expect(bar.bottom, 700);
    expect(bar.height, inInclusiveRange(64, 112));
    expect(
      bar.top,
      greaterThan(tester.getBottomLeft(find.text('Contenido')).dy),
    );
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(tab, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Vitrina a 2x conserva el subtítulo y la acción Volver', (
    tester,
  ) async {
    await render(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => TrophyShowcaseScreen(
                user: const UserProfile(id: 'fixture', nombre: 'Prueba'),
                initialBadges: AchievementItem.mockList,
              ),
            ),
          ),
          child: const Text('Abrir vitrina'),
        ),
      ),
      2,
    );
    await tester.tap(find.text('Abrir vitrina'));
    await tester.pumpAndSettle();
    final back = find.byTooltip('Volver');
    expectTarget(tester, back);
    expect(
      find.text('Colecciona medallas por tus hábitos sustentables'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.tapAt(tester.getRect(back).centerLeft + const Offset(2, 0));
    await tester.pumpAndSettle();
    expect(find.text('Abrir vitrina'), findsOneWidget);
  });

  testWidgets('Error compacto muestra todo el mensaje y conserva Reintentar', (
    tester,
  ) async {
    const message =
        'No se pudo abrir el registro. Comprueba los datos, vuelve a conectar y reintenta la operación.';
    var retries = 0;
    await render(
      tester,
      HabitikErrorView.compact(message: message, onRetry: () => retries++),
      2,
    );
    expect(tester.widget<Text>(find.text(message)).maxLines, isNull);
    final retry = find.widgetWithText(TextButton, 'Reintentar');
    expectTarget(tester, retry);
    await tester.tap(retry);
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Botón principal a 2x conserva el texto y desactiva la acción al cargar',
    (tester) async {
      var taps = 0;
      var loading = false;
      late StateSetter change;
      const label = 'Crear cuenta y hogar';
      await render(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            change = setState;
            return PrimaryButton(
              label: label,
              icon: Icons.check_circle_outline_rounded,
              loading: loading,
              onTap: () => taps++,
            );
          },
        ),
        2,
      );
      final button = find.byType(PrimaryButton);
      expectTarget(tester, button);
      await tester.tap(button);
      expect(taps, 1);
      change(() => loading = true);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(button, warnIfMissed: false);
      expect(taps, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Formulario manual a 2x permite alcanzar fechas y cancelar', (
    tester,
  ) async {
    var cancels = 0;
    await render(
      tester,
      SingleChildScrollView(
        child: BillFormView(
          initialData: BillRecord.empty,
          onConfirm: (_) {},
          onCancel: () => cancels++,
        ),
      ),
      2,
    );
    final electricity = find.ancestor(
      of: find.textContaining('Electricidad'),
      matching: find.byType(InkWell),
    );
    final from = find.ancestor(
      of: find.text('Desde'),
      matching: find.byType(InkWell),
    );
    expectTarget(tester, electricity.first);
    expectTarget(tester, from.first);
    final cancel = find.byKey(const Key('bill_cancel_button'));
    await tester.ensureVisible(cancel);
    expectTarget(tester, cancel);
    await tester.tap(cancel);
    expect(cancels, 1);
    expect(tester.takeException(), isNull);
  });

  test('Contraste mínimo de los colores de etiquetas y botones del tema', () {
    double contrast(Color a, Color b) {
      final x = a.computeLuminance();
      final y = b.computeLuminance();
      return x >= y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
    }

    for (final (text, background) in [
      (HabitikColors.textMid, HabitikColors.bgWhite),
      (HabitikColors.green200, HabitikColors.darkCardBg),
      (Colors.white, HabitikColors.green800),
    ]) {
      expect(contrast(text, background), greaterThanOrEqualTo(4.5));
    }
    for (final color in HabitikColors.heroGreen.colors) {
      expect(contrast(Colors.white, color), greaterThanOrEqualTo(4.5));
    }
  });
}

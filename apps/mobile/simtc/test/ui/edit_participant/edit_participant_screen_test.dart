import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/services/api/api_client.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/connectivity_service.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/router.dart';
import 'package:simtc/ui/core/app_localization.dart';
import 'package:simtc/ui/core/form_factor.dart';
import 'package:simtc/ui/core/theme/app_theme.dart';
import 'package:simtc/ui/core/widgets/app_buttons.dart';
import 'package:simtc/ui/edit_participant/edit_participant_screen.dart';

class _MockApiClient extends Mock implements ApiClient {}

class _MockConnectivity extends Mock implements Connectivity {}

void main() {
  late _MockApiClient api;
  late AppDatabase db;
  late ParticipantRepository participantRepository;
  late ConnectivityService connectivity;
  late GoRouter router;
  late Future<Object?> closed;

  const patchPath = '/participants/tp-1';

  setUp(() {
    api = _MockApiClient();
    db = AppDatabase(
      DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true),
    );
    participantRepository = ParticipantRepository(apiClient: api, database: db);
    connectivity = ConnectivityService();
  });

  tearDown(() async {
    await db.close();
    connectivity.dispose();
  });

  Future<void> seed({String? cnhExpiration = '2020-01-10'}) async {
    await db.into(db.sessions).insert(
          SessionsCompanion.insert(
            id: 'sess-1',
            companyName: 'Bracell',
            courseName: 'Direção Defensiva',
            city: 'Itabira',
            state: 'MG',
            status: 'EM_ANDAMENTO',
            cachedAt: DateTime(2026, 9, 12, 7),
          ),
        );
    await db.into(db.participants).insert(
          ParticipantsCompanion.insert(
            id: 'tp-1',
            sessionId: 'sess-1',
            name: 'Ana',
            cpf: '042.118.***-**',
            participationType: 'TEORICA_E_PRATICA',
            status: 'PENDENTE',
            email: const Value('ana@x.com'),
            cnhCategory: const Value('B'),
            cnhExpiration: Value(cnhExpiration),
            cachedAt: DateTime(2026, 9, 12, 7),
          ),
        );
  }

  void patchAnswers({bool documentsCleared = false}) {
    when(() => api.patch<Map<String, dynamic>>(patchPath, data: any(named: 'data')))
        .thenAnswer((_) async => Response<Map<String, dynamic>>(
              requestOptions: RequestOptions(path: patchPath),
              statusCode: 200,
              data: {'id': 'tp-1', 'documentsCleared': documentsCleared},
            ));
  }

  Future<void> goOffline() async {
    final plugin = _MockConnectivity();
    when(plugin.checkConnectivity).thenAnswer((_) async => [ConnectivityResult.none]);
    when(() => plugin.onConnectivityChanged).thenAnswer((_) => const Stream.empty());
    connectivity.dispose();
    connectivity = ConnectivityService(connectivity: plugin);
    await connectivity.initialize();
  }

  Future<void> pumpEdit(
    WidgetTester tester, {
    FormFactor formFactor = FormFactor.phone,
    Size screen = const Size(412, 1400),
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    router = GoRouter(
      initialLocation: '/origem',
      routes: [
        GoRoute(
          path: '/origem',
          builder: (context, state) => const Scaffold(body: Text('origem')),
        ),
        GoRoute(
          path: '/sessions/:sessionId/participants/:participantId/edit',
          builder: (context, state) => EditParticipantScreen(
            sessionId: state.pathParameters['sessionId']!,
            participantId: state.pathParameters['participantId']!,
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<ParticipantRepository>.value(value: participantRepository),
          ChangeNotifierProvider<ConnectivityService>.value(value: connectivity),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light,
          locale: AppLocalization.locale,
          supportedLocales: AppLocalization.supportedLocales,
          localizationsDelegates: AppLocalization.delegates,
          routerConfig: router,
          builder: (context, child) =>
              FormFactorScope(formFactor: formFactor, child: child!),
        ),
      ),
    );
    closed = router.push<Object?>(AppRoutes.editParticipant('sess-1', 'tp-1'));
    await tester.pumpAndSettle();
  }

  Finder field(String key) => find.descendant(
        of: find.byKey(Key(key)),
        matching: find.byType(TextField),
      );

  VoidCallback? saveAction(WidgetTester tester) => tester
      .widget<AppCtaButton>(find.widgetWithText(AppCtaButton, 'Salvar'))
      .onPressed;

  testWidgets('mostra os dados, o CPF só como texto mascarado, e Salvar fechado',
      (tester) async {
    await seed();
    await pumpEdit(tester);

    expect(find.text('042.118.***-**'), findsOneWidget);
    expect(tester.widget<TextField>(field('campo-nome')).controller!.text, 'Ana');
    expect(tester.widget<TextField>(field('campo-email')).controller!.text, 'ana@x.com');
    expect(tester.widget<TextField>(field('campo-cnh-vencimento')).controller!.text,
        '10/01/2020');
    expect(saveAction(tester), isNull, reason: 'nada mudou');
  });

  testWidgets('CNH vencida aparece avisada, sem travar o salvar', (tester) async {
    await seed();
    await pumpEdit(tester);

    expect(find.text('CNH vencida.'), findsOneWidget);

    await tester.enterText(field('campo-nome'), 'Ana Paula');
    await tester.pump();
    expect(saveAction(tester), isNotNull);
  });

  testWidgets('corrigir a validade: manda o PATCH, fecha com true e avisa', (tester) async {
    await seed();
    patchAnswers();
    await pumpEdit(tester);

    await tester.enterText(field('campo-cnh-vencimento'), '12032027');
    await tester.pump();
    expect(find.text('CNH vencida.'), findsNothing);
    await tester.tap(find.widgetWithText(AppCtaButton, 'Salvar'));
    await tester.pumpAndSettle();

    final sent = verify(() => api.patch<Map<String, dynamic>>(patchPath,
        data: captureAny(named: 'data'))).captured.single as Map;
    expect(sent['cnhExpiration'], '2027-03-12');
    expect(sent['name'], 'Ana');
    expect(await closed, true);
    expect(find.text('Dados atualizados.'), findsOneWidget);
  });

  testWidgets('quando o servidor apagou os documentos, o aviso diz para gerar de novo',
      (tester) async {
    await seed();
    patchAnswers(documentsCleared: true);
    await pumpEdit(tester);

    await tester.enterText(field('campo-nome'), 'Ana Paula');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppCtaButton, 'Salvar'));
    await tester.pumpAndSettle();

    expect(
      find.text('Dados atualizados. Certificado e relatório apagados; gere de '
          'novo no painel.'),
      findsOneWidget,
    );
  });

  testWidgets('sem internet: avisa, Salvar fechado e nada é enviado', (tester) async {
    await seed();
    await goOffline();
    await pumpEdit(tester);

    await tester.enterText(field('campo-nome'), 'Ana Paula');
    await tester.pump();

    expect(find.textContaining('Sem conexão'), findsOneWidget);
    expect(saveAction(tester), isNull);
    verifyNever(() => api.patch<Map<String, dynamic>>(any(), data: any(named: 'data')));
  });

  testWidgets('recusa do servidor: a tela fica aberta com a mensagem', (tester) async {
    await seed();
    when(() => api.patch<Map<String, dynamic>>(patchPath, data: any(named: 'data')))
        .thenThrow(const ApiException(message: 'E-mail inválido', statusCode: 400));
    await pumpEdit(tester);

    await tester.enterText(field('campo-nome'), 'Ana Paula');
    await tester.pump();
    await tester.tap(find.widgetWithText(AppCtaButton, 'Salvar'));
    await tester.pumpAndSettle();

    expect(find.text('E-mail inválido'), findsOneWidget);
    expect(find.byType(EditParticipantScreen), findsOneWidget);
  });

  testWidgets('no tablet abre como janela, com os mesmos campos', (tester) async {
    await seed();
    await pumpEdit(tester,
        formFactor: FormFactor.tablet, screen: const Size(1024, 768));

    expect(find.byKey(const Key('campo-nome')), findsOneWidget);
    expect(find.byKey(const Key('campo-cnh-categoria')), findsOneWidget);
  });
}

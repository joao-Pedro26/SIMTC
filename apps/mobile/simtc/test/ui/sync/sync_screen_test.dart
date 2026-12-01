import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:simtc/data/models/auth_user.dart';
import 'package:simtc/data/repositories/auth_repository.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/services/assessment_sync_service.dart';
import 'package:simtc/data/services/connectivity_service.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/router.dart';
import 'package:simtc/ui/core/form_factor.dart';
import 'package:simtc/ui/core/theme/app_typography.dart';
import 'package:simtc/ui/core/widgets/pill_nav_bar.dart';
import 'package:simtc/ui/core/widgets/app_buttons.dart';
import 'package:simtc/ui/sync/sync_screen.dart';

import '../../support/a11y.dart';
import '../../support/fake_assessment_sync_service.dart';

class _MockConnectivity extends Mock implements Connectivity {}

class _MockParticipantRepository extends Mock implements ParticipantRepository {}

class _MockAuthRepository extends Mock implements AuthRepository {}

void main() {
  late ConnectivityService connectivity;
  late FakeAssessmentSyncService sync;
  late _MockParticipantRepository participants;
  late _MockAuthRepository auth;
  late StreamController<List<OfflineAssignment>> assignmentsStream;
  final agora = DateTime(2026, 9, 29, 9);

  setUp(() {
    connectivity = ConnectivityService();
    participants = _MockParticipantRepository();
    auth = _MockAuthRepository();
    assignmentsStream = StreamController<List<OfflineAssignment>>.broadcast();
    when(() => auth.currentUser).thenReturn(const AuthUser(
      id: 'u1',
      name: 'Carla Souza',
      email: 'carla@simtc.com.br',
      role: AppUserRole.consultant,
      consultantId: 'c-eu',
    ));
    when(() => participants.watchOfflineAssignments('u1'))
        .thenAnswer((_) => assignmentsStream.stream);
    when(() => participants.dismissRefusedAssignment(any()))
        .thenAnswer((_) async {});
  });
  tearDown(() {
    connectivity.dispose();
    assignmentsStream.close();
  });

  Future<void> goOffline() async {
    final plugin = _MockConnectivity();
    when(plugin.checkConnectivity)
        .thenAnswer((_) async => [ConnectivityResult.none]);
    when(() => plugin.onConnectivityChanged)
        .thenAnswer((_) => const Stream.empty());
    connectivity.dispose();
    connectivity = ConnectivityService(connectivity: plugin);
    await connectivity.initialize();
  }

  /// A aba aberta pela rota real, com a Home atrás dela no go_router.
  Future<void> pump(
    WidgetTester tester, {
    List<LocalAssessment> queue = const [],
    Set<String> sendingIds = const {},
    DateTime? lastSyncedAt,
    bool waitingForCatalog = false,
    bool hasPendingAssignments = false,
    List<OfflineAssignment> assignments = const [],
    Size size = const Size(420, 1600),
    FormFactor formFactor = FormFactor.phone,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    sync = FakeAssessmentSyncService(
      queue: queue,
      sendingIds: sendingIds,
      lastSyncedAt: lastSyncedAt,
      waitingForCatalog: waitingForCatalog,
      hasPendingAssignments: hasPendingAssignments,
    );
    final router = GoRouter(
      initialLocation: AppRoutes.sync,
      routes: [
        GoRoute(
          path: AppRoutes.home,
          builder: (context, state) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: AppRoutes.sync,
          builder: (context, state) => SyncScreen(clock: () => agora),
        ),
        GoRoute(
          path: '/sessions/:sessionId',
          builder: (context, state) =>
              Scaffold(body: Text('detalhe ${state.uri}')),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AssessmentSyncService>.value(value: sync),
          ChangeNotifierProvider<ConnectivityService>.value(value: connectivity),
          Provider<ParticipantRepository>.value(value: participants),
          ChangeNotifierProvider<AuthRepository>.value(value: auth),
        ],
        child: FormFactorScope(
          formFactor: formFactor,
          child: MaterialApp.router(routerConfig: router),
        ),
      ),
    );
    await tester.pump();
    assignmentsStream.add(assignments);
    await tester.pump();
    await tester.pump();
  }

  List<LocalAssessment> filaDoCanvas() => [
        queuedAssessment(
          '1',
          participantName: 'Ana Paula Ribeiro',
          score: 86.6667,
          endTime: DateTime(2026, 9, 29, 8, 41),
        ),
        queuedAssessment(
          '2',
          participantName: 'Rodrigo Tavares',
          status: LocalSyncStatus.error,
          lastAttemptAt: DateTime(2026, 9, 29, 7, 58),
          lastError: 'tempo esgotado',
        ),
      ];

  testWidgets('tudo o que se toca tem 48 e rótulo (Fase 8C)', (tester) async {
    await pump(tester, queue: filaDoCanvas());

    await expectAccessibleTargets(tester);
  });

  group('reservas offline (atribuições aguardando internet)', () {
    testWidgets('sem reservas, a seção não aparece e o vazio segue como hoje',
        (tester) async {
      await pump(tester);

      expect(find.text('Atribuições aguardando internet'), findsNothing);
      expect(find.text('Atribuições recusadas'), findsNothing);
      expect(find.text('Nenhuma avaliação na fila'), findsOneWidget);
    });

    testWidgets(
        'pendente: nome e "aguardando", e a aba não diz que tudo chegou ao '
        'servidor', (tester) async {
      await pump(
        tester,
        hasPendingAssignments: true,
        assignments: [offlineAssignment('tp-1', participantName: 'Ana Paula Ribeiro')],
      );

      expect(find.text('Atribuições aguardando internet'), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.text('Aguardando'), findsOneWidget);
      expect(find.byKey(const Key('sync-empty')), findsNothing);
      expect(find.textContaining('Tudo o que você confirmou'), findsNothing);
      // "Sincronizar agora" adianta o envio das reservas também.
      final button = tester.widget<AppCtaButton>(
          find.widgetWithText(AppCtaButton, 'Sincronizar agora'));
      expect(button.onPressed, isNotNull);
    });

    testWidgets('recusada: nome, motivo por código e "OK" que a apaga',
        (tester) async {
      await pump(
        tester,
        assignments: [
          offlineAssignment('tp-1',
              participantName: 'Ana Paula Ribeiro',
              status: OfflineAssignmentStatus.refused,
              refusalCode: 'ALREADY_ASSESSED'),
        ],
      );

      expect(find.text('Atribuições recusadas'), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(
        find.text('Recusada: o participante foi avaliado por outro consultor'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sync-empty')), findsNothing);

      await tester.tap(find.text('OK'));
      await tester.pump();

      verify(() => participants.dismissRefusedAssignment('tp-1')).called(1);
    });

    testWidgets('as reservas aparecem junto com as avaliações da fila',
        (tester) async {
      await pump(
        tester,
        queue: filaDoCanvas(),
        hasPendingAssignments: true,
        assignments: [offlineAssignment('tp-9', participantName: 'Marcos Alves')],
      );

      expect(find.text('Pendentes'), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.text('Marcos Alves'), findsOneWidget);
    });
  });

  group('"Tentar novamente" e "Descartar" (Fase 8C)', () {
    LocalAssessment refused() => queuedAssessment(
          '3',
          participantName: 'Marcos Vinícius Alves',
          status: LocalSyncStatus.error,
          lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
          lastError: SendFailure.refused,
        );

    testWidgets('no celular, um embaixo do outro, na largura inteira e com o '
        'texto numa linha', (tester) async {
      await pump(tester, queue: [refused()], size: const Size(412, 1600));

      final retry = tester.getRect(find.widgetWithText(OutlinedButton, 'Tentar novamente'));
      final discard = tester.getRect(find.widgetWithText(OutlinedButton, 'Descartar'));
      expect(discard.top, retry.bottom + 8);
      expect(retry.width, discard.width);
      expect(retry.left, discard.left);
      expect(tester.getSize(find.text('Tentar novamente')).height,
          lessThan(2 * 14), reason: 'uma linha só');
    });

    testWidgets('com largura (o tablet), lado a lado', (tester) async {
      await pump(
        tester,
        queue: [refused()],
        size: const Size(1280, 800),
        formFactor: FormFactor.tablet,
      );

      final retry = tester.getRect(find.widgetWithText(OutlinedButton, 'Tentar novamente'));
      final discard = tester.getRect(find.widgetWithText(OutlinedButton, 'Descartar'));
      expect(discard.top, retry.top);
      expect(discard.left, retry.right + 8);
    });
  });

  testWidgets(
      'item recusado pelo servidor: "Descartar" pede confirmação e tira a '
      'avaliação da fila', (tester) async {
    final refused = queuedAssessment(
      '3',
      participantName: 'Marcos Vinícius Alves',
      status: LocalSyncStatus.error,
      lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
      lastError: SendFailure.refused,
    );
    await pump(tester, queue: [refused]);

    expect(find.text('Tentar novamente'), findsOneWidget);
    await tester.tap(find.text('Descartar'));
    await tester.pumpAndSettle();
    expect(find.text('Descartar a avaliação?'), findsOneWidget);
    expect(
      find.text('A avaliação de Marcos Vinícius Alves não foi aceita pelo '
          'servidor e será apagada deste aparelho.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(sync.discardCalls, isEmpty);

    await tester.tap(find.text('Descartar'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Descartar'));
    await tester.pumpAndSettle();

    expect(sync.discardCalls, [refused.id]);
    expect(find.text('Marcos Vinícius Alves'), findsNothing);
  });

  testWidgets(
      'recusada por o participante não estar mais com o consultor: a linha diz '
      'o motivo e tem o "Descartar"', (tester) async {
    final released = queuedAssessment(
      '3',
      participantName: 'Marcos Vinícius Alves',
      status: LocalSyncStatus.error,
      lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
      lastError: SendFailure.notAssigned,
    );
    await pump(tester, queue: [released]);

    expect(
      find.text('Falhou às 08:05 · o participante não está mais com você'),
      findsOneWidget,
    );
    expect(find.text('Tentar novamente'), findsOneWidget);

    await tester.tap(find.text('Descartar'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Descartar'));
    await tester.pumpAndSettle();

    expect(sync.discardCalls, [released.id]);
    expect(find.text('Marcos Vinícius Alves'), findsNothing);
  });

  group('"Descartar" que não descarta', () {
    const notDiscarded = 'Não foi possível descartar. Tente de novo.';

    /// A aba com um item recusado, e o "Descartar" dele já confirmado.
    Future<LocalAssessment> confirmDiscard(
      WidgetTester tester, {
      required void Function() arrange,
    }) async {
      final refused = queuedAssessment(
        '3',
        participantName: 'Marcos Vinícius Alves',
        status: LocalSyncStatus.error,
        lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
        lastError: SendFailure.refused,
      );
      await pump(tester, queue: [refused]);
      arrange();

      await tester.tap(find.text('Descartar'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Descartar'));
      await tester.pumpAndSettle();
      return refused;
    }

    testWidgets(
        'o serviço não apagou (deixou de ser recusa, ou há envio no ar): avisa, '
        'e o item continua na fila', (tester) async {
      final refused = await confirmDiscard(
        tester,
        arrange: () => sync.discardResult = false,
      );

      expect(sync.discardCalls, [refused.id]);
      expect(find.text(notDiscarded), findsOneWidget);
      expect(find.text('Marcos Vinícius Alves'), findsOneWidget);
    });

    testWidgets(
        'a avaliação foi reenviada e aceita com o diálogo aberto: o aviso diz '
        'que não há o que descartar (Fase 8C)', (tester) async {
      await confirmDiscard(
        tester,
        arrange: () {
          sync.discardResult = false;
          sync.queueAfterRefusal = const [];
        },
      );

      expect(
        find.text('Esta avaliação já foi aceita pelo servidor; não há o que '
            'descartar.'),
        findsOneWidget,
      );
      expect(find.text(notDiscarded), findsNothing);
    });

    testWidgets('o descarte deu erro: o mesmo aviso, e o item continua na fila',
        (tester) async {
      final refused = await confirmDiscard(
        tester,
        arrange: () => sync.discardError = StateError('banco local indisponível'),
      );

      expect(sync.discardCalls, [refused.id]);
      expect(find.text(notDiscarded), findsOneWidget);
      expect(find.text('Marcos Vinícius Alves'), findsOneWidget);
    });
  });

  testWidgets('falha de rede ou de tempo não tem "Descartar": tenta sozinha',
      (tester) async {
    await pump(tester, queue: filaDoCanvas());

    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.text('Descartar'), findsNothing);
  });

  testWidgets('o erro do envio inteiro não tem "Descartar": tenta sozinha (Fase 8D)',
      (tester) async {
    await pump(tester, queue: [
      queuedAssessment(
        '4',
        participantName: 'Rodrigo Tavares',
        status: LocalSyncStatus.error,
        lastAttemptAt: DateTime(2026, 9, 29, 7, 58),
        lastError: SendFailure.sendFailed,
      ),
    ]);

    expect(find.text('Falhou às 07:58 · erro no envio'), findsOneWidget);
    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.text('Descartar'), findsNothing);
  });

  group('fila esperando o catálogo (Fase 8D)', () {
    const aviso = Key('sync-catalog-notice');

    testWidgets('diz por que a fila não sai, e que sai sozinha', (tester) async {
      await pump(tester, queue: filaDoCanvas(), waitingForCatalog: true);

      expect(find.byKey(aviso), findsOneWidget);
      expect(
        find.text('A fila espera o catálogo de avaliação, apagado do aparelho '
            'pelo "Limpar cache local". Ela sai sozinha quando a aba Sessões '
            'baixar o catálogo de novo.'),
        findsOneWidget,
      );
      // O aviso fica acima da lista de pendentes.
      expect(
        tester.getTopLeft(find.byKey(aviso)).dy,
        lessThan(tester.getTopLeft(find.text('Pendentes')).dy),
      );
    });

    testWidgets('sem rede, vale o cartão de sem conexão', (tester) async {
      await goOffline();
      await pump(tester, queue: filaDoCanvas(), waitingForCatalog: true);

      expect(find.byKey(const Key('sync-offline-card')), findsOneWidget);
      expect(find.byKey(aviso), findsNothing);
    });

    testWidgets('com o catálogo no aparelho, nada a dizer', (tester) async {
      await pump(tester, queue: filaDoCanvas());

      expect(find.byKey(aviso), findsNothing);
    });
  });

  testWidgets(
      'com um envio no ar, o "Descartar" do item recusado fica desabilitado',
      (tester) async {
    final refused = queuedAssessment(
      '3',
      participantName: 'Marcos Vinícius Alves',
      status: LocalSyncStatus.error,
      lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
      lastError: SendFailure.refused,
    );
    await pump(
      tester,
      queue: [queuedAssessment('1', participantName: 'Ana Paula Ribeiro'), refused],
      sendingIds: {'local-1'},
    );

    expect(find.text('Enviando'), findsOneWidget);
    final discard = tester.widget<OutlinedButton>(
      find.ancestor(of: find.text('Descartar'), matching: find.byType(OutlinedButton)),
    );
    expect(discard.onPressed, isNull);
  });

  AppCtaButton syncNowButton(WidgetTester tester) =>
      tester.widget<AppCtaButton>(find.byType(AppCtaButton));

  testWidgets(
      'com rede: a última sincronização, cada pendente com a sua pílula e '
      '"Sincronizar agora" habilitado', (tester) async {
    await pump(
      tester,
      queue: filaDoCanvas(),
      lastSyncedAt: DateTime(2026, 9, 29, 7, 12),
    );

    expect(find.text('Última sincronização hoje 07:12'), findsOneWidget);
    expect(find.text('Pendentes'), findsOneWidget);
    // O título da aba e o da lista são cabeçalhos (Fase 8C).
    expect(tester.getSemantics(find.text('Sincronizar').first),
        isSemantics(isHeader: true));
    expect(tester.getSemantics(find.text('Pendentes')),
        isSemantics(isHeader: true));
    expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
    expect(find.text('Avaliação prática · 86,7% · 08:41'), findsOneWidget);
    expect(find.text('Na fila'), findsOneWidget);
    expect(find.text('Rodrigo Tavares'), findsOneWidget);
    expect(find.text('Falhou às 07:58 · tempo esgotado'), findsOneWidget);
    expect(find.text('Erro'), findsOneWidget);
    expect(find.text('Tentar novamente'), findsOneWidget);
    expect(find.byKey(const Key('sync-offline-card')), findsNothing);
    expect(syncNowButton(tester).onPressed, isNotNull);
    expect(find.text('Disponível quando houver conexão'), findsNothing);
  });

  testWidgets('durante o envio: pílula "Enviando" e o botão ocupado',
      (tester) async {
    await pump(
      tester,
      queue: [queuedAssessment('1', participantName: 'Ana Paula Ribeiro')],
      sendingIds: {'local-1'},
    );

    expect(find.text('Enviando'), findsOneWidget);
    expect(find.text('Na fila'), findsNothing);
    expect(syncNowButton(tester).isLoading, isTrue);
  });

  testWidgets(
      'sem rede: o cartão âmbar com a contagem, e "Sincronizar agora" '
      'desabilitado com a explicação', (tester) async {
    await goOffline();

    await pump(tester, queue: filaDoCanvas());

    expect(find.byKey(const Key('sync-offline-card')), findsOneWidget);
    expect(find.text('2 avaliações na fila'), findsOneWidget);
    expect(
      find.text('Sem conexão agora. Nada é perdido: a fila sobe sozinha quando '
          'o sinal voltar.'),
      findsOneWidget,
    );
    expect(syncNowButton(tester).onPressed, isNull);
    expect(find.text('Disponível quando houver conexão'), findsOneWidget);
    final retry = tester.widget<OutlinedButton>(
      find.ancestor(of: find.text('Tentar novamente'), matching: find.byType(OutlinedButton)),
    );
    expect(retry.onPressed, isNull);
  });

  testWidgets('"Sincronizar agora" e "Tentar novamente" pedem o envio',
      (tester) async {
    await pump(tester, queue: filaDoCanvas());

    await tester.tap(find.text('Sincronizar agora'));
    await tester.tap(find.text('Tentar novamente'));
    await tester.pump();

    expect(sync.syncNowCalls, 2);
  });

  testWidgets('fila vazia: tudo enviado, e nada a sincronizar', (tester) async {
    await pump(tester);

    expect(find.byKey(const Key('sync-empty')), findsOneWidget);
    expect(find.text('Nenhuma avaliação na fila'), findsOneWidget);
    expect(find.text('Tudo o que você confirmou já chegou ao servidor.'),
        findsOneWidget);
    expect(find.text('Nenhuma avaliação enviada ainda'), findsOneWidget);
    expect(find.text('Pendentes'), findsNothing);
    expect(syncNowButton(tester).onPressed, isNull);
  });

  testWidgets('a tela acompanha a fila sozinha', (tester) async {
    await pump(tester, queue: filaDoCanvas());

    sync.setQueue(const []);
    await tester.pump();

    expect(find.byKey(const Key('sync-empty')), findsOneWidget);
  });

  testWidgets('"Sessões" na navbar leva para a Home', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Sessões'));
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('o voltar do Android leva para a Home, em vez de fechar o app',
      (tester) async {
    await pump(tester);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('home'), findsOneWidget);
  });

  group('tablet', () {
    PillNavBar navBar(WidgetTester tester) =>
        tester.widget<PillNavBar>(find.byType(PillNavBar));
    Rect item(WidgetTester tester, String id) =>
        tester.getRect(find.byKey(ValueKey('sync-item-$id')));

    testWidgets('paisagem (quadro "4j"): navbar na lateral e a fila numa '
        'coluna de 860 centrada à direita dela', (tester) async {
      await pump(
        tester,
        queue: filaDoCanvas(),
        size: const Size(1280, 800),
        formFactor: FormFactor.tablet,
      );

      expect(navBar(tester).layout, PillNavLayout.rail);
      final id = filaDoCanvas().first.id;
      expect(item(tester, id).width, 860);
      expect(item(tester, id).center.dx, 116 + (1280 - 116) / 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('retrato (quadro "4u"): pílula na base e a fila com 24 de '
        'recuo do texto', (tester) async {
      await pump(
        tester,
        queue: filaDoCanvas(),
        size: const Size(800, 1280),
        formFactor: FormFactor.tablet,
      );

      expect(navBar(tester).layout, PillNavLayout.tabletBottom);
      final id = filaDoCanvas().first.id;
      expect(item(tester, id).left, 4);
      expect(item(tester, id).right, 796);
      final title = find.descendant(
        of: find.byKey(ValueKey('sync-item-$id')),
        matching: find.byType(Text),
      );
      expect(tester.getRect(title.first).left, 24);
    });

    testWidgets('cabeçalho com título de 24 e 24 de recuo', (tester) async {
      await pump(
        tester,
        size: const Size(800, 1280),
        formFactor: FormFactor.tablet,
      );

      final title = find.text('Sincronizar').first;
      expect(tester.widget<Text>(title).style!.fontSize,
          AppTypography.homeTitle.fontSize);
      expect(tester.getRect(title).left, 24);
    });

    testWidgets('"Sessões" na pílula leva para a Home', (tester) async {
      await pump(
        tester,
        size: const Size(800, 1280),
        formFactor: FormFactor.tablet,
      );

      await tester.tap(find.text('Sessões'));
      await tester.pumpAndSettle();

      expect(find.text('home'), findsOneWidget);
    });
  });

  testWidgets('tocar num item abre o treinamento com o participante (celular)',
      (tester) async {
    await pump(tester, queue: filaDoCanvas());

    await tester.tap(find.text('Ana Paula Ribeiro'));
    await tester.pumpAndSettle();

    expect(
      find.text('detalhe /sessions/sess-1?participante=1'),
      findsOneWidget,
    );
  });

  testWidgets('no tablet, o toque também abre o treinamento com o participante',
      (tester) async {
    await pump(
      tester,
      queue: filaDoCanvas(),
      size: const Size(1280, 800),
      formFactor: FormFactor.tablet,
    );

    await tester.tap(find.text('Ana Paula Ribeiro'));
    await tester.pumpAndSettle();

    expect(
      find.text('detalhe /sessions/sess-1?participante=1'),
      findsOneWidget,
    );
  });

  group('edição de avaliação concluída (01/12/2026)', () {
    testWidgets('edição na fila aparece como "Edição de avaliação"', (tester) async {
      await pump(tester, queue: [
        queuedAssessment('1',
            participantName: 'Ana Paula Ribeiro', score: 80, editedFromRevision: 2),
      ]);

      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.textContaining('Edição de avaliação'), findsOneWidget);
      expect(find.textContaining('Avaliação prática'), findsNothing);
    });

    testWidgets(
        'edição recusada mostra o motivo e "Descartar edição"; descartar apaga a linha',
        (tester) async {
      final refused = queuedAssessment(
        '3',
        participantName: 'Marcos Vinícius Alves',
        status: LocalSyncStatus.error,
        lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
        lastError: SendFailure.editRevisionConflict,
        editedFromRevision: 2,
      );
      await pump(tester, queue: [refused]);

      expect(
        find.text('Edição de avaliação · Falhou às 08:05 · a avaliação mudou no servidor'),
        findsOneWidget,
      );
      expect(find.text('Tentar novamente'), findsNothing,
          reason: 'reenviar uma edição recusada não muda a resposta');
      await tester.tap(find.text('Descartar edição'));
      await tester.pumpAndSettle();
      expect(find.text('Descartar a edição?'), findsOneWidget);
      expect(
        find.text('A edição de Marcos Vinícius Alves não foi aceita pelo servidor '
            'e será apagada deste aparelho. Vale a avaliação já enviada.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(sync.discardCalls, isEmpty);

      await tester.tap(find.text('Descartar edição'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Descartar'));
      await tester.pumpAndSettle();

      expect(sync.discardCalls, [refused.id]);
      expect(find.text('Marcos Vinícius Alves'), findsNothing);
    });

    testWidgets('edição com falha de rede continua com "Tentar novamente" e sem descartar',
        (tester) async {
      await pump(tester, queue: [
        queuedAssessment(
          '4',
          participantName: 'Ana Paula Ribeiro',
          status: LocalSyncStatus.error,
          lastAttemptAt: DateTime(2026, 9, 29, 8, 5),
          lastError: SendFailure.noConnection,
          editedFromRevision: 2,
        ),
      ]);

      expect(find.text('Tentar novamente'), findsOneWidget);
      expect(find.text('Descartar edição'), findsNothing);
    });
  });

}

import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:provider/provider.dart';
import 'package:simtc/data/models/auth_user.dart';
import 'package:simtc/data/models/session_consultant.dart';
import 'package:simtc/data/models/session_participant.dart';
import 'package:simtc/data/models/training_session.dart';
import 'package:simtc/data/repositories/assessment_catalog_repository.dart';
import 'package:simtc/data/repositories/assessment_repository.dart';
import 'package:simtc/data/repositories/auth_repository.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/repositories/session_consultant_repository.dart';
import 'package:simtc/data/repositories/session_repository.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/connectivity_service.dart';
import 'package:simtc/data/services/ibge_city_service.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/router.dart';
import 'package:simtc/ui/add_participant/add_participant_screen.dart';
import 'package:simtc/ui/checklist/checklist_screen.dart';
import 'package:simtc/ui/core/date_labels.dart';
import 'package:simtc/ui/edit_participant/edit_participant_screen.dart';
import 'package:simtc/ui/core/form_factor.dart';
import 'package:simtc/ui/core/theme/app_colors.dart';
import 'package:simtc/ui/core/theme/app_icons.dart';
import 'package:simtc/ui/core/theme/app_spacing.dart';
import 'package:simtc/ui/core/theme/app_typography.dart';
import 'package:simtc/ui/core/widgets/app_buttons.dart';
import 'package:simtc/ui/core/widgets/app_search_field.dart';
import 'package:simtc/ui/core/widgets/app_top_bar.dart';
import 'package:simtc/ui/core/widgets/company_logo.dart';
import 'package:simtc/ui/core/widgets/filter_chip_bar.dart';
import 'package:simtc/ui/core/widgets/sync_status_indicator.dart';
import 'package:simtc/ui/result/result_screen.dart';
import 'package:simtc/ui/session_consultants/session_consultants_screen.dart';
import 'package:simtc/ui/session_detail/participant_row.dart';
import 'package:simtc/ui/session_detail/reveal_flash.dart';
import 'package:simtc/ui/session_detail/session_detail_screen.dart';
import 'package:simtc/ui/session_edit/session_edit_screen.dart';
import 'package:simtc/utils/result.dart';

import '../../support/fake_assessment_sync_service.dart';
import '../../support/fake_ibge_city_service.dart';
import '../../support/a11y.dart';
import '../../support/ripple.dart';

class _MockSessionRepository extends Mock implements SessionRepository {}

class _MockParticipantRepository extends Mock implements ParticipantRepository {}

class _MockAssessmentRepository extends Mock implements AssessmentRepository {}

class _MockAssessmentCatalogRepository extends Mock
    implements AssessmentCatalogRepository {}

class _MockAuthRepository extends Mock implements AuthRepository {}

class _MockConsultantRepository extends Mock
    implements SessionConsultantRepository {}

class _MockConnectivity extends Mock implements Connectivity {}

void main() {
  late _MockSessionRepository sessions;
  late _MockParticipantRepository participants;
  late _MockAssessmentRepository assessments;
  late _MockAssessmentCatalogRepository catalog;
  late _MockAuthRepository auth;
  late _MockConsultantRepository consultants;
  late ConnectivityService connectivity;
  late StreamController<TrainingSession?> sessionStream;
  late StreamController<List<SessionParticipant>> participantsStream;
  late StreamController<List<LocalAssessment>> localStream;
  late StreamController<List<SessionConsultant>> consultantsStream;
  late StreamController<List<OfflineAssignment>> assignmentsStream;

  const carla = SessionConsultant(id: 'c-resp', name: 'Carla Mendes');
  const rafael = SessionConsultant(id: 'c-outro', name: 'Rafael Lima');
  const tatiane = SessionConsultant(id: 'c-3', name: 'Tatiane Souza');

  const consultora = AuthUser(
    id: 'u1',
    name: 'Carla Souza',
    email: 'carla@simtc.com.br',
    role: AppUserRole.consultant,
    consultantId: 'c-eu',
  );
  const admin = AuthUser(
    id: 'u-admin',
    name: 'Sebastião Souza',
    email: 'admin@simtc.com.br',
    role: AppUserRole.admin,
    consultantId: 'c-admin',
  );

  TrainingSession session({
    SessionStatus status = SessionStatus.emAndamento,
    String? responsible = 'c-resp',
    bool downloaded = true,
  }) {
    return TrainingSession(
      id: 'sess-1',
      companyName: 'Bracell Celulose',
      courseName: 'Direção Defensiva — Veículo Pesado',
      city: 'Itabira',
      state: 'MG',
      date: DateTime(2026, 9, 12),
      status: status,
      notes: 'Pátio 3 — apresentar-se na portaria B às 07h30.',
      totalParticipants: 0,
      assessableParticipants: 0,
      assessedParticipants: 0,
      responsibleConsultantId: responsible,
      participantsSyncedAt: downloaded ? DateTime(2026, 9, 23, 8) : null,
    );
  }

  SessionParticipant participant(
    String id,
    String name, {
    ParticipantStatus status = ParticipantStatus.pendente,
    ParticipationType type = ParticipationType.teoricaEPratica,
    String? assignedTo,
    String? assignedName,
    double? score,
    String cpf = '042.118.***-**',
    String? cnhCategory = 'AB',
    // Longe no futuro: o relógio da tela é o real, e a linha padrão não pode
    // virar "vencida" com o tempo.
    String? cnhExpiration = '2099-03-12',
    bool offlinePending = false,
  }) {
    return SessionParticipant(
      id: id,
      sessionId: 'sess-1',
      name: name,
      maskedCpf: cpf,
      cnhCategory: cnhCategory,
      cnhExpiration: cnhExpiration,
      participationType: type,
      status: status,
      assignedConsultantId: assignedTo,
      assignedConsultantName: assignedName,
      score: score,
      offlinePending: offlinePending,
    );
  }

  setUp(() {
    sessions = _MockSessionRepository();
    participants = _MockParticipantRepository();
    assessments = _MockAssessmentRepository();
    catalog = _MockAssessmentCatalogRepository();
    auth = _MockAuthRepository();
    consultants = _MockConsultantRepository();
    connectivity = ConnectivityService();
    sessionStream = StreamController<TrainingSession?>.broadcast();
    participantsStream = StreamController<List<SessionParticipant>>.broadcast();
    localStream = StreamController<List<LocalAssessment>>.broadcast();
    consultantsStream = StreamController<List<SessionConsultant>>.broadcast();
    assignmentsStream = StreamController<List<OfflineAssignment>>.broadcast();

    when(() => sessions.watchSession('sess-1'))
        .thenAnswer((_) => sessionStream.stream);
    when(() => consultants.watchBySession('sess-1'))
        .thenAnswer((_) => consultantsStream.stream);
    when(() => participants.watchBySession('sess-1'))
        .thenAnswer((_) => participantsStream.stream);
    when(() => assessments.watchSessionAssessments('sess-1', 'u1'))
        .thenAnswer((_) => localStream.stream);
    // O ADMIN dos testes da Fase 6A é outro usuário, com a própria fila.
    when(() => assessments.watchSessionAssessments('sess-1', 'u-admin'))
        .thenAnswer((_) => localStream.stream);
    when(() => participants.syncSession('sess-1'))
        .thenAnswer((_) async => const Success(0));
    when(() => participants.watchOfflineAssignments(any()))
        .thenAnswer((_) => assignmentsStream.stream);
    when(() => participants.dismissRefusedAssignment(any()))
        .thenAnswer((_) async {});
    when(() => auth.currentUser).thenReturn(consultora);
    when(() => auth.isAuthenticated).thenReturn(true);
    when(() => catalog.loadCatalog(sessionId: any(named: 'sessionId')))
        .thenAnswer((_) async => const []);
    // O checklist abre sem avaliação iniciada: só lê, nada é gravado.
    when(() => assessments.findCurrent(
          trainingParticipantId: any(named: 'trainingParticipantId'),
          ownerUserId: any(named: 'ownerUserId'),
        )).thenAnswer((_) async => null);
    when(() => assessments.findInProgressOther(
          ownerUserId: any(named: 'ownerUserId'),
          consultantId: any(named: 'consultantId'),
          exceptTrainingParticipantId: any(named: 'exceptTrainingParticipantId'),
        )).thenAnswer((_) async => null);
    // O checklist confere de novo se outra avaliação está em andamento
    // quando o aparelho muda (Fase 8D): aqui, nada muda.
    when(() => assessments.watchInProgressChanges())
        .thenAnswer((_) => const Stream.empty());
  });

  tearDown(() {
    sessionStream.close();
    participantsStream.close();
    localStream.close();
    consultantsStream.close();
    assignmentsStream.close();
    connectivity.dispose();
  });

  Widget withProviders(Widget child) {
    return MultiProvider(
      providers: [
        Provider<SessionRepository>.value(value: sessions),
        Provider<ParticipantRepository>.value(value: participants),
        Provider<IbgeCityService>.value(value: FakeIbgeCityService()),
        Provider<SessionConsultantRepository>.value(value: consultants),
        Provider<AssessmentRepository>.value(value: assessments),
        Provider<AssessmentCatalogRepository>.value(value: catalog),
        ChangeNotifierProvider<AuthRepository>.value(value: auth),
        ChangeNotifierProvider<ConnectivityService>.value(value: connectivity),
      ],
      child: child,
    );
  }

  /// Tela alta: a lista inteira fica montada, sem depender de rolagem.
  void tallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Future<void> show(
    WidgetTester tester, {
    TrainingSession? withSession,
    List<SessionParticipant> withParticipants = const [],
    List<LocalAssessment> withLocal = const [],
  }) async {
    tallScreen(tester);
    await tester.pumpWidget(
      withProviders(
        const MaterialApp(home: SessionDetailScreen(sessionId: 'sess-1')),
      ),
    );
    sessionStream.add(withSession ?? session());
    participantsStream.add(withParticipants);
    localStream.add(withLocal);
    await tester.pump();
  }

  /// Avaliação deste aparelho, do jeito que o `AssessmentRepository` guarda.
  LocalAssessment local(
    String participantId,
    LocalSyncStatus status, {
    DateTime? startTime,
    double? score,
    DateTime? lastAttemptAt,
  }) {
    final at = startTime ?? DateTime.now();
    return LocalAssessment(
      id: 'local-$participantId',
      trainingParticipantId: participantId,
      sessionId: 'sess-1',
      date: at,
      startTime: at,
      syncStatus: status,
      attemptCount: 0,
      createdAt: at,
      updatedAt: at,
      ownerUserId: 'u1',
      score: score,
      lastAttemptAt: lastAttemptAt,
    );
  }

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

  testWidgets('mostra skeleton antes da primeira leitura do cache',
      (tester) async {
    await tester.pumpWidget(
      withProviders(
        const MaterialApp(home: SessionDetailScreen(sessionId: 'sess-1')),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('session-detail-skeleton')), findsOneWidget);
  });

  testWidgets(
      'o cabeçalho mostra empresa, curso, local, data, status, observações e '
      'progresso', (tester) async {
    await show(tester, withParticipants: [
      participant('a', 'Ana Paula Ribeiro', status: ParticipantStatus.aprovado, score: 90),
      participant('b', 'Bruno Lima'),
    ]);

    expect(find.text('Bracell Celulose'), findsOneWidget);
    expect(find.text('Direção Defensiva — Veículo Pesado'), findsOneWidget);
    expect(find.text('Itabira/MG'), findsOneWidget);
    expect(find.text('12 set 2026'), findsOneWidget);
    expect(find.text('Em andamento'), findsOneWidget);
    expect(find.text('Pátio 3 — apresentar-se na portaria B às 07h30.'),
        findsOneWidget);
    expect(find.text('1 de 2 participantes avaliados'), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);
    expect(find.text('BC'), findsOneWidget, reason: 'iniciais no lugar do logo');
    // "Participantes" é cabeçalho para o leitor de tela (Fase 8C).
    expect(
      tester.getSemantics(find.text('Participantes')),
      isSemantics(label: 'Participantes', isHeader: true),
    );
    // O peso 500 de verdade, do eixo wght (Fase 8C).
    expect(
      tester.widget<Text>(find.text('1 de 2 participantes avaliados')).style,
      AppTypography.progressLabel,
    );
  });

  testWidgets('cada situação de participante tem o seu chip', (tester) async {
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu'),
      participant('2', 'Carlos Eduardo Nunes'),
      participant('3', 'Marcos Vinícius Alves',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-2',
          assignedName: 'Rafael Lima'),
      participant('4', 'Juliana Freitas Costa',
          status: ParticipantStatus.aprovado, score: 86.4),
      participant('5', 'Rodrigo Tavares',
          status: ParticipantStatus.necessitaReavaliacao, score: 62),
      participant('6', 'Simone Barbosa', type: ParticipationType.somenteTeorica),
    ]);

    expect(find.text('Avaliando'), findsOneWidget);
    expect(find.text('Pendente'), findsOneWidget);
    expect(find.text('Rafael Lima'), findsOneWidget);
    expect(find.text('Em avaliação com outro consultor.'), findsOneWidget);
    expect(find.text('Aprovado · 86%'), findsOneWidget);
    expect(find.text('Reavaliar · 62%'), findsOneWidget);
    expect(find.text('Somente teórica'), findsOneWidget);
    // A linha mostra a CNH no lugar do CPF mascarado.
    expect(find.text('Cat. AB · Vence 12/03/2099'), findsNWidgets(6));
    expect(find.text('042.118.***-**'), findsNothing);
  });

  testWidgets('CNH vencida aparece em vermelho; a válida, na cor padrão',
      (tester) async {
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro', cnhExpiration: '2020-03-12'),
      participant('2', 'Carlos Eduardo Nunes'),
    ]);

    final expired =
        tester.widget<Text>(find.text('Cat. AB · Vencida em 12/03/2020'));
    expect(expired.style?.color, AppColors.dangerInk);
    final valid = tester.widget<Text>(find.text('Cat. AB · Vence 12/03/2099'));
    expect(valid.style?.color, isNot(AppColors.dangerInk));
  });

  testWidgets('sem CNH cadastrada, a linha diz "CNH não informada"',
      (tester) async {
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro',
          cnhCategory: null, cnhExpiration: null),
    ]);

    expect(find.text('CNH não informada'), findsOneWidget);
  });

  testWidgets('"Atribuir a mim" chama o repositório com o consultor logado',
      (tester) async {
    when(() => participants.assign('2',
            consultantId: 'c-eu', consultantName: 'Carla Souza'))
        .thenAnswer((_) async => const Success(AssignOutcome.confirmed));

    await show(tester, withParticipants: [
      participant('2', 'Carlos Eduardo Nunes'),
    ]);

    await tester.tap(find.text('Atribuir a mim'));
    await tester.pump(); // resposta do assign
    await tester.pump(); // post-frame do SnackBar
    await tester.pump(const Duration(milliseconds: 750));

    verify(() => participants.assign('2',
        consultantId: 'c-eu', consultantName: 'Carla Souza')).called(1);
    expect(find.text('Participante atribuído a você.'), findsOneWidget);
  });

  testWidgets(
      'offline, "Atribuir a mim" fica habilitado e o aviso explica a regra',
      (tester) async {
    await goOffline();
    when(() => participants.assign('2',
            consultantId: 'c-eu', consultantName: 'Carla Souza'))
        .thenAnswer((_) async => const Success(AssignOutcome.pendingOffline));

    await show(tester, withParticipants: [
      participant('2', 'Carlos Eduardo Nunes'),
    ]);

    final button = tester.widget<AppCtaButton>(find.byType(AppCtaButton));
    expect(button.onPressed, isNotNull);
    expect(
      find.text('Sem conexão: dá para atribuir e avaliar. A atribuição é '
          'confirmada quando a internet voltar — se outro consultor pegar a '
          'pessoa antes, ela é recusada.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Atribuir a mim'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));

    expect(
      find.text('Atribuído a você. Sem internet: será confirmado quando a '
          'conexão voltar.'),
      findsOneWidget,
    );
    // Sem rede e com a reserva só no aparelho, não há o que baixar de novo.
    verify(() => participants.syncSession('sess-1')).called(1);
  });

  testWidgets(
      'offline, quem a regra offline não aceita continua sem o botão',
      (tester) async {
    await goOffline();

    await show(tester, withParticipants: [
      participant('2', 'Carlos Eduardo Nunes'),
    ], withSession: session(status: SessionStatus.planejado, responsible: 'c-2'));

    expect(find.text('Atribuir a mim'), findsNothing);
  });

  testWidgets('reserva aguardando internet: chip "Avaliando", e '
      '"Reavaliando" com nota anterior', (tester) async {
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-eu',
          offlinePending: true),
      participant('2', 'Bruno Lima',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-eu',
          score: 55,
          offlinePending: true),
    ]);

    expect(find.text('Avaliando'), findsOneWidget);
    expect(find.text('Reavaliando'), findsOneWidget);
  });

  testWidgets(
      'reserva recusada desta sessão vira aviso com o motivo, e "OK" a apaga',
      (tester) async {
    await show(tester, withParticipants: [
      participant('2', 'Carlos Eduardo Nunes',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-2',
          assignedName: 'Rafael Lima'),
    ]);
    assignmentsStream.add([
      offlineAssignment('2',
          participantName: 'Carlos Eduardo Nunes',
          status: OfflineAssignmentStatus.refused,
          refusalCode: 'TAKEN'),
      offlineAssignment('9',
          participantName: 'De Outra Sessão',
          sessionId: 'outra',
          status: OfflineAssignmentStatus.refused,
          refusalCode: 'TAKEN'),
    ]);
    await tester.pump();

    expect(
      find.text('Sua atribuição de Carlos Eduardo Nunes foi recusada: outro '
          'consultor ficou com o participante'),
      findsOneWidget,
    );
    expect(find.textContaining('De Outra Sessão'), findsNothing);

    await tester.tap(find.text('OK'));
    await tester.pump();

    verify(() => participants.dismissRefusedAssignment('2')).called(1);
  });

  testWidgets('sessão planejada não oferece "Atribuir a mim"', (tester) async {
    await show(
      tester,
      withSession: session(status: SessionStatus.planejado, responsible: 'c-2'),
      withParticipants: [participant('2', 'Carlos Eduardo Nunes')],
    );

    expect(find.text('Atribuir a mim'), findsNothing);
    expect(find.text('Iniciar sessão'), findsNothing);
    expect(
      find.text('Aguardando o responsável iniciar a sessão para atribuir e '
          'avaliar participantes.'),
      findsOneWidget,
    );
  });

  testWidgets('o responsável inicia a sessão depois de confirmar',
      (tester) async {
    when(() => sessions.start('sess-1'))
        .thenAnswer((_) async => const Success<void>(null));

    await show(
      tester,
      withSession: session(status: SessionStatus.planejado, responsible: 'c-eu'),
    );

    await tester.tap(find.text('Iniciar sessão'));
    await tester.pumpAndSettle();
    expect(find.text('Iniciar a sessão?'), findsOneWidget);

    await tester.tap(find.text('Iniciar'));
    await tester.pumpAndSettle();

    verify(() => sessions.start('sess-1')).called(1);
  });

  testWidgets('sessão nunca baixada avisa, em vez de dizer que está vazia',
      (tester) async {
    await show(tester, withSession: session(downloaded: false));

    expect(
      find.text('Os participantes desta sessão ainda não foram baixados. '
          'Puxe para atualizar quando houver conexão.'),
      findsOneWidget,
    );
    expect(find.text('Nenhum participante inscrito nesta sessão.'), findsNothing);
  });

  testWidgets(
      'sessão nunca baixada: a busca diz por que não acha nada, sem "0 de 0" '
      '(Fase 8D)', (tester) async {
    await show(tester, withSession: session(downloaded: false));

    await tester.tap(find.byTooltip('Buscar'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'ana');
    await tester.pump();

    expect(
      find.text('A busca procura nos participantes baixados, e os desta '
          'sessão ainda não foram baixados.'),
      findsOneWidget,
    );
    expect(find.textContaining('de 0'), findsNothing);
  });

  testWidgets(
      'sessão nunca baixada cuja descida falhou com conexão: o motivo e '
      '"Tentar novamente" (Fase 8C)', (tester) async {
    // A sessão sai do cache antes da resposta do servidor, como no aparelho.
    final reply = Completer<Result<int>>();
    when(() => participants.syncSession('sess-1')).thenAnswer((_) => reply.future);
    await show(tester, withSession: session(downloaded: false));
    reply.complete(Failure(Exception('erro'), 'Erro no servidor.'));
    await tester.pump();
    await tester.pump();

    expect(
      find.text('Não foi possível baixar os participantes desta sessão.'),
      findsOneWidget,
    );
    expect(find.textContaining('Puxe para atualizar'), findsNothing);
    expect(find.byType(SnackBar), findsNothing, reason: 'um aviso só');

    when(() => participants.syncSession('sess-1'))
        .thenAnswer((_) async => const Success(0));
    await tester.tap(find.text('Tentar novamente'));
    await tester.pump();

    verify(() => participants.syncSession('sess-1')).called(2);
    expect(
      find.text('Não foi possível baixar os participantes desta sessão.'),
      findsNothing,
    );
  });

  testWidgets('os chips filtram a lista', (tester) async {
    await show(tester, withParticipants: [
      participant('2', 'Carlos Eduardo Nunes'),
      participant('4', 'Juliana Freitas Costa',
          status: ParticipantStatus.aprovado, score: 86),
    ]);

    // Com os contadores, os quatro chips não cabem em 420px: traz
    // "Concluídos" para a faixa visível antes do toque.
    await tester.ensureVisible(find.widgetWithText(InkWell, 'Concluídos'));
    await tester.pump();
    await tester.tap(find.widgetWithText(InkWell, 'Concluídos'));
    await tester.pump();

    expect(find.text('Juliana Freitas Costa'), findsOneWidget);
    expect(find.text('Carlos Eduardo Nunes'), findsNothing);
  });

  group('busca de participantes (Fase 8B)', () {
    List<SessionParticipant> turma() => [
          participant('1', 'Ana Paula Ribeiro', cpf: '042.118.***-**'),
          participant('2', 'Mariana Costa',
              status: ParticipantStatus.aprovado,
              score: 90,
              cpf: '311.902.***-**'),
          participant('3', 'José Antônio Lima', cpf: '555.123.***-**'),
        ];

    Future<void> openSearch(WidgetTester tester) async {
      await tester.tap(find.byTooltip('Buscar'));
      await tester.pump();
    }

    testWidgets(
        'a lupa na ponta da barra abre o campo no lugar dos chips, na mesma '
        'altura; o X fecha e o filtro de antes volta', (tester) async {
      await show(tester, withParticipants: turma());
      await tester.tap(find.widgetWithText(InkWell, 'Pendentes'));
      await tester.pump();
      final bar = find.byKey(const Key('participants-filter-bar'));
      final barHeight = tester.getSize(bar).height;
      expect(
        tester.getRect(find.byTooltip('Buscar')).right,
        420 - (AppSpacing.xl - AppSpacing.md),
      );

      await openSearch(tester);

      expect(find.byType(FilterChipBar), findsNothing);
      expect(find.byType(AppSearchField), findsOneWidget);
      expect(find.text('Buscar por nome ou CPF'), findsOneWidget);
      expect(tester.getSize(bar).height, barHeight);
      expect(barHeight, 54 + 1);

      await tester.tap(find.byTooltip('Fechar a busca'));
      await tester.pump();

      expect(find.byType(AppSearchField), findsNothing);
      expect(find.byType(FilterChipBar), findsOneWidget);
      expect(find.text('Mariana Costa'), findsNothing,
          reason: 'o filtro "Pendentes" voltou');
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
    });

    testWidgets(
        'procura em todos, ignorando o chip, pelo nome sem acento nem '
        'maiúscula, e diz quantos achou', (tester) async {
      await show(tester, withParticipants: turma());
      await tester.tap(find.widgetWithText(InkWell, 'Pendentes'));
      await tester.pump();
      await openSearch(tester);

      await tester.enterText(find.byType(TextField), 'ANA');
      await tester.pump();

      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.text('Mariana Costa'), findsOneWidget,
          reason: 'aprovada, fora do chip "Pendentes", aparece na busca');
      expect(find.text('José Antônio Lima'), findsNothing);
      expect(find.text('2 de 3 participantes'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'jose antonio');
      await tester.pump();

      expect(find.text('José Antônio Lima'), findsOneWidget);
      expect(find.text('1 de 3 participantes'), findsOneWidget);
    });

    testWidgets('aberta e vazia, mostra todos, sem a contagem', (tester) async {
      await show(tester, withParticipants: turma());
      await tester.tap(find.widgetWithText(InkWell, 'Pendentes'));
      await tester.pump();
      await openSearch(tester);

      expect(find.text('Mariana Costa'), findsOneWidget);
      expect(find.text('3 de 3 participantes'), findsNothing);
    });

    testWidgets(
        'pelo CPF: com o CPF inteiro, compara os 6 primeiros dígitos; com '
        'menos, o começo', (tester) async {
      await show(tester, withParticipants: turma());
      await openSearch(tester);

      await tester.enterText(find.byType(TextField), '311.902.555-01');
      await tester.pump();
      expect(find.text('Mariana Costa'), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsNothing);
      expect(find.text('José Antônio Lima'), findsNothing);

      await tester.enterText(find.byType(TextField), '04');
      await tester.pump();
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.text('Mariana Costa'), findsNothing);
    });

    testWidgets('a busca por CPF continua achando a linha, que mostra a CNH',
        (tester) async {
      await show(tester, withParticipants: turma());
      await openSearch(tester);

      await tester.enterText(find.byType(TextField), '042118');
      await tester.pump();

      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
      expect(find.text('Mariana Costa'), findsNothing);
      expect(find.text('Cat. AB · Vence 12/03/2099'), findsOneWidget);
      expect(find.text('042.118.***-**'), findsNothing);
    });

    testWidgets('sem resultado, diz que não achou', (tester) async {
      await show(tester, withParticipants: turma());
      await openSearch(tester);

      await tester.enterText(find.byType(TextField), ' xyz ');
      await tester.pump();

      expect(
        find.text('Nenhum participante encontrado para “xyz”.'),
        findsOneWidget,
      );
      expect(find.text('0 de 3 participantes'), findsOneWidget);
      // A frase e a contagem são anunciadas quando mudam (Fase 8C).
      expect(
        tester.getSemantics(
            find.text('Nenhum participante encontrado para “xyz”.')),
        isSemantics(isLiveRegion: true),
      );
      expect(
        tester.getSemantics(find.text('0 de 3 participantes')),
        isSemantics(isLiveRegion: true),
      );
    });

    testWidgets(
        'no celular, o voltar com a busca aberta fecha a busca e fica na tela',
        (tester) async {
      await show(tester, withParticipants: turma());
      await openSearch(tester);
      await tester.enterText(find.byType(TextField), 'ana');
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pump();

      expect(find.byType(AppSearchField), findsNothing);
      expect(find.byType(FilterChipBar), findsOneWidget);
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      expect(find.text('José Antônio Lima'), findsOneWidget);
    });

    testWidgets('o texto continua quando a lista se atualiza',
        (tester) async {
      await show(tester, withParticipants: turma());
      await openSearch(tester);
      await tester.enterText(find.byType(TextField), 'mari');
      await tester.pump();

      participantsStream.add(turma());
      await tester.pump();

      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'mari',
      );
      expect(find.text('Mariana Costa'), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsNothing);
    });
  });

  testWidgets('tudo o que se toca tem 48 e rótulo, no consultor e no ADMIN '
      '(Fase 8C)', (tester) async {
    // Exceção aceita: o ⋮ do card tem 48×32 (ajuste visual de 01/12/2026, para
    // caber acima da seta sem cobri-la). Sem conexão ele fica apagado e sai da
    // conferência; o resto da linha do consultor continua conferido.
    await goOffline();
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro'),
      participant('3', 'Marcos Vinícius Alves',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-outro',
          assignedName: 'Rafael Lima'),
    ]);
    await expectAccessibleTargets(tester);

    when(() => auth.currentUser).thenReturn(admin);
    await show(tester, withParticipants: [participant('1', 'Ana Paula Ribeiro')]);
    await expectAccessibleTargets(tester);
  });

  group('fonte do sistema grande (Fase 8C)', () {
    Finder inList(Finder finder) =>
        find.descendant(of: find.byType(ListView), matching: finder);

    testWidgets('na fonte normal, o cabeçalho e os filtros ficam fixos',
        (tester) async {
      await show(tester, withParticipants: [participant('1', 'Ana Paula Ribeiro')]);

      expect(find.text('Bracell Celulose'), findsOneWidget);
      expect(inList(find.text('Bracell Celulose')), findsNothing);
      expect(inList(find.byType(FilterChipBar)), findsNothing);
    });

    testWidgets('em 1,3×, o cabeçalho e os filtros rolam junto com a lista',
        (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await show(tester, withParticipants: [participant('1', 'Ana Paula Ribeiro')]);

      expect(inList(find.text('Bracell Celulose')), findsOneWidget);
      expect(inList(find.byType(FilterChipBar)), findsOneWidget);
      final header = tester.getTopLeft(find.text('Bracell Celulose')).dy;
      final chips = tester.getTopLeft(find.byType(FilterChipBar)).dy;
      final row = tester.getTopLeft(find.text('Ana Paula Ribeiro')).dy;
      expect(header, lessThan(chips));
      expect(chips, lessThan(row));
    });
  });

  testWidgets(
      'a linha mostra a ondulação do toque; a de outro consultor, sobre o '
      'fundo apagado (Fase 8C)', (tester) async {
    await show(tester, withParticipants: [
      participant('1', 'Ana Paula Ribeiro'),
      participant('3', 'Marcos Vinícius Alves',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-outro',
          assignedName: 'Rafael Lima'),
    ]);

    Finder inkOf(String id) => find
        .descendant(
          of: find.byKey(ValueKey('participante-$id')),
          matching: find.byType(InkWell),
        )
        .first;

    expectVisibleRipple(tester, inkOf('1'), background: AppColors.surface);
    expectVisibleRipple(tester, inkOf('3'), background: AppColors.background);
  });

  group('avaliação deste aparelho na linha "comigo"', () {
    SessionParticipant minha() => participant('1', 'Ana Paula Ribeiro',
        status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu');

    ParticipantRow row(WidgetTester tester) =>
        tester.widget<ParticipantRow>(find.byKey(const ValueKey('participante-1')));

    testWidgets(
        'o rascunho mostra a hora em que a avaliação começou, no "Iniciar '
        'avaliação"',
        (tester) async {
      final start = DateTime.now().subtract(const Duration(minutes: 12, seconds: 41));

      await show(
        tester,
        withParticipants: [minha()],
        withLocal: [local('1', LocalSyncStatus.draft, startTime: start)],
      );

      expect(find.text('Avaliando'), findsOneWidget);
      expect(find.text(startedLabel(start, DateTime.now())), findsOneWidget);
      expect(row(tester).onTap, isNotNull, reason: 'o rascunho abre o checklist');
    });

    testWidgets(
        'na fila: chip "Na fila", o % e "aguardando envio" — e a linha não '
        'abre mais o checklist', (tester) async {
      await show(
        tester,
        withParticipants: [minha()],
        withLocal: [local('1', LocalSyncStatus.pendingSync, score: 86.6667)],
      );

      expect(find.text('Na fila'), findsOneWidget);
      expect(find.text('86,7% · aguardando envio'), findsOneWidget);
      expect(find.text('Avaliando'), findsNothing);
      expect(row(tester).onTap, isNotNull, reason: 'abre o Resultado');
    });

    testWidgets('com erro no envio: chip "Erro no envio" e quando falhou',
        (tester) async {
      final now = DateTime.now();

      await show(
        tester,
        withParticipants: [minha()],
        withLocal: [
          local(
            '1',
            LocalSyncStatus.error,
            score: 62,
            lastAttemptAt: DateTime(now.year, now.month, now.day, 7, 58),
          ),
        ],
      );

      expect(find.text('Erro no envio'), findsOneWidget);
      expect(find.text('62,0% · falhou às 07:58'), findsOneWidget);
      expect(row(tester).onTap, isNotNull, reason: 'abre o Resultado');
    });

    testWidgets(
        'enviada e aceita, mas a sessão ainda não foi baixada de novo: chip '
        '"Enviada", e a linha abre o Resultado', (tester) async {
      final now = DateTime.now();

      await show(
        tester,
        withParticipants: [minha()],
        withLocal: [
          local(
            '1',
            LocalSyncStatus.synced,
            score: 86.6667,
            lastAttemptAt: DateTime(now.year, now.month, now.day, 8, 12),
          ),
        ],
      );

      expect(find.text('Enviada'), findsOneWidget);
      expect(find.text('86,7% · enviada às 08:12'), findsOneWidget);
      expect(find.text('Avaliando'), findsNothing);
      expect(row(tester).onTap, isNotNull, reason: 'abre o Resultado');
    });
  });

  group('ações de ADMIN (Fase 6A)', () {
    AppIconAction action(WidgetTester tester, IconData icon) =>
        tester.widget<AppIconAction>(find.widgetWithIcon(AppIconAction, icon));

    testWidgets('consultor comum não vê o lápis nem o adicionar participante',
        (tester) async {
      await show(tester, withParticipants: [
        participant('2', 'Carlos Eduardo Nunes'),
      ]);

      expect(find.byType(AppIconAction), findsNothing);
      expect(find.byTooltip('Editar dados do treinamento'), findsNothing);
      expect(find.byTooltip('Adicionar participante'), findsNothing);
    });

    testWidgets(
        'ADMIN vê os dois, habilitados, e o cabeçalho continua com o status e '
        'as observações', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);

      expect(action(tester, AppIcons.edit).onPressed, isNotNull);
      expect(action(tester, AppIcons.addParticipant).onPressed, isNotNull);
      expect(find.byTooltip('Editar dados do treinamento'), findsOneWidget);
      expect(find.byTooltip('Adicionar participante'), findsOneWidget);
      // O quadro "1f" não desenha os dois, mas o ADMIN precisa de ambos.
      expect(find.text('Em andamento'), findsOneWidget);
      expect(find.text('Pátio 3 — apresentar-se na portaria B às 07h30.'),
          findsOneWidget);
    });

    testWidgets('o adicionar fica na linha do título "Participantes", à direita',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);

      final title = tester.getCenter(find.text('Participantes'));
      final add = tester.getCenter(find.byTooltip('Adicionar participante'));
      expect(add.dy, closeTo(title.dy, 1));
      expect(add.dx, greaterThan(title.dx));
      expect(tester.getSize(find.widgetWithIcon(AppIconAction, AppIcons.addParticipant)),
          const Size(48, 48));
      // O ícone de 20 do quadro "1f" (Fase 8C).
      expect(tester.widget<Icon>(find.byIcon(AppIcons.addParticipant)).size, 20);
    });

    testWidgets(
        'a linha do título "Participantes" do ADMIN tem 62 de altura, como a do '
        'quadro "1f" (15 + 32 + 15): o alvo de 48 começa 7 abaixo do topo dela',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);

      final row = find
          .ancestor(of: find.text('Participantes'), matching: find.byType(Padding))
          .first;
      final target = find.widgetWithIcon(AppIconAction, AppIcons.addParticipant);
      expect(find.descendant(of: row, matching: target), findsOneWidget);
      expect(tester.getSize(row).height, 62);
      expect(tester.getTopLeft(target).dy - tester.getTopLeft(row).dy, 7);
    });

    testWidgets('sessão planejada também aceita as ações de ADMIN',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester, withSession: session(status: SessionStatus.planejado));

      expect(action(tester, AppIcons.edit).onPressed, isNotNull);
      expect(action(tester, AppIcons.addParticipant).onPressed, isNotNull);
    });

    testWidgets(
        'ADMIN sem conexão: os dois continuam à vista, apagados, com o aviso '
        'do canvas', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await goOffline();

      await show(tester, withParticipants: [
        participant('2', 'Carlos Eduardo Nunes'),
      ]);

      expect(action(tester, AppIcons.edit).onPressed, isNull);
      expect(action(tester, AppIcons.addParticipant).onPressed, isNull);
      expect(
        find.text('Ações administrativas precisam de conexão. A avaliação '
            'continua funcionando offline.'),
        findsOneWidget,
      );
      expect(find.textContaining('atribuir precisa de internet'), findsNothing,
          reason: 'um aviso por vez');
    });

    testWidgets(
        'ADMIN em sessão concluída ou cancelada: apagados, e o aviso diz que '
        'os dados não mudam mais', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester, withSession: session(status: SessionStatus.concluido));

      expect(action(tester, AppIcons.edit).onPressed, isNull);
      expect(action(tester, AppIcons.addParticipant).onPressed, isNull);
      expect(
        find.text('Sessão concluída: os participantes ficam só para consulta, '
            'e os dados não podem mais ser alterados.'),
        findsOneWidget,
      );

      sessionStream.add(session(status: SessionStatus.cancelado));
      await tester.pump();

      expect(action(tester, AppIcons.edit).onPressed, isNull);
      expect(
        find.text('Sessão cancelada: os participantes ficam só para consulta, '
            'e os dados não podem mais ser alterados.'),
        findsOneWidget,
      );
    });

    testWidgets('consultor comum em sessão concluída vê o aviso de sempre',
        (tester) async {
      await show(tester, withSession: session(status: SessionStatus.concluido));

      expect(
        find.text('Sessão concluída: os participantes ficam só para consulta.'),
        findsOneWidget,
      );
    });

    testWidgets('antes de a sessão carregar, o lápis do ADMIN já está lá, apagado',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await tester.pumpWidget(
        withProviders(
          const MaterialApp(home: SessionDetailScreen(sessionId: 'sess-1')),
        ),
      );
      await tester.pump();

      expect(action(tester, AppIcons.edit).onPressed, isNull);
    });
  });

  group('consultores da sessão (Fase 6B)', () {
    AppIconAction action(WidgetTester tester, IconData icon) =>
        tester.widget<AppIconAction>(find.widgetWithIcon(AppIconAction, icon));

    testWidgets('consultor comum não vê o ícone de pessoas nem a contagem',
        (tester) async {
      await show(tester);
      consultantsStream.add(const [carla, rafael, tatiane]);
      await tester.pump();

      expect(find.byTooltip('Consultores da sessão'), findsNothing);
      expect(find.byIcon(AppIcons.consultants), findsNothing);
      expect(find.textContaining('consultor'), findsNothing);
    });

    testWidgets(
        'ADMIN vê o ícone de pessoas entre o lápis e o indicador de envio, '
        'como no quadro "1f"', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);

      expect(action(tester, AppIcons.consultants).onPressed, isNotNull);
      final edit = tester.getCenter(find.byTooltip('Editar dados do treinamento'));
      final people = tester.getCenter(find.byTooltip('Consultores da sessão'));
      final sync = tester.getCenter(find.byType(SyncStatusIndicator));
      expect(people.dx, greaterThan(edit.dx));
      expect(people.dx, lessThan(sync.dx));
      expect(people.dy, edit.dy);
      expect(
        tester.getSize(find.widgetWithIcon(AppIconAction, AppIcons.consultants)),
        const Size(48, 48),
      );
    });

    testWidgets(
        'o ícone de pessoas fica ligado sem conexão e em sessão concluída: a '
        'tela de lá abre para leitura', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await goOffline();

      await show(tester, withSession: session(status: SessionStatus.concluido));

      expect(action(tester, AppIcons.edit).onPressed, isNull);
      expect(action(tester, AppIcons.consultants).onPressed, isNotNull);
    });

    testWidgets(
        'o cabeçalho do ADMIN mostra "3 consultores" depois da data, com o '
        'ícone do quadro', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);
      expect(find.textContaining('consultor'), findsNothing,
          reason: 'os consultores ainda não chegaram do cache');

      consultantsStream.add(const [carla, rafael, tatiane]);
      await tester.pump();

      final label = find.text('3 consultores');
      expect(label, findsOneWidget);
      final date = tester.getRect(find.text('12 set 2026'));
      final count = tester.getRect(label);
      final chip = tester.getRect(find.text('Em andamento'));
      // Na ordem de leitura: à direita na mesma linha, ou na linha de baixo
      // quando não cabe (a fonte de teste é mais larga que a do app).
      bool comesAfter(Rect later, Rect earlier) =>
          later.top >= earlier.bottom ||
          ((later.center.dy - earlier.center.dy).abs() < 2 &&
              later.left > earlier.right);
      expect(comesAfter(count, date), isTrue, reason: 'a contagem vem depois da data');
      expect(comesAfter(chip, count), isTrue, reason: 'o status vem por último');

      // O ícone fica à esquerda do texto, a 5 dele, como os outros dois.
      final icon = tester.getRect(find.byIcon(AppIcons.consultantCount));
      expect(count.left - icon.right, 5);
      expect(icon.width, 17);
    });

    testWidgets('com um consultor só, o singular; sem nenhum no aparelho, some',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);

      await show(tester);
      consultantsStream.add(const [carla]);
      await tester.pump();
      expect(find.text('1 consultor'), findsOneWidget);

      consultantsStream.add(const []);
      await tester.pump();
      expect(find.textContaining('consultor'), findsNothing);
      expect(find.byIcon(AppIcons.consultantCount), findsNothing);
    });

    testWidgets(
        'num celular de 360 de largura, a barra do ADMIN com os três ícones e '
        'o cabeçalho com a contagem não estouram', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        withProviders(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: const SessionDetailScreen(sessionId: 'sess-1'),
          ),
        ),
      );
      sessionStream.add(session());
      participantsStream.add(const []);
      localStream.add(const []);
      consultantsStream.add(const [carla, rafael, tatiane]);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('3 consultores'), findsOneWidget);
      expect(find.byTooltip('Consultores da sessão'), findsOneWidget);
    });
  });

  group('o ADMIN desatribui pelo ⋮ da linha (Fase 6B)', () {
    late SessionParticipant marcos;

    setUp(() {
      marcos = participant(
        '3',
        'Marcos Vinícius Alves',
        status: ParticipantStatus.emAvaliacao,
        assignedTo: 'c-outro',
        assignedName: 'Rafael Lima',
      );
      when(() => auth.currentUser).thenReturn(admin);
      when(() => participants.unassign(any()))
          .thenAnswer((_) async => const Success<void>(null));
    });

    Finder menuOf(String id) => find.byKey(ValueKey('menu-$id'));

    PopupMenuButton<Object?> menuButton(WidgetTester tester, String id) =>
        tester.widget<PopupMenuButton<Object?>>(
          find.descendant(
            of: find.byKey(ValueKey('participante-$id')),
            matching: find.byWidgetPredicate((w) => w is PopupMenuButton),
          ),
        );

    /// Abre o ⋮ da linha e escolhe "Desatribuir participante".
    Future<void> chooseUnassign(WidgetTester tester, String id) async {
      await tester.tap(menuOf(id));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Desatribuir participante'));
      await tester.pumpAndSettle();
    }

    testWidgets('consultor comum: na linha de quem está com outro, o ⋮ só tem '
        '"Editar participante"', (tester) async {
      when(() => auth.currentUser).thenReturn(consultora);

      await show(tester, withParticipants: [marcos]);
      await tester.tap(menuOf('3'));
      await tester.pumpAndSettle();

      expect(find.text('Em avaliação com outro consultor.'), findsOneWidget);
      expect(find.text('Editar participante'), findsOneWidget);
      expect(find.text('Desatribuir participante'), findsNothing);
    });

    testWidgets(
        'o ADMIN vê o ⋮ em toda linha, num alvo de 48dp com o ícone na margem '
        'da lista (na linha de quem está com outro, sem seta)', (tester) async {
      await show(tester, withParticipants: [
        participant('1', 'Ana Paula Ribeiro',
            status: ParticipantStatus.emAvaliacao, assignedTo: 'c-admin'),
        participant('2', 'Carlos Eduardo Nunes'),
        marcos,
        participant('4', 'Juliana Freitas Costa',
            status: ParticipantStatus.aprovado, score: 86.4),
      ]);

      expect(find.byIcon(AppIcons.more), findsNWidgets(4));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('participante-3')),
          matching: find.byIcon(AppIcons.more),
        ),
        findsOneWidget,
      );
      expect(menuButton(tester, '3').enabled, isTrue);
      expect(find.byTooltip('Mais opções'), findsNWidgets(4));

      final target = tester.getRect(
        find.ancestor(of: menuOf('3'), matching: find.byType(SizedBox)).first,
      );
      expect(target.size, const Size(48, 32));
      // A tela de teste tem 420 de largura; a margem da lista é de 20.
      expect(
        tester.getRect(find.descendant(
          of: find.byKey(const ValueKey('participante-3')),
          matching: find.byIcon(AppIcons.more),
        )).right,
        420 - 20 - 2,
      );
      // A nota de baixo continua na margem de sempre.
      final row = tester.getRect(find.byKey(const ValueKey('participante-3')));
      final note = tester.getRect(find.text('Em avaliação com outro consultor.'));
      expect(note.left - row.left, 20);
      // A linha não abre nada: quem age é o menu.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('participante-3')),
          matching: find.byIcon(AppIcons.chevronRight),
        ),
        findsNothing,
      );
    });


    // Editar dados do participante (01/12/2026).
    Future<void> openMenu(WidgetTester tester, String id) async {
      await tester.tap(menuOf(id));
      await tester.pumpAndSettle();
    }

    testWidgets('consultor comum tem o ⋮ em toda linha com a sessão em andamento',
        (tester) async {
      when(() => auth.currentUser).thenReturn(consultora);

      await show(tester, withParticipants: [
        participant('2', 'Carlos Eduardo Nunes'),
        participant('4', 'Juliana Freitas Costa',
            status: ParticipantStatus.aprovado, score: 86.4),
      ]);

      expect(find.byIcon(AppIcons.more), findsNWidgets(2));
      expect(menuButton(tester, '2').enabled, isTrue);
    });

    testWidgets('consultor comum em sessão concluída não tem o ⋮', (tester) async {
      when(() => auth.currentUser).thenReturn(consultora);

      await show(
        tester,
        withSession: session(status: SessionStatus.concluido),
        withParticipants: [participant('2', 'Carlos Eduardo Nunes')],
      );

      expect(find.byIcon(AppIcons.more), findsNothing);
    });

    testWidgets('consultor comum sem conexão: o ⋮ fica apagado', (tester) async {
      when(() => auth.currentUser).thenReturn(consultora);
      await goOffline();

      await show(tester, withParticipants: [participant('2', 'Carlos Eduardo Nunes')]);

      expect(menuButton(tester, '2').enabled, isFalse);
    });

    testWidgets('na linha de quem está com outro, o menu tem Desatribuir e Editar',
        (tester) async {
      await show(tester, withParticipants: [marcos]);
      await openMenu(tester, '3');

      expect(find.text('Desatribuir participante'), findsOneWidget);
      expect(find.text('Editar participante'), findsOneWidget);
    });

    testWidgets('nas outras linhas, o menu tem só "Editar participante"',
        (tester) async {
      await show(tester, withParticipants: [participant('2', 'Carlos Eduardo Nunes')]);
      await openMenu(tester, '2');

      expect(find.text('Editar participante'), findsOneWidget);
      expect(find.text('Desatribuir participante'), findsNothing);
    });

    testWidgets('onde a linha abre algo, o ⋮ fica logo acima da seta', (tester) async {
      await show(tester, withParticipants: [
        participant('4', 'Juliana Freitas Costa',
            status: ParticipantStatus.aprovado, score: 86.4),
      ]);

      final row = find.byKey(const ValueKey('participante-4'));
      final dots = tester.getRect(find.descendant(of: row, matching: find.byIcon(AppIcons.more)));
      final arrow =
          tester.getRect(find.descendant(of: row, matching: find.byIcon(AppIcons.chevronRight)));

      expect(dots.bottom, lessThanOrEqualTo(arrow.top + 0.01));
      expect(dots.center.dx, closeTo(arrow.center.dx, 0.5));
    });

    testWidgets('a seta fica no meio da linha e o ⋮, menor, acima dela sem encostar',
        (tester) async {
      await show(tester, withParticipants: [
        participant('4', 'Juliana Freitas Costa',
            status: ParticipantStatus.aprovado, score: 86.4),
      ]);

      final row = find.byKey(const ValueKey('participante-4'));
      final dots = tester.getRect(find.descendant(of: row, matching: find.byIcon(AppIcons.more)));
      final arrow =
          tester.getRect(find.descendant(of: row, matching: find.byIcon(AppIcons.chevronRight)));
      final name = tester.getRect(find.text('Juliana Freitas Costa'));
      final chip = tester.getRect(find.text('Aprovado · 86%'));

      expect(dots.width, closeTo(20, 0.5));
      // O ⋮ acompanha o recuo de cima (19): 4 abaixo do que ficava com 15.
      expect(dots.top - tester.getRect(row).top, closeTo(4 + 6, 0.5));
      // O ⋮ na altura do nome ou acima, na mesma coluna da seta, sem tocá-la.
      expect(dots.center.dy, lessThanOrEqualTo(name.center.dy));
      expect(dots.bottom, lessThanOrEqualTo(arrow.top));
      expect(dots.center.dx, closeTo(arrow.center.dx, 0.5));
      // A seta e a tag, centradas na vertical uma com a outra.
      expect(arrow.center.dy, closeTo(chip.center.dy, 1));
    });

    testWidgets('sem conexão, o menu inteiro fica apagado (Editar também precisa de internet)',
        (tester) async {
      await goOffline();

      await show(tester, withParticipants: [participant('2', 'Carlos Eduardo Nunes')]);

      expect(menuButton(tester, '2').enabled, isFalse);
    });

    testWidgets(
        'as linhas mantêm os recuos de sempre, com ou sem o ⋮: 20 dos lados e '
        '15 em cima e embaixo', (tester) async {
      await show(tester, withParticipants: [
        participant('2', 'Carlos Eduardo Nunes'),
        marcos,
      ]);

      // A linha pendente, com o "Atribuir a mim" embaixo.
      final pending = tester.getRect(find.byKey(const ValueKey('participante-2')));
      final pendingName = tester.getRect(find.text('Carlos Eduardo Nunes'));
      final assign = tester.getRect(find.byKey(const ValueKey('atribuir-2')));
      expect(pendingName.left - pending.left, 20);
      // 0,8 do traço de cima mais os 19 do recuo (4 a mais que embaixo).
      expect(pendingName.top - pending.top, closeTo(19.8, 0.01));
      expect(assign.left - pending.left, 20);
      expect(pending.right - assign.right, 20);
      expect(pending.bottom - assign.bottom, 15);

      // A linha com o ⋮: o nome e a nota na mesma margem.
      final other = tester.getRect(find.byKey(const ValueKey('participante-3')));
      final otherName = tester.getRect(find.text('Marcos Vinícius Alves'));
      final note = tester.getRect(find.text('Em avaliação com outro consultor.'));
      expect(otherName.left - other.left, 20);
      expect(other.bottom - note.bottom, 15);
    });

    testWidgets(
        'o menu oferece "Desatribuir participante", e a confirmação diz com '
        'quem está e para onde volta', (tester) async {
      await show(tester, withParticipants: [marcos]);

      await tester.tap(menuOf('3'));
      await tester.pumpAndSettle();
      expect(find.text('Desatribuir participante'), findsOneWidget);

      await tester.tap(find.text('Desatribuir participante'));
      await tester.pumpAndSettle();

      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(
          of: dialog,
          matching: find.text('Desatribuir Marcos Vinícius Alves?'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dialog,
          matching: find.text(
            'Está em avaliação com Rafael Lima. Ao desatribuir, volta para '
            'Pendente e pode ser avaliado por outro consultor.',
          ),
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Voltar'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Desatribuir'), findsOneWidget);
      verifyNever(() => participants.unassign(any()));
    });

    testWidgets('numa reavaliação, a confirmação diz que volta para Não '
        'recomendado', (tester) async {
      await show(tester, withParticipants: [
        participant(
          '3',
          'Marcos Vinícius Alves',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-outro',
          assignedName: 'Rafael Lima',
          score: 62,
        ),
      ]);

      await chooseUnassign(tester, '3');

      expect(
        find.text(
          'Está em avaliação com Rafael Lima. Ao desatribuir, volta para Não '
          'recomendado e pode ser avaliado por outro consultor.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('sem o nome do consultor no aparelho, a confirmação fala em '
        'outro consultor', (tester) async {
      await show(tester, withParticipants: [
        participant('3', 'Marcos Vinícius Alves',
            status: ParticipantStatus.emAvaliacao, assignedTo: 'c-outro'),
      ]);

      await chooseUnassign(tester, '3');

      expect(
        find.text(
          'Está em avaliação com outro consultor. Ao desatribuir, volta para '
          'Pendente e pode ser avaliado por outro consultor.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('"Voltar" fecha a confirmação sem desatribuir', (tester) async {
      await show(tester, withParticipants: [marcos]);
      await chooseUnassign(tester, '3');

      await tester.tap(find.widgetWithText(TextButton, 'Voltar'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      verifyNever(() => participants.unassign(any()));
    });

    testWidgets('confirmando, desatribui e avisa com o nome do participante',
        (tester) async {
      await show(tester, withParticipants: [marcos]);
      await chooseUnassign(tester, '3');

      await tester.tap(find.widgetWithText(FilledButton, 'Desatribuir'));
      await tester.pumpAndSettle();

      verify(() => participants.unassign('3')).called(1);
      expect(find.text('Marcos Vinícius Alves foi desatribuído.'), findsOneWidget);
    });

    testWidgets(
        'com a resposta demorando: a linha gira no lugar do ⋮, e o ⋮ das '
        'outras linhas não abre', (tester) async {
      final reply = Completer<Result<void>>();
      when(() => participants.unassign('3')).thenAnswer((_) => reply.future);
      final bruno = participant(
        '7',
        'Bruno Lima',
        status: ParticipantStatus.emAvaliacao,
        assignedTo: 'c-outro',
        assignedName: 'Rafael Lima',
      );
      await show(tester, withParticipants: [marcos, bruno]);
      await chooseUnassign(tester, '3');

      await tester.tap(find.widgetWithText(FilledButton, 'Desatribuir'));
      await tester.pump();
      // Um quadro no meio do envio.
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byKey(const ValueKey('desatribuindo-3')), findsOneWidget);
      expect(menuOf('3'), findsNothing);
      expect(menuButton(tester, '7').enabled, isFalse);
      expect(find.textContaining('foi desatribuído'), findsNothing);

      reply.complete(const Success<void>(null));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('desatribuindo-3')), findsNothing);
      expect(menuButton(tester, '7').enabled, isTrue);
      expect(find.text('Marcos Vinícius Alves foi desatribuído.'), findsOneWidget);
    });

    testWidgets('recusado pelo servidor: o motivo aparece', (tester) async {
      when(() => participants.unassign('3')).thenAnswer(
        (_) async => const Failure(
          ApiException(
            message: 'Um ou mais participantes não estão em avaliação',
            statusCode: 409,
          ),
          'Um ou mais participantes não estão em avaliação',
        ),
      );
      await show(tester, withParticipants: [marcos]);
      await chooseUnassign(tester, '3');

      await tester.tap(find.widgetWithText(FilledButton, 'Desatribuir'));
      await tester.pumpAndSettle();

      expect(
        find.text('Um ou mais participantes não estão em avaliação'),
        findsOneWidget,
      );
      expect(find.textContaining('foi desatribuído'), findsNothing);
    });

    testWidgets('sem conexão, o ⋮ continua à vista, apagado, e não abre',
        (tester) async {
      await goOffline();

      await show(tester, withParticipants: [marcos]);

      expect(find.byIcon(AppIcons.more), findsOneWidget);
      expect(menuButton(tester, '3').enabled, isFalse);
      expect(
        tester.widget<Icon>(find.byIcon(AppIcons.more)).color,
        AppColors.textMuted,
      );
      // O motivo é o aviso que a lista já mostra.
      expect(
        find.text('Ações administrativas precisam de conexão. A avaliação '
            'continua funcionando offline.'),
        findsOneWidget,
      );

      await tester.tap(menuOf('3'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Desatribuir participante'), findsNothing);
    });

    testWidgets(
        'em sessão concluída, o ⋮ segue à vista: só "Editar participante" vale, '
        '"Desatribuir" fica apagado', (tester) async {
      await show(
        tester,
        withSession: session(status: SessionStatus.concluido),
        withParticipants: [marcos],
      );

      expect(menuButton(tester, '3').enabled, isTrue);
      await tester.tap(menuOf('3'));
      await tester.pumpAndSettle();

      PopupMenuItem<Object?> item(String label) =>
          tester.widget<PopupMenuItem<Object?>>(
            find.ancestor(
              of: find.text(label),
              matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
            ),
          );
      expect(item('Desatribuir participante').enabled, isFalse);
      expect(item('Editar participante').enabled, isTrue);
    });

    testWidgets(
        'num celular de 360 de largura com a fonte ampliada, a linha com o '
        'chip e o ⋮ não estoura', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        withProviders(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: const TextScaler.linear(1.3)),
              child: child!,
            ),
            home: const SessionDetailScreen(sessionId: 'sess-1'),
          ),
        ),
      );
      sessionStream.add(session());
      participantsStream.add([marcos]);
      localStream.add(const []);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(tester.getSize(menuOf('3')).height, 32);
      // O ícone (20) fica centrado no alvo de 48, 14 para dentro da margem.
      expect(tester.getRect(find.byIcon(AppIcons.more)).right, 360 - 20 - 2);
    });
  });

  group('navegação pelas rotas reais', () {
    /// O detalhe aberto pelo `createRouter` de produção; devolve o router,
    /// para o teste empilhar outra rota real por cima.
    Future<GoRouter> showWithRouter(
      WidgetTester tester,
      List<SessionParticipant> list,
    ) async {
      tallScreen(tester);
      final router = createRouter(
        auth,
        initialLocation: AppRoutes.sessionDetail('sess-1'),
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        withProviders(MaterialApp.router(routerConfig: router)),
      );
      sessionStream.add(session());
      participantsStream.add(list);
      await tester.pump();
      return router;
    }

    testWidgets('o meu participante abre o checklist de verdade',
        (tester) async {
      final ana = participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu');
      when(() => participants.watchParticipant('1'))
          .thenAnswer((_) => Stream.value(ana));
      await showWithRouter(tester, [ana]);

      await tester.tap(find.text('Ana Paula Ribeiro'));
      await tester.pumpAndSettle();

      final screen = tester.widget<ChecklistScreen>(find.byType(ChecklistScreen));
      expect(screen.fromResult, isFalse, reason: 'o voltar leva ao detalhe');
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
    });

    testWidgets(
        'o checklist aberto pelo "Reavaliar" do Resultado (?origem=resultado) '
        'sabe que tem o Resultado embaixo', (tester) async {
      final ana = participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.necessitaReavaliacao, score: 62);
      when(() => participants.watchParticipant('1'))
          .thenAnswer((_) => Stream.value(ana));
      final router = await showWithRouter(tester, [ana]);

      // O que o "Reavaliar" do Resultado faz, pela rota de produção.
      router.push(AppRoutes.participantChecklist('sess-1', '1', fromResult: true));
      await tester.pumpAndSettle();

      final screen = tester.widget<ChecklistScreen>(find.byType(ChecklistScreen));
      expect(screen.participantId, '1');
      expect(screen.fromResult, isTrue);
    });

    testWidgets('dois toques rápidos na linha abrem um checklist só (Fase 8C)',
        (tester) async {
      final ana = participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu');
      when(() => participants.watchParticipant('1'))
          .thenAnswer((_) => Stream.value(ana));
      await showWithRouter(tester, [ana]);

      await tester.tap(find.text('Ana Paula Ribeiro'));
      // O segundo toque antes do próximo quadro: a rota nova ainda não
      // está montada.
      await tester.tap(find.text('Ana Paula Ribeiro'));
      await tester.pumpAndSettle();

      expect(find.byType(ChecklistScreen, skipOffstage: false), findsOneWidget);
    });

    testWidgets(
        'dois toques rápidos no lápis do ADMIN abrem uma tela só (Fase 8C)',
        (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await showWithRouter(tester, [participant('1', 'Ana Paula Ribeiro')]);

      await tester.tap(find.byTooltip('Editar dados do treinamento'));
      // O segundo toque antes do próximo quadro: a rota nova ainda não
      // está montada.
      await tester.tap(find.byTooltip('Editar dados do treinamento'));
      // A 1.12 anima o skeleton enquanto carrega: sem `pumpAndSettle`.
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(SessionEditScreen, skipOffstage: false), findsOneWidget);
    });

    testWidgets('um concluído abre o Resultado', (tester) async {
      final juliana = participant('4', 'Juliana Freitas Costa',
          status: ParticipantStatus.aprovado, score: 86);
      when(() => participants.watchParticipant('4'))
          .thenAnswer((_) => Stream.value(juliana));
      when(() => participants.fetchAssessment('4'))
          .thenAnswer((_) async => const Success(null));
      when(() => assessments.findByParticipant('4')).thenAnswer((_) async => null);
      await showWithRouter(tester, [juliana]);

      await tester.tap(find.text('Juliana Freitas Costa'));
      await tester.pumpAndSettle();

      final screen = tester.widget<ResultScreen>(find.byType(ResultScreen));
      expect(screen.participantId, '4');
      expect(screen.justConfirmed, isFalse);
      expect(find.text('Avaliação concluída'), findsOneWidget);
      expect(find.text('86,0%'), findsOneWidget);
    });

    testWidgets('a linha "Na fila" abre o Resultado, só para leitura', (tester) async {
      final ana = participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu');
      final queued = local('1', LocalSyncStatus.pendingSync, score: 86.6667);
      when(() => participants.watchParticipant('1'))
          .thenAnswer((_) => Stream.value(ana));
      when(() => assessments.findByParticipant('1')).thenAnswer((_) async => queued);
      when(() => assessments.loadItems(queued.id)).thenAnswer((_) async => const []);
      await showWithRouter(tester, [ana]);
      localStream.add([queued]);
      await tester.pump();

      await tester.tap(find.text('Ana Paula Ribeiro'));
      await tester.pumpAndSettle();

      final screen = tester.widget<ResultScreen>(find.byType(ResultScreen));
      expect(screen.justConfirmed, isFalse);
      expect(find.byType(ChecklistScreen), findsNothing);
      expect(find.text('Avaliação concluída'), findsOneWidget);
    });

    testWidgets(
        'o Resultado de logo depois do "Confirmar" (?confirmada=1) traz o '
        '"Próximo participante", que volta ao detalhe', (tester) async {
      final ana = participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.emAvaliacao, assignedTo: 'c-eu');
      final queued = local('1', LocalSyncStatus.pendingSync, score: 86.6667);
      when(() => participants.watchParticipant('1'))
          .thenAnswer((_) => Stream.value(ana));
      when(() => assessments.findByParticipant('1')).thenAnswer((_) async => queued);
      when(() => assessments.loadItems(queued.id)).thenAnswer((_) async => const []);
      final router = await showWithRouter(tester, [ana]);

      // O que o checklist faz depois do "Confirmar", pela rota de produção.
      router.push(AppRoutes.participantResult('sess-1', '1', justConfirmed: true));
      await tester.pumpAndSettle();

      final screen = tester.widget<ResultScreen>(find.byType(ResultScreen));
      expect(screen.participantId, '1');
      expect(screen.justConfirmed, isTrue);
      expect(find.text('Próximo participante'), findsOneWidget);

      await tester.tap(find.text('Próximo participante'));
      await tester.pumpAndSettle();

      expect(find.byType(ResultScreen), findsNothing);
      expect(find.byType(SessionDetailScreen), findsOneWidget);
      expect(find.text('Ana Paula Ribeiro'), findsOneWidget);
    });

    testWidgets('pendente e de outro consultor não abrem nada', (tester) async {
      await showWithRouter(tester, [
        participant('2', 'Carlos Eduardo Nunes'),
        participant('3', 'Marcos Vinícius Alves',
            status: ParticipantStatus.emAvaliacao, assignedTo: 'c-2'),
      ]);

      await tester.tap(find.text('Carlos Eduardo Nunes'));
      await tester.tap(find.text('Marcos Vinícius Alves'));
      await tester.pumpAndSettle();

      expect(find.byType(ResultScreen), findsNothing);
      expect(find.byType(ChecklistScreen), findsNothing);
    });

    group('ADMIN', () {
      /// O detalhe do ADMIN pelas rotas reais. As telas de ADMIN assinam o
      /// mesmo cache depois: cada assinatura recebe a sessão de novo, como o
      /// banco de verdade faz (o stream de transmissão dos outros testes só
      /// entrega a quem já estava ouvindo).
      Future<GoRouter> showAdmin(WidgetTester tester) async {
        when(() => auth.currentUser).thenReturn(admin);
        when(() => sessions.watchSession('sess-1'))
            .thenAnswer((_) => Stream.value(session()));
        when(() => participants.watchBySession('sess-1'))
            .thenAnswer((_) => Stream.value(const []));
        final router = await showWithRouter(tester, const []);
        await tester.pumpAndSettle();
        // Só as chamadas daqui para a frente interessam (a abertura já baixou
        // a sessão uma vez).
        clearInteractions(participants);
        return router;
      }

      testWidgets(
          'o lápis abre "Dados do treinamento"; voltar de lá depois de salvar '
          'baixa a sessão de novo', (tester) async {
        final router = await showAdmin(tester);

        await tester.tap(find.byTooltip('Editar dados do treinamento'));
        await tester.pumpAndSettle();

        expect(find.byType(SessionEditScreen), findsOneWidget);

        router.pop(true);
        await tester.pumpAndSettle();

        expect(find.byType(SessionEditScreen), findsNothing);
        expect(find.byType(SessionDetailScreen), findsOneWidget);
        verify(() => participants.syncSession('sess-1')).called(1);
      });

      testWidgets('voltar de "Dados do treinamento" sem salvar não baixa nada',
          (tester) async {
        final router = await showAdmin(tester);
        await tester.tap(find.byTooltip('Editar dados do treinamento'));
        await tester.pumpAndSettle();

        router.pop();
        await tester.pumpAndSettle();

        expect(find.byType(SessionDetailScreen), findsOneWidget);
        verifyNever(() => participants.syncSession(any()));
      });

      testWidgets(
          'o adicionar abre "Adicionar participante"; fechar com alguém '
          'adicionado baixa a sessão de novo', (tester) async {
        final router = await showAdmin(tester);

        await tester.tap(find.byTooltip('Adicionar participante'));
        await tester.pumpAndSettle();

        expect(find.byType(AddParticipantScreen), findsOneWidget);

        router.pop(true);
        await tester.pumpAndSettle();

        expect(find.byType(AddParticipantScreen), findsNothing);
        verify(() => participants.syncSession('sess-1')).called(1);
      });

      testWidgets('"Editar participante" no ⋮ abre a tela de edição por cima da lista',
          (tester) async {
        when(() => auth.currentUser).thenReturn(admin);
        when(() => sessions.watchSession('sess-1'))
            .thenAnswer((_) => Stream.value(session()));
        final ana = participant('2', 'Ana Paula Ribeiro');
        when(() => participants.watchBySession('sess-1'))
            .thenAnswer((_) => Stream.value([ana]));
        when(() => participants.findParticipant('2')).thenAnswer((_) async => ana);
        await showWithRouter(tester, [ana]);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('menu-2')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Editar participante'));
        await tester.pumpAndSettle();

        expect(find.byType(EditParticipantScreen), findsOneWidget);
      });

      testWidgets('o ícone de pessoas abre "Consultores", e o voltar traz de '
          'volta ao detalhe', (tester) async {
        when(() => consultants.watchBySession('sess-1'))
            .thenAnswer((_) => Stream.value(const [carla, rafael]));
        when(() => consultants.fetchTeam())
            .thenAnswer((_) async => const Success([carla, rafael, tatiane]));
        final router = await showAdmin(tester);

        await tester.tap(find.byTooltip('Consultores da sessão'));
        await tester.pumpAndSettle();

        final screen = tester.widget<SessionConsultantsScreen>(
          find.byType(SessionConsultantsScreen),
        );
        expect(screen.sessionId, 'sess-1');

        router.pop();
        await tester.pumpAndSettle();

        expect(find.byType(SessionConsultantsScreen), findsNothing);
        expect(find.byType(SessionDetailScreen), findsOneWidget);
      });

      testWidgets('fechar "Adicionar participante" sem adicionar não baixa nada',
          (tester) async {
        final router = await showAdmin(tester);
        await tester.tap(find.byTooltip('Adicionar participante'));
        await tester.pumpAndSettle();

        router.pop(false);
        await tester.pumpAndSettle();

        expect(find.byType(SessionDetailScreen), findsOneWidget);
        verifyNever(() => participants.syncSession(any()));
      });
    });
  });

  group('tablet (Fase 7A)', () {
    /// O detalhe num tablet. [embedded]: o painel da direita em paisagem,
    /// que no app tem 1280 - 116 - 392 - 1 = 771 de largura.
    Future<void> showTablet(
      WidgetTester tester, {
      bool embedded = false,
      Size size = const Size(800, 2400),
      VoidCallback? onBack,
      List<SessionParticipant> withParticipants = const [],
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        withProviders(
          FormFactorScope(
            formFactor: FormFactor.tablet,
            child: MaterialApp(
              home: SessionDetailScreen(
                sessionId: 'sess-1',
                embedded: embedded,
                onBack: onBack,
              ),
            ),
          ),
        ),
      );
      sessionStream.add(session());
      participantsStream.add(withParticipants);
      localStream.add(const []);
      await tester.pump();
    }

    /// A linha (`Row`) mais próxima que tem a barra de progresso dentro.
    Finder progressRow() => find
        .ancestor(
          of: find.byType(LinearProgressIndicator),
          matching: find.byType(Row),
        )
        .first;

    final dois = [
      participant('1', 'Ana Paula Ribeiro',
          status: ParticipantStatus.aprovado, score: 86.4),
      participant('2', 'Carlos Eduardo Nunes'),
    ];

    testWidgets('retrato (quadro "4e"): barra de topo, logo de 56, título de 20 '
        'e 24 de recuo em tudo', (tester) async {
      await showTablet(tester, withParticipants: dois);

      expect(find.byType(AppTopBar), findsOneWidget);
      expect(tester.getSize(find.byType(CompanyLogo)), const Size(56, 56));
      expect(tester.getRect(find.byType(CompanyLogo)).left, 24);
      final title = tester.widget<Text>(find.text('Bracell Celulose'));
      expect(title.style!.fontSize, 20);
      expect(tester.getRect(find.text('Participantes')).left, 24);
      expect(tester.getRect(find.text('Ana Paula Ribeiro')).left, 24);
      expect(tester.getRect(find.text('Todos')).left, greaterThanOrEqualTo(24));
      expect(find.text('1 de 2 participantes avaliados'), findsOneWidget);
    });

    testWidgets('celular continua com logo de 52 e recuo de 20', (tester) async {
      await show(tester, withParticipants: dois);

      expect(tester.getSize(find.byType(CompanyLogo)), const Size(52, 52));
      expect(tester.getRect(find.text('Ana Paula Ribeiro')).left, 20);
      expect(
        tester.widget<Text>(find.text('Bracell Celulose')).style!.fontSize,
        18,
      );
    });

    testWidgets('o voltar da barra chama o onBack, quando ele vem',
        (tester) async {
      var backs = 0;
      await showTablet(tester, onBack: () => backs++);

      await tester.tap(find.byTooltip('Voltar'));
      await tester.pump();

      expect(backs, 1);
    });

    testWidgets('painel em paisagem, consultor (quadro "4c"): sem barra de '
        'topo e o progresso curto, de 240, à direita do nome', (tester) async {
      await showTablet(
        tester,
        embedded: true,
        size: const Size(771, 2400),
        withParticipants: dois,
      );

      expect(find.byType(AppTopBar), findsNothing);
      expect(find.text('Detalhe da sessão'), findsNothing);
      expect(find.text('1 de 2 avaliados'), findsOneWidget);
      expect(find.text('1 de 2 participantes avaliados'), findsNothing);
      final bar = tester.getRect(find.byType(LinearProgressIndicator));
      expect(bar.width, 240);
      expect(bar.right, 771 - 24);
      expect(
        find.descendant(of: progressRow(), matching: find.text('Bracell Celulose')),
        findsOneWidget,
      );
    });

    testWidgets('painel em paisagem, ADMIN (quadro "4d"): lápis e pessoas na '
        'linha da empresa, progresso na linha de local e data', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await showTablet(
        tester,
        embedded: true,
        size: const Size(771, 2400),
        withParticipants: dois,
      );

      final company = tester.getRect(find.text('Bracell Celulose'));
      final edit = tester.getRect(find.byTooltip('Editar dados do treinamento'));
      final people = tester.getRect(find.byTooltip('Consultores da sessão'));
      expect(edit.top, lessThan(company.bottom));
      expect(people.right, 771 - 24);
      expect(edit.right, people.left);

      final bar = tester.getRect(find.byType(LinearProgressIndicator));
      expect(bar.width, 240);
      expect(bar.right, 771 - 24);
      expect(
        find.descendant(of: progressRow(), matching: find.text('Itabira/MG')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: progressRow(), matching: find.text('Bracell Celulose')),
        findsNothing,
      );
    });

    testWidgets('no tablet, o ⋮ do ADMIN fica na margem de 24', (tester) async {
      when(() => auth.currentUser).thenReturn(admin);
      await showTablet(tester, withParticipants: [
        participant(
          '3',
          'Marcos Vinícius Alves',
          status: ParticipantStatus.emAvaliacao,
          assignedTo: 'c-outro',
          assignedName: 'Rafael Lima',
        ),
      ]);

      // O ícone do ⋮ (24) fica na margem; o "adicionar" (22) tem o alvo
      // de 48 na mesma posição, como no celular.
      expect(tester.getRect(find.byIcon(AppIcons.more)).right, 800 - 24 - 2);
      expect(
        tester.getRect(find.byTooltip('Adicionar participante')).right,
        800 - 12,
      );
    });
  });

  testWidgets(
      'vindo da aba Sincronizar, rola até o participante, longe da tela, e o pisca',
      (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      withProviders(
        const MaterialApp(
          home: SessionDetailScreen(
            sessionId: 'sess-1',
            revealParticipantId: 'p-30',
          ),
        ),
      ),
    );
    sessionStream.add(session());
    participantsStream.add([
      for (var i = 1; i <= 40; i++) participant('p-$i', 'Participante $i'),
    ]);
    localStream.add(const []);

    final row = find.byKey(const ValueKey('participante-p-30'));
    final flash = find.ancestor(of: row, matching: find.byType(RevealFlash));
    final tint = find.descendant(of: flash, matching: find.byType(ColoredBox));
    expect(row, findsNothing, reason: 'a linha 30 começa fora da área pintada');

    var flashed = false;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (tint.evaluate().isNotEmpty &&
          tester.widget<ColoredBox>(tint).color.a > 0) {
        flashed = true;
      }
    }

    expect(row, findsOneWidget);
    expect(tester.getRect(row).top, greaterThanOrEqualTo(0));
    expect(tester.getRect(row).bottom, lessThanOrEqualTo(800));
    expect(flashed, isTrue, reason: 'a linha pisca depois de chegar nela');
  });
}

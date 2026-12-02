import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:simtc/data/repositories/assessment_repository.dart';
import 'package:simtc/data/repositories/participant_repository.dart';
import 'package:simtc/data/services/api/api_client.dart';
import 'package:simtc/data/services/api/api_exception.dart';
import 'package:simtc/data/services/assessment_sync_service.dart';
import 'package:simtc/data/services/connectivity_service.dart';
import 'package:simtc/data/services/local/app_database.dart';
import 'package:simtc/utils/result.dart';

class _MockApiClient extends Mock implements ApiClient {}

class _MockParticipantRepository extends Mock implements ParticipantRepository {}

class _MockConnectivity extends Mock implements Connectivity {}

/// O repositório de participantes de verdade (reservas offline no banco), só
/// que o download de pós-envio é registrado em vez de ir à rede.
class _RealParticipants extends ParticipantRepository {
  _RealParticipants({
    required super.apiClient,
    required super.database,
    required super.currentUserId,
  });

  final List<String> refreshed = [];

  @override
  Future<Result<int>> syncSession(String sessionId) async {
    refreshed.add(sessionId);
    return const Success(0);
  }
}

/// O repositório de verdade, com uma falha ao entrar: o `claimUnowned` e a
/// primeira leitura da fila podem quebrar (erro do banco local).
class _FailingEntryRepository extends AssessmentRepository {
  _FailingEntryRepository({
    required super.database,
    this.failClaim = false,
    this.failFirstQueueRead = false,
  });

  final bool failClaim;
  final bool failFirstQueueRead;

  @override
  Future<void> claimUnowned(String ownerUserId) async {
    if (failClaim) throw Exception('disco cheio');
    return super.claimUnowned(ownerUserId);
  }

  @override
  Stream<List<LocalAssessment>> watchQueue(String ownerUserId) {
    final real = super.watchQueue(ownerUserId);
    if (!failFirstQueueRead) return real;
    return Stream<List<LocalAssessment>>.multi((controller) {
      controller.addError(Exception('leitura falhou'));
      final subscription = real.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      controller.onCancel = subscription.cancel;
    });
  }
}

/// O catálogo termina de gravar logo depois de a rodada ver que ele faltava.
class _CatalogArrivesMidRound extends AssessmentRepository {
  _CatalogArrivesMidRound({required super.database}) : _db = database;

  final AppDatabase _db;
  bool _arrived = false;

  @override
  Future<bool> waitsForCatalog(List<LocalAssessment> assessments) async {
    final waits = await super.waitsForCatalog(assessments);
    if (waits && !_arrived) {
      _arrived = true;
      await _db.into(_db.assessmentCategories).insert(
          AssessmentCategoriesCompanion.insert(id: 'cat-1', code: 'A', name: 'Antes', order: 1));
      await _db.into(_db.infractions).insert(InfractionsCompanion.insert(
          id: 'inf-1', categoryId: 'cat-1', description: 'Cinto', order: 1));
      await _db.into(_db.infractionNotes).insert(InfractionNotesCompanion.insert(
          id: 'note-m', infractionId: 'inf-1', noteType: 'M', deduction: 3));
      // O aviso do catálogo chega antes de a rodada marcar a espera.
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    return waits;
  }
}

void main() {
  late AppDatabase db;
  late AssessmentRepository assessments;
  late _MockApiClient api;
  late _MockParticipantRepository participants;
  late _MockConnectivity plugin;
  late StreamController<List<ConnectivityResult>> network;
  late ConnectivityService connectivity;
  late ValueNotifier<String?> user;

  /// Cada envio que chegou ao "backend", com os itens do corpo.
  late List<List<Map<String, dynamic>>> sent;
  AssessmentSyncService? service;

  const semRede = ApiException(message: 'Sem conexão', isNetworkError: true);

  /// A resposta do `POST /practical-assessments/sync` real: 201, item a item.
  Response<List<dynamic>> reply(
    List<Map<String, dynamic>> payload,
    String? Function(String trainingParticipantId) errorFor,
  ) {
    return Response<List<dynamic>>(
      requestOptions: RequestOptions(path: AssessmentSyncService.syncPath),
      statusCode: 201,
      data: [
        for (final item in payload)
          {
            'trainingParticipantId': item['trainingParticipantId'],
            'status': errorFor(item['trainingParticipantId'] as String) == null
                ? 'fulfilled'
                : 'rejected',
            'error': errorFor(item['trainingParticipantId'] as String),
          },
      ],
    );
  }

  List<Map<String, dynamic>> payloadOf(Invocation invocation) =>
      (invocation.namedArguments[#data] as List).cast<Map<String, dynamic>>();

  void answer(String? Function(String trainingParticipantId) errorFor) {
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      final payload = payloadOf(invocation);
      sent.add(payload);
      return reply(payload, errorFor);
    });
  }

  void acceptAll() => answer((_) => null);

  void failWith(ApiException error) {
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      sent.add(payloadOf(invocation));
      throw error;
    });
  }

  /// Só o `POST sync` falha; o `assign-offline` segue o que o teste definiu.
  void failWithOnSync(ApiException error) {
    when(() => api.post<List<dynamic>>(AssessmentSyncService.syncPath,
        data: any(named: 'data'))).thenAnswer((invocation) async {
      sent.add(payloadOf(invocation));
      throw error;
    });
  }

  Future<void> useConnectivity(ConnectivityResult result) async {
    when(plugin.checkConnectivity).thenAnswer((_) async => [result]);
    connectivity.dispose();
    connectivity = ConnectivityService(connectivity: plugin);
    await connectivity.initialize();
  }

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    assessments = AssessmentRepository(database: db);
    api = _MockApiClient();
    participants = _MockParticipantRepository();
    plugin = _MockConnectivity();
    network = StreamController<List<ConnectivityResult>>.broadcast();
    when(plugin.checkConnectivity).thenAnswer((_) async => [ConnectivityResult.wifi]);
    when(() => plugin.onConnectivityChanged).thenAnswer((_) => network.stream);
    connectivity = ConnectivityService(connectivity: plugin);
    await connectivity.initialize();
    user = ValueNotifier<String?>('user-1');
    sent = [];
    when(() => participants.syncSession(any()))
        .thenAnswer((_) async => const Success(0));
    // Sem reservas offline: o serviço as lê a cada rodada e as segue.
    when(() => participants.watchOfflineAssignments(any()))
        .thenAnswer((_) => const Stream<List<OfflineAssignment>>.empty());
    when(() => participants.loadPendingAssignments(any()))
        .thenAnswer((_) async => const <OfflineAssignment>[]);
    acceptAll();
  });

  tearDown(() async {
    service?.dispose();
    service = null;
    user.dispose();
    connectivity.dispose();
    await network.close();
    await db.close();
  });

  AssessmentSyncService startService({
    List<Duration> retryDelays = const [Duration(hours: 1)],
    AssessmentRepository? repository,
    ParticipantRepository? participantRepository,
    DateTime Function()? now,
  }) {
    final started = AssessmentSyncService(
      apiClient: api,
      assessments: repository ?? assessments,
      participants: participantRepository ?? participants,
      connectivity: connectivity,
      authChanges: user,
      currentUserId: () => user.value,
      now: now ?? () => DateTime(2026, 9, 29, 9, 15),
      retryDelays: retryDelays,
    );
    service = started..start();
    return started;
  }

  /// O que o "Confirmar" da tela 1.6 deixa no banco.
  Future<LocalAssessment> confirmed(
    String participantId, {
    String owner = 'user-1',
  }) async {
    final draft = await assessments.openDraft(
      trainingParticipantId: participantId,
      sessionId: 'sess-1',
      ownerUserId: owner,
      consultantId: 'c-eu',
    );
    await assessments.confirm(draft.id, participantName: 'P $participantId', score: 90);
    return draft;
  }

  Future<LocalAssessment> row(String id) {
    return (db.select(db.localAssessments)..where((t) => t.id.equals(id)))
        .getSingle();
  }

  Future<LocalSyncStatus> statusOf(String id) async => (await row(id)).syncStatus;

  /// Espera o trabalho assíncrono do serviço (streams do drift, envio)
  /// cumprir [condition].
  Future<void> until(FutureOr<bool> Function() condition) async {
    for (var i = 0; i < 400; i++) {
      if (await condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    fail('a condição não se cumpriu a tempo');
  }

  test('confirmar com rede envia sozinho, e a aceita sai da fila', () async {
    final sync = startService();

    final a = await confirmed('tp-1');

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
    expect(sent, hasLength(1));
    expect(sent.single.single['trainingParticipantId'], 'tp-1');
    await until(() => sync.queue.isEmpty);
    verify(() => participants.syncSession('sess-1')).called(1);
  });

  test(
      'ao entrar, sai o que já estava no aparelho — inclusive as avaliações '
      'sem dono, da Fase 4', () async {
    user.value = null;
    final mine = await confirmed('tp-1');
    final legacy = await confirmed('tp-2', owner: 'quem-for');
    await (db.update(db.localAssessments)..where((t) => t.id.equals(legacy.id)))
        .write(const LocalAssessmentsCompanion(ownerUserId: Value(null)));
    startService();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent, isEmpty, reason: 'ninguém logado, nada sai');

    user.value = 'user-1';

    await until(() async =>
        await statusOf(mine.id) == LocalSyncStatus.synced &&
        await statusOf(legacy.id) == LocalSyncStatus.synced);
    expect(sent.single.map((p) => p['trainingParticipantId']),
        unorderedEquals(['tp-1', 'tp-2']));
    expect((await row(legacy.id)).ownerUserId, 'user-1');
  });

  test('avaliação de outro consultor não sai no nome de quem está logado',
      () async {
    final theirs = await confirmed('tp-1', owner: 'user-2');
    final mine = await confirmed('tp-2');

    startService();

    await until(() async => await statusOf(mine.id) == LocalSyncStatus.synced);
    expect(sent.expand((batch) => batch).map((p) => p['trainingParticipantId']),
        ['tp-2']);
    expect(await statusOf(theirs.id), LocalSyncStatus.pendingSync);
  });

  test('o backend recusando um item deixa só ele na fila, com o motivo',
      () async {
    answer((id) => id == 'tp-2' ? 'Foreign key constraint violated' : null);
    final ok = await confirmed('tp-1');
    final refused = await confirmed('tp-2');

    final sync = startService();

    await until(() async => await statusOf(refused.id) == LocalSyncStatus.error);
    expect(await statusOf(ok.id), LocalSyncStatus.synced);
    expect((await row(refused.id)).lastError, SendFailure.refused);
    await until(() => sync.queue.length == 1);
    expect(sync.queue.single.id, refused.id);
  });

  test(
      'sem rede, não tenta: a fila fica "Na fila" e sai sozinha quando a rede '
      'volta', () async {
    await useConnectivity(ConnectivityResult.none);
    final sync = startService();

    final a = await confirmed('tp-1');
    await until(() => sync.queue.length == 1);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent, isEmpty);
    expect(await statusOf(a.id), LocalSyncStatus.pendingSync);

    network.add([ConnectivityResult.wifi]);

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
  });

  test(
      'falha de rede marca a fila com o motivo e tenta de novo sozinha, '
      'depois da espera', () async {
    failWith(semRede);
    startService(retryDelays: const [Duration(milliseconds: 50)]);

    final a = await confirmed('tp-1');
    await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
    expect((await row(a.id)).lastError, SendFailure.noConnection);

    acceptAll();

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
    expect(sent, hasLength(2));
  });

  test('cada tipo de falha tem o seu motivo', () async {
    startService();
    final cases = [
      (
        const ApiException(message: 'x', isNetworkError: true, isTimeout: true),
        SendFailure.timeout,
      ),
      (const ApiException(message: 'x', statusCode: 503), SendFailure.serverDown),
      // O pedido inteiro recusado não é a recusa de um item (Fase 8D).
      (
        const ApiException(message: 'Consultor não identificado', statusCode: 409),
        SendFailure.sendFailed,
      ),
      (
        const ApiException(message: 'items must be an array', statusCode: 400),
        SendFailure.sendFailed,
      ),
    ];

    for (var i = 0; i < cases.length; i++) {
      final (error, reason) = cases[i];
      failWith(error);
      final a = await confirmed('tp-$i');
      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      expect((await row(a.id)).lastError, reason, reason: '$error');
    }
  });

  test(
      'um 4xx no pedido inteiro não libera o "Descartar": a fila tenta de novo '
      'sozinha (Fase 8D)', () async {
    failWith(const ApiException(message: 'Bad Request', statusCode: 400));
    final sync = startService(retryDelays: const [Duration(milliseconds: 50)]);

    final a = await confirmed('tp-1');
    await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
    await until(() => !sync.isSending);
    expect((await row(a.id)).lastError, SendFailure.sendFailed);
    expect(SendFailure.refusals, isNot(contains(SendFailure.sendFailed)));
    expect(await sync.discardRefused(a.id), isFalse);
    expect(await db.select(db.localAssessments).get(), hasLength(1));

    acceptAll();

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
  });

  test(
      'um item que a resposta não cita não é uma recusa: fica com o erro do '
      'envio, sem o "Descartar" (Fase 8D)', () async {
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      sent.add(payloadOf(invocation));
      return Response<List<dynamic>>(
        requestOptions: RequestOptions(path: AssessmentSyncService.syncPath),
        statusCode: 201,
        data: const [],
      );
    });
    startService();

    final a = await confirmed('tp-1');

    await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
    expect((await row(a.id)).lastError, SendFailure.sendFailed);
  });

  test(
      '401 no envio não marca erro: a sessão foi encerrada (ou o servidor '
      'recusou de novo) e a fila fica pendente', () async {
    failWith(const ApiException(message: 'Unauthorized', statusCode: 401));
    startService();

    final a = await confirmed('tp-1');
    await until(() => sent.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(await statusOf(a.id), LocalSyncStatus.pendingSync);
    expect((await row(a.id)).lastError, isNull);
  });

  test(
      '401 com o usuário ainda logado (a renovação passou e o servidor recusou '
      'de novo) tenta mais tarde, sem esperar outro gatilho', () async {
    failWith(const ApiException(message: 'Unauthorized', statusCode: 401));
    startService(retryDelays: const [Duration(milliseconds: 20)]);

    final a = await confirmed('tp-1');
    await until(() => sent.length >= 2);

    expect(await statusOf(a.id), LocalSyncStatus.pendingSync);
    expect((await row(a.id)).lastError, isNull);
  });

  test(
      'trocar de usuário com o envio a caminho não manda a fila de quem saiu '
      'no nome de quem entrou', () async {
    failWith(semRede);
    final sync = startService();
    final a = await confirmed('tp-1');
    await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
    acceptAll();
    sent.clear();

    final sending = sync.syncNow();
    user.value = 'user-2';
    await sending;
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(sent, isEmpty);
    expect(await statusOf(a.id), LocalSyncStatus.error);
  });

  test(
      'sem o catálogo no aparelho (depois do "Limpar cache local"), a '
      'avaliação com marcações não sai vazia: espera o catálogo voltar, e sai '
      'assim que ele volta, sem esperar a próxima tentativa (Fase 8D)',
      () async {
    final sync = startService(retryDelays: const [Duration(hours: 1)]);
    final draft = await assessments.openDraft(
      trainingParticipantId: 'tp-1',
      sessionId: 'sess-1',
      ownerUserId: 'user-1',
      consultantId: 'c-eu',
    );
    await assessments.mark(
      localAssessmentId: draft.id,
      infractionId: 'inf-1',
      infractionNoteId: 'note-m',
    );
    await assessments.confirm(draft.id, participantName: 'P tp-1', score: 70);
    await Future<void>.delayed(const Duration(milliseconds: 80));

    expect(sent, isEmpty);
    expect(await statusOf(draft.id), LocalSyncStatus.pendingSync);
    expect((await row(draft.id)).lastError, isNull);
    expect(sync.queue, hasLength(1));
    expect(sync.isWaitingForCatalog, isTrue);

    // A Home baixa o catálogo de novo: o envio sai na hora, com a marcação.
    await db.into(db.assessmentCategories).insert(
        AssessmentCategoriesCompanion.insert(id: 'cat-1', code: 'A', name: 'Antes', order: 1));
    await db.into(db.infractions).insert(InfractionsCompanion.insert(
        id: 'inf-1', categoryId: 'cat-1', description: 'Cinto', order: 1));
    await db.into(db.infractionNotes).insert(InfractionNotesCompanion.insert(
        id: 'note-m', infractionId: 'inf-1', noteType: 'M', deduction: 3));

    await until(() async => await statusOf(draft.id) == LocalSyncStatus.synced);
    expect(sent.single.single['items'], [
      {'infractionNoteId': 'note-m'},
    ]);
    expect(sync.isWaitingForCatalog, isFalse);
  });

  test(
      'o catálogo que chega durante a rodada que viu que ele faltava: a fila '
      'sai na repetição, sem esperar a próxima tentativa (Fase 8D)', () async {
    final draft = await assessments.openDraft(
      trainingParticipantId: 'tp-1',
      sessionId: 'sess-1',
      ownerUserId: 'user-1',
      consultantId: 'c-eu',
    );
    await assessments.mark(
      localAssessmentId: draft.id,
      infractionId: 'inf-1',
      infractionNoteId: 'note-m',
    );
    await assessments.confirm(draft.id, participantName: 'P tp-1', score: 70);
    final sync = startService(
      retryDelays: const [Duration(hours: 1)],
      repository: _CatalogArrivesMidRound(database: db),
    );

    await until(() async => await statusOf(draft.id) == LocalSyncStatus.synced);
    expect(sync.isWaitingForCatalog, isFalse);
  });

  test('uma falha ao entrar (dar dono às avaliações antigas) não impede '
      'seguir a fila', () async {
    final sync = startService(
      repository: _FailingEntryRepository(database: db, failClaim: true),
    );

    final a = await confirmed('tp-1');

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
    expect(sync.queue, isEmpty);
  });

  test('uma leitura da fila que falha não para de seguir a fila', () async {
    final sync = startService(
      repository: _FailingEntryRepository(database: db, failFirstQueueRead: true),
    );
    failWith(semRede);

    await confirmed('tp-1');

    await until(() => sync.queue.length == 1);
  });

  test('a espera entre tentativas não pode ser uma lista vazia', () {
    expect(
      () => AssessmentSyncService(
        apiClient: api,
        assessments: assessments,
        participants: participants,
        connectivity: connectivity,
        authChanges: user,
        currentUserId: () => user.value,
        retryDelays: const [],
      ),
      throwsAssertionError,
    );
  });

  test('"Sincronizar agora" não espera a próxima tentativa', () async {
    failWith(semRede);
    final sync = startService(retryDelays: const [Duration(hours: 1)]);
    final a = await confirmed('tp-1');
    await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
    acceptAll();

    await sync.syncNow();

    expect(await statusOf(a.id), LocalSyncStatus.synced);
  });

  test(
      'avaliação que ficou em erro numa execução anterior sai sozinha ao '
      'entrar de novo', () async {
    final a = await confirmed('tp-1');
    await assessments.saveSendResults(
      {a.id: SendFailure.noConnection},
      at: DateTime(2026, 9, 29, 8),
    );
    expect(await statusOf(a.id), LocalSyncStatus.error);

    startService();

    await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
    expect(sent, hasLength(1));
  });

  test(
      'um envio por vez: o que entra no meio do envio sai num segundo envio, '
      'logo depois', () async {
    final gate = Completer<void>();
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      final payload = payloadOf(invocation);
      sent.add(payload);
      if (sent.length == 1) await gate.future;
      return reply(payload, (_) => null);
    });
    final sync = startService();

    final first = await confirmed('tp-1');
    await until(() => sent.length == 1);
    expect(sync.isSending, isTrue);
    expect(sync.isSendingItem(first.id), isTrue);

    final second = await confirmed('tp-2');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent, hasLength(1), reason: 'o segundo espera o primeiro terminar');
    expect(sync.isSendingItem(second.id), isFalse);

    gate.complete();

    await until(() async => await statusOf(second.id) == LocalSyncStatus.synced);
    expect(sent, hasLength(2));
    expect(sent[1].map((p) => p['trainingParticipantId']), ['tp-2']);
    await until(() => !sync.isSending);
  });

  test(
      'quem espera o "Sincronizar agora" com um envio no ar espera também a '
      'rodada repetida', () async {
    final gate = Completer<void>();
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      final payload = payloadOf(invocation);
      sent.add(payload);
      if (sent.length == 1) await gate.future;
      return reply(payload, (_) => null);
    });
    final sync = startService();
    await confirmed('tp-1');
    await until(() => sent.length == 1);
    final second = await confirmed('tp-2');

    final done = sync.syncNow();
    gate.complete();
    await done;

    expect(await statusOf(second.id), LocalSyncStatus.synced);
    expect(sync.isSending, isFalse);
  });

  test('"Descartar" apaga a avaliação que o servidor recusou e tira da fila',
      () async {
    answer((_) => 'Participante removido da sessão');
    final sync = startService();
    final refused = await confirmed('tp-1');
    await until(() async => await statusOf(refused.id) == LocalSyncStatus.error);
    expect((await row(refused.id)).lastError, SendFailure.refused);
    // O envio que recusou a avaliação ainda pode estar fechando a rodada.
    await until(() => !sync.isSending);

    expect(await sync.discardRefused(refused.id), isTrue);

    await until(() => sync.queue.isEmpty);
    expect(await db.select(db.localAssessments).get(), isEmpty);
  });

  group('recusa por o participante não estar mais com o consultor (Fase 6B)', () {
    /// O backend recusando com o código de "não está mais com você" para
    /// [released], e com uma recusa comum para os outros.
    void refuse({required String released}) {
      when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
          .thenAnswer((invocation) async {
        final payload = payloadOf(invocation);
        sent.add(payload);
        return Response<List<dynamic>>(
          requestOptions: RequestOptions(path: AssessmentSyncService.syncPath),
          statusCode: 201,
          data: [
            for (final item in payload)
              if (item['trainingParticipantId'] == released)
                {
                  'trainingParticipantId': released,
                  'status': 'rejected',
                  'error': 'Este participante não está mais em avaliação com '
                      'você. A avaliação não foi registrada.',
                  'code': 'NOT_ASSIGNED',
                }
              else
                {
                  'trainingParticipantId': item['trainingParticipantId'],
                  'status': 'rejected',
                  'error': 'Participante não encontrado',
                  'code': null,
                },
          ],
        );
      });
    }

    test('ganha o motivo próprio; a recusa sem código continua "recusada pelo '
        'servidor"', () async {
      refuse(released: 'tp-1');
      final released = await confirmed('tp-1');
      final other = await confirmed('tp-2');

      startService();

      await until(() async =>
          await statusOf(released.id) == LocalSyncStatus.error &&
          await statusOf(other.id) == LocalSyncStatus.error);
      expect((await row(released.id)).lastError, SendFailure.notAssigned);
      expect((await row(released.id)).lastError,
          'o participante não está mais com você');
      expect((await row(other.id)).lastError, SendFailure.refused);
    });

    test('"Descartar" também apaga a avaliação recusada por esse motivo',
        () async {
      refuse(released: 'tp-1');
      final sync = startService();
      final released = await confirmed('tp-1');
      await until(() async => await statusOf(released.id) == LocalSyncStatus.error);
      expect((await row(released.id)).lastError, SendFailure.notAssigned);
      await until(() => !sync.isSending);

      expect(await sync.discardRefused(released.id), isTrue);

      await until(() => sync.queue.isEmpty);
      expect(await db.select(db.localAssessments).get(), isEmpty);
    });

    test('um código que o app não conhece é uma recusa comum', () async {
      when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
          .thenAnswer((invocation) async {
        final payload = payloadOf(invocation);
        sent.add(payload);
        return Response<List<dynamic>>(
          requestOptions: RequestOptions(path: AssessmentSyncService.syncPath),
          statusCode: 201,
          data: [
            for (final item in payload)
              {
                'trainingParticipantId': item['trainingParticipantId'],
                'status': 'rejected',
                'error': 'x',
                'code': 'OUTRO',
              },
          ],
        );
      });
      final refused = await confirmed('tp-1');

      startService();

      await until(() async => await statusOf(refused.id) == LocalSyncStatus.error);
      expect((await row(refused.id)).lastError, SendFailure.refused);
    });
  });

  test('"Descartar" não apaga a avaliação que falhou por rede', () async {
    failWith(semRede);
    final sync = startService();
    final failed = await confirmed('tp-1');
    await until(() async => await statusOf(failed.id) == LocalSyncStatus.error);
    // Sem envio no ar: quem recusa o descarte aqui é o motivo da falha, não a
    // guarda de envio em andamento.
    await until(() => !sync.isSending);

    expect(await sync.discardRefused(failed.id), isFalse);
    expect(await statusOf(failed.id), LocalSyncStatus.error);
  });

  test(
      '"Descartar" não apaga a avaliação enquanto há um envio no ar: o reenvio '
      'pode estar levando justo ela', () async {
    answer((_) => 'Participante removido da sessão');
    final sync = startService();
    final refused = await confirmed('tp-1');
    await until(() async => await statusOf(refused.id) == LocalSyncStatus.error);
    await until(() => !sync.isSending);

    // O reenvio da recusada, com o servidor ainda sem responder.
    final gate = Completer<void>();
    when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
        .thenAnswer((invocation) async {
      final payload = payloadOf(invocation);
      sent.add(payload);
      await gate.future;
      return reply(payload, (_) => null);
    });
    unawaited(sync.syncNow());
    await until(() => sent.length == 2);

    expect(sync.isSending, isTrue);
    expect((await row(refused.id)).lastError, SendFailure.refused,
        reason: 'o banco ainda diz "recusada": só o resultado do envio muda a '
            'linha');
    expect(await sync.discardRefused(refused.id), isFalse);
    expect(await db.select(db.localAssessments).get(), hasLength(1));
    expect(await statusOf(refused.id), LocalSyncStatus.error);

    gate.complete();

    await until(() async => await statusOf(refused.id) == LocalSyncStatus.synced);
    await until(() => !sync.isSending);
  });

  test('mostra à tela a última sincronização aceita', () async {
    final sync = startService();
    expect(sync.lastSyncedAt, isNull);

    await confirmed('tp-1');

    await until(() => sync.lastSyncedAt != null);
    expect(sync.lastSyncedAt, DateTime(2026, 9, 29, 9, 15));
    expect(sync.queue, isEmpty);
  });

  test(
      'a última sincronização não volta para trás quando a reavaliação apaga '
      'a avaliação enviada (Fase 8D)', () async {
    var clock = DateTime(2026, 9, 29, 9, 15);
    final sync = startService(now: () => clock);
    await confirmed('tp-1');
    await until(() => sync.lastSyncedAt == DateTime(2026, 9, 29, 9, 15));
    clock = DateTime(2026, 9, 29, 9, 40);
    await confirmed('tp-2');
    await until(() => sync.lastSyncedAt == DateTime(2026, 9, 29, 9, 40));
    await until(() => !sync.isSending);

    // "Reavaliar" o tp-2: o rascunho novo apaga do aparelho a enviada às 9:40.
    await assessments.openDraft(
      trainingParticipantId: 'tp-2',
      sessionId: 'sess-1',
      ownerUserId: 'user-1',
      consultantId: 'c-eu',
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));

    expect(sync.lastSyncedAt, DateTime(2026, 9, 29, 9, 40));
  });

  test('sair da conta para de seguir a fila de quem saiu', () async {
    failWith(semRede);
    final sync = startService();
    await confirmed('tp-1');
    await until(() => sync.queue.length == 1);

    user.value = null;

    expect(sync.queue, isEmpty);
    expect(sync.lastSyncedAt, isNull);
  });

  group('download de pós-envio que falha (revisão de 30/09/2026)', () {
    /// Controla, uma a uma, as respostas do `syncSession` mockado — para
    /// separar cada tentativa de download sem depender de tempo real.
    List<Completer<Result<int>>> gateDownloads() {
      final calls = <Completer<Result<int>>>[];
      when(() => participants.syncSession('sess-1')).thenAnswer((_) {
        final completer = Completer<Result<int>>();
        calls.add(completer);
        return completer.future;
      });
      return calls;
    }

    test(
        'falhando, o download é tentado de novo no próximo syncNow, mesmo com '
        'a fila vazia', () async {
      final calls = gateDownloads();
      final sync = startService();

      final a = await confirmed('tp-1');
      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      await until(() => calls.length == 1);
      calls[0].complete(Failure(Exception('sem rede'), 'sem rede'));
      await until(() => sync.queue.isEmpty);

      await sync.syncNow();
      await until(() => calls.length == 2);

      calls[1].complete(const Success(1));
      await Future<void>.delayed(Duration.zero);

      verify(() => participants.syncSession('sess-1')).called(2);
    });

    test(
        'sessão aceita de novo durante o download em voo é baixada de novo '
        'sozinha, sem dois downloads ao mesmo tempo', () async {
      final calls = <Completer<Result<int>>>[];
      var inFlight = 0;
      var maxInFlight = 0;
      when(() => participants.syncSession('sess-1')).thenAnswer((_) {
        final completer = Completer<Result<int>>();
        calls.add(completer);
        inFlight++;
        if (inFlight > maxInFlight) maxInFlight = inFlight;
        return completer.future.whenComplete(() => inFlight--);
      });
      startService();

      final a = await confirmed('tp-1');
      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      await until(() => calls.length == 1);

      // Com o primeiro download em voo, outro participante da mesma sessão é
      // confirmado e aceito.
      final b = await confirmed('tp-2');
      await until(() async => await statusOf(b.id) == LocalSyncStatus.synced);
      expect(calls, hasLength(1), reason: 'a sessão já está sendo baixada');

      calls[0].complete(const Success(1));

      await until(() => calls.length == 2);
      calls[1].complete(const Success(1));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(calls, hasLength(2), reason: 'sem laço de retentativa');
      expect(maxInFlight, 1);
    });

    test('um download bem-sucedido não é repetido no gatilho seguinte', () async {
      final sync = startService();

      final a = await confirmed('tp-1');
      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      await until(() => sync.queue.isEmpty);
      // Dá tempo do download de pós-envio (unawaited) terminar sozinho.
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await sync.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      verify(() => participants.syncSession('sess-1')).called(1);
    });

    test('trocar de usuário esquece as sessões que esperavam novo download',
        () async {
      final calls = gateDownloads();
      final sync = startService();

      final a = await confirmed('tp-1');
      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      await until(() => calls.length == 1);
      calls[0].complete(Failure(Exception('sem rede'), 'sem rede'));
      await until(() => sync.queue.isEmpty);

      user.value = null;
      user.value = 'user-1';
      await Future<void>.delayed(const Duration(milliseconds: 30));

      await sync.syncNow();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(calls, hasLength(1),
          reason: 'trocar de usuário esqueceu a sessão pendente');
    });
  });
  group('reservas offline enviadas antes da fila (atribuição sem internet)', () {
    late _RealParticipants real;

    /// A ordem em que os POSTs chegaram ao "backend": `assign` e `sync`.
    late List<String> order;

    /// Os `claims` de cada `POST assign-offline`.
    late List<List<Map<String, dynamic>>> assignCalls;

    /// O que o `POST assign-offline` responde (ou lança), dado o lote.
    late FutureOr<Response<List<dynamic>>> Function(List<Map<String, dynamic>>)
        assignHandler;

    Response<List<dynamic>> assignReply(List<Map<String, dynamic>> items) {
      return Response<List<dynamic>>(
        requestOptions:
            RequestOptions(path: AssessmentSyncService.assignOfflinePath),
        statusCode: 201,
        data: items,
      );
    }

    Map<String, dynamic> fulfilled(String id) =>
        {'participantId': id, 'status': 'fulfilled'};

    Map<String, dynamic> rejected(String id, {String? code, String? error}) => {
          'participantId': id,
          'status': 'rejected',
          if (error != null) 'error': error,
          if (code != null) 'code': code,
        };

    setUp(() async {
      real = _RealParticipants(
        apiClient: api,
        database: db,
        currentUserId: () => user.value,
      );
      order = [];
      assignCalls = [];
      assignHandler = (claims) => assignReply(
          [for (final c in claims) fulfilled(c['participantId'] as String)]);
      when(() => api.post<List<dynamic>>(AssessmentSyncService.syncPath,
          data: any(named: 'data'))).thenAnswer((invocation) async {
        order.add('sync');
        final payload = payloadOf(invocation);
        sent.add(payload);
        return reply(payload, (_) => null);
      });
      when(() => api.post<List<dynamic>>(AssessmentSyncService.assignOfflinePath,
          data: any(named: 'data'))).thenAnswer((invocation) async {
        order.add('assign');
        final data = invocation.namedArguments[#data] as Map<String, dynamic>;
        final claims = (data['claims'] as List).cast<Map<String, dynamic>>();
        assignCalls.add(claims);
        return assignHandler(claims);
      });
      await db.into(db.sessions).insert(SessionsCompanion.insert(
            id: 'sess-1',
            companyName: 'Bracell',
            courseName: 'Direção Defensiva',
            city: 'Itabira',
            state: 'MG',
            status: 'EM_ANDAMENTO',
            cachedAt: DateTime(2026, 12, 1, 8),
          ));
    });

    Future<void> seedParticipant(
      String id, {
      String status = 'PENDENTE',
      String? consultant,
    }) {
      return db.into(db.participants).insert(ParticipantsCompanion.insert(
            id: id,
            sessionId: 'sess-1',
            name: 'Participante $id',
            cpf: '042.118.***-**',
            participationType: 'TEORICA_E_PRATICA',
            status: status,
            assignedConsultantId: Value(consultant),
            cachedAt: DateTime(2026, 12, 1, 8),
          ));
    }

    Future<void> reserve(
      String id, {
      String? known,
      String owner = 'user-1',
      String consultant = 'c-1',
      OfflineAssignmentStatus status = OfflineAssignmentStatus.pending,
      DateTime? createdAt,
    }) async {
      await db.into(db.offlineAssignments).insert(OfflineAssignmentsCompanion.insert(
            participantId: id,
            sessionId: 'sess-1',
            ownerUserId: owner,
            consultantId: consultant,
            consultantName: 'Consultor Um',
            participantName: 'Participante $id',
            knownAssessmentStartTime: Value(known),
            status: status,
            createdAt: createdAt ?? DateTime(2026, 12, 1, 8),
          ));
    }

    Future<OfflineAssignment?> reservation(String id) {
      return (db.select(db.offlineAssignments)
            ..where((t) => t.participantId.equals(id)))
          .getSingleOrNull();
    }

    Future<Participant> participantRow(String id) {
      return (db.select(db.participants)..where((t) => t.id.equals(id))).getSingle();
    }

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 60));

    test(
        'o POST assign-offline sai antes do POST sync, com o startTime gravado; '
        'a aceita entra no lote dessa rodada', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1', known: '2026-11-20T13:05:00.123Z');
      final a = await confirmed('tp-1');

      startService(participantRepository: real);

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      expect(order, ['assign', 'sync']);
      expect(assignCalls.single, [
        {'participantId': 'tp-1', 'knownAssessmentStartTime': '2026-11-20T13:05:00.123Z'},
      ]);
      expect(sent.single.single['trainingParticipantId'], 'tp-1');
      expect(await reservation('tp-1'), isNull);
      final participant = await participantRow('tp-1');
      expect(participant.status, 'EM_AVALIACAO');
      expect(participant.assignedConsultantId, 'c-1');
      expect(real.refreshed, contains('sess-1'));
    });

    test('sem avaliação anterior, knownAssessmentStartTime vai como nulo',
        () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');

      startService(participantRepository: real);

      await until(() => assignCalls.isNotEmpty);
      expect(assignCalls.single.single.containsKey('knownAssessmentStartTime'), isTrue);
      expect(assignCalls.single.single['knownAssessmentStartTime'], isNull);
      await until(() async => await reservation('tp-1') == null);
    });

    test(
        'recusada (TAKEN): a reserva fica refused com o código, a avaliação '
        'confirmada leva assignmentRefused e não vai no sync, e a sessão é '
        'baixada de novo', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      final held = await confirmed('tp-1');
      final free = await confirmed('tp-2');
      assignHandler = (_) => assignReply([
            rejected('tp-1',
                code: 'TAKEN',
                error: 'Outro consultor ficou com este participante antes de a sua atribuição chegar.'),
          ]);

      final sync = startService(participantRepository: real);

      await until(() async => await statusOf(free.id) == LocalSyncStatus.synced);
      await until(() async =>
          (await row(held.id)).lastError == SendFailure.assignmentRefused);
      final refused = (await reservation('tp-1'))!;
      expect(refused.status, OfflineAssignmentStatus.refused);
      expect(refused.refusalCode, 'TAKEN');
      expect(refused.refusalMessage, contains('Outro consultor'));
      expect(await statusOf(held.id), LocalSyncStatus.error);
      expect(sent.expand((b) => b).map((p) => p['trainingParticipantId']), ['tp-2']);
      expect(real.refreshed, contains('sess-1'));
      expect(SendFailure.refusals, contains(SendFailure.assignmentRefused));
      expect(SendFailure.assignmentRefused, 'outro consultor ficou com o participante');
      await until(() => !sync.isSending);
    });

    test(
        'recusa antiga + nova avaliação: openDraft apaga a recusa, e a avaliação '
        'confirmada vai no POST sync, sem assignmentRefused', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1', status: OfflineAssignmentStatus.refused);
      final a = await confirmed('tp-1');
      expect(await reservation('tp-1'), isNull);

      startService(participantRepository: real);

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      expect(sent.expand((b) => b).map((p) => p['trainingParticipantId']), ['tp-1']);
      expect((await row(a.id)).lastError, isNot(SendFailure.assignmentRefused));
    });

    test(
        'código desconhecido ou ausente continua sendo recusa, com texto padrão '
        'quando o servidor não manda o error', () async {
      await seedParticipant('tp-1');
      await seedParticipant('tp-2');
      await reserve('tp-1');
      await reserve('tp-2');
      assignHandler = (_) => assignReply([
            rejected('tp-1', code: 'OUTRA_COISA', error: 'texto do servidor'),
            rejected('tp-2'),
          ]);

      startService(participantRepository: real);

      await until(() async =>
          (await reservation('tp-1'))?.status == OfflineAssignmentStatus.refused &&
          (await reservation('tp-2'))?.status == OfflineAssignmentStatus.refused);
      final first = (await reservation('tp-1'))!;
      final second = (await reservation('tp-2'))!;
      expect(first.refusalCode, 'OUTRA_COISA');
      expect(first.refusalMessage, 'texto do servidor');
      expect(second.refusalCode, '');
      expect(second.refusalMessage, isNotEmpty);
    });

    for (final error in [
      semRede,
      const ApiException(message: 'x', statusCode: 503),
      const ApiException(message: 'Cannot POST', statusCode: 404),
    ]) {
      test(
          'falha ($error) mantém a reserva pendente, segura a avaliação dela, '
          'manda as outras e agenda nova tentativa', () async {
        await seedParticipant('tp-1');
        await reserve('tp-1');
        final held = await confirmed('tp-1');
        final free = await confirmed('tp-2');
        assignHandler = (_) => throw error;

        startService(
            retryDelays: const [Duration(milliseconds: 40)],
            participantRepository: real);

        await until(() async => await statusOf(free.id) == LocalSyncStatus.synced);
        expect(order.take(2), ['assign', 'sync']);
        expect((await reservation('tp-1'))!.status, OfflineAssignmentStatus.pending);
        expect((await reservation('tp-1'))!.attemptCount, greaterThanOrEqualTo(1));
        expect(await statusOf(held.id), LocalSyncStatus.pendingSync);
        expect(sent.expand((b) => b).map((p) => p['trainingParticipantId']), ['tp-2']);

        // A retentativa sai sozinha e, com o servidor de volta, a reserva passa.
        assignHandler = (claims) => assignReply([fulfilled('tp-1')]);
        await until(() async => await statusOf(held.id) == LocalSyncStatus.synced);
        expect(await reservation('tp-1'), isNull);
      });
    }

    test('401: nada é marcado, a fila não sai e tenta mais tarde', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      final free = await confirmed('tp-2');
      assignHandler =
          (_) => throw const ApiException(message: 'Unauthorized', statusCode: 401);

      startService(
          retryDelays: const [Duration(milliseconds: 30)],
          participantRepository: real);

      await until(() => assignCalls.length >= 2);
      expect(sent, isEmpty, reason: 'a rodada acabou no 401');
      expect(await statusOf(free.id), LocalSyncStatus.pendingSync);
      final kept = (await reservation('tp-1'))!;
      expect(kept.status, OfflineAssignmentStatus.pending);
      expect(kept.attemptCount, 0);
    });

    test(
        'trocar de usuário com o envio a caminho não aplica nada e não manda '
        'a fila: reenviar é seguro no servidor', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      await confirmed('tp-1');
      final gate = Completer<Response<List<dynamic>>>();
      assignHandler = (_) => gate.future;

      startService(participantRepository: real);
      await until(() => assignCalls.isNotEmpty);

      user.value = 'user-2';
      gate.complete(assignReply([fulfilled('tp-1')]));
      await settle();

      expect((await reservation('tp-1'))!.status, OfflineAssignmentStatus.pending);
      expect((await participantRow('tp-1')).status, 'PENDENTE');
      expect(sent, isEmpty);
    });

    test(
        'aceita para uma reserva que sumiu no meio (desatribuída localmente): '
        'chama o unassign e baixa a sessão', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      final gate = Completer<Response<List<dynamic>>>();
      assignHandler = (_) => gate.future;
      Map<String, dynamic>? unassignBody;
      when(() => api.post<Map<String, dynamic>>('/practical-assessments/unassign',
          data: any(named: 'data'))).thenAnswer((invocation) async {
        unassignBody = invocation.namedArguments[#data] as Map<String, dynamic>;
        return Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: '/practical-assessments/unassign'),
          statusCode: 201,
          data: <String, dynamic>{},
        );
      });

      startService(participantRepository: real);
      await until(() => assignCalls.isNotEmpty);
      expect(await real.unassign('tp-1'), isA<Success<void>>());
      gate.complete(assignReply([fulfilled('tp-1')]));

      await until(() => unassignBody != null);
      expect(unassignBody, {
        'participantIds': ['tp-1'],
      });
      await until(() => real.refreshed.contains('sess-1'));
    });

    test(
        'reserva que sumiu porque um assign online a trocou (linha já em '
        'avaliação com ela) não chama o unassign', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      final gate = Completer<Response<List<dynamic>>>();
      assignHandler = (_) => gate.future;
      var unassigned = false;
      when(() => api.post<Map<String, dynamic>>('/practical-assessments/unassign',
          data: any(named: 'data'))).thenAnswer((_) async {
        unassigned = true;
        throw semRede;
      });

      startService(participantRepository: real);
      await until(() => assignCalls.isNotEmpty);
      await db.delete(db.offlineAssignments).go();
      await (db.update(db.participants)..where((t) => t.id.equals('tp-1'))).write(
          const ParticipantsCompanion(
              status: Value('EM_AVALIACAO'), assignedConsultantId: Value('c-1')));
      gate.complete(assignReply([fulfilled('tp-1')]));

      await until(() => real.refreshed.contains('sess-1'));
      expect(unassigned, isFalse);
    });

    test(
        'reserva nova pendente gravada no banco dispara o envio; contar uma '
        'tentativa não dispara outro', () async {
      await seedParticipant('tp-1');
      assignHandler = (_) => throw const ApiException(message: 'x', statusCode: 404);
      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);
      await settle();
      expect(assignCalls, isEmpty);

      await reserve('tp-1');

      await until(() => assignCalls.length == 1);
      await until(() async => (await reservation('tp-1'))!.attemptCount == 1);
      await settle();
      expect(assignCalls, hasLength(1), reason: 'só a espera da retentativa repete');
    });

    test(
        'uma avaliação segurada + outra com erro 500 + reserva em 404 não '
        'viram laço: um POST de cada, até a espera da retentativa', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      await confirmed('tp-1');
      final failing = await confirmed('tp-2');
      assignHandler = (_) => throw const ApiException(message: 'x', statusCode: 404);
      failWithOnSync(const ApiException(message: 'x', statusCode: 500));

      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);

      await until(() async => await statusOf(failing.id) == LocalSyncStatus.error);
      await settle();
      // Na abertura a fila e as reservas disparam uma rodada cada (a segunda
      // repete a primeira): no máximo duas, e depois só a espera da retentativa.
      final assigns = assignCalls.length;
      final syncs = sent.length;
      expect(assigns, lessThanOrEqualTo(2));
      expect(syncs, lessThanOrEqualTo(2));
      await settle();
      await settle();
      expect(assignCalls, hasLength(assigns));
      expect(sent, hasLength(syncs));
    });

    test(
        'rodada com reservas sem enviar não zera a espera crescente nem a '
        'avança duas vezes (404 sozinho, e 404 junto de falha no sync)', () async {
      const delays = [
        Duration(milliseconds: 30),
        Duration(milliseconds: 80),
        Duration(hours: 1),
      ];
      await seedParticipant('tp-1');
      await reserve('tp-1');
      assignHandler = (_) => throw const ApiException(message: 'x', statusCode: 404);

      startService(retryDelays: delays, participantRepository: real);

      await until(() => assignCalls.length >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(assignCalls, hasLength(3), reason: '30 ms, 80 ms e depois 1 h');

      service!.dispose();
      service = null;
      assignCalls.clear();
      final failing = await confirmed('tp-2');
      failWithOnSync(const ApiException(message: 'x', statusCode: 500));
      startService(retryDelays: delays, participantRepository: real);

      await until(() => assignCalls.length >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(assignCalls, hasLength(3),
          reason: 'reserva e sync falhando na mesma rodada avançam a espera uma vez');
      expect(await statusOf(failing.id), LocalSyncStatus.error);
    });

    test(
        'avaliação confirmada depois da recusa, ou que sobrou de uma rodada '
        'interrompida, também leva assignmentRefused — sem reescrever a que já '
        'leva', () async {
      await seedParticipant('tp-1');
      await seedParticipant('tp-2');
      // A recusa chega depois de a avaliação ser confirmada (openDraft apaga
      // a recusa que já existia antes de iniciar).
      final pending = await confirmed('tp-1');
      final marked = await confirmed('tp-2');
      await reserve('tp-1', status: OfflineAssignmentStatus.refused);
      await reserve('tp-2', status: OfflineAssignmentStatus.refused);
      await assessments.saveSendResults(
          {marked.id: SendFailure.assignmentRefused},
          at: DateTime(2026, 12, 1, 7));
      final attempts = (await row(marked.id)).attemptCount;

      final sync = startService(participantRepository: real);

      await until(() async =>
          (await row(pending.id)).lastError == SendFailure.assignmentRefused);
      expect(sent, isEmpty);
      await sync.syncNow();
      expect((await row(marked.id)).attemptCount, attempts);
      expect((await row(pending.id)).attemptCount, 1);
    });

    test(
        'lotes de 20, em sequência: o primeiro é aplicado antes do segundo e a '
        'falha de um lote deixa os seguintes pendentes', () async {
      for (var i = 0; i < 45; i++) {
        final id = 'tp-${i.toString().padLeft(2, '0')}';
        await seedParticipant(id);
        await reserve(id, createdAt: DateTime(2026, 12, 1, 8, 0, i));
      }
      var call = 0;
      assignHandler = (claims) {
        call++;
        if (call == 2) throw const ApiException(message: 'x', statusCode: 503);
        return assignReply(
            [for (final c in claims) fulfilled(c['participantId'] as String)]);
      };

      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);

      await until(() => assignCalls.length == 2);
      await settle();
      expect(assignCalls.map((c) => c.length), [20, 20]);
      expect(assignCalls[0].first['participantId'], 'tp-00');
      expect(assignCalls[1].first['participantId'], 'tp-20');
      expect(await db.select(db.offlineAssignments).get(), hasLength(25));
      expect(await reservation('tp-00'), isNull, reason: 'o 1º lote foi aplicado');
      expect((await reservation('tp-20'))!.attemptCount, 1);
      expect((await reservation('tp-40'))!.attemptCount, 0, reason: 'o 3º nem saiu');
    });

    test(
        'item que a resposta não cita, ou corpo fora do formato, é falha de '
        'envio: fica pendente e conta a tentativa', () async {
      await seedParticipant('tp-1');
      await seedParticipant('tp-2');
      await reserve('tp-1');
      await reserve('tp-2');
      assignHandler = (_) => assignReply([fulfilled('tp-1')]);

      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);

      await until(() async => await reservation('tp-1') == null);
      await until(() async => (await reservation('tp-2'))?.attemptCount == 1);
      expect((await reservation('tp-2'))!.status, OfflineAssignmentStatus.pending);

      assignHandler = (_) => Response<List<dynamic>>(
            requestOptions:
                RequestOptions(path: AssessmentSyncService.assignOfflinePath),
            statusCode: 201,
            data: [
              {'status': 'fulfilled'},
              'lixo',
            ],
          );
      await service!.syncNow();
      expect((await reservation('tp-2'))!.attemptCount, 2);
      expect((await reservation('tp-2'))!.status, OfflineAssignmentStatus.pending);
    });

    test(
        'hasPendingAssignments é verdadeiro só com reserva pendente, avisa ao '
        'mudar e zera na troca de usuário', () async {
      await seedParticipant('tp-1');
      assignHandler = (_) => throw const ApiException(message: 'x', statusCode: 404);
      final sync = startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);
      var notified = 0;
      sync.addListener(() => notified++);
      await settle();
      expect(sync.hasPendingAssignments, isFalse);

      await reserve('tp-1');
      await until(() => sync.hasPendingAssignments);
      expect(notified, greaterThan(0));

      user.value = 'user-2';
      expect(sync.hasPendingAssignments, isFalse);

      user.value = 'user-1';
      await until(() => sync.hasPendingAssignments);
      await db.update(db.offlineAssignments).write(const OfflineAssignmentsCompanion(
          status: Value(OfflineAssignmentStatus.refused)));
      await until(() => !sync.hasPendingAssignments);
    });

    test(
        'trocar de usuário no meio da aplicação do resultado para tudo: o 2º '
        'item não chama o unassign e a reserva do outro usuário fica intacta',
        () async {
      await seedParticipant('tp-1');
      await seedParticipant('tp-2');
      await reserve('tp-1');
      await reserve('tp-2');
      final gate = Completer<Response<List<dynamic>>>();
      assignHandler = (claims) {
        if (claims.length == 2) return gate.future;
        return assignReply(const []);
      };
      final firstUnassign = Completer<void>();
      var unassigns = 0;
      when(() => api.post<Map<String, dynamic>>('/practical-assessments/unassign',
          data: any(named: 'data'))).thenAnswer((_) async {
        unassigns++;
        await firstUnassign.future;
        return Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: '/practical-assessments/unassign'),
          statusCode: 201,
          data: <String, dynamic>{},
        );
      });

      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);
      await until(() => assignCalls.isNotEmpty);
      // As duas reservas somem no meio do envio: o aceito vira `unassign`.
      await db.delete(db.offlineAssignments).go();
      gate.complete(assignReply([fulfilled('tp-1'), fulfilled('tp-2')]));
      await until(() => unassigns == 1);

      user.value = 'user-2';
      await reserve('tp-2', owner: 'user-2', consultant: 'c-2');
      firstUnassign.complete();
      await settle();

      expect(unassigns, 1, reason: 'o 2º item era de quem saiu');
      final theirs = (await reservation('tp-2'))!;
      expect(theirs.ownerUserId, 'user-2');
      expect(theirs.status, OfflineAssignmentStatus.pending);
    });

    test(
        'R15: com o serviço parado e a reserva já recusada, confirmar o '
        'rascunho marca assignmentRefused sem outro gatilho', () async {
      await seedParticipant('tp-1');
      // A recusa chegou com o rascunho aberto: abrir antes dela, porque o
      // `openDraft` apaga uma recusa antiga.
      final late = await assessments.openDraft(
        trainingParticipantId: 'tp-1',
        sessionId: 'sess-1',
        ownerUserId: 'user-1',
        consultantId: 'c-eu',
      );
      await reserve('tp-1', status: OfflineAssignmentStatus.refused);
      startService(participantRepository: real);
      await settle();

      await assessments.confirm(late.id, participantName: 'P tp-1', score: 90);

      await until(() async =>
          (await row(late.id)).lastError == SendFailure.assignmentRefused);
      expect(sent, isEmpty);
    });

    test(
        'reserva pendente desfeita localmente solta a avaliação segurada: ela '
        'sai sem outro gatilho e sem laço', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1');
      final held = await confirmed('tp-1');
      assignHandler = (_) => throw const ApiException(message: 'x', statusCode: 404);
      startService(
          retryDelays: const [Duration(hours: 1)], participantRepository: real);
      await until(() async => (await reservation('tp-1'))!.attemptCount >= 1);
      await settle();
      expect(sent, isEmpty);

      expect(await real.unassign('tp-1'), isA<Success<void>>());

      await until(() async => await statusOf(held.id) == LocalSyncStatus.synced);
      await settle();
      expect(sent, hasLength(1));
    });

    test('reservas de outro dono não saem no nome de quem está logado', () async {
      await seedParticipant('tp-1');
      await reserve('tp-1', owner: 'user-2');

      startService(participantRepository: real);
      await settle();

      expect(assignCalls, isEmpty);
      expect((await reservation('tp-1'))!.status, OfflineAssignmentStatus.pending);
    });
  });

  group('edição de avaliação concluída (01/12/2026)', () {
    const editPath = '/practical-assessments/pa-1/edit';
    late List<({String path, Map<String, dynamic> body})> editCalls;

    Response<Map<String, dynamic>> editOk(String path, int revision) =>
        Response<Map<String, dynamic>>(
          requestOptions: RequestOptions(path: path),
          statusCode: 201,
          data: {
            'assessmentId': 'pa-1',
            'revision': revision,
            'score': 80,
            'participantStatus': 'APROVADO',
          },
        );

    void editReplies(
      Future<Response<Map<String, dynamic>>> Function(
              String path, Map<String, dynamic> body)
          handler,
    ) {
      when(() => api.post<Map<String, dynamic>>(any(), data: any(named: 'data')))
          .thenAnswer((invocation) {
        final path = invocation.positionalArguments.single as String;
        final body = invocation.namedArguments[#data] as Map<String, dynamic>;
        editCalls.add((path: path, body: body));
        return handler(path, body);
      });
    }

    void editAccepted({int revision = 3}) =>
        editReplies((path, _) async => editOk(path, revision));

    void editFails(ApiException error) =>
        editReplies((path, body) async => throw error);

    ApiException refusal(int status, String code) =>
        ApiException(message: 'recusada', statusCode: status, code: code);

    /// Uma avaliação já aceita (com id e revisão do servidor) reaberta e
    /// confirmada de novo: o que o "Confirmar" da edição deixa no banco.
    Future<LocalAssessment> confirmedEdit(
      String participantId, {
      String owner = 'user-1',
      String? remoteId = 'pa-1',
      int known = 2,
    }) async {
      final draft = await confirmed(participantId, owner: owner);
      await (db.update(db.localAssessments)..where((t) => t.id.equals(draft.id)))
          .write(LocalAssessmentsCompanion(
        editedFromRevision: Value(known),
        remoteAssessmentId: Value(remoteId),
        syncedRevision: Value(known),
      ));
      return draft;
    }

    setUp(() => editCalls = []);

    test('o /sync aceito guarda assessmentId e revision na linha', () async {
      when(() => api.post<List<dynamic>>(any(), data: any(named: 'data')))
          .thenAnswer((invocation) async {
        final payload = payloadOf(invocation);
        sent.add(payload);
        return Response<List<dynamic>>(
          requestOptions: RequestOptions(path: AssessmentSyncService.syncPath),
          statusCode: 201,
          data: [
            for (final item in payload)
              {
                'trainingParticipantId': item['trainingParticipantId'],
                'status': 'fulfilled',
                'assessmentId': 'pa-77',
                'revision': 1,
              },
          ],
        );
      });
      final a = await confirmed('tp-1');

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      final saved = await row(a.id);
      expect(saved.remoteAssessmentId, 'pa-77');
      expect(saved.syncedRevision, 1);
    });

    test('resposta antiga do /sync, sem ids, é aceita e não guarda id', () async {
      final a = await confirmed('tp-1');

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      expect((await row(a.id)).remoteAssessmentId, isNull);
    });

    test('uma edição vai para /practical-assessments/{id}/edit com knownRevision e as faltas',
        () async {
      editAccepted();
      final a = await confirmedEdit('tp-1', known: 2);

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      final saved = await row(a.id);
      expect(editCalls, hasLength(1));
      expect(editCalls.single.path, editPath);
      expect(editCalls.single.body, {
        'knownRevision': 2,
        'startTime': saved.startTime.toUtc().toIso8601String(),
        'endTime': saved.endTime!.toUtc().toIso8601String(),
        'items': <Object?>[],
      });
      expect(sent, isEmpty, reason: 'a edição não passa pelo /sync');
    });

    test('edição aceita com startTime na resposta: o participante guarda o texto '
        'do servidor (02/12/2026)', () async {
      await db.into(db.sessions).insert(SessionsCompanion.insert(
            id: 'sess-1',
            companyName: 'Bracell',
            courseName: 'Direção Defensiva',
            city: 'Itabira',
            state: 'MG',
            status: 'EM_ANDAMENTO',
            cachedAt: DateTime(2026, 12, 1, 8),
          ));
      await db.into(db.participants).insert(ParticipantsCompanion.insert(
            id: 'tp-1',
            sessionId: 'sess-1',
            name: 'Participante tp-1',
            cpf: '042.118.***-**',
            participationType: 'TEORICA_E_PRATICA',
            status: 'APROVADO',
            cachedAt: DateTime(2026, 12, 1, 8),
          ));
      editReplies((path, _) async => Response<Map<String, dynamic>>(
            requestOptions: RequestOptions(path: path),
            statusCode: 201,
            data: {
              'assessmentId': 'pa-1',
              'revision': 3,
              'score': 80,
              'participantStatus': 'APROVADO',
              'startTime': '2026-12-02T11:05:00.123Z',
            },
          ));
      final a = await confirmedEdit('tp-1', known: 2);

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      final participant = await (db.select(db.participants)
            ..where((t) => t.id.equals('tp-1')))
          .getSingle();
      expect(participant.assessmentStartTime, '2026-12-02T11:05:00.123Z');
    });

    test('edição aceita: linha synced, revisão nova, sessão marcada para baixar de novo',
        () async {
      editAccepted(revision: 3);
      final a = await confirmedEdit('tp-1', known: 2);

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.synced);
      final saved = await row(a.id);
      expect(saved.syncedRevision, 3);
      expect(saved.editedFromRevision, isNull);
      expect(saved.lastError, isNull);
      await until(() {
        try {
          verify(() => participants.syncSession('sess-1')).called(1);
          return true;
        } catch (_) {
          return false;
        }
      });
    });

    test('a edição e uma avaliação normal saem na mesma rodada, cada uma no seu endpoint',
        () async {
      editAccepted();
      final edit = await confirmedEdit('tp-1');
      final normal = await confirmed('tp-2');

      startService();

      await until(() async =>
          await statusOf(edit.id) == LocalSyncStatus.synced &&
          await statusOf(normal.id) == LocalSyncStatus.synced);
      expect(sent.single.map((p) => p['trainingParticipantId']), ['tp-2']);
      expect(editCalls.single.path, editPath);
    });

    for (final (code, reason) in [
      ('REVISION_CONFLICT', SendFailure.editRevisionConflict),
      ('NOT_OWNER', SendFailure.editNotOwner),
      ('SESSION_CLOSED', SendFailure.editSessionClosed),
      ('IN_REASSESSMENT', SendFailure.editInReassessment),
    ]) {
      test('409 com code $code: linha em error com o motivo, e não é reenviada',
          () async {
        editFails(refusal(409, code));
        final a = await confirmedEdit('tp-1');

        final sync = startService();

        await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
        expect((await row(a.id)).lastError, reason);
        expect(SendFailure.refusals, contains(reason));
        expect(editCalls, hasLength(1));

        await sync.syncNow();
        await sync.syncNow();

        expect(editCalls, hasLength(1),
            reason: 'recusa do servidor não é reenviada sozinha');
        expect((await row(a.id)).editedFromRevision, 2);
      });
    }

    test('404 NOT_FOUND vira editNotFound', () async {
      editFails(refusal(404, 'NOT_FOUND'));
      final a = await confirmedEdit('tp-1');

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      expect((await row(a.id)).lastError, SendFailure.editNotFound);
      expect(SendFailure.refusals, contains(SendFailure.editNotFound));
    });

    test('404 sem code (servidor ainda sem o endpoint) é erro de envio, e tenta de novo',
        () async {
      editFails(const ApiException(message: 'Cannot POST', statusCode: 404));
      final a = await confirmedEdit('tp-1');

      final sync = startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      expect((await row(a.id)).lastError, SendFailure.sendFailed);
      await sync.syncNow();
      expect(editCalls.length, greaterThanOrEqualTo(2));
    });

    test('sem rede ou timeout: a edição continua na fila, sem motivo de recusa',
        () async {
      editFails(semRede);
      final a = await confirmedEdit('tp-1');

      final sync = startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      expect((await row(a.id)).lastError, SendFailure.noConnection);
      expect(SendFailure.refusals, isNot(contains(SendFailure.noConnection)));

      editFails(const ApiException(
          message: 'tempo', isNetworkError: true, isTimeout: true));
      await sync.syncNow();
      expect((await row(a.id)).lastError, SendFailure.timeout);
      expect((await row(a.id)).editedFromRevision, 2);
    });

    test('depois de uma falha de rede, a edição sai quando a rede volta', () async {
      editFails(semRede);
      final a = await confirmedEdit('tp-1');
      final sync = startService();
      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);

      editAccepted(revision: 3);
      await sync.syncNow();

      expect(await statusOf(a.id), LocalSyncStatus.synced);
    });

    test('edição de outro usuário (token) nunca sai com o token de quem está logado',
        () async {
      editAccepted();
      final theirs = await confirmedEdit('tp-1', owner: 'user-2');

      startService();
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(editCalls, isEmpty);
      expect(await statusOf(theirs.id), LocalSyncStatus.pendingSync);
    });

    test('trocar de usuário com a edição a caminho não manda a edição de quem saiu',
        () async {
      editFails(semRede);
      final a = await confirmedEdit('tp-1');
      final sync = startService();
      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      editAccepted();
      editCalls.clear();

      final sending = sync.syncNow();
      user.value = 'user-2';
      await sending;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(editCalls, isEmpty);
      expect(await statusOf(a.id), LocalSyncStatus.error);
    });

    test('edição sem remoteAssessmentId não é enviada e fica com erro editNotFound',
        () async {
      editAccepted();
      final a = await confirmedEdit('tp-1', remoteId: null);

      startService();

      await until(() async => await statusOf(a.id) == LocalSyncStatus.error);
      expect((await row(a.id)).lastError, SendFailure.editNotFound);
      expect(editCalls, isEmpty, reason: 'nunca monta uma URL sem o id');
    });

    test('sem o catálogo no aparelho, a edição com marcações espera: nunca vai vazia',
        () async {
      editAccepted();
      final a = await confirmedEdit('tp-1');
      await assessments.mark(
        localAssessmentId: a.id,
        infractionId: 'inf-1',
        infractionNoteId: 'note-m',
      );

      final sync = startService();
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(editCalls, isEmpty,
          reason: 'sem catálogo as faltas sairiam todas apagadas');
      expect(await statusOf(a.id), LocalSyncStatus.pendingSync);
      expect(sync.isWaitingForCatalog, isTrue);
    });
  });

}

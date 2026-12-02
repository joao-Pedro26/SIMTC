import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../models/remote_assessment.dart';
import '../models/session_participant.dart';
import '../models/training_session.dart';
import '../services/api/api_exception.dart';
import '../services/local/app_database.dart';
import '../../utils/result.dart';

/// Tamanho máximo da observação do instrutor numa falta. Espelha
/// `ASSESSMENT_OBSERVATION_MAX_LENGTH` do `@simtc/shared-types`.
const kAssessmentObservationMaxLength = 500;

/// O consultor já tem outra avaliação em andamento (rascunho iniciado e ainda
/// não confirmado): só uma por vez (decisão de 01/10/2026).
/// [trainingParticipantId] é o participante dessa avaliação em andamento.
class EvaluationInProgressException implements Exception {
  const EvaluationInProgressException(this.trainingParticipantId);

  final String trainingParticipantId;

  @override
  String toString() =>
      'EvaluationInProgressException(em andamento: $trainingParticipantId)';
}

/// Como terminou o [AssessmentRepository.startEdit].
enum EditStart {
  /// A linha de edição está aberta (um `draft`): o checklist abre com as faltas.
  ready,

  /// As faltas do servidor não estão no aparelho e baixá-las precisa de
  /// internet (sem rede, ou o tempo esgotou).
  needsInternet,

  /// Não dá para abrir a edição agora: a avaliação de outro usuário deste
  /// aparelho ainda espera o envio (não se apaga), o servidor não tem a
  /// avaliação ou não mandou o id e a revisão dela, ou deu erro que não é de rede.
  unavailable,
}

/// A avaliação prática feita no aparelho: o rascunho do checklist (Fase 4) e
/// a fila de envio (Fase 5A).
///
/// Só fala com o `AppDatabase`: quem sobe a fila para o backend é o
/// `AssessmentSyncService`, que usa os métodos da fila daqui para ler o que
/// enviar e gravar o resultado de cada envio.
class AssessmentRepository {
  AssessmentRepository({
    required AppDatabase database,
    Future<Result<RemoteAssessment?>> Function(String participantId)?
        fetchRemoteAssessment,
  })  : _db = database,
        _fetchRemote = fetchRemoteAssessment;

  final AppDatabase _db;

  /// A leitura `GET /practical-assessments/by-participant/:id`, de onde a
  /// edição baixa as faltas do servidor ([startEdit]). Nula: não baixa.
  final Future<Result<RemoteAssessment?>> Function(String participantId)?
      _fetchRemote;
  static const Uuid _uuid = Uuid();

  /// Situações de quem já confirmou e espera o backend aceitar.
  static const List<LocalSyncStatus> _queued = [
    LocalSyncStatus.pendingSync,
    LocalSyncStatus.error,
  ];

  /// A avaliação em andamento de [ownerUserId] para o participante, ou nula
  /// se ela ainda não foi iniciada — o checklist abre sem gravar nada e mostra
  /// o "Iniciar avaliação" (decisão de 29/09/2026).
  ///
  /// Dois casos contam como não iniciada, mesmo com uma linha no banco, porque
  /// o "Iniciar" começa um rascunho novo no lugar dela (ver [openDraft]):
  /// - a avaliação já foi enviada (`synced`): é uma reavaliação — inclusive
  ///   uma atribuição refeita pelo painel web;
  /// - o rascunho é de outro consultor: num aparelho compartilhado, quem
  ///   pegou o participante agora não herda as marcações de quem saiu.
  ///
  /// Uma avaliação na fila (`pendingSync`/`error`) é sempre devolvida: ela é
  /// de alguém que confirmou e só espera o envio. Um rascunho sem dono (de
  /// antes da Fase 5A) passa a ser de [ownerUserId], com as marcações.
  Future<LocalAssessment?> findCurrent({
    required String trainingParticipantId,
    required String ownerUserId,
  }) async {
    final existing = await findByParticipant(trainingParticipantId);
    if (existing == null || _startsOver(existing, ownerUserId)) return null;
    if (existing.ownerUserId != null) return existing;
    await (_db.update(_db.localAssessments)
          ..where((t) => t.id.equals(existing.id)))
        .write(LocalAssessmentsCompanion(ownerUserId: Value(ownerUserId)));
    return existing.copyWith(ownerUserId: Value(ownerUserId));
  }

  /// O rascunho que [ownerUserId] tem em andamento com outro participante que
  /// não [exceptTrainingParticipantId] — iniciado, ainda não confirmado, e
  /// que ele ainda consegue abrir ([_canStillOpen]). Nulo se não há.
  /// Avaliação confirmada (na fila ou enviada) não conta.
  ///
  /// [consultantId] é o `Consultant.id` de [ownerUserId]: é com ele que a
  /// atribuição do participante é conferida. Sem perfil de consultor (nulo),
  /// nenhum participante está com o usuário, e nada bloqueia.
  ///
  /// Com [startedAfter], só conta o rascunho iniciado depois desse instante.
  /// É a regra de quem volta a uma avaliação antiga (Fase 6B): o participante
  /// foi liberado com ela pela metade, o consultor começou outra, e o
  /// primeiro voltou para ele. Entre duas em andamento, vale a que começou
  /// por último — a antiga espera.
  Future<LocalAssessment?> findInProgressOther({
    required String ownerUserId,
    required String? consultantId,
    required String exceptTrainingParticipantId,
    DateTime? startedAfter,
  }) async {
    if (consultantId == null) return null;

    final drafts = await (_db.select(_db.localAssessments)
          ..where((t) =>
              t.ownerUserId.equals(ownerUserId) &
              t.syncStatus.equalsValue(LocalSyncStatus.draft) &
              t.trainingParticipantId.equals(exceptTrainingParticipantId).not())
          ..orderBy([(t) => OrderingTerm.asc(t.startTime)]))
        .get();
    for (final draft in drafts) {
      if (startedAfter != null && !draft.startTime.isAfter(startedAfter)) {
        continue;
      }
      if (await _canStillOpen(draft, consultantId)) return draft;
    }
    return null;
  }

  /// A avaliação iniciada ainda pode ser aberta pelo consultor: a sessão dela
  /// está em andamento no aparelho e o participante continua com ele — a
  /// mesma condição com que o detalhe da sessão abre o checklist.
  ///
  /// Fora disso, ela é uma "avaliação presa" (decisão de 06/10/2026): a
  /// sessão foi concluída ou cancelada, a sessão saiu do aparelho (o
  /// consultor foi removido dela) ou o participante foi liberado ou passado a
  /// outro consultor. O rascunho continua guardado, mas não segura mais a
  /// regra de uma avaliação por vez — antes, bloqueava o "Iniciar avaliação"
  /// de todos os outros participantes, sem saída na interface.
  ///
  /// Uma reserva offline `pending` do mesmo dono e consultor (01/12/2026)
  /// vale como o participante estar com ele: a linha do cache segue
  /// "Pendente" (ou "Não recomendado") até o servidor aceitar, e sem isso o
  /// rascunho contaria como presa e a regra de uma avaliação por vez cairia
  /// justo sem internet.
  Future<bool> _canStillOpen(LocalAssessment draft, String consultantId) async {
    final participant = await (_db.select(_db.participants)
          ..where((t) => t.id.equals(draft.trainingParticipantId)))
        .getSingleOrNull();
    if (participant == null) return false;

    final withConsultant =
        participant.status == ParticipantStatus.emAvaliacao.wireValue &&
            participant.assignedConsultantId == consultantId;
    if (!withConsultant) {
      final reservation = await (_db.select(_db.offlineAssignments)
            ..where((t) =>
                t.participantId.equals(participant.id) &
                t.ownerUserId.equals(draft.ownerUserId ?? '') &
                t.consultantId.equals(consultantId) &
                t.status.equalsValue(OfflineAssignmentStatus.pending)))
          .getSingleOrNull();
      if (reservation == null) return false;
    }

    final session = await (_db.select(_db.sessions)
          ..where((t) => t.id.equals(participant.sessionId)))
        .getSingleOrNull();
    return session?.status == SessionStatus.emAndamento.wireValue;
  }

  /// "Iniciar avaliação": cria o rascunho de [ownerUserId] com `startTime`
  /// agora — a hora de início mostrada e enviada vem daqui. Se a
  /// avaliação já está em andamento ([findCurrent]), devolve a mesma, sem
  /// recomeçar: um segundo toque não muda a hora de início — e é assim que
  /// uma avaliação antiga continua de onde parou (Fase 6B).
  ///
  /// Só uma avaliação em andamento por consultor, em todas as sessões: se
  /// [ownerUserId] já tem um rascunho com outro participante — e ainda
  /// consegue abri-lo ([findInProgressOther], que confere a atribuição com
  /// [consultantId]) —, lança [EvaluationInProgressException] e não grava
  /// nada. Para o rascunho que já existia, só conta o outro que começou
  /// depois dele.
  ///
  /// `date` é a data de calendário da sessão (como `TrainingSession.date`,
  /// meia-noite local); sessão sem data, ou fora do cache, usa a de hoje.
  Future<LocalAssessment> openDraft({
    required String trainingParticipantId,
    required String sessionId,
    required String ownerUserId,
    required String? consultantId,
  }) async {
    final current = await findCurrent(
      trainingParticipantId: trainingParticipantId,
      ownerUserId: ownerUserId,
    );
    if (current != null) {
      // A avaliação confirmada não espera ninguém: é só leitura. E ela segue
      // segurada pela recusa que tiver: não se apaga a recusa dela aqui.
      if (current.syncStatus == LocalSyncStatus.draft) {
        await _db.transaction(() async {
          final newer = await findInProgressOther(
            ownerUserId: ownerUserId,
            consultantId: consultantId,
            exceptTrainingParticipantId: trainingParticipantId,
            startedAfter: current.startTime,
          );
          if (newer != null) {
            throw EvaluationInProgressException(newer.trainingParticipantId);
          }
          await _deleteOwnRefusedAssignment(trainingParticipantId, ownerUserId);
        });
      }
      return current;
    }

    final existing = await findByParticipant(trainingParticipantId);
    final session = await (_db.select(_db.sessions)
          ..where((t) => t.id.equals(sessionId)))
        .getSingleOrNull();
    final id = _uuid.v4();
    final now = DateTime.now();
    await _db.transaction(() async {
      final inProgress = await findInProgressOther(
        ownerUserId: ownerUserId,
        consultantId: consultantId,
        exceptTrainingParticipantId: trainingParticipantId,
      );
      if (inProgress != null) {
        throw EvaluationInProgressException(inProgress.trainingParticipantId);
      }
      if (existing != null) await _delete(existing.id);
      await _deleteOwnRefusedAssignment(trainingParticipantId, ownerUserId);
      await _db.into(_db.localAssessments).insert(
            LocalAssessmentsCompanion.insert(
              id: id,
              trainingParticipantId: trainingParticipantId,
              sessionId: sessionId,
              date: session?.date ?? DateTime(now.year, now.month, now.day),
              startTime: now,
              syncStatus: LocalSyncStatus.draft,
              createdAt: now,
              updatedAt: now,
              ownerUserId: Value(ownerUserId),
            ),
          );
    });
    return await (_db.select(_db.localAssessments)
          ..where((t) => t.id.equals(id)))
        .getSingle();
  }

  /// Iniciar a avaliação apaga a recusa antiga de reserva offline do próprio
  /// dono (só `refused`, só dele). O participante voltou para este consultor
  /// por outro caminho (painel web, ou um assign online cuja gravação local
  /// falhou), e a recusa velha marcaria como recusada uma avaliação válida.
  /// Nunca é chamada no download: apagar lá soltaria uma avaliação antiga
  /// recusada para sobrescrever a de outro consultor.
  Future<void> _deleteOwnRefusedAssignment(
    String trainingParticipantId,
    String ownerUserId,
  ) async {
    await (_db.delete(_db.offlineAssignments)
          ..where((t) =>
              t.participantId.equals(trainingParticipantId) &
              t.ownerUserId.equals(ownerUserId) &
              t.status.equalsValue(OfflineAssignmentStatus.refused)))
        .go();
  }

  /// "Editar avaliação" do Resultado (01/12/2026): deixa aberta, como um
  /// `draft` do dono, a linha local de uma avaliação que o servidor já aceitou
  /// (ou que está na fila), para o checklist corrigir as faltas.
  ///
  /// - Linha na fila (`pendingSync`/`error`) do dono: volta a `draft`, com o
  ///   `editedFromRevision` como estava (nulo segue como avaliação normal).
  /// - Linha `synced` do dono cujo id e revisão são os mesmos que o cache de
  ///   participantes viu do servidor: vira `draft` com
  ///   `editedFromRevision = syncedRevision`.
  /// - Qualquer outro caso (sem linha, sem ids, revisão do cache diferente da
  ///   que o aparelho tem, linha de outro dono): baixa as faltas do servidor
  ///   e cria a linha, substituindo a antiga. Precisa de internet.
  ///
  /// A fila não enviada de OUTRO usuário nunca é apagada: [EditStart.unavailable].
  Future<EditStart> startEdit({
    required String ownerUserId,
    required String trainingParticipantId,
    required String sessionId,
    required String? participantName,
  }) async {
    final existing = await findByParticipant(trainingParticipantId);
    final mine = existing != null &&
        (existing.ownerUserId == null || existing.ownerUserId == ownerUserId);

    if (mine) {
      switch (existing.syncStatus) {
        case LocalSyncStatus.draft:
          return EditStart.ready;
        case LocalSyncStatus.pendingSync || LocalSyncStatus.error:
          await (_db.update(_db.localAssessments)
                ..where((t) => t.id.equals(existing.id)))
              .write(LocalAssessmentsCompanion(
            syncStatus: const Value(LocalSyncStatus.draft),
            ownerUserId: Value(ownerUserId),
            updatedAt: Value(DateTime.now()),
          ));
          return EditStart.ready;
        case LocalSyncStatus.synced:
          final participant = await (_db.select(_db.participants)
                ..where((t) => t.id.equals(trainingParticipantId)))
              .getSingleOrNull();
          final remoteId = existing.remoteAssessmentId;
          final revision = existing.syncedRevision;
          if (remoteId != null &&
              revision != null &&
              participant?.assessmentId == remoteId &&
              participant?.assessmentRevision == revision &&
              _sameTimesAsCache(existing, participant!)) {
            await (_db.update(_db.localAssessments)
                  ..where((t) => t.id.equals(existing.id)))
                .write(LocalAssessmentsCompanion(
              syncStatus: const Value(LocalSyncStatus.draft),
              ownerUserId: Value(ownerUserId),
              editedFromRevision: Value(revision),
              updatedAt: Value(DateTime.now()),
            ));
            return EditStart.ready;
          }
      }
    } else if (existing != null &&
        (existing.syncStatus == LocalSyncStatus.pendingSync ||
            existing.syncStatus == LocalSyncStatus.error)) {
      return EditStart.unavailable;
    }

    return _downloadEdit(
      existingId: existing?.id,
      ownerUserId: ownerUserId,
      trainingParticipantId: trainingParticipantId,
      sessionId: sessionId,
      participantName: participantName,
    );
  }

  /// O horário da linha local bate com o do cache (início e fim, ao segundo: o
  /// drift guarda `DateTime` em segundos)? Antes de 02/12/2026 o "Corrigir
  /// horário" da web não subia a revisão, então revisão igual não basta: a
  /// edição leva o horário, e uma linha velha desfaria a correção. Cache sem
  /// horário não confirma nada: baixa de novo.
  static bool _sameTimesAsCache(LocalAssessment local, Participant cached) {
    final cachedStart = DateTime.tryParse(cached.assessmentStartTime ?? '');
    final cachedEnd = cached.assessedAt;
    if (cachedStart == null || cachedEnd == null) return false;
    int seconds(DateTime moment) => moment.millisecondsSinceEpoch ~/ 1000;
    return seconds(cachedStart) == seconds(local.startTime) &&
        seconds(cachedEnd) == seconds(local.endTime ?? local.startTime);
  }

  /// Baixa a avaliação do servidor e a grava como linha de edição, no lugar
  /// da linha antiga do participante.
  Future<EditStart> _downloadEdit({
    required String? existingId,
    required String ownerUserId,
    required String trainingParticipantId,
    required String sessionId,
    required String? participantName,
  }) async {
    final fetch = _fetchRemote;
    if (fetch == null) return EditStart.needsInternet;

    final result = await fetch(trainingParticipantId);
    if (result is Failure<RemoteAssessment?>) {
      final error = result.exception;
      return error is ApiException && error.isNetworkError
          ? EditStart.needsInternet
          : EditStart.unavailable;
    }
    final remote = result.dataOrNull;
    final remoteId = remote?.id;
    final revision = remote?.revision;
    if (remote == null || remoteId == null || revision == null) {
      return EditStart.unavailable;
    }

    // A edição SUBSTITUI as faltas do servidor, e o envio só leva as que o
    // catálogo do aparelho conhece. Com o catálogo carregado, uma falta baixada
    // fora dele sumiria do servidor sem ninguém ter decidido isso: não abre.
    // (Catálogo vazio não entra aqui: a fila espera o catálogo antes de enviar.)
    final infractionOfNote = await _infractionOfNote();
    if (infractionOfNote.isNotEmpty &&
        remote.items.any(
          (item) => infractionOfNote[item.infractionNoteId] != item.infractionId,
        )) {
      return EditStart.unavailable;
    }

    final session = await (_db.select(_db.sessions)
          ..where((t) => t.id.equals(sessionId)))
        .getSingleOrNull();
    final now = DateTime.now();
    final id = _uuid.v4();
    await _db.transaction(() async {
      if (existingId != null) await _delete(existingId);
      await _db.into(_db.localAssessments).insert(
            LocalAssessmentsCompanion.insert(
              id: id,
              trainingParticipantId: trainingParticipantId,
              sessionId: sessionId,
              date: session?.date ?? DateTime(now.year, now.month, now.day),
              startTime: remote.startTime,
              endTime: Value(remote.endTime),
              syncStatus: LocalSyncStatus.draft,
              createdAt: now,
              updatedAt: now,
              ownerUserId: Value(ownerUserId),
              participantName: Value(participantName),
              score: Value(remote.score),
              remoteAssessmentId: Value(remoteId),
              syncedRevision: Value(revision),
              editedFromRevision: Value(revision),
            ),
          );
      for (final item in remote.items) {
        await _db.into(_db.localAssessmentItems).insert(
              LocalAssessmentItemsCompanion.insert(
                id: _uuid.v4(),
                localAssessmentId: id,
                infractionId: item.infractionId,
                infractionNoteId: item.infractionNoteId,
                updatedAt: now,
                observation: Value(item.observation),
              ),
            );
      }
    });
    return EditStart.ready;
  }

  /// Ver [findCurrent]: avaliação já enviada, ou rascunho de outro consultor.
  static bool _startsOver(LocalAssessment existing, String ownerUserId) {
    return switch (existing.syncStatus) {
      LocalSyncStatus.synced => true,
      LocalSyncStatus.draft =>
        existing.ownerUserId != null && existing.ownerUserId != ownerUserId,
      LocalSyncStatus.pendingSync || LocalSyncStatus.error => false,
    };
  }

  Future<void> _delete(String localAssessmentId) async {
    await (_db.delete(_db.localAssessmentItems)
          ..where((t) => t.localAssessmentId.equals(localAssessmentId)))
        .go();
    await (_db.delete(_db.localAssessments)
          ..where((t) => t.id.equals(localAssessmentId)))
        .go();
  }

  /// A avaliação local do participante, em qualquer situação, ou nula.
  Future<LocalAssessment?> findByParticipant(String trainingParticipantId) {
    return (_db.select(_db.localAssessments)
          ..where(
              (t) => t.trainingParticipantId.equals(trainingParticipantId)))
        .getSingleOrNull();
  }

  /// Marcações da avaliação — uma linha por infração marcada. A tela junta
  /// isto com o catálogo (`AssessmentCatalogRepository.loadCatalog`) para
  /// montar as seções do acordeão.
  Stream<List<LocalAssessmentItem>> watchItems(String localAssessmentId) {
    final query = _db.select(_db.localAssessmentItems)
      ..where((t) => t.localAssessmentId.equals(localAssessmentId));
    return query.watch();
  }

  /// As mesmas marcações de [watchItems], lidas uma vez.
  Future<List<LocalAssessmentItem>> loadItems(String localAssessmentId) {
    return (_db.select(_db.localAssessmentItems)
          ..where((t) => t.localAssessmentId.equals(localAssessmentId)))
        .get();
  }

  /// Marca (ou troca) a nota de uma infração — uma infração tem no máximo
  /// uma nota selecionada por vez, garantido pela chave única
  /// (`localAssessmentId`, `infractionId`): a troca é um upsert numa
  /// instrução só, sem janela entre ler e gravar.
  ///
  /// Devolve as marcações atualizadas: quem escreve não espera o `watchItems`
  /// para saber o resultado da própria escrita (o stream de uma assinatura já
  /// aberta pode notificar um turno de evento depois).
  Future<List<LocalAssessmentItem>> mark({
    required String localAssessmentId,
    required String infractionId,
    required String infractionNoteId,
  }) async {
    final now = DateTime.now();
    final items = _db.localAssessmentItems;
    await _db.into(items).insert(
          LocalAssessmentItemsCompanion.insert(
            id: _uuid.v4(),
            localAssessmentId: localAssessmentId,
            infractionId: infractionId,
            infractionNoteId: infractionNoteId,
            updatedAt: now,
          ),
          onConflict: DoUpdate(
            (_) => LocalAssessmentItemsCompanion(
              infractionNoteId: Value(infractionNoteId),
              updatedAt: Value(now),
            ),
            target: [items.localAssessmentId, items.infractionId],
          ),
        );
    return loadItems(localAssessmentId);
  }

  /// Desmarca a infração — o mesmo botão apertado de novo tira a nota.
  /// Mesma razão do `mark` para devolver a lista, em vez de `void`.
  Future<List<LocalAssessmentItem>> unmark({
    required String localAssessmentId,
    required String infractionId,
  }) async {
    await (_db.delete(_db.localAssessmentItems)
          ..where((t) =>
              t.localAssessmentId.equals(localAssessmentId) &
              t.infractionId.equals(infractionId)))
        .go();
    return loadItems(localAssessmentId);
  }

  /// Grava a observação do instrutor numa infração já marcada. O texto é
  /// aparado e cortado em [kAssessmentObservationMaxLength]; vazio vira nulo.
  /// Se a infração não está marcada, não faz nada (não cria item sem nota).
  /// Devolve as marcações atualizadas, como `mark` e `unmark`.
  Future<List<LocalAssessmentItem>> setObservation({
    required String localAssessmentId,
    required String infractionId,
    String? observation,
  }) async {
    var text = observation?.trim() ?? '';
    if (text.length > kAssessmentObservationMaxLength) {
      text = text.substring(0, kAssessmentObservationMaxLength);
    }
    await (_db.update(_db.localAssessmentItems)
          ..where((t) =>
              t.localAssessmentId.equals(localAssessmentId) &
              t.infractionId.equals(infractionId)))
        .write(
      LocalAssessmentItemsCompanion(
        observation: Value(text.isEmpty ? null : text),
        updatedAt: Value(DateTime.now()),
      ),
    );
    return loadItems(localAssessmentId);
  }

  /// "Confirmar" da tela 1.6: grava `startTime` e `endTime` (os horários que
  /// a tela mostrou, ou a hora do toque no fim se nenhum for dado), o nome do
  /// participante e o % que a tela mostrou, e põe a avaliação na fila de
  /// envio. Sem `startTime`, a coluna fica como está. Quem sobe é o
  /// `AssessmentSyncService`, que observa a fila.
  ///
  /// Se o participante voltou para o consultor com o rascunho aberto, a recusa
  /// antiga da reserva offline é apagada, como no [openDraft]: senão a
  /// avaliação válida ficaria segurada e marcada como recusada. Sem a linha
  /// estar com ele (a recusa acabou de chegar, por exemplo), a recusa fica.
  Future<void> confirm(
    String localAssessmentId, {
    required String? participantName,
    required double score,
    DateTime? startTime,
    DateTime? endTime,
  }) {
    final now = DateTime.now();
    return _db.transaction(() async {
      await _deleteRefusalIfReturned(localAssessmentId);
      await (_db.update(_db.localAssessments)
            ..where((t) => t.id.equals(localAssessmentId)))
          .write(
        LocalAssessmentsCompanion(
          startTime:
              startTime == null ? const Value.absent() : Value(startTime),
          endTime: Value(endTime ?? now),
          participantName: Value(participantName),
          score: Value(score),
          syncStatus: const Value(LocalSyncStatus.pendingSync),
          lastError: const Value(null),
          updatedAt: Value(now),
        ),
      );
    });
  }

  /// Ver [confirm]: apaga a recusa do dono da avaliação se a linha do
  /// participante está em avaliação com o consultor dessa mesma reserva.
  Future<void> _deleteRefusalIfReturned(String localAssessmentId) async {
    final assessment = await (_db.select(_db.localAssessments)
          ..where((t) => t.id.equals(localAssessmentId)))
        .getSingleOrNull();
    final owner = assessment?.ownerUserId;
    if (assessment == null || owner == null) return;

    final id = assessment.trainingParticipantId;
    final reservation = await (_db.select(_db.offlineAssignments)
          ..where((t) => t.participantId.equals(id)))
        .getSingleOrNull();
    final participant = await (_db.select(_db.participants)
          ..where((t) => t.id.equals(id)))
        .getSingleOrNull();
    final returned = reservation != null &&
        participant?.status == ParticipantStatus.emAvaliacao.wireValue &&
        participant?.assignedConsultantId == reservation.consultantId;
    if (returned) await _deleteOwnRefusedAssignment(id, owner);
  }

  /// A fila de envio de [ownerUserId]: as avaliações confirmadas que o
  /// backend ainda não aceitou (`pendingSync` e `error`), na ordem em que
  /// foram confirmadas.
  Stream<List<LocalAssessment>> watchQueue(String ownerUserId) =>
      _queueOf(ownerUserId).watch();

  /// A mesma fila de [watchQueue], lida uma vez — é o que o envio manda, sem
  /// as avaliações seguradas: a de um participante com reserva offline
  /// `pending` ou `refused` do mesmo dono não vai no `POST /sync` (voltaria
  /// `NOT_ASSIGNED` e se perderia antes de a reserva ser tentada).
  Future<List<LocalAssessment>> loadQueue(String ownerUserId) async {
    // As edições de avaliação concluída não vão no `/sync`: têm endpoint
    // próprio ([loadEditQueue]).
    final queue = await (_queueOf(ownerUserId)
          ..where((t) => t.editedFromRevision.isNull()))
        .get();
    if (queue.isEmpty) return queue;
    final held = await _reservedParticipantIds(ownerUserId);
    if (held.isEmpty) return queue;
    return [
      for (final assessment in queue)
        if (!held.contains(assessment.trainingParticipantId)) assessment,
    ];
  }

  /// As edições de avaliação concluída de [ownerUserId] que ainda não foram
  /// aceitas (`pendingSync`/`error`), na ordem em que foram confirmadas.
  /// Em [skipReasons] ficam os motivos de recusa do servidor: a linha em erro
  /// com um deles não volta sozinha para o envio (reenviar não muda a
  /// resposta); só some da fila pelo "Descartar".
  Future<List<LocalAssessment>> loadEditQueue(
    String ownerUserId, {
    Set<String> skipReasons = const {},
  }) async {
    final edits = await (_queueOf(ownerUserId)
          ..where((t) => t.editedFromRevision.isNotNull()))
        .get();
    if (skipReasons.isEmpty) return edits;
    return [
      for (final edit in edits)
        if (!(edit.syncStatus == LocalSyncStatus.error &&
            skipReasons.contains(edit.lastError)))
          edit,
    ];
  }

  /// As avaliações confirmadas (`pendingSync`/`error`) de [ownerUserId] cujo
  /// participante tem reserva `refused` e que ainda não levam o motivo
  /// [reason] — as que o serviço precisa marcar com a recusa. As que já estão
  /// em `error` com [reason] ficam de fora: nada de escrita repetida.
  Future<List<LocalAssessment>> loadRefusedUnmarked(
    String ownerUserId, {
    required String reason,
  }) async {
    final refused = await _reservedParticipantIds(
      ownerUserId,
      status: OfflineAssignmentStatus.refused,
    );
    if (refused.isEmpty) return const [];
    // Uma edição não tem reserva: a recusa é de uma reavaliação à parte.
    final queue = await (_queueOf(ownerUserId)
          ..where((t) => t.editedFromRevision.isNull()))
        .get();
    return [
      for (final assessment in queue)
        if (refused.contains(assessment.trainingParticipantId) &&
            !(assessment.syncStatus == LocalSyncStatus.error &&
                assessment.lastError == reason))
          assessment,
    ];
  }

  /// Participantes com reserva offline de [ownerUserId] — de qualquer
  /// situação, ou só de [status].
  Future<Set<String>> _reservedParticipantIds(
    String ownerUserId, {
    OfflineAssignmentStatus? status,
  }) async {
    final rows = await (_db.select(_db.offlineAssignments)
          ..where((t) =>
              t.ownerUserId.equals(ownerUserId) &
              (status == null
                  ? const Constant(true)
                  : t.status.equalsValue(status))))
        .get();
    return {for (final row in rows) row.participantId};
  }

  /// O lote tem marcações e o catálogo não está no aparelho — o "Limpar
  /// cache local" apagou e a Home ainda não baixou de novo (Fase 8A).
  /// Montar o envio agora mandaria as avaliações sem nenhuma nota, porque
  /// [syncPayload] só leva as que existem no catálogo, e o servidor as
  /// aprovaria com 100%. Avaliação sem marcação nenhuma não precisa dele.
  Future<bool> waitsForCatalog(List<LocalAssessment> assessments) async {
    final note = await (_db.select(_db.infractionNotes)..limit(1))
        .getSingleOrNull();
    if (note != null) return false;

    final ids = [for (final assessment in assessments) assessment.id];
    final item = await (_db.select(_db.localAssessmentItems)
          ..where((t) => t.localAssessmentId.isIn(ids))
          ..limit(1))
        .getSingleOrNull();
    return item != null;
  }

  /// Se o catálogo está no aparelho, avisando quando muda — é como a fila que
  /// espera por ele ([waitsForCatalog]) sabe que pode sair (Fase 8D).
  Stream<bool> watchHasCatalog() {
    return (_db.select(_db.infractionNotes)..limit(1))
        .watch()
        .map((notes) => notes.isNotEmpty);
  }

  /// Avisa quando muda algo que decide se outra avaliação está em andamento
  /// ([findInProgressOther]): as avaliações do aparelho ou os participantes
  /// (um deles liberado prende a avaliação dele) ou as reservas offline (uma
  /// reserva pendente segura o rascunho, [_canStillOpen]). Não emite ao
  /// assinar. O checklist confere de novo o "Você já está avaliando…" (Fase 8D).
  Stream<void> watchInProgressChanges() {
    return _db
        .tableUpdates(TableUpdateQuery.onAllTables([
          _db.localAssessments,
          _db.participants,
          _db.offlineAssignments,
        ]))
        .map((_) {});
  }

  /// Quantas avaliações [ownerUserId] iniciou e ainda não confirmou — todas,
  /// inclusive as presas (sessão concluída, participante liberado): a
  /// confirmação do "Sair" avisa que elas ficam no aparelho (Fase 8A).
  Future<int> countDrafts(String ownerUserId) async {
    final drafts = await (_db.select(_db.localAssessments)
          ..where((t) =>
              t.ownerUserId.equals(ownerUserId) &
              t.syncStatus.equalsValue(LocalSyncStatus.draft)))
        .get();
    return drafts.length;
  }

  SimpleSelectStatement<$LocalAssessmentsTable, LocalAssessment> _queueOf(
    String ownerUserId,
  ) {
    return _db.select(_db.localAssessments)
      ..where((t) =>
          t.ownerUserId.equals(ownerUserId) & t.syncStatus.isInValues(_queued))
      ..orderBy([(t) => OrderingTerm.asc(t.endTime)]);
  }

  /// As avaliações de [ownerUserId] numa sessão, em qualquer situação — o
  /// detalhe da sessão mostra com elas a hora de início do rascunho e o chip
  /// "Na fila"/"Erro no envio".
  Stream<List<LocalAssessment>> watchSessionAssessments(
    String sessionId,
    String ownerUserId,
  ) {
    return (_db.select(_db.localAssessments)
          ..where((t) =>
              t.sessionId.equals(sessionId) &
              t.ownerUserId.equals(ownerUserId)))
        .watch();
  }

  /// Dá a [ownerUserId] as avaliações sem dono — as que a Fase 4 deixou no
  /// aparelho antes de existir a coluna (decisão de 29/09/2026: ficam com o
  /// primeiro usuário que entrar). O nome do participante vem do cache, se
  /// ele ainda estiver lá.
  Future<void> claimUnowned(String ownerUserId) {
    return _db.transaction(() async {
      final unowned = await (_db.select(_db.localAssessments)
            ..where((t) => t.ownerUserId.isNull()))
          .get();
      for (final row in unowned) {
        final participant = await (_db.select(_db.participants)
              ..where((t) => t.id.equals(row.trainingParticipantId)))
            .getSingleOrNull();
        await (_db.update(_db.localAssessments)
              ..where((t) => t.id.equals(row.id)))
            .write(
          LocalAssessmentsCompanion(
            ownerUserId: Value(ownerUserId),
            participantName: Value(row.participantName ?? participant?.name),
          ),
        );
      }
    });
  }

  /// Corpo do `POST /practical-assessments/sync` para [assessments], no
  /// mesmo formato que o painel web manda (`assessment-drawer.tsx`):
  /// - `date` como `AAAA-MM-DD`, a data de calendário da avaliação;
  /// - `startTime` e `endTime` em ISO UTC;
  /// - `items` só com as notas que existem no catálogo do aparelho, na
  ///   infração em que foram marcadas.
  ///
  /// Uma marcação que ficou órfã por mudança no catálogo não vai: é o que o
  /// checklist e a tela 1.6 mostraram, e o que o consultor confirmou
  /// (`buildChecklistSections` ignora as mesmas marcações).
  Future<List<Map<String, dynamic>>> syncPayload(
    List<LocalAssessment> assessments,
  ) async {
    final infractionOfNote = await _infractionOfNote();

    final payload = <Map<String, dynamic>>[];
    for (final assessment in assessments) {
      final endTime = assessment.endTime;
      payload.add({
        'trainingParticipantId': assessment.trainingParticipantId,
        'date': _calendarDate(assessment.date),
        'startTime': assessment.startTime.toUtc().toIso8601String(),
        if (endTime != null) 'endTime': endTime.toUtc().toIso8601String(),
        'items': await _itemsPayload(assessment.id, infractionOfNote),
      });
    }
    return payload;
  }

  /// Corpo do `POST /practical-assessments/{id}/edit` para [assessment]: a
  /// revisão que o aparelho viu quando a edição começou, o horário (desde
  /// 02/12/2026) e as faltas de agora, que SUBSTITUEM as do servidor (mesma
  /// montagem de [syncPayload]).
  Future<Map<String, dynamic>> editPayload(LocalAssessment assessment) async {
    final infractionOfNote = await _infractionOfNote();
    final endTime = assessment.endTime;
    return {
      'knownRevision': assessment.editedFromRevision,
      'startTime': assessment.startTime.toUtc().toIso8601String(),
      if (endTime != null) 'endTime': endTime.toUtc().toIso8601String(),
      'items': await _itemsPayload(assessment.id, infractionOfNote),
    };
  }

  Future<Map<String, String>> _infractionOfNote() async {
    final notes = await _db.select(_db.infractionNotes).get();
    return {for (final note in notes) note.id: note.infractionId};
  }

  Future<List<Map<String, dynamic>>> _itemsPayload(
    String localAssessmentId,
    Map<String, String> infractionOfNote,
  ) async {
    final items = await loadItems(localAssessmentId);
    return [
      for (final item in items)
        if (infractionOfNote[item.infractionNoteId] == item.infractionId)
          {
            'infractionNoteId': item.infractionNoteId,
            if (item.observation != null) 'observation': item.observation,
          },
    ];
  }

  /// Grava o resultado de um envio numa transação só, para a fila mudar de
  /// uma vez: `null` em [results] é "aceita pelo backend" (sai da fila); um
  /// texto é o motivo da falha, que a aba Sincronizar mostra.
  ///
  /// [accepted] (por id local) traz o id e a revisão que o servidor devolveu
  /// para cada avaliação aceita: ficam gravados para a edição posterior.
  Future<void> saveSendResults(
    Map<String, String?> results, {
    required DateTime at,
    Map<String, ({String assessmentId, int revision})> accepted = const {},
  }) {
    return _db.transaction(() async {
      for (final MapEntry(key: id, value: failure) in results.entries) {
        final row = await (_db.select(_db.localAssessments)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (row == null) continue;
        final remote = failure == null ? accepted[id] : null;
        if (row.syncStatus == LocalSyncStatus.draft) {
          // O consultor reabriu a linha para editar enquanto o envio estava no
          // ar: não a devolve a `synced`/`error` (o checklist aberto perderia a
          // correção). Se o servidor aceitou, guarda os ids e faz do rascunho
          // uma edição a partir da revisão devolvida.
          if (remote != null) {
            await (_db.update(_db.localAssessments)
                  ..where((t) => t.id.equals(id)))
                .write(LocalAssessmentsCompanion(
              remoteAssessmentId: Value(remote.assessmentId),
              syncedRevision: Value(remote.revision),
              editedFromRevision: Value(remote.revision),
              updatedAt: Value(at),
            ));
          }
          continue;
        }
        await (_db.update(_db.localAssessments)
              ..where((t) => t.id.equals(id)))
            .write(
          LocalAssessmentsCompanion(
            syncStatus: Value(
              failure == null ? LocalSyncStatus.synced : LocalSyncStatus.error,
            ),
            lastError: Value(failure),
            lastAttemptAt: Value(at),
            attemptCount: Value(row.attemptCount + 1),
            updatedAt: Value(at),
            remoteAssessmentId: remote == null
                ? const Value.absent()
                : Value(remote.assessmentId),
            syncedRevision:
                remote == null ? const Value.absent() : Value(remote.revision),
          ),
        );
      }
    });
  }

  /// O servidor aceitou a edição de [localAssessmentId]: a linha volta a
  /// `synced` com a revisão nova, e deixa de ser uma edição.
  ///
  /// [serverStartTime] é o início que o servidor gravou, como ele o mandou: vai
  /// para `Participants.assessmentStartTime` (texto, nunca `DateTime`), senão a
  /// próxima reserva offline de reavaliação deste aparelho seria recusada por
  /// "avaliação diferente da vista". Nulo (servidor antigo): não mexe.
  Future<void> saveEditResult(
    String localAssessmentId, {
    required int newRevision,
    required DateTime at,
    String? serverStartTime,
  }) async {
    final row = await (_db.select(_db.localAssessments)
          ..where((t) => t.id.equals(localAssessmentId)))
        .getSingleOrNull();
    if (row == null) return;
    if (serverStartTime != null) {
      // O fim também (`assessedAt` é o fim, ou o início sem fim, como no
      // download): senão a próxima edição acharia o horário diferente do
      // cache e baixaria de novo à toa (ver [_sameTimesAsCache]).
      await (_db.update(_db.participants)
            ..where((t) => t.id.equals(row.trainingParticipantId)))
          .write(ParticipantsCompanion(
        assessmentStartTime: Value(serverStartTime),
        assessedAt: Value(row.endTime ?? row.startTime),
      ));
    }
    if (row.syncStatus == LocalSyncStatus.draft) {
      // Reaberta durante o envio: o rascunho segue, agora a partir da revisão
      // que o servidor acabou de gravar.
      await (_db.update(_db.localAssessments)
            ..where((t) => t.id.equals(localAssessmentId)))
          .write(LocalAssessmentsCompanion(
        syncedRevision: Value(newRevision),
        editedFromRevision: Value(newRevision),
        updatedAt: Value(at),
      ));
      return;
    }
    await (_db.update(_db.localAssessments)
          ..where((t) => t.id.equals(localAssessmentId)))
        .write(
      LocalAssessmentsCompanion(
        syncStatus: const Value(LocalSyncStatus.synced),
        syncedRevision: Value(newRevision),
        editedFromRevision: const Value(null),
        lastError: const Value(null),
        lastAttemptAt: Value(at),
        attemptCount: Value(row.attemptCount + 1),
        updatedAt: Value(at),
      ),
    );
  }

  /// "Descartar avaliação" (decisão de 01/10/2026): apaga o rascunho e as
  /// marcações — o participante volta a "não iniciada" e continua com quem
  /// estava. Só apaga rascunho: devolve `false` (e não mexe em nada) se a
  /// avaliação já foi confirmada ou não existe mais.
  Future<bool> discardDraft(String localAssessmentId) {
    return _discardWhere(
      localAssessmentId,
      (row) => row.syncStatus == LocalSyncStatus.draft,
    );
  }

  /// "Descartar" da aba Sincronizar: apaga a avaliação que o envio deixou em
  /// erro com um dos motivos de [reasons] — na prática, as recusas do
  /// servidor. Se no meio do caminho ela foi reenviada e aceita, ou o motivo
  /// mudou, devolve `false` e não apaga.
  Future<bool> discardFailed(
    String localAssessmentId, {
    required Set<String> reasons,
  }) {
    return _discardWhere(
      localAssessmentId,
      (row) =>
          row.syncStatus == LocalSyncStatus.error &&
          reasons.contains(row.lastError),
    );
  }

  Future<bool> _discardWhere(
    String localAssessmentId,
    bool Function(LocalAssessment row) allowed,
  ) {
    return _db.transaction(() async {
      final row = await (_db.select(_db.localAssessments)
            ..where((t) => t.id.equals(localAssessmentId)))
          .getSingleOrNull();
      if (row == null || !allowed(row)) return false;
      await _delete(localAssessmentId);
      return true;
    });
  }

  /// Quando o último envio de [ownerUserId] foi aceito — o "Última
  /// sincronização" da aba Sincronizar. Nulo se nada foi aceito ainda.
  Stream<DateTime?> watchLastSyncedAt(String ownerUserId) {
    final table = _db.localAssessments;
    final last = table.lastAttemptAt.max();
    final query = _db.selectOnly(table)
      ..addColumns([last])
      ..where(table.ownerUserId.equals(ownerUserId) &
          table.syncStatus.equalsValue(LocalSyncStatus.synced));
    return query.map((row) => row.read(last)).watchSingle();
  }
}

String _twoDigits(int value) => value.toString().padLeft(2, '0');

/// "2026-09-29" — a data de calendário, sem hora nem fuso.
String _calendarDate(DateTime date) =>
    '${date.year}-${_twoDigits(date.month)}-${_twoDigits(date.day)}';

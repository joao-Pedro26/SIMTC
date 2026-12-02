import 'dart:async';

import 'package:drift/drift.dart';

import '../../utils/result.dart';
import '../../utils/scoring.dart';
import '../models/cpf_lookup.dart';
import '../models/remote_assessment.dart';
import '../models/session_consultant.dart';
import '../models/session_participant.dart';
import '../models/training_session.dart';
import '../services/api/api_client.dart';
import '../services/api/api_exception.dart';
import '../services/local/app_database.dart';

enum _WriteOutcome { written, cacheCleared, superseded }

/// Resultado de [ParticipantRepository.assign]: o servidor confirmou, ou a
/// reserva ficou só no aparelho (sem internet) até a fila enviá-la.
enum AssignOutcome { confirmed, pendingOffline }

/// Sobreposição da reserva offline sobre a linha do participante: enquanto a
/// reserva do usuário logado está `pending`, o participante aparece em
/// avaliação com ele (mantendo `score`, que marca a reavaliação) e com
/// `offlinePending`. Reserva recusada, de outro dono ou sem usuário logado não
/// sobrepõe nada. Função pura, testada à parte.
SessionParticipant overlayOfflineAssignment(
  SessionParticipant participant,
  OfflineAssignment? assignment,
  String? currentUserId,
) {
  if (assignment == null ||
      currentUserId == null ||
      assignment.status != OfflineAssignmentStatus.pending ||
      assignment.ownerUserId != currentUserId) {
    return participant;
  }
  return SessionParticipant(
    id: participant.id,
    sessionId: participant.sessionId,
    name: participant.name,
    maskedCpf: participant.maskedCpf,
    participationType: participant.participationType,
    status: ParticipantStatus.emAvaliacao,
    email: participant.email,
    assignedConsultantId: assignment.consultantId,
    assignedConsultantName: assignment.consultantName,
    score: participant.score,
    assessedByConsultantId: participant.assessedByConsultantId,
    assessedAt: participant.assessedAt,
    cnhCategory: participant.cnhCategory,
    cnhExpiration: participant.cnhExpiration,
    assessmentStartTime: participant.assessmentStartTime,
    assessmentId: participant.assessmentId,
    assessmentRevision: participant.assessmentRevision,
    offlinePending: true,
  );
}

/// Participantes de uma sessão e a autoatribuição.
///
/// Mesma regra do `SessionRepository`: a tela lê do banco, nunca da resposta
/// HTTP. `syncSession()` baixa o detalhe e grava; `watchBySession()` serve a
/// lista. Offline, a tela continua com o que foi baixado na última vez que a
/// sessão foi aberta com sinal (decisão de 23/09/2026: baixar ao abrir, sem
/// pré-carregar sessões que o consultor não abriu).
class ParticipantRepository {
  ParticipantRepository({
    required ApiClient apiClient,
    required AppDatabase database,
    DateTime Function()? now,
    String? Function()? currentUserId,
  })  : _api = apiClient,
        _db = database,
        _now = now ?? DateTime.now,
        _currentUserId = currentUserId;

  final ApiClient _api;
  final AppDatabase _db;
  final DateTime Function() _now;

  /// Quem está logado agora, para a sobreposição das reservas offline (só as
  /// do usuário logado valem). Nulo: sem usuário, sem reserva offline.
  final String? Function()? _currentUserId;

  /// Por sessão, o instante da última mudança aceita pelo backend (consultor
  /// que entrou ou saiu, participante atribuído ou liberado). Um GET pedido
  /// antes dela traz o estado de antes: se fosse gravado, desfaria a mudança
  /// no cache — e as telas baixam a mesma sessão em paralelo.
  final Map<String, DateTime> _lastAcceptedChange = {};

  static const String _assignPath = '/practical-assessments/assign';
  static const String _unassignPath = '/practical-assessments/unassign';

  static const String _refreshFailed =
      'Não foi possível atualizar. Mostrando os dados já baixados.';
  static const String _assignFailed =
      'Não foi possível atribuir o participante. Tente de novo.';
  static const String _unassignFailed =
      'Não foi possível desatribuir o participante. Tente de novo.';
  static const String _resultFailed = 'Não foi possível carregar o resultado.';
  static const String _lookupFailed = 'Não foi possível consultar o CPF.';
  static const String _addFailed =
      'Não foi possível adicionar o participante. Tente de novo.';
  static const String _updateFailed =
      'Não foi possível salvar o participante. Tente de novo.';

  /// Participantes da sessão em ordem de nome, já com a sobreposição das
  /// reservas offline do usuário logado. A ordem de exibição (meus primeiro,
  /// somente teórica por último) é regra de tela e fica na
  /// `SessionDetailViewModel`.
  ///
  /// Um stream só sobre o `join`: a transação do [confirmOfflineAssignment]
  /// (grava a linha e apaga a reserva) vira uma emissão única e coerente.
  Stream<List<SessionParticipant>> watchBySession(String sessionId) {
    final query = _participantsWithReservation()
      ..where(_db.participants.sessionId.equals(sessionId))
      ..orderBy([OrderingTerm(expression: _db.participants.name)]);

    return query.watch().map((rows) {
      final userId = _currentUserId?.call();
      return rows
          .map((row) => _overlayRow(row, userId))
          .toList(growable: false);
    });
  }

  /// Um participante do cache — o cabeçalho do checklist (Fase 4). Emite
  /// nulo se ele não estiver no aparelho.
  Stream<SessionParticipant?> watchParticipant(String participantId) {
    final query = _participantsWithReservation()
      ..where(_db.participants.id.equals(participantId));
    return query.watchSingleOrNull().map((row) {
      return row == null ? null : _overlayRow(row, _currentUserId?.call());
    });
  }

  /// Uma leitura só do participante do cache; nulo se ele não estiver no
  /// aparelho. Para quem precisa do valor agora, sem assinar o stream.
  Future<SessionParticipant?> findParticipant(String participantId) async {
    final query = _participantsWithReservation()
      ..where(_db.participants.id.equals(participantId));
    final row = await query.getSingleOrNull();
    return row == null ? null : _overlayRow(row, _currentUserId?.call());
  }

  JoinedSelectStatement<HasResultSet, dynamic> _participantsWithReservation() {
    return _db.select(_db.participants).join([
      leftOuterJoin(
        _db.offlineAssignments,
        _db.offlineAssignments.participantId.equalsExp(_db.participants.id),
      ),
    ]);
  }

  SessionParticipant _overlayRow(TypedResult row, String? userId) {
    return overlayOfflineAssignment(
      SessionParticipant.fromRow(row.readTable(_db.participants)),
      row.readTableOrNull(_db.offlineAssignments),
      userId,
    );
  }

  /// Registra que o backend acabou de aceitar uma mudança nesta sessão. Os
  /// downloads pedidos antes deste instante não são mais gravados.
  void markSessionChanged(String sessionId) {
    _lastAcceptedChange[sessionId] = _now();
  }

  /// Baixa `GET /training-sessions/:id` e regrava a sessão, os participantes e
  /// os consultores dela numa transação só. Devolve quantos participantes
  /// ficaram.
  ///
  /// O `participantsSyncedAt` é a hora em que o GET foi **pedido**, não a da
  /// escrita: os dados valem a partir de quando foram pedidos. Um GET
  /// respondido antes de um envio aceito, mas gravado depois, não pode parecer
  /// posterior a ele (a linha "Enviada" do detalhe compara os dois horários).
  Future<Result<int>> syncSession(String sessionId) async {
    final requestedAt = _now();
    final generation = _db.cacheGeneration;
    try {
      final response =
          await _api.get<Map<String, dynamic>>('/training-sessions/$sessionId');
      final body = response.data;
      final list = body?['participants'];

      // Mesma lição do `syncAll`: um corpo 200 fora do formato não pode virar
      // "sessão sem ninguém" — isso apagaria os participantes do cache.
      if (body == null || body['id'] != sessionId || list is! List) {
        return Failure(
          Exception('resposta de /training-sessions/$sessionId fora do formato'),
          _refreshFailed,
        );
      }

      final session = TrainingSession.fromJson(body);
      final participants = list
          .whereType<Map<String, dynamic>>()
          .map((json) => SessionParticipant.fromJson(json, sessionId: sessionId))
          .where((p) => p.id.isNotEmpty)
          .toList(growable: false);

      // Um GET pedido antes de uma mudança aceita traz o estado de antes dela:
      // não se grava (o cache já tem o depois), e para quem chamou segue como
      // sucesso — o dado que importa está no cache.
      final changedAt = _lastAcceptedChange[sessionId];
      if (changedAt != null && requestedAt.isBefore(changedAt)) {
        return Success(participants.length);
      }

      final written = await _write(
        session,
        participants,
        SessionConsultant.listFromJson(body),
        requestedAt,
        generation,
      );
      // `superseded`: uma mudança aceita chegou enquanto a escrita esperava a
      // vez; o cache já tem o depois, e para quem chamou segue como sucesso.
      if (written == _WriteOutcome.cacheCleared) {
        return Failure(
          Exception('cache apagado durante o download'),
          _refreshFailed,
        );
      }
      return Success(participants.length);
    } on ApiException catch (error) {
      // 403 (consultor saiu da sessão) e 404 (sessão apagada) têm mensagem
      // própria do backend que explica o que aconteceu; o resto é "sem rede ou
      // servidor fora", e a mensagem genérica diz o que importa: o cache ficou.
      final ownMessage = error.statusCode == 403 || error.statusCode == 404;
      return Failure(error, ownMessage ? error.message : _refreshFailed);
    } catch (error) {
      return Failure(Exception('$error'), _refreshFailed);
    }
  }

  /// Não grava nada se o cache foi apagado depois que o download começou
  /// ([AppDatabase.cacheGeneration]) ou se uma mudança aceita (ex.: reserva
  /// offline confirmada) foi marcada depois que o GET foi pedido. A segunda
  /// checagem é refeita aqui, **dentro** da transação: a primeira, em
  /// [syncSession], roda antes de a escrita esperar a vez no banco, e uma
  /// confirmação que commita nesse intervalo seria desfeita.
  Future<_WriteOutcome> _write(
    TrainingSession session,
    List<SessionParticipant> participants,
    List<SessionConsultant>? consultants,
    DateTime now,
    int generation,
  ) {
    final assessable = participants
        .where((p) => p.participationType == ParticipationType.teoricaEPratica)
        .toList(growable: false);

    // As contagens do card da Home são recalculadas daqui, com a mesma regra
    // do `participantStats` do backend — voltar para a Home depois de abrir a
    // sessão mostra os números que o consultor acabou de ver.
    final fields = SessionsCompanion(
      companyName: Value(session.companyName),
      companyLogoUrl: Value(session.companyLogoUrl),
      courseName: Value(session.courseName),
      courseId: session.courseId == null
          ? const Value.absent()
          : Value(session.courseId),
      city: Value(session.city),
      state: Value(session.state),
      date: Value(session.date),
      status: Value(session.status.wireValue),
      notes: Value(session.notes),
      responsibleConsultantId: Value(session.responsibleConsultantId),
      totalParticipants: Value(participants.length),
      assessableParticipants: Value(assessable.length),
      assessedParticipants: Value(assessable.where((p) => p.isAssessed).length),
      participantsSyncedAt: Value(now),
    );

    return _db.transaction(() async {
      if (_db.cacheGeneration != generation) return _WriteOutcome.cacheCleared;
      final changedAt = _lastAcceptedChange[session.id];
      if (changedAt != null && now.isBefore(changedAt)) {
        return _WriteOutcome.superseded;
      }
      // `cachedAt` só entra se a linha for nova: é a idade da agenda inteira
      // que a Home mostra offline, e o detalhe de uma sessão não atualiza as
      // outras. No conflito, o `DoUpdate` grava só `fields`.
      await _db.into(_db.sessions).insert(
            fields.copyWith(id: Value(session.id), cachedAt: Value(now)),
            onConflict: DoUpdate((_) => fields),
          );

      await (_db.delete(_db.participants)
            ..where((t) => t.sessionId.equals(session.id)))
          .go();

      for (final p in participants) {
        await _db.into(_db.participants).insert(
              ParticipantsCompanion.insert(
                id: p.id,
                sessionId: session.id,
                name: p.name,
                cpf: p.maskedCpf,
                participationType: p.participationType.wireValue,
                status: p.status.wireValue,
                email: Value(p.email),
                assignedConsultantId: Value(p.assignedConsultantId),
                assignedConsultantName: Value(p.assignedConsultantName),
                score: Value(p.score),
                assessedByConsultantId: Value(p.assessedByConsultantId),
                assessedAt: Value(p.assessedAt),
                cnhCategory: Value(p.cnhCategory),
                cnhExpiration: Value(p.cnhExpiration),
                assessmentStartTime: Value(p.assessmentStartTime),
                assessmentId: Value(p.assessmentId),
                assessmentRevision: Value(p.assessmentRevision),
                cachedAt: now,
              ),
            );
      }

      // Os consultores vêm no mesmo corpo (Fase 6B). Nulo: a resposta não
      // trouxe a lista, e o que já está no cache fica.
      if (consultants != null) {
        await _db.replaceSessionConsultants(
          session.id,
          consultants.map((c) => c.toCompanion(session.id)),
        );
      }
      return _WriteOutcome.written;
    });
  }

  /// Reserva o participante para o consultor logado
  /// (`POST /practical-assessments/assign`).
  ///
  /// Tenta online primeiro: a reserva é o que impede dois consultores de
  /// avaliarem a mesma pessoa. Com sucesso, a linha local muda na hora — a
  /// tela não espera o re-sync para mostrar "Avaliando".
  ///
  /// Só um erro de **rede** (inclui timeout) pode virar reserva offline
  /// ([AssignOutcome.pendingOffline]), e só pelas condições de
  /// [_reserveOffline]; 409 e demais erros seguem como falha. Se as condições
  /// não batem, devolve a falha de rede de sempre ("precisa de internet").
  Future<Result<AssignOutcome>> assign(
    String participantId, {
    required String consultantId,
    required String consultantName,
  }) async {
    // Quem pediu: lido antes da rede, para a reserva e a limpeza não irem para
    // outro usuário se o login mudar durante a espera.
    final userId = _currentUserId?.call();
    try {
      await _api.post<Map<String, dynamic>>(
        _assignPath,
        data: {
          'participantIds': [participantId],
        },
      );
    } on ApiException catch (error) {
      if (error.isNetworkError) {
        final offline = await _reserveOffline(
          participantId,
          userId: userId,
          consultantId: consultantId,
          consultantName: consultantName,
        );
        if (offline != null) return offline;
      }
      // 409 traz o motivo do conflito ("já estão em avaliação com outro
      // consultor", "aprovados não podem ser reavaliados"...), e sem rede a
      // mensagem do `ApiException` já diz o que fazer.
      final ownMessage = error.statusCode == 409 || error.isNetworkError;
      return Failure(error, ownMessage ? error.message : _assignFailed);
    } catch (error) {
      return Failure(Exception('$error'), _assignFailed);
    }

    try {
      final row = await (_db.select(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .getSingleOrNull();
      if (row != null) markSessionChanged(row.sessionId);
      await _db.transaction(() async {
        await (_db.update(_db.participants)
              ..where((t) => t.id.equals(participantId)))
            .write(
          ParticipantsCompanion(
            status: Value(ParticipantStatus.emAvaliacao.wireValue),
            assignedConsultantId: Value(consultantId),
            assignedConsultantName: Value(consultantName),
          ),
        );
        // Uma reserva antiga do próprio usuário (uma recusada, por exemplo)
        // não pode ficar segurando as avaliações do participante.
        if (userId != null) {
          await (_db.delete(_db.offlineAssignments)
                ..where((t) =>
                    t.participantId.equals(participantId) &
                    t.ownerUserId.equals(userId)))
              .go();
        }
      });
    } catch (_) {
      // O backend já reservou — isso é o que importa. Se a escrita local
      // falhar, o re-sync que a tela dispara em seguida corrige a linha.
    }
    return const Success(AssignOutcome.confirmed);
  }

  /// Reserva só no aparelho, quando o `assign` falhou por falta de rede.
  /// Nulo: não pode (o chamador devolve a falha de rede). Tudo pelo cache:
  /// - há usuário logado;
  /// - a sessão está `EM_ANDAMENTO` e o participante é `TEORICA_E_PRATICA`;
  /// - está `PENDENTE`, ou `NAO_RECOMENDADO` **com** `assessmentStartTime` (a
  ///   identidade da avaliação vista; sem ela o servidor não teria como
  ///   proteger a avaliação de outro consultor).
  ///
  /// Uma reserva de outro dono (aparelho compartilhado) não é sobrescrita; uma
  /// própria `refused` é trocada pela nova; uma própria `pending` é mantida
  /// (idempotente).
  Future<Result<AssignOutcome>?> _reserveOffline(
    String participantId, {
    required String? userId,
    required String consultantId,
    required String consultantName,
  }) async {
    if (userId == null) return null;
    try {
      return await _db.transaction<Result<AssignOutcome>?>(() async {
        final existing = await (_db.select(_db.offlineAssignments)
              ..where((t) => t.participantId.equals(participantId)))
            .getSingleOrNull();
        if (existing != null) {
          if (existing.ownerUserId != userId) return null;
          if (existing.status == OfflineAssignmentStatus.pending) {
            return const Success(AssignOutcome.pendingOffline);
          }
        }

        final row = await (_db.select(_db.participants)
              ..where((t) => t.id.equals(participantId)))
            .getSingleOrNull();
        if (row == null) return null;
        final session = await (_db.select(_db.sessions)
              ..where((t) => t.id.equals(row.sessionId)))
            .getSingleOrNull();
        if (session == null ||
            SessionStatus.parse(session.status) != SessionStatus.emAndamento ||
            ParticipationType.parse(row.participationType) !=
                ParticipationType.teoricaEPratica) {
          return null;
        }

        final status = ParticipantStatus.parse(row.status);
        final String? known;
        if (status == ParticipantStatus.pendente) {
          known = null;
        } else if (status == ParticipantStatus.necessitaReavaliacao &&
            row.assessmentStartTime != null) {
          known = row.assessmentStartTime;
        } else {
          return null;
        }

        // `insertOrReplace` troca a linha inteira: uma recusa antiga não deixa
        // código, mensagem nem tentativas para trás.
        await _db.into(_db.offlineAssignments).insert(
              OfflineAssignmentsCompanion.insert(
                participantId: participantId,
                sessionId: row.sessionId,
                ownerUserId: userId,
                consultantId: consultantId,
                consultantName: consultantName,
                participantName: row.name,
                knownAssessmentStartTime: Value(known),
                status: OfflineAssignmentStatus.pending,
                createdAt: _now(),
              ),
              mode: InsertMode.insertOrReplace,
            );
        return const Success(AssignOutcome.pendingOffline);
      });
    } catch (_) {
      return null;
    }
  }

  /// Reservas do dono (pendentes e recusadas), da mais antiga para a mais
  /// nova: a aba Sincronizar e o aviso de recusa leem daqui.
  Stream<List<OfflineAssignment>> watchOfflineAssignments(String ownerUserId) {
    final query = _db.select(_db.offlineAssignments)
      ..where((t) => t.ownerUserId.equals(ownerUserId))
      ..orderBy([(t) => OrderingTerm(expression: t.createdAt)]);
    return query.watch();
  }

  /// As reservas `pending` do dono, na ordem em que foram feitas — o lote que
  /// o serviço envia.
  Future<List<OfflineAssignment>> loadPendingAssignments(String ownerUserId) {
    return (_db.select(_db.offlineAssignments)
          ..where((t) =>
              t.ownerUserId.equals(ownerUserId) &
              t.status.equalsValue(OfflineAssignmentStatus.pending))
          ..orderBy([(t) => OrderingTerm(expression: t.createdAt)]))
        .get();
  }

  /// O servidor aceitou a reserva: grava na linha do participante o mesmo que
  /// o `assign` online grava, apaga a reserva e marca a sessão para baixar de
  /// novo — numa transação, para o stream emitir uma vez só e a linha nunca
  /// voltar a "Pendente" no meio.
  ///
  /// Devolve `false`, sem gravar nada, se a reserva já não existe como
  /// `pending` (foi desatribuída localmente enquanto o envio estava no ar).
  Future<bool> confirmOfflineAssignment(
    String participantId, {
    required String ownerUserId,
  }) {
    return _db.transaction(() async {
      final reservation = await (_db.select(_db.offlineAssignments)
            ..where((t) =>
                t.participantId.equals(participantId) &
                t.ownerUserId.equals(ownerUserId) &
                t.status.equalsValue(OfflineAssignmentStatus.pending)))
          .getSingleOrNull();
      if (reservation == null) return false;

      // Também sem a linha do participante no cache: um GET em andamento não
      // pode desfazer a mudança.
      markSessionChanged(reservation.sessionId);
      await (_db.update(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .write(
        ParticipantsCompanion(
          status: Value(ParticipantStatus.emAvaliacao.wireValue),
          assignedConsultantId: Value(reservation.consultantId),
          assignedConsultantName: Value(reservation.consultantName),
        ),
      );
      await (_db.delete(_db.offlineAssignments)
            ..where((t) => t.participantId.equals(participantId)))
          .go();
      return true;
    });
  }

  /// O servidor recusou a reserva: fica `refused`, com o [code] e o texto do
  /// app, até o consultor tocar "OK" ([dismissRefusedAssignment]). Devolve
  /// `false`, sem gravar nada, se ela já não existe como `pending`.
  Future<bool> refuseOfflineAssignment(
    String participantId, {
    required String ownerUserId,
    required String code,
    required String message,
  }) async {
    final updated = await (_db.update(_db.offlineAssignments)
          ..where((t) =>
              t.participantId.equals(participantId) &
              t.ownerUserId.equals(ownerUserId) &
              t.status.equalsValue(OfflineAssignmentStatus.pending)))
        .write(
      OfflineAssignmentsCompanion(
        status: const Value(OfflineAssignmentStatus.refused),
        refusalCode: Value(code),
        refusalMessage: Value(message),
      ),
    );
    return updated > 0;
  }

  /// "OK" no aviso de recusa: apaga a reserva, mas só se estiver `refused`.
  Future<void> dismissRefusedAssignment(String participantId) async {
    await (_db.delete(_db.offlineAssignments)
          ..where((t) =>
              t.participantId.equals(participantId) &
              t.status.equalsValue(OfflineAssignmentStatus.refused)))
        .go();
  }

  /// Anota uma tentativa de envio da reserva de [ownerUserId] (hora e
  /// contador). Reserva de outro dono não é tocada.
  Future<void> recordAssignmentAttempt(
    String participantId,
    DateTime at, {
    required String ownerUserId,
  }) {
    return _db.transaction(() async {
      final row = await (_db.select(_db.offlineAssignments)
            ..where((t) =>
                t.participantId.equals(participantId) &
                t.ownerUserId.equals(ownerUserId)))
          .getSingleOrNull();
      if (row == null) return;
      await (_db.update(_db.offlineAssignments)
            ..where((t) => t.participantId.equals(participantId)))
          .write(
        OfflineAssignmentsCompanion(
          lastAttemptAt: Value(at),
          attemptCount: Value(row.attemptCount + 1),
        ),
      );
    });
  }

  /// A avaliação do participante no backend
  /// (`GET /practical-assessments/by-participant/:id`), para a tela de
  /// Resultado (Fase 5B). `Success(null)` quando o backend não tem avaliação
  /// dele. Nada é guardado no aparelho (decisão de 01/10/2026): sem rede, a
  /// tela mostra o que o cache da sessão já tem.
  Future<Result<RemoteAssessment?>> fetchAssessment(String participantId) async {
    try {
      final response = await _api
          .get<Object?>('/practical-assessments/by-participant/$participantId');
      final body = response.data;
      // O NestJS responde 200 sem corpo quando a avaliação não existe.
      if (body == null || body == '') return const Success(null);

      final assessment = RemoteAssessment.tryParse(body);
      if (assessment == null) {
        return Failure(
          Exception('resposta de by-participant/$participantId fora do formato'),
          _resultFailed,
        );
      }
      return Success(assessment);
    } on ApiException catch (error) {
      return Failure(error, error.isNetworkError ? error.message : _resultFailed);
    } catch (error) {
      return Failure(Exception('$error'), _resultFailed);
    }
  }

  /// "Desatribuir participante" (decisão de 01/10/2026): libera no backend
  /// (`POST /practical-assessments/unassign`) o participante reservado para o
  /// consultor logado.
  ///
  /// Precisa de conexão, como o [assign]. Com sucesso, a linha local muda na
  /// hora pela mesma regra do backend: sem atribuição, e de volta ao status de
  /// antes — "Pendente" se nunca foi avaliado, ou o da nota anterior numa
  /// reavaliação.
  ///
  /// Com reserva offline `pending` do usuário logado, é local: apaga a reserva
  /// e não toca na rede (ela só existe no aparelho). Se um `assign` com timeout
  /// chegou ao servidor, o próximo download mostra isso.
  Future<Result<void>> unassign(String participantId) async {
    final userId = _currentUserId?.call();
    if (userId != null) {
      try {
        final removed = await (_db.delete(_db.offlineAssignments)
              ..where((t) =>
                  t.participantId.equals(participantId) &
                  t.ownerUserId.equals(userId) &
                  t.status.equalsValue(OfflineAssignmentStatus.pending)))
            .go();
        if (removed > 0) return const Success<void>(null);
      } catch (error) {
        return Failure(Exception('$error'), _unassignFailed);
      }
    }
    try {
      await _api.post<Map<String, dynamic>>(
        _unassignPath,
        data: {
          'participantIds': [participantId],
        },
      );
    } on ApiException catch (error) {
      // 409: "não estão atribuídos a você" (o painel passou o participante
      // para outro consultor, por exemplo). Sem rede, a mensagem do
      // `ApiException` já diz o que fazer.
      final ownMessage = error.statusCode == 409 || error.isNetworkError;
      return Failure(error, ownMessage ? error.message : _unassignFailed);
    } catch (error) {
      return Failure(Exception('$error'), _unassignFailed);
    }

    try {
      final row = await (_db.select(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .getSingleOrNull();
      if (row != null) markSessionChanged(row.sessionId);
      final score = row?.score;
      await (_db.update(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .write(
        ParticipantsCompanion(
          status: Value(score != null
              ? getApprovalStatus(score)
              : ParticipantStatus.pendente.wireValue),
          assignedConsultantId: const Value(null),
          assignedConsultantName: const Value(null),
        ),
      );
    } catch (_) {
      // O backend já liberou — isso é o que importa. O próximo sync da
      // sessão corrige a linha.
    }
    return const Success<void>(null);
  }

  /// Corrige nome, e-mail e CNH do participante (ADMIN,
  /// `PATCH /participants/:id`, id da inscrição). Manda os quatro campos: o
  /// servidor compara com o que tem; `null` limpa e-mail e CNH. Precisa de
  /// internet, e o cache só muda depois do 200 — nunca se mostra no aparelho um
  /// dado que o servidor não aceitou.
  ///
  /// `Success(true)` quando o servidor apagou certificado e relatório já
  /// gerados (nome ou CNH mudaram): a tela avisa para gerar de novo.
  Future<Result<bool>> updateData(
    String participantId, {
    String? name,
    ({String? value})? email,
    ({String? value})? cnhCategory,
    ({String? value})? cnhExpiration,
  }) async {
    // Só o que mudou vai: o cache pode estar velho (ou sem e-mail, em quem
    // atualizou o app), e reenviar tudo desfaria correções feitas no painel.
    // Campo `null` = não mexe; `(value: null)` = limpa.
    final body = <String, Object?>{
      if (name != null) 'name': name,
      if (email != null) 'email': email.value,
      if (cnhCategory != null) 'cnhCategory': cnhCategory.value,
      if (cnhExpiration != null) 'cnhExpiration': cnhExpiration.value,
    };
    final bool documentsCleared;
    try {
      final response = await _api.patch<Map<String, dynamic>>(
        '/participants/$participantId',
        data: body,
      );
      documentsCleared = response.data?['documentsCleared'] == true;
    } on ApiException catch (error) {
      // 403 (desde 02/12/2026): o consultor não está mais no treinamento, ou
      // ele saiu de andamento. A mensagem do servidor diz qual, e a sessão é
      // baixada de novo para o ⋮ refletir o estado real.
      if (error.statusCode == 403) {
        final row = await (_db.select(_db.participants)
              ..where((t) => t.id.equals(participantId)))
            .getSingleOrNull();
        if (row != null) unawaited(syncSession(row.sessionId));
      }
      final ownMessage = error.statusCode == 400 ||
          error.statusCode == 403 ||
          error.statusCode == 404 ||
          error.isNetworkError;
      return Failure(error, ownMessage ? error.message : _updateFailed);
    } catch (error) {
      return Failure(Exception('$error'), _updateFailed);
    }

    try {
      final row = await (_db.select(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .getSingleOrNull();
      if (row != null) markSessionChanged(row.sessionId);
      await (_db.update(_db.participants)
            ..where((t) => t.id.equals(participantId)))
          .write(
        ParticipantsCompanion(
          name: name == null ? const Value.absent() : Value(name),
          email: email == null ? const Value.absent() : Value(email.value),
          cnhCategory: cnhCategory == null
              ? const Value.absent()
              : Value(cnhCategory.value),
          cnhExpiration: cnhExpiration == null
              ? const Value.absent()
              : Value(cnhExpiration.value),
        ),
      );
    } catch (_) {
      // O servidor já gravou — isso é o que importa. O próximo sync da sessão
      // corrige a linha.
    }
    return Success(documentsCleared);
  }

  /// Consulta de CPF de "Adicionar participante" (Fase 6A,
  /// `POST /training-sessions/:id/participants/lookup`, só ADMIN): diz se o
  /// CPF já tem cadastro — com nome e e-mail, para a tela preencher — e se já
  /// está nesta sessão. [cpf] vai só com dígitos, no corpo (não na URL).
  ///
  /// Toda falha tem a mesma mensagem: a tela não bloqueia por causa dela —
  /// segue como formulário simples, e o backend resolve o CPF repetido.
  Future<Result<CpfLookup>> lookupCpf(String sessionId, String cpf) async {
    try {
      final response = await _api.post<Map<String, dynamic>>(
        '/training-sessions/$sessionId/participants/lookup',
        data: {'cpf': cpf},
      );
      final lookup = CpfLookup.tryParse(response.data);
      if (lookup == null) {
        return Failure(
          Exception('resposta de participants/lookup fora do formato'),
          _lookupFailed,
        );
      }
      return Success(lookup);
    } on ApiException catch (error) {
      return Failure(error, _lookupFailed);
    } catch (error) {
      return Failure(Exception('$error'), _lookupFailed);
    }
  }

  /// "Adicionar participante" (Fase 6A): inscreve na sessão
  /// (`POST /training-sessions/:id/participants`, só ADMIN). [cpf] vai só com
  /// dígitos, como o painel web manda. Para um CPF que já tem cadastro, o
  /// backend reaproveita o cadastro e grava nele o [name] — e o [email], se
  /// vier preenchido (vazio não apaga o que já está lá).
  ///
  /// Recusas com motivo próprio: 409 (CPF já inscrito nesta sessão), 400
  /// (inscrições encerradas: sessão concluída ou cancelada) e 404.
  ///
  /// Com sucesso, a linha entra no cache na hora, já com o CPF mascarado — o
  /// CPF inteiro nunca é guardado no aparelho.
  Future<Result<SessionParticipant>> add(
    String sessionId, {
    required String cpf,
    required String name,
    String? email,
    required ParticipationType participationType,
    required String cnhCategory,
    required String cnhExpiration,
  }) async {
    final SessionParticipant added;
    try {
      final response = await _api.post<Map<String, dynamic>>(
        '/training-sessions/$sessionId/participants',
        data: {
          'cpf': cpf,
          'name': name,
          if (email != null && email.isNotEmpty) 'email': email,
          'participationType': participationType.wireValue,
          'cnhCategory': cnhCategory,
          'cnhExpiration': cnhExpiration,
        },
      );
      final parsed = SessionParticipant.fromJson(
        response.data ?? const <String, dynamic>{},
        sessionId: sessionId,
      );
      // O que acabou de ir é o que o servidor gravou: a linha nova já mostra
      // a CNH, mesmo que a resposta não a repita.
      added = SessionParticipant(
        id: parsed.id,
        sessionId: parsed.sessionId,
        name: parsed.name,
        maskedCpf: parsed.maskedCpf,
        participationType: parsed.participationType,
        status: parsed.status,
        email: parsed.email ?? (email != null && email.isNotEmpty ? email : null),
        assignedConsultantId: parsed.assignedConsultantId,
        assignedConsultantName: parsed.assignedConsultantName,
        score: parsed.score,
        assessedByConsultantId: parsed.assessedByConsultantId,
        assessedAt: parsed.assessedAt,
        cnhCategory: parsed.cnhCategory ?? cnhCategory,
        cnhExpiration: parsed.cnhExpiration ?? cnhExpiration,
        assessmentStartTime: parsed.assessmentStartTime,
      );
    } on ApiException catch (error) {
      final ownMessage = error.statusCode == 409 ||
          error.statusCode == 400 ||
          error.statusCode == 404 ||
          error.isNetworkError;
      return Failure(error, ownMessage ? error.message : _addFailed);
    } catch (error) {
      return Failure(Exception('$error'), _addFailed);
    }

    // O backend já inscreveu. Um corpo fora do formato não vira falha: o `add`
    // devolve um participante com `id` vazio e sem linha no cache (o admin
    // tentaria de novo e receberia "CPF já inscrito"); o re-sync do detalhe o
    // traz depois.
    if (added.id.isEmpty) {
      return Success(
        SessionParticipant(
          id: '',
          sessionId: sessionId,
          name: name,
          maskedCpf: maskCpf(cpf),
          participationType: participationType,
          status: ParticipantStatus.pendente,
          cnhCategory: cnhCategory,
          cnhExpiration: cnhExpiration,
        ),
      );
    }

    try {
      await _db.into(_db.participants).insertOnConflictUpdate(
            ParticipantsCompanion.insert(
              id: added.id,
              sessionId: sessionId,
              name: added.name,
              cpf: added.maskedCpf,
              participationType: added.participationType.wireValue,
              status: added.status.wireValue,
              email: Value(added.email),
              cachedAt: _now(),
              cnhCategory: Value(added.cnhCategory),
              cnhExpiration: Value(added.cnhExpiration),
            ),
          );
    } catch (_) {
      // Sessão fora do cache, por exemplo (a linha violaria a chave
      // estrangeira): o re-sync do detalhe corrige.
    }
    return Success(added);
  }
}

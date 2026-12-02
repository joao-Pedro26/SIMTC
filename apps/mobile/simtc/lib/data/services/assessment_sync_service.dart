import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart' show Response;
import 'package:flutter/foundation.dart';

import '../../utils/app_log.dart';
import '../../utils/result.dart';
import '../models/session_participant.dart';
import '../repositories/assessment_repository.dart';
import '../repositories/participant_repository.dart';
import 'api/api_client.dart';
import 'api/api_exception.dart';
import 'connectivity_service.dart';
import 'local/app_database.dart';

/// Motivo de uma falha de envio, do jeito que a aba Sincronizar e a linha do
/// participante mostram ("Falhou às 07:58 · sem conexão").
abstract final class SendFailure {
  static const String noConnection = 'sem conexão';
  static const String timeout = 'tempo esgotado';
  static const String serverDown = 'servidor indisponível';
  static const String refused = 'recusada pelo servidor';

  /// O pedido inteiro voltou com erro (um 4xx, como um 400 de validação), ou
  /// a resposta não falou de um item: nenhum item foi recusado de fato, e a
  /// fila tenta de novo sozinha (Fase 8D). Só a recusa item a item é [refused].
  static const String sendFailed = 'erro no envio';

  /// O servidor recusou porque o participante não está mais em avaliação com
  /// quem enviou (Fase 6B): um ADMIN o desatribuiu, ou o consultor saiu da
  /// sessão, antes de o envio chegar.
  static const String notAssigned = 'o participante não está mais com você';

  /// O código que o backend manda junto com a recusa de [notAssigned].
  static const String notAssignedCode = 'NOT_ASSIGNED';

  /// O servidor recusou a reserva offline do participante (`TAKEN`,
  /// `ALREADY_ASSESSED`...): a avaliação confirmada dele nunca chegou a ser
  /// enviada e não será (01/12/2026). Marca a avaliação, não a reserva.
  static const String assignmentRefused =
      'outro consultor ficou com o participante';

  /// As recusas da edição de uma avaliação concluída (01/12/2026), pelo
  /// `code` que o servidor manda no corpo. Nenhuma se resolve reenviando.
  static const String editNotOwner = 'você não é mais o avaliador desta avaliação';
  static const String editSessionClosed = 'o treinamento já foi concluído';
  static const String editInReassessment = 'o participante está em reavaliação';
  static const String editRevisionConflict = 'a avaliação mudou no servidor';
  static const String editNotFound = 'a avaliação não existe mais';

  static const Map<String, String> editReasonByCode = {
    'NOT_OWNER': editNotOwner,
    'SESSION_CLOSED': editSessionClosed,
    'IN_REASSESSMENT': editInReassessment,
    'REVISION_CONFLICT': editRevisionConflict,
    'NOT_FOUND': editNotFound,
  };

  static const Set<String> editRefusals = {
    editNotOwner,
    editSessionClosed,
    editInReassessment,
    editRevisionConflict,
    editNotFound,
  };

  /// As recusas do servidor: tentar de novo sozinho não resolve, e a aba
  /// Sincronizar oferece o "Descartar".
  static const Set<String> refusals = {
    refused,
    notAssigned,
    assignmentRefused,
    ...editRefusals,
  };
}

/// Envia ao backend a fila de avaliações confirmadas (Fase 5A).
///
/// Um só para o app inteiro, criado no `AppDependencies`: o envio acontece de
/// qualquer tela. Quando envia (decisão de 29/09/2026):
/// - depois do login, ou quando o app abre com sessão salva — a primeira
///   leitura da fila daquele usuário, com o que já estiver nela, `pendingSync`
///   ou `error` (uma falha de uma execução anterior não fica esperando o
///   timer da retentativa, que não sobrevive ao processo morrer);
/// - entra avaliação nova na fila depois disso — o "Confirmar" da tela 1.6;
/// - a rede volta (`ConnectivityService.onReconnected`);
/// - o app volta do segundo plano, e nos botões da aba Sincronizar
///   ([syncNow]);
/// - depois de uma falha, sozinho, com espera crescente ([retryDelays]).
///
/// Um envio por vez, com a fila inteira num `POST /practical-assessments/sync`.
/// O backend responde 201 mesmo recusando itens, então o resultado é lido
/// item a item. Reenviar é seguro: o backend atualiza o registro do
/// participante em vez de criar outro.
///
/// Antes da fila, as reservas offline de participantes (atribuição feita sem
/// internet, 01/12/2026) vão em `POST /practical-assessments/assign-offline`,
/// em lotes de [assignChunkSize]: uma avaliação cuja reserva ainda não foi
/// aceita não vai no `sync` (voltaria `NOT_ASSIGNED`). Reenviar uma reserva é
/// idempotente no servidor, por isso a troca de usuário no meio do caminho só
/// descarta o resultado.
///
/// Depois de um envio aceito, a sessão é baixada de novo, para a linha do
/// participante sair de "comigo" no cache (revisão de 30/09/2026). Se esse
/// download falhar, a sessão fica pendente em [_sessionsToRefresh], e
/// qualquer novo [syncNow] — mesmo com a fila vazia — tenta baixá-la de novo,
/// uma sessão de cada vez.
class AssessmentSyncService extends ChangeNotifier {
  AssessmentSyncService({
    required ApiClient apiClient,
    required AssessmentRepository assessments,
    required ParticipantRepository participants,
    required ConnectivityService connectivity,
    required Listenable authChanges,
    required String? Function() currentUserId,
    DateTime Function()? now,
    this.retryDelays = defaultRetryDelays,
  })  : assert(retryDelays.isNotEmpty, 'retryDelays não pode ser vazia'),
        _api = apiClient,
        _assessments = assessments,
        _participants = participants,
        _connectivity = connectivity,
        _authChanges = authChanges,
        _currentUserId = currentUserId,
        _now = now ?? DateTime.now;

  final ApiClient _api;
  final AssessmentRepository _assessments;
  final ParticipantRepository _participants;
  final ConnectivityService _connectivity;

  /// Avisa quando o usuário logado muda (o `AuthRepository`) — a fila é de
  /// quem está logado.
  final Listenable _authChanges;

  /// `AuthUser.id` de quem está logado agora, ou nulo.
  final String? Function() _currentUserId;
  final DateTime Function() _now;

  /// Espera entre uma falha e a próxima tentativa; a última se repete.
  final List<Duration> retryDelays;

  static const List<Duration> defaultRetryDelays = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 10),
  ];

  static const String syncPath = '/practical-assessments/sync';
  static const String assignOfflinePath = '/practical-assessments/assign-offline';
  static const String editPathPrefix = '/practical-assessments';

  /// Reservas por `POST assign-offline`: o servidor aceita até 200, e o
  /// timeout do cliente (20 s) não comporta um lote desses em rede ruim.
  static const int assignChunkSize = 20;

  static const String _refusalFallbackMessage =
      'O servidor não aceitou a atribuição deste participante.';

  StreamSubscription<List<LocalAssessment>>? _queueSubscription;
  StreamSubscription<DateTime?>? _lastSyncedSubscription;
  StreamSubscription<bool>? _catalogSubscription;
  StreamSubscription<List<OfflineAssignment>>? _assignmentsSubscription;
  StreamSubscription<void>? _reconnectSubscription;
  Timer? _retryTimer;

  bool _started = false;
  bool _disposed = false;
  String? _userId;
  int _failures = 0;

  /// A rodada de envio no ar, com as repetições pedidas no meio dela
  /// ([_again]): quem chama [syncNow] durante uma rodada espera até a última.
  Future<void>? _running;
  bool _again = false;

  /// Sessões com envio aceito que ainda esperam ser baixadas de novo — porque
  /// o download de pós-envio ainda não rodou ou a tentativa anterior falhou.
  /// Enquanto uma sessão está aqui, a linha do participante mostra "Enviada"
  /// em vez do status do servidor (revisão de 30/09/2026).
  final Set<String> _sessionsToRefresh = {};

  /// Sessões de [_sessionsToRefresh] cujo download está em voo agora — evita
  /// baixar a mesma sessão duas vezes ao mesmo tempo.
  final Set<String> _refreshingSessions = {};

  /// Sessões aceitas de novo (outro participante confirmado depois) enquanto
  /// o download delas estava em voo. Esse download pode ter sido pedido antes
  /// do segundo envio: o sucesso dele não tira a sessão de [_sessionsToRefresh],
  /// e ela é baixada de novo assim que ele termina.
  final Set<String> _reacceptedInFlight = {};

  /// Liga em [_follow], antes de assinar a fila daquele usuário; [_onQueue]
  /// desliga ao consumir a primeira emissão. Só nela o que já está em `error`
  /// também dispara envio — nas seguintes, só item `pendingSync` novo.
  bool _firstQueueEmission = false;

  /// Situação da reserva offline de cada participante do usuário logado, da
  /// última leitura do banco.
  Map<String, OfflineAssignmentStatus> _reservations = const {};

  /// Participantes com reserva `pending` na leitura anterior: só um id que não
  /// estava aqui dispara envio — contar uma tentativa reemite o stream e não
  /// pode virar laço.
  Set<String> _knownPendingReservations = const {};
  bool _hasPendingAssignments = false;

  List<LocalAssessment> _queue = const [];
  Set<String> _sendingIds = const {};
  DateTime? _lastSyncedAt;
  bool _waitingForCatalog = false;

  /// A fila de quem está logado: confirmadas e ainda não aceitas, na ordem
  /// do "Confirmar".
  List<LocalAssessment> get queue => _queue;

  /// Um envio está no ar.
  bool get isSending => _running != null;

  /// A avaliação faz parte do envio no ar ("Enviando" na aba Sincronizar).
  bool isSendingItem(String localAssessmentId) =>
      _sendingIds.contains(localAssessmentId);

  /// Quando o último envio foi aceito — nulo se nada foi aceito ainda. Nunca
  /// volta para trás enquanto o mesmo usuário está logado: a reavaliação
  /// apaga do aparelho a avaliação já enviada, e sem ela o banco diria o
  /// horário de um envio anterior (Fase 8D).
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// A fila tem marcações e o catálogo não está no aparelho (o "Limpar cache
  /// local" apagou): ela espera, e sai sozinha assim que o catálogo voltar
  /// (Fase 8D). A aba Sincronizar diz por que a fila não saiu.
  bool get isWaitingForCatalog => _waitingForCatalog;

  /// Há reserva offline esperando para ser enviada (`pending`, não recusada).
  bool get hasPendingAssignments => _hasPendingAssignments;

  /// Começa a seguir o usuário logado, a fila dele e a conexão. Chamado uma
  /// vez, pelo `AppDependencies`.
  void start() {
    if (_started || _disposed) return;
    _started = true;
    _authChanges.addListener(_onAuthChanged);
    _reconnectSubscription =
        _connectivity.onReconnected.listen((_) => unawaited(syncNow()));
    _onAuthChanged();
  }

  void _onAuthChanged() {
    final userId = _currentUserId();
    if (userId == _userId) return;

    _userId = userId;
    _failures = 0;
    _retryTimer?.cancel();
    _queueSubscription?.cancel();
    _lastSyncedSubscription?.cancel();
    _catalogSubscription?.cancel();
    _assignmentsSubscription?.cancel();
    _queue = const [];
    _reservations = const {};
    _knownPendingReservations = const {};
    _hasPendingAssignments = false;
    _lastSyncedAt = null;
    _waitingForCatalog = false;
    _firstQueueEmission = false;
    _sessionsToRefresh.clear();
    _reacceptedInFlight.clear();
    notifyListeners();

    if (userId != null) unawaited(_follow(userId));
  }

  Future<void> _follow(String userId) async {
    try {
      await _assessments.claimUnowned(userId);
    } catch (error) {
      // Uma falha do banco ao dar dono às avaliações antigas (da Fase 4) não
      // pode deixar a fila sem ser seguida: a aba diria "Tudo o que você
      // confirmou já chegou ao servidor" com a fila cheia. As sem dono ficam
      // para a próxima entrada.
      appLog('Não foi possível dar dono às avaliações antigas: $error');
    }
    if (_disposed || _userId != userId) return;

    _firstQueueEmission = true;
    // Um erro na leitura da fila só é registrado e a assinatura segue: a
    // fila volta a aparecer no próximo evento do banco.
    _queueSubscription = _assessments.watchQueue(userId).listen(
          _onQueue,
          onError: (Object error) => appLog('Leitura da fila falhou: $error'),
        );
    _lastSyncedSubscription = _assessments.watchLastSyncedAt(userId).listen(
      (at) {
        // Ver [lastSyncedAt]: um horário anterior ao que a tela já mostra é
        // o de um envio mais antigo, que sobrou no banco.
        final last = _lastSyncedAt;
        if (at == null || (last != null && !at.isAfter(last))) return;
        _lastSyncedAt = at;
        notifyListeners();
      },
      onError: (Object error) =>
          appLog('Leitura da última sincronização falhou: $error'),
    );
    _assignmentsSubscription =
        _participants.watchOfflineAssignments(userId).listen(
              _onAssignments,
              onError: (Object error) =>
                  appLog('Leitura das reservas offline falhou: $error'),
            );
    _catalogSubscription = _assessments.watchHasCatalog().listen(
      (hasCatalog) {
        // Com uma rodada no ar, o catálogo pode ter chegado depois de ela ver
        // que ele não estava: o `syncNow` a repete no fim (Fase 8D).
        if (!hasCatalog || !(_waitingForCatalog || isSending)) return;
        _setWaitingForCatalog(false);
        unawaited(syncNow());
      },
      onError: (Object error) =>
          appLog('Leitura do catálogo falhou: $error'),
    );
  }

  void _onQueue(List<LocalAssessment> queue) {
    _queue = queue;
    notifyListeners();

    // Primeira leitura da fila deste usuário (login, ou app abrindo com
    // sessão salva): envia o que já estiver nela, pendente ou em erro de uma
    // execução anterior — o timer da retentativa não sobrevive ao processo
    // morrer. Da segunda emissão em diante, só item pendente novo dispara
    // envio — reenviar a cada mudança da fila tentaria de novo sem esperar.
    if (_firstQueueEmission) {
      _firstQueueEmission = false;
      if (queue.isNotEmpty) unawaited(syncNow());
      return;
    }

    // Avaliação de participante com reserva `pending` fica segurada: não é
    // item novo, ou uma outra avaliação falhando e a segurada repetiriam o
    // envio sem espera. Com a reserva `refused` conta: a rodada a marca com
    // [SendFailure.assignmentRefused] e ela deixa de ser `pendingSync`.
    final hasNew = queue.any((a) =>
        a.syncStatus == LocalSyncStatus.pendingSync &&
        !_sendingIds.contains(a.id) &&
        _reservations[a.trainingParticipantId] !=
            OfflineAssignmentStatus.pending);
    if (hasNew) unawaited(syncNow());
  }

  void _onAssignments(List<OfflineAssignment> assignments) {
    _reservations = {for (final a in assignments) a.participantId: a.status};
    final pending = {
      for (final a in assignments)
        if (a.status == OfflineAssignmentStatus.pending) a.participantId,
    };
    final isNew = pending.difference(_knownPendingReservations).isNotEmpty;
    // Reserva que deixou de ser pendente (desatribuída aqui, ou um `assign`
    // online a trocou) solta a avaliação segurada dela: sem isto ela esperaria
    // outro gatilho. Com uma rodada no ar não precisa: ela lê a fila depois
    // das reservas — e é o que evita uma rodada a mais a cada aceita.
    final released = _knownPendingReservations
        .difference(pending)
        .any(_hasIdleQueuedAssessment);
    _knownPendingReservations = pending;

    final has = pending.isNotEmpty;
    if (has != _hasPendingAssignments) {
      _hasPendingAssignments = has;
      notifyListeners();
    }
    if (isNew || (released && !isSending)) unawaited(syncNow());
  }

  bool _hasIdleQueuedAssessment(String participantId) => _queue.any((a) =>
      a.trainingParticipantId == participantId &&
      a.syncStatus == LocalSyncStatus.pendingSync &&
      !_sendingIds.contains(a.id));

  /// "Descartar" da aba Sincronizar (decisão de 01/10/2026): apaga do
  /// aparelho a avaliação que o servidor recusou — só se ela ainda estiver
  /// recusada; uma reenviada e aceita no meio do caminho não é apagada, e
  /// falha de rede ou de servidor nunca é descartada (tenta de novo sozinha).
  /// Com um envio no ar não apaga e devolve `false`: a linha só muda quando o
  /// resultado chega, e o reenvio pode estar levando justo essa avaliação.
  /// A fila se atualiza pelo stream do banco.
  Future<bool> discardRefused(String localAssessmentId) async {
    if (isSending) return false;
    return _assessments.discardFailed(
      localAssessmentId,
      reasons: SendFailure.refusals,
    );
  }

  /// Envia a fila agora, sem esperar a próxima tentativa. Sem rede, não tenta:
  /// a volta da rede chama de novo. Com um envio já no ar, repete no fim
  /// dele, para levar o que entrou na fila no meio do caminho — e quem chamou
  /// espera até essa repetição terminar.
  Future<void> syncNow() {
    if (_disposed) return Future<void>.value();

    final running = _running;
    if (running != null) {
      _again = true;
      return running;
    }

    final round = _runRounds();
    _running = round;
    notifyListeners();
    return round;
  }

  Future<void> _runRounds() async {
    try {
      do {
        _again = false;
        try {
          await _sendQueue();
        } catch (error) {
          // Rede de segurança: os erros esperados já viram motivo na fila. Um
          // erro inesperado (do banco, por exemplo) não pode travar o envio.
          appLog('Envio da fila falhou: $error');
          _scheduleRetry();
        } finally {
          _sendingIds = const {};
          notifyListeners();
        }
      } while (_again && !_disposed);
    } finally {
      _running = null;
      notifyListeners();
    }
  }

  Future<void> _sendQueue() async {
    final userId = _userId;
    if (userId == null || _connectivity.isOffline) return;

    // Antes de mais nada, tenta de novo o download de pós-envio que ficou
    // pendente de uma rodada anterior — mesmo que esta não tenha nada para
    // enviar (revisão de 30/09/2026): é o "próximo gatilho" da retentativa.
    unawaited(_refreshPendingSessions());

    _retryTimer?.cancel();

    // As reservas offline vão antes: uma avaliação só pode ir no `sync` depois
    // de a reserva dela ser aceita.
    final assignments = await _sendAssignments(userId);
    if (assignments == _AssignmentsRound.stop || _userId != userId) return;
    await _markRefusedAssessments(userId);
    if (_userId != userId) return;
    final unsent = assignments == _AssignmentsRound.unsent;

    final batch = await _assessments.loadQueue(userId);
    final edits = await _assessments.loadEditQueue(
      userId,
      skipReasons: SendFailure.editRefusals,
    );
    if (batch.isEmpty && edits.isEmpty) {
      // Reserva que não saiu mantém a espera crescente: zerá-la aqui faria o
      // servidor sem o endpoint receber um POST a cada 30 s para sempre.
      if (unsent) {
        _scheduleRetry();
      } else {
        _failures = 0;
      }
      _setWaitingForCatalog(false);
      return;
    }
    // As edições também esperam o catálogo: sem ele as faltas sairiam todas
    // apagadas, e a edição SUBSTITUI as do servidor.
    if (await _assessments.waitsForCatalog([...batch, ...edits])) {
      // Ver `AssessmentRepository.waitsForCatalog`: a fila espera, sem erro.
      // Ela sai assim que o catálogo voltar (ver [isWaitingForCatalog]); a
      // espera crescente fica como rede de segurança.
      _setWaitingForCatalog(true);
      _scheduleRetry();
      return;
    }
    _setWaitingForCatalog(false);

    _sendingIds = {for (final a in [...batch, ...edits]) a.id};
    notifyListeners();

    // Nulo: a rodada acaba aqui (401 ou troca de usuário).
    final syncFailed = batch.isEmpty ? false : await _sendSync(userId, batch);
    if (syncFailed == null) return;
    final editsFailed = edits.isEmpty ? false : await _sendEdits(userId, edits);
    if (editsFailed == null) return;

    // Uma tentativa só por rodada, falhem as reservas, o sync, as edições ou
    // todos.
    if (unsent || syncFailed || editsFailed) {
      _scheduleRetry();
    } else {
      _failures = 0;
    }
  }

  /// O `POST /practical-assessments/sync` com [batch]. Devolve se algum item
  /// falhou, ou nulo se a rodada deve acabar (401, ou troca de usuário).
  Future<bool?> _sendSync(String userId, List<LocalAssessment> batch) async {
    final results = <String, String?>{};
    final accepted = <String, ({String assessmentId, int revision})>{};
    try {
      final payload = await _assessments.syncPayload(batch);
      // Quem saiu (e quem entrou) no meio da montagem do lote: o POST levaria
      // o token de quem está logado agora, com a fila de quem saiu — e o
      // servidor recusaria tudo como "não está mais com você".
      if (_userId != userId) return null;
      final response = await _api.post<List<dynamic>>(syncPath, data: payload);
      final outcome = _outcomeByParticipant(response.data);
      for (final assessment in batch) {
        final item = outcome[assessment.trainingParticipantId];
        results[assessment.id] = item == null ? SendFailure.sendFailed : item.failure;
        final remote = item?.remote;
        if (remote != null) accepted[assessment.id] = remote;
      }
    } on ApiException catch (error) {
      // 401: nada falhou por culpa da avaliação, e a fila não ganha erro. Se
      // a sessão acabou de vez, o usuário já saiu (o `ApiClient` avisou) e a
      // fila espera o dono entrar de novo. Se ele continua logado (a
      // renovação passou e o servidor recusou de novo), tenta mais tarde.
      if (error.statusCode == 401) {
        if (_userId == userId) _scheduleRetry();
        return null;
      }
      final reason = _reasonFor(error);
      for (final assessment in batch) {
        results[assessment.id] = reason;
      }
    }

    await _assessments.saveSendResults(results, at: _now(), accepted: accepted);

    // O backend recalcula o score e muda o status do participante: as
    // sessões aceitas entram no conjunto de quem precisa ser baixado de novo,
    // para a linha virar Aprovado/Reavaliar (chip "Enviada" até lá).
    _markSessionsToRefresh({
      for (final a in batch)
        if (results[a.id] == null) a.sessionId,
    });
    return results.values.any((failure) => failure != null);
  }

  /// Envia as edições de avaliação concluída, uma por vez, na ordem em que
  /// foram confirmadas, cada uma em `POST /practical-assessments/{id}/edit`.
  /// Devolve se alguma falhou de um jeito que vale tentar de novo (rede,
  /// servidor); recusa do servidor não conta. Nulo: a rodada acaba (401 ou
  /// troca de usuário). Uma edição sem o id do servidor nunca monta URL: fica
  /// com [SendFailure.editNotFound].
  Future<bool?> _sendEdits(String userId, List<LocalAssessment> edits) async {
    var retryable = false;
    final sessions = <String>{};
    try {
      for (final edit in edits) {
        if (_userId != userId) return null;
        final remoteId = edit.remoteAssessmentId;
        if (remoteId == null) {
          await _assessments.saveSendResults(
            {edit.id: SendFailure.editNotFound},
            at: _now(),
          );
          continue;
        }

        String failure;
        try {
          final payload = await _assessments.editPayload(edit);
          // Ver [_sendSync]: o POST levaria o token de quem está logado agora.
          if (_userId != userId) return null;
          final response = await _api.post<Map<String, dynamic>>(
            '$editPathPrefix/$remoteId/edit',
            data: payload,
          );
          final known = payload['knownRevision'] as int;
          final revision =
              (response.data?['revision'] as num?)?.toInt() ?? known + 1;
          // Desde 02/12/2026; servidor antigo não manda (nulo: não mexe).
          final startTime = response.data?['startTime'];
          await _assessments.saveEditResult(
            edit.id,
            newRevision: revision,
            at: _now(),
            serverStartTime: startTime is String ? startTime : null,
          );
          sessions.add(edit.sessionId);
          continue;
        } on ApiException catch (error) {
          if (error.statusCode == 401) {
            if (_userId == userId) _scheduleRetry();
            return null;
          }
          failure = _editReasonFor(error);
        }

        if (!SendFailure.editRefusals.contains(failure)) retryable = true;
        await _assessments.saveSendResults({edit.id: failure}, at: _now());
      }
    } finally {
      _markSessionsToRefresh(sessions);
    }
    return retryable;
  }

  static String _editReasonFor(ApiException error) {
    final status = error.statusCode;
    if (status == 404 || status == 409) {
      final reason = SendFailure.editReasonByCode[error.code];
      if (reason != null) return reason;
    }
    return _reasonFor(error);
  }

  /// Põe as sessões na lista de quem precisa ser baixado de novo e começa o
  /// download, com o cuidado da [_reacceptedInFlight] para um download em voo
  /// que pode ter saído antes da mudança.
  void _markSessionsToRefresh(Set<String> sessionIds) {
    if (sessionIds.isEmpty) return;
    _reacceptedInFlight.addAll(sessionIds.intersection(_refreshingSessions));
    _sessionsToRefresh.addAll(sessionIds);
    unawaited(_refreshPendingSessions());
  }

  /// Envia as reservas `pending` de [userId], em lotes de [assignChunkSize],
  /// um lote por vez e o resultado de cada um aplicado antes do seguinte.
  /// Falha de rede, 5xx, 404 (servidor ainda sem o endpoint) e demais erros
  /// mantêm a reserva pendente — com a tentativa anotada — e param nesse lote:
  /// os seguintes ficam como estão. 401 acaba a rodada como na fila.
  Future<_AssignmentsRound> _sendAssignments(String userId) async {
    final pending = await _participants.loadPendingAssignments(userId);
    if (pending.isEmpty) return _AssignmentsRound.done;

    for (var start = 0; start < pending.length; start += assignChunkSize) {
      // Antes de cada POST: ele levaria o token de quem está logado agora, e
      // nunca as reservas de quem saiu.
      if (_userId != userId) return _AssignmentsRound.stop;
      final chunk = pending.sublist(
        start,
        math.min(start + assignChunkSize, pending.length),
      );

      final Response<List<dynamic>> response;
      try {
        response = await _api.post<List<dynamic>>(
          assignOfflinePath,
          data: {
            'claims': [
              for (final reservation in chunk)
                {
                  'participantId': reservation.participantId,
                  'knownAssessmentStartTime': reservation.knownAssessmentStartTime,
                },
            ],
          },
        );
      } on ApiException catch (error) {
        if (error.statusCode == 401) {
          if (_userId == userId) _scheduleRetry();
          return _AssignmentsRound.stop;
        }
        appLog('Envio das reservas offline falhou: ${error.message}');
        // Trocou de usuário: nada é aplicado, nem a contagem da tentativa.
        if (_userId != userId) return _AssignmentsRound.stop;
        await _recordAttempts(chunk, userId);
        return _AssignmentsRound.unsent;
      }

      // Trocou de usuário durante o POST: não aplica nada (reenviar é
      // idempotente no servidor).
      if (_userId != userId) return _AssignmentsRound.stop;

      final outcome = _assignmentOutcomes(response.data);
      final sessions = <String>{};
      var unsent = false;
      for (final reservation in chunk) {
        // A cada item: os awaits daqui (banco e rede) deixam o usuário trocar
        // no meio, e o resto da resposta é de quem saiu.
        if (_userId != userId) return _AssignmentsRound.stop;
        final item = outcome[reservation.participantId];
        if (item == null) {
          unsent = true;
          await _participants.recordAssignmentAttempt(
            reservation.participantId,
            _now(),
            ownerUserId: userId,
          );
        } else if (item.fulfilled) {
          await _applyAccepted(reservation, userId);
          sessions.add(reservation.sessionId);
        } else {
          final refused = await _participants.refuseOfflineAssignment(
            reservation.participantId,
            ownerUserId: userId,
            code: item.code,
            message: item.message,
          );
          if (refused) sessions.add(reservation.sessionId);
        }
      }
      if (_userId == userId) _markSessionsToRefresh(sessions);
      if (unsent) return _AssignmentsRound.unsent;
    }
    return _AssignmentsRound.done;
  }

  /// O servidor aceitou [reservation].
  ///
  /// `confirmOfflineAssignment` falso: a reserva sumiu enquanto o envio estava
  /// no ar (desatribuída localmente, ou um `assign` online a trocou). O
  /// servidor agora tem o participante com este consultor: se a linha local
  /// não diz isso, libera-o no servidor (melhor esforço, nunca lança).
  ///
  /// O `unassign` online leva o token de quem está logado agora: só sai se
  /// [userId], o dono da reserva, ainda é esse usuário.
  Future<void> _applyAccepted(OfflineAssignment reservation, String userId) async {
    final confirmed = await _participants.confirmOfflineAssignment(
      reservation.participantId,
      ownerUserId: userId,
    );
    if (confirmed || _userId != userId) return;
    try {
      final local =
          await _participants.findParticipant(reservation.participantId);
      final stillWithHim = local?.status == ParticipantStatus.emAvaliacao &&
          local?.assignedConsultantId == reservation.consultantId;
      if (stillWithHim || _userId != userId) return;
      await _participants.unassign(reservation.participantId);
    } catch (error) {
      appLog('Não foi possível liberar a reserva desfeita: $error');
    }
  }

  Future<void> _recordAttempts(
    List<OfflineAssignment> chunk,
    String userId,
  ) async {
    for (final reservation in chunk) {
      await _participants.recordAssignmentAttempt(
        reservation.participantId,
        _now(),
        ownerUserId: userId,
      );
    }
  }

  /// Marca com [SendFailure.assignmentRefused] as avaliações confirmadas de
  /// quem teve a reserva recusada e ainda não levam o motivo — a recusa de
  /// agora, uma avaliação confirmada depois dela, ou uma rodada que morreu
  /// entre recusar e marcar.
  Future<void> _markRefusedAssessments(String userId) async {
    final unmarked = await _assessments.loadRefusedUnmarked(
      userId,
      reason: SendFailure.assignmentRefused,
    );
    if (unmarked.isEmpty || _userId != userId) return;
    await _assessments.saveSendResults(
      {for (final a in unmarked) a.id: SendFailure.assignmentRefused},
      at: _now(),
    );
  }

  /// `{participantId: resultado}` da resposta de `assign-offline`: `[{
  /// participantId, status: 'fulfilled' | 'rejected', error, code }]`. Item
  /// ausente ou fora do formato não entra: é falha de envio, tenta de novo.
  static Map<String, _AssignmentOutcome> _assignmentOutcomes(Object? body) {
    if (body is! List) return const {};
    final outcome = <String, _AssignmentOutcome>{};
    for (final item in body.whereType<Map<dynamic, dynamic>>()) {
      final id = item['participantId'];
      if (id is! String) continue;
      switch (item['status']) {
        case 'fulfilled':
          outcome[id] = const _AssignmentOutcome.fulfilled();
        case 'rejected':
          final error = item['error'];
          final code = item['code'];
          appLog('Reserva de $id recusada: $error ($code)');
          outcome[id] = _AssignmentOutcome.rejected(
            code: code is String ? code : '',
            message: error is String && error.isNotEmpty
                ? error
                : _refusalFallbackMessage,
          );
      }
    }
    return outcome;
  }

  /// Tenta de novo, um de cada vez, o download das sessões de
  /// [_sessionsToRefresh] que não estão sendo baixadas agora. Com sucesso, a
  /// sessão sai do conjunto; com falha ou exceção, fica para a próxima
  /// chamada — nunca duas rodadas baixando a mesma sessão ao mesmo tempo. Uma
  /// sessão aceita de novo durante o download dela ([_reacceptedInFlight])
  /// não sai do conjunto por esse download e é baixada de novo, sozinha, assim
  /// que ele termina.
  Future<void> _refreshPendingSessions() async {
    final targets = _sessionsToRefresh.difference(_refreshingSessions);
    if (targets.isEmpty) return;

    _refreshingSessions.addAll(targets);
    var again = false;
    try {
      for (final sessionId in targets) {
        var succeeded = false;
        try {
          final result = await _participants.syncSession(sessionId);
          succeeded = result is Success;
        } catch (_) {
          // Fica em _sessionsToRefresh: a próxima rodada tenta de novo.
        }
        if (_reacceptedInFlight.remove(sessionId)) {
          again = true;
        } else if (succeeded) {
          _sessionsToRefresh.remove(sessionId);
        }
      }
    } finally {
      _refreshingSessions.removeAll(targets);
    }
    if (again && !_disposed) unawaited(_refreshPendingSessions());
  }

  /// `{trainingParticipantId: nulo se aceita, ou o motivo}`, da resposta do
  /// backend: `[{ trainingParticipantId, status: 'fulfilled' | 'rejected',
  /// error, code }]`. A mensagem crua da recusa vai só para o log; o `code`,
  /// quando o app o conhece, vira um motivo próprio.
  static Map<String, _SyncOutcome> _outcomeByParticipant(Object? body) {
    if (body is! List) return const {};
    final outcome = <String, _SyncOutcome>{};
    for (final item in body.whereType<Map<dynamic, dynamic>>()) {
      final id = item['trainingParticipantId'];
      if (id is! String) continue;
      if (item['status'] == 'fulfilled') {
        // `assessmentId` e `revision` vêm de servidor atualizado (01/12/2026);
        // um mais antigo não os manda, e a linha fica sem eles.
        final assessmentId = item['assessmentId'];
        final revision = item['revision'];
        outcome[id] = _SyncOutcome.accepted(
          assessmentId is String && revision is num
              ? (assessmentId: assessmentId, revision: revision.toInt())
              : null,
        );
      } else {
        appLog('Avaliação de $id recusada: ${item['error']}');
        outcome[id] = _SyncOutcome.failed(
          item['code'] == SendFailure.notAssignedCode
              ? SendFailure.notAssigned
              : SendFailure.refused,
        );
      }
    }
    return outcome;
  }

  static String _reasonFor(ApiException error) {
    if (error.isTimeout) return SendFailure.timeout;
    if (error.isNetworkError) return SendFailure.noConnection;
    final status = error.statusCode;
    if (status != null && status >= 500) return SendFailure.serverDown;
    return SendFailure.sendFailed;
  }

  void _setWaitingForCatalog(bool waiting) {
    if (_waitingForCatalog == waiting) return;
    _waitingForCatalog = waiting;
    notifyListeners();
  }

  void _scheduleRetry() {
    if (_disposed) return;
    final delay = retryDelays[math.min(_failures, retryDelays.length - 1)];
    _failures++;
    _retryTimer?.cancel();
    _retryTimer = Timer(delay, () => unawaited(syncNow()));
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_started) _authChanges.removeListener(_onAuthChanged);
    _retryTimer?.cancel();
    _queueSubscription?.cancel();
    _lastSyncedSubscription?.cancel();
    _catalogSubscription?.cancel();
    _assignmentsSubscription?.cancel();
    _reconnectSubscription?.cancel();
    super.dispose();
  }
}

/// Como terminou o envio das reservas offline numa rodada.
enum _AssignmentsRound {
  /// Nada pendente, ou tudo respondido.
  done,

  /// Alguma reserva continua pendente (rede, 5xx, 404, item ausente): a rodada
  /// segue com a fila e agenda a nova tentativa.
  unsent,

  /// 401 ou troca de usuário: a rodada acaba aqui.
  stop,
}

/// O resultado de uma reserva na resposta de `assign-offline`.
class _AssignmentOutcome {
  const _AssignmentOutcome.fulfilled()
      : fulfilled = true,
        code = '',
        message = '';
  const _AssignmentOutcome.rejected({required this.code, required this.message})
      : fulfilled = false;

  final bool fulfilled;
  final String code;
  final String message;
}

/// O resultado de uma avaliação na resposta do `sync`: aceita (com o id e a
/// revisão do servidor, se ele os mandou) ou o motivo da recusa.
class _SyncOutcome {
  const _SyncOutcome.accepted(this.remote) : failure = null;
  const _SyncOutcome.failed(this.failure) : remote = null;

  final String? failure;
  final ({String assessmentId, int revision})? remote;
}

import '../../data/services/local/app_database.dart';
import '../core/date_labels.dart';
import '../core/score_labels.dart';

/// Como um item da fila aparece na aba Sincronizar (canvas "2h").
enum QueueItemState {
  /// Confirmada, esperando o próximo envio: pílula "Na fila".
  queued,

  /// Faz parte do envio no ar: pílula "Enviando" (não está no canvas —
  /// aprovada em 29/09/2026).
  sending,

  /// O último envio falhou: pílula "Erro" e o botão "Tentar novamente".
  failed,
}

QueueItemState queueItemStateOf(LocalAssessment item, {required bool sending}) {
  if (sending) return QueueItemState.sending;
  return item.syncStatus == LocalSyncStatus.error
      ? QueueItemState.failed
      : QueueItemState.queued;
}

/// O nome do participante guardado no "Confirmar" — "Participante" nas
/// avaliações de antes da Fase 5A cujo nome não estava mais no cache.
String queueItemTitle(LocalAssessment item) {
  final name = item.participantName?.trim() ?? '';
  return name.isEmpty ? 'Participante' : name;
}

/// O rótulo de uma edição de avaliação concluída na aba Sincronizar.
const String editLabel = 'Edição de avaliação';

/// "Avaliação prática · 86,7% · 08:41" ou "Falhou às 07:58 · tempo
/// esgotado". Sem o "+ assinatura" do canvas: a assinatura saiu do app em
/// 20/09/2026.
String queueItemMeta(LocalAssessment item, QueueItemState state, DateTime now) {
  // Edição de avaliação concluída (01/12/2026): outro rótulo, no lugar do de
  // avaliação normal.
  final edit = item.editedFromRevision != null;
  if (state == QueueItemState.failed) {
    final at = item.lastAttemptAt;
    final reason = item.lastError ?? '';
    return [
      if (edit) editLabel,
      at == null ? 'Falhou' : 'Falhou ${atLabel(at, now)}',
      if (reason.isNotEmpty) reason,
    ].join(' · ');
  }

  final score = item.score;
  final end = item.endTime;
  return [
    edit ? editLabel : 'Avaliação prática',
    if (score != null) percentLabel(score),
    if (end != null) clockLabel(end, now),
  ].join(' · ');
}

/// "3 avaliações na fila", do cartão âmbar sem rede.
String queueCountLabel(int count) =>
    count == 1 ? '1 avaliação na fila' : '$count avaliações na fila';

/// "Última sincronização hoje 07:12" — o último envio aceito.
String lastSyncLabel(DateTime? at, DateTime now) => at == null
    ? 'Nenhuma avaliação enviada ainda'
    : 'Última sincronização ${momentLabel(at, now)}';

/// Por que o servidor recusou a atribuição feita sem internet, pelo `code` que
/// ele devolve — o texto do servidor não vai para a tela (o aparelho mais
/// antigo pode guardar outro). Código novo ou ausente cai no último.
String assignmentRefusalReason(String? code) => switch (code) {
      'TAKEN' => 'outro consultor ficou com o participante',
      'ALREADY_ASSESSED' => 'o participante foi avaliado por outro consultor',
      'SESSION_CLOSED' => 'o treinamento não aceita mais avaliações',
      _ => 'recusada pelo servidor',
    };

/// O aviso do detalhe da sessão para uma reserva recusada.
String assignmentRefusedNotice(OfflineAssignment assignment) =>
    'Sua atribuição de ${assignment.participantName} foi recusada: '
    '${assignmentRefusalReason(assignment.refusalCode)}';

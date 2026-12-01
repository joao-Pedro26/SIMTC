import 'package:drift/drift.dart';

/// Situação de sincronização de uma avaliação feita no aparelho.
enum LocalSyncStatus {
  /// Em preenchimento; ainda não finalizada pelo consultor.
  draft,

  /// Finalizada e aguardando envio.
  pendingSync,

  /// Aceita pelo backend.
  synced,

  /// O envio falhou; fica na fila para nova tentativa.
  error,
}

/// Situação de uma reserva offline de participante.
enum OfflineAssignmentStatus {
  /// Feita sem internet; ainda não chegou ao servidor.
  pending,

  /// O servidor recusou (`refusalCode`/`refusalMessage`); fica até o
  /// consultor tocar "OK" no aviso.
  refused,
}

/// Cache das sessões de `GET /training-sessions`.
class Sessions extends Table {
  TextColumn get id => text()();
  TextColumn get companyName => text()();
  TextColumn get companyLogoUrl => text().nullable()();
  TextColumn get courseName => text()();

  /// `Course.id` — decide quais categorias do catálogo valem no checklist
  /// desta sessão. Nulo no cache de antes do esquema 6, até o próximo sync.
  TextColumn get courseId => text().nullable()();
  TextColumn get city => text()();
  TextColumn get state => text()();
  DateTimeColumn get date => dateTime().nullable()();
  TextColumn get status => text()();
  TextColumn get notes => text().nullable()();

  /// Total de participantes inscritos — mostrado na linha de meta do card.
  IntColumn get totalParticipants => integer().withDefault(const Constant(0))();

  /// Participantes que recebem avaliação prática: denominador do progresso.
  IntColumn get assessableParticipants =>
      integer().withDefault(const Constant(0))();

  /// Avaliáveis já concluídos: numerador do progresso.
  IntColumn get assessedParticipants =>
      integer().withDefault(const Constant(0))();

  /// `Consultant.id` do responsável — decide quem vê "Iniciar sessão".
  TextColumn get responsibleConsultantId => text().nullable()();

  /// Quando os participantes desta sessão foram baixados pela última vez.
  /// Nulo = nunca baixados, o que a tela distingue de "baixados e vazia".
  DateTimeColumn get participantsSyncedAt => dateTime().nullable()();

  /// Quando esta linha veio da API — mostra ao usuário a idade do cache.
  DateTimeColumn get cachedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Cache dos participantes de uma sessão (`TrainingParticipant`).
class Participants extends Table {
  /// Id do `TrainingParticipant` (não o do `Participant`).
  TextColumn get id => text()();
  TextColumn get sessionId => text().references(Sessions, #id)();
  TextColumn get name => text()();
  TextColumn get cpf => text()();
  TextColumn get email => text().nullable()();
  TextColumn get participationType => text()();
  TextColumn get status => text()();
  TextColumn get assignedConsultantId => text().nullable()();
  TextColumn get assignedConsultantName => text().nullable()();

  /// Score da avaliação já sincronizada, quando houver.
  RealColumn get score => real().nullable()();

  /// `PracticalAssessment.consultantId`: quem fez a avaliação — filtro "Meus".
  TextColumn get assessedByConsultantId => text().nullable()();

  /// Fim (ou início) da avaliação sincronizada — a linha "hoje 08:12".
  DateTimeColumn get assessedAt => dateTime().nullable()();

  /// Categoria da CNH do participante (`A`…`AE`), do cadastro.
  TextColumn get cnhCategory => text().nullable()();

  /// Vencimento da CNH: data de calendário, texto `AAAA-MM-DD`, sem fuso.
  TextColumn get cnhExpiration => text().nullable()();

  /// `assessment.startTime` exatamente como o servidor mandou (string ISO).
  /// É a identidade da rodada de avaliação que o aparelho viu — a reserva
  /// offline a devolve ao servidor. Texto, e não `DateTimeColumn`: o drift
  /// grava `DateTime` em segundos, e perder os milissegundos faria toda
  /// reavaliação offline ser recusada (01/12/2026).
  TextColumn get assessmentStartTime => text().nullable()();

  /// `assessment.id` e `assessment.revision` como o servidor mandou: a edição
  /// de uma avaliação concluída (01/12/2026) precisa do id para pedir a
  /// correção e da revisão para o servidor saber que a avaliação não mudou
  /// desde que o aparelho a viu. Nulos sem avaliação (ou com cache anterior à v10).
  TextColumn get assessmentId => text().nullable()();
  IntColumn get assessmentRevision => integer().nullable()();
  DateTimeColumn get cachedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Cache dos consultores de uma sessão (`SessionConsultant` do backend): a
/// tela "Consultores" e o "N consultores" do detalhe, que abrem offline
/// (Fase 6B). Vem do detalhe da sessão, junto com os participantes.
///
/// A linha some com a sessão (`ON DELETE CASCADE`): quem apaga sessões do
/// cache — a Home, ao tirar o que saiu da agenda, e a troca de usuário — não
/// precisa saber desta tabela.
@DataClassName('SessionConsultantRow')
class SessionConsultants extends Table {
  TextColumn get sessionId =>
      text().references(Sessions, #id, onDelete: KeyAction.cascade)();

  /// `Consultant.id`.
  TextColumn get consultantId => text()();
  TextColumn get name => text()();
  TextColumn get email => text().nullable()();

  @override
  Set<Column> get primaryKey => {sessionId, consultantId};
}

/// Catálogo: categorias de avaliação (`GET /assessment-categories`).
class AssessmentCategories extends Table {
  TextColumn get id => text()();
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get description => text().nullable()();
  IntColumn get order => integer()();

  /// `courseIds` do backend, separados por vírgula (ids cuid não têm
  /// vírgula): os cursos em que a categoria vale. Nulo no catálogo de antes
  /// do esquema 6, até o próximo sync.
  TextColumn get courseIds => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Catálogo: infrações de cada categoria.
class Infractions extends Table {
  TextColumn get id => text()();
  TextColumn get categoryId => text().references(AssessmentCategories, #id)();
  TextColumn get description => text()();
  IntColumn get order => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Catálogo: notas de cada infração (B, PM, M) com o peso usado no score.
class InfractionNotes extends Table {
  TextColumn get id => text()();
  TextColumn get infractionId => text().references(Infractions, #id)();

  /// `B`, `PM` ou `M`, como vem do backend.
  TextColumn get noteType => text()();
  TextColumn get comment => text().nullable()();

  /// `deduction` do backend — o cálculo do score usa este valor, não constantes.
  IntColumn get deduction => integer()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Avaliação preenchida no aparelho (rascunho, fila de envio e histórico).
class LocalAssessments extends Table {
  /// Id local (uuid), gerado no aparelho — o id do backend só existe após o sync.
  TextColumn get id => text()();

  /// `TrainingParticipant.id`; um participante tem no máximo uma avaliação.
  TextColumn get trainingParticipantId => text()();
  TextColumn get sessionId => text()();
  DateTimeColumn get date => dateTime()();
  DateTimeColumn get startTime => dateTime()();
  DateTimeColumn get endTime => dateTime().nullable()();
  TextColumn get syncStatus => textEnum<LocalSyncStatus>()();

  /// Mensagem do último erro de envio, mostrada na tela de Sincronização.
  TextColumn get lastError => text().nullable()();
  DateTimeColumn get lastAttemptAt => dateTime().nullable()();
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime()();

  /// `AuthUser.id` de quem fez a avaliação (decisão de 29/09/2026). O backend
  /// atribui a avaliação ao dono do token que a envia, então a fila só pode
  /// sair no nome de quem a preencheu. Nulo nas avaliações de antes da Fase
  /// 5A — ficam com o primeiro usuário que entrar
  /// (`AssessmentRepository.claimUnowned`).
  TextColumn get ownerUserId => text().nullable()();

  /// Nome do participante no "Confirmar": a aba Sincronizar mostra a fila
  /// mesmo depois que um logout apaga o cache de participantes.
  TextColumn get participantName => text().nullable()();

  /// % geral no "Confirmar" — o que a tela 1.6 mostrou. A linha "Na fila" e
  /// a aba Sincronizar mostram sem recalcular.
  RealColumn get score => real().nullable()();

  /// `PracticalAssessment.id` no servidor, guardado quando o envio é aceito
  /// (a resposta do `sync` o devolve). Nulo antes do primeiro envio aceito e
  /// nas avaliações enviadas por versões antigas do app.
  TextColumn get remoteAssessmentId => text().nullable()();

  /// A `revision` que o servidor devolveu no último envio aceito: a versão das
  /// faltas que este aparelho tem. Nula como [remoteAssessmentId].
  IntColumn get syncedRevision => integer().nullable()();

  /// Nulo: avaliação normal. Preenchido: é uma EDIÇÃO de uma avaliação que o
  /// servidor já aceitou, e o valor é a `revision` que o aparelho viu quando a
  /// edição começou. É o que o servidor confere para não sobrescrever uma
  /// avaliação que mudou (01/12/2026).
  IntColumn get editedFromRevision => integer().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
        {trainingParticipantId},
      ];
}

/// Nota marcada em uma infração dentro de uma avaliação local.
class LocalAssessmentItems extends Table {
  TextColumn get id => text()();
  TextColumn get localAssessmentId => text().references(LocalAssessments, #id)();
  TextColumn get infractionId => text()();

  /// `InfractionNote.id` escolhido — é o que o sync envia.
  TextColumn get infractionNoteId => text()();

  /// Observação do instrutor sobre a falta (máx. [kAssessmentObservationMaxLength]
  /// caracteres, já normalizada). Nula quando não há.
  TextColumn get observation => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};

  /// Uma nota por infração em cada avaliação: remarcar substitui a anterior.
  @override
  List<Set<Column>> get uniqueKeys => [
        {localAssessmentId, infractionId},
      ];
}

/// Reserva de participante feita sem internet (01/12/2026), enviada por
/// `POST /practical-assessments/assign-offline` quando há rede.
///
/// **Sem chave estrangeira** para `participants`/`sessions`: o cache é apagado
/// no logout e no "Limpar cache local", e a reserva não pode ir junto. Só a
/// troca de servidor (`AppDatabase.clearAll`) a apaga.
class OfflineAssignments extends Table {
  /// `TrainingParticipant.id` — um participante tem no máximo uma reserva.
  TextColumn get participantId => text()();
  TextColumn get sessionId => text()();

  /// `AuthUser.id` de quem reservou: só é enviada com o token do dono.
  TextColumn get ownerUserId => text()();
  TextColumn get consultantId => text()();
  TextColumn get consultantName => text()();

  /// Nome do participante, para o aviso aparecer mesmo sem o cache.
  TextColumn get participantName => text()();

  /// `assessment.startTime` que o aparelho viu, string ISO do servidor sem
  /// perda de milissegundos. Nulo: o participante estava sem avaliação.
  TextColumn get knownAssessmentStartTime => text().nullable()();
  TextColumn get status => textEnum<OfflineAssignmentStatus>()();

  /// Código de recusa do servidor (`TAKEN`, `ALREADY_ASSESSED`...).
  TextColumn get refusalCode => text().nullable()();
  TextColumn get refusalMessage => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  DateTimeColumn get lastAttemptAt => dateTime().nullable()();
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {participantId};
}

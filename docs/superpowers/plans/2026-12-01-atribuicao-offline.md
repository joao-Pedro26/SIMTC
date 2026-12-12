# Atribuição offline de participantes — Plano de Implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: usar superpowers:subagent-driven-development, uma task por vez, um commit por task, ledger/briefs/reports em `.superpowers/sdd/2026-12-01-atribuicao-offline/`. Os passos usam checkbox (`- [ ]`). Sessão principal em **Opus**; não criar `.claude/agents/`; o modelo é escolhido no despacho. Só delegar quando compensa:
>
> | Task | Fase | Quem faz | Modelo |
> |---|---|---|---|
> | 1 — Linha de base | setup | Subagente | Haiku |
> | 2 — Backend: `POST /practical-assessments/assign-offline` | A | Sessão principal (regra de negócio compartilhada) | Opus |
> | 3 — Mobile: drift v9 e modelos | B | Subagente implementador + **revisão em Opus** | Sonnet / Opus |
> | 4 — Mobile: `ParticipantRepository` (reserva offline e sobreposição) | B | Subagente implementador + **revisão em Opus** | Sonnet / Opus |
> | 5 — Mobile: `AssessmentSyncService` envia as reservas antes da fila | B | Subagente implementador + **revisão em Opus** | Sonnet / Opus |
> | 6 — Mobile: telas e textos | B | Subagente implementador | Sonnet |
> | 7 — Documentação (CLAUDE.md) | C | Sessão principal | Opus |
> | 8 — Revisão final e verificação | D | Revisor (Opus) + Haiku para rodar suítes | Opus / Haiku |
>
> Ordem: 1 → 2 → 3 → 4 → 5 → 6 → 7 → 8 (cada task do mobile depende da anterior). Correções de revisão de 1–5 linhas e mensagens de commit: sessão principal.

**Goal:** O consultor consegue atribuir a si um participante sem internet — tanto o "Atribuir a mim" (participante pendente) quanto o "Iniciar avaliação" de uma reavaliação — e avaliar na hora. Quando a rede volta, a reserva é confirmada no servidor antes do envio da avaliação. Se outro consultor tiver ficado com a pessoa (ou a reavaliado) nesse meio tempo, a reserva é **recusada e o consultor é avisado**; a avaliação dele não é gravada.

**Architecture:** Endpoint novo `POST /practical-assessments/assign-offline`, em lote, com resposta item a item (mesmo formato do `sync`). Cada item leva o participante e o `startTime` da avaliação que o aparelho viu (`null` se não havia). O servidor só aceita se o participante continua livre **e** a avaliação dele é exatamente a que o aparelho viu. No app, a reserva offline vive numa tabela própria do drift (v9), sobreposta aos participantes do cache na leitura; o `AssessmentSyncService` envia as reservas pendentes antes da fila de avaliações e segura as avaliações cuja reserva ainda não foi confirmada.

**Tech Stack:** NestJS + Prisma + class-validator (jest); Flutter + drift + provider. O web e o `shared-types` não mudam.

**Spec:** este plano (seção "Decisões e regras" abaixo). Decisões tomadas com o João em 01/12/2026: turmas às vezes têm 2+ consultores ao mesmo tempo; política de conflito = **recusar e avisar**; reavaliação offline **também** é permitida (geralmente quem reavalia é quem avaliou a primeira vez), sem restringir a ela.

---

## Decisões e regras

### Por que endpoint novo, e não um campo no `assign`

O `ValidationPipe` global roda com `forbidNonWhitelisted: true` (`apps/backend/src/main.ts`): um campo novo no `AssignParticipantsDto` faria um backend antigo responder 400, e o mesmo DTO serve ao `unassign`. Um endpoint novo deixa o `assign` intocado (o app instalado e o web seguem iguais), e um backend antigo responde 404 — que o app trata como "servidor ainda não atualizado: tenta depois".

### Contrato

```
POST /practical-assessments/assign-offline        (ADMIN, CONSULTANT)
Body: { "claims": [ { "participantId": "tp-1", "knownAssessmentStartTime": "2026-11-20T13:05:00.000Z" | null } ] }
201:  [ { "participantId": "tp-1", "status": "fulfilled" | "rejected", "error"?: string, "code"?: string } ]
```

- `claims`: 1 a 200 itens; `participantId` string; `knownAssessmentStartTime` ISO 8601 ou `null`/ausente (= o aparelho viu o participante sem avaliação).
- O consultor vem do token (`resolveConsultantId`, como no `assign`). Sem perfil de consultor → o pedido inteiro é recusado (409), como no `assign`.
- Códigos de recusa (constantes exportadas pelo backend, ao lado de `SYNC_REFUSAL_NOT_ASSIGNED`):

| `code` | Quando | `error` (texto do servidor) |
|---|---|---|
| `TAKEN` | `EM_AVALIACAO` com outro consultor, ou perdeu a corrida na gravação | "Outro consultor ficou com este participante antes de a sua atribuição chegar." |
| `ALREADY_ASSESSED` | `APROVADO`, ou a avaliação atual não é a que o aparelho viu | "Este participante foi avaliado por outro consultor enquanto você estava sem internet." |
| `SESSION_CLOSED` | treinamento `PLANEJADO` ou `CANCELADO` | "Este treinamento não aceita mais avaliações." |
| `NOT_ASSESSABLE` | `SOMENTE_TEORICA` | "Este participante não tem avaliação prática." |
| `NOT_FOUND` | participante não existe | "Participante não encontrado." |

### Regra do servidor, por item (nesta ordem)

1. Não existe → `NOT_FOUND`.
2. `EM_AVALIACAO` com **o próprio** consultor → `fulfilled` sem gravar (reenvio de uma reserva já aceita cuja resposta se perdeu, ou o pedido online que deu timeout mas chegou).
3. `SOMENTE_TEORICA` → `NOT_ASSESSABLE`.
4. Treinamento fora de `EM_ANDAMENTO`/`CONCLUIDO` → `SESSION_CLOSED`. **`CONCLUIDO` é aceito** pelo mesmo motivo da Fase 8D-1 do `sync`: o ADMIN concluir a sessão no fim do dia não pode derrubar uma avaliação feita em campo. O app só cria a reserva com a sessão `EM_ANDAMENTO` no cache.
5. `EM_AVALIACAO` com outro → `TAKEN`.
6. `APROVADO` → `ALREADY_ASSESSED`.
7. Avaliação atual ≠ a vista: (`known` nulo e existe avaliação) ou (`known` preenchido e não existe avaliação, ou `assessment.startTime.getTime() !== new Date(known).getTime()`) → `ALREADY_ASSESSED`. O `startTime` é a identidade de uma rodada de avaliação — a mesma que o `alreadySaved` do `syncOne` já usa.
8. Grava com `updateMany` condicional (mesmo padrão do `assignParticipants`, Fase 8D-1): `where` com o `id`, o `status` e o `assignedConsultantId` lidos, **e** o filtro de relação da avaliação (`assessment: { is: null }` ou `assessment: { is: { startTime } }` — conferir nos tipos gerados do Prisma que `TrainingParticipantWhereInput` aceita). `data: { status: 'EM_AVALIACAO', assignedConsultantId }`. `count !== 1` → `TAKEN`.

Os itens são processados **em sequência** (são poucos, e a ordem fica determinística nos testes). Ids repetidos no lote contam uma vez (o primeiro). A recusa de um item não afeta os outros.

**Limitação aceita:** se o ADMIN corrigir no web o horário (`PATCH .../times`) da avaliação anterior enquanto o consultor está offline, o `startTime` muda e a reavaliação offline é recusada como `ALREADY_ASSESSED`. Raro; o consultor reavalia de novo online.

### Regra do app

- **Quando a reserva vira offline:** o `assign` tenta online como hoje. Só um **erro de rede** (`ApiException.isNetworkError`, inclui timeout) vira reserva offline, e só se, pelo cache: a sessão está `EM_ANDAMENTO`; o participante é `TEORICA_E_PRATICA`; está `PENDENTE`, ou `NAO_RECOMENDADO` **com** `assessmentStartTime` no cache. 409 e outros erros seguem como hoje. Se as condições não batem, devolve a falha de rede de sempre ("precisa de internet").
- **Reavaliação com cache antigo:** participante `NAO_RECOMENDADO` baixado antes da v9 não tem `assessmentStartTime` → não reserva offline (sem a identidade da avaliação vista, o servidor não teria como proteger a avaliação do outro). O próximo download com sinal preenche.
- **`assessmentStartTime` é guardado como texto**, exatamente a string ISO que o servidor mandou em `assessment.startTime`. O drift grava `DateTime` em segundos (não há `build.yaml` mudando isso), e perder os milissegundos faria toda reavaliação offline ser recusada.
- **Sobreposição:** enquanto a reserva está pendente, o participante aparece como `EM_AVALIACAO` com o consultor logado (nome dele), mantendo `score` (a linha diz "Reavaliando · você" quando era reavaliação), com a marca `offlinePending`. Só as reservas **do usuário logado** sobrepõem.
- **Reserva confirmada:** grava na linha do participante o mesmo que o `assign` online grava, apaga a reserva e marca a sessão para baixar de novo.
- **Reserva recusada:** a reserva fica com status `refused`, o `code` e o texto do app; a avaliação local daquele participante, se já confirmada (`pendingSync`/`error`), recebe a recusa nova `SendFailure.assignmentRefused` (entra em `SendFailure.refusals` → a aba Sincronizar oferece o "Descartar"); um rascunho vira "avaliação parada" pela regra que já existe (o participante não está mais com o consultor). A sessão é baixada de novo para mostrar com quem a pessoa ficou. A reserva recusada some quando o consultor toca "OK" no aviso.
- **Avaliação segurada:** uma avaliação cuja reserva está pendente ou recusada **não** vai no `POST /sync` (senão volta `NOT_ASSIGNED` e se perde antes de a reserva ser tentada).
- **Desatribuir uma reserva pendente** é local: apaga a reserva, sem rede. Se o envio dela estava no ar e voltar aceito para uma reserva que não existe mais, o serviço chama o `unassign` online (melhor esforço) e baixa a sessão.
- **Dono:** a reserva guarda `ownerUserId` e só é enviada com o token do dono, como a fila de avaliações. Sobrevive a logout e a "Limpar cache local"; só a troca de servidor (`clearAll`) apaga.
- **Fila ociosa (atualização do app):** reservas pendentes também contam como fila ocupada.

### Compatibilidade e deploy

- App antigo: não usa o endpoint novo; nada muda para ele. A versão nova **não** precisa ser obrigatória.
- **Ordem de deploy:** backend → APK. Um APK novo com backend antigo recebe 404 e mantém as reservas pendentes (e as avaliações delas seguradas) até o backend subir — não perde nada, mas não envia.
- Sem migration de banco no servidor.

---

## Global Constraints

- **Código escrito uma vez:** sem protótipo, spike, script em `/tmp` nem versão provisória. Dúvida de API (Prisma relation filter em `updateMany`, drift `createTable`/`addColumn`, `textEnum`) se resolve lendo os tipos/código do pacote. Testes ficam no repo. Verificar (`type-check`, `jest`, `flutter analyze`, `flutter test`) é obrigatório.
- **O plano não traz a implementação pronta:** descreve arquivos, assinaturas, comportamento, bordas e critérios de teste. Exceção: o contrato acima.
- **Árvore suja:** pode haver arquivos não commitados de outras features. Nunca `git add -A`/`git add .`, nunca `git restore/checkout/stash`. Commitar só os arquivos desta feature: `git add <caminhos>` e `git commit -m "..." -- <caminhos>`, conferindo `git diff --cached --stat`.
- **Banco do servidor:** nada de migration. Nunca `prisma migrate reset`, `db push` nem `migrate dev`.
- **Não mexer no `assignParticipants` nem no `syncOne`** — o comportamento online fica igual.
- **Mobile:** `schemaVersion` 8 → 9 dentro do `transaction()` existente do `onUpgrade`, com comentário no padrão dos outros passos; a tabela nova **não** tem chave estrangeira para `participants`/`sessions` (o cache é apagado no logout e no "Limpar cache local"; a reserva não pode ir junto). Tokens `AppColors`/`AppTypography`/`AppIcons`; `app_contrast_test` continua passando.
- Testes pré-existentes que já falham não são regressão: a Task 1 registra a linha de base e a Task 8 compara.
- Commits em português, sem acento, `tipo(escopo): descricao`, uma linha, sem `Co-Authored-By`. Texto ao usuário em português, com acento.

## Review Focus

1. Servidor: a avaliação de outro consultor nunca é sobrescrita — reavaliação feita no meio tempo (mesmo que de novo `NAO_RECOMENDADO`) → `ALREADY_ASSESSED`; corrida perdida na gravação → `TAKEN`; comparação do `startTime` por `getTime()` (milissegundos) — Task 2.
2. Reenvio idempotente: reserva já aceita (`EM_AVALIACAO` com o próprio) → `fulfilled`; `CONCLUIDO` aceito, `CANCELADO` recusado — Task 2.
3. Drift: migração 8→9 preserva participantes, fila e rascunhos; a reserva sobrevive a `clearSessionsCache` e `clearDownloadedData`, some no `clearAll`; `assessmentStartTime` é a string do servidor sem perda — Task 3.
4. Repositório: só erro de rede vira reserva offline; reavaliação sem `assessmentStartTime` não reserva; a sobreposição some quando a reserva é confirmada **sem** a linha voltar a "Pendente" no meio — Task 4.
5. Serviço: reservas antes da fila; avaliação com reserva pendente/recusada fica fora do lote; 404 e rede mantêm pendente; 401 e troca de usuário no meio seguem o padrão da fila; recusa marca a avaliação confirmada com `assignmentRefused` — Task 5.

---

## Estrutura de arquivos

| Arquivo | Responsabilidade | Task |
|---|---|---|
| `apps/backend/src/practical-assessments/dto/assign-offline.dto.ts` (novo) | `AssignOfflineDto`, `OfflineClaimDto` | 2 |
| `apps/backend/src/practical-assessments/sync-refused.exception.ts` | Constantes dos códigos de recusa da reserva offline | 2 |
| `apps/backend/src/practical-assessments/practical-assessments.service.ts` | `assignOffline` (+ `claimOne` privado) | 2 |
| `apps/backend/src/practical-assessments/practical-assessments.controller.ts` | Rota com `@Roles(ADMIN, CONSULTANT)` | 2 |
| `apps/backend/test/practical-assessments.service.spec.ts` | Testes do service, do DTO e do controller | 2 |
| `apps/mobile/simtc/lib/data/services/local/{tables,app_database}.dart` (+ `.g.dart`) | `Participants.assessmentStartTime`, tabela `OfflineAssignments`, v9, `clearAll` | 3 |
| `apps/mobile/simtc/lib/data/models/session_participant.dart` | `assessmentStartTime`, `offlinePending` | 3 |
| `apps/mobile/simtc/lib/data/repositories/participant_repository.dart` | `assign` com saída offline, sobreposição, `unassign` local, API da tabela de reservas | 4 |
| `apps/mobile/simtc/lib/app_providers.dart` | `currentUserId` no `ParticipantRepository`; fila ociosa conta reservas | 4, 6 |
| `apps/mobile/simtc/lib/data/services/assessment_sync_service.dart` | Envio das reservas, `SendFailure.assignmentRefused`, `hasPendingAssignments` | 5 |
| `apps/mobile/simtc/lib/data/repositories/assessment_repository.dart` | `loadQueue` segura avaliações com reserva não confirmada | 5 |
| `apps/mobile/simtc/lib/ui/session_detail/{session_detail_viewmodel,session_detail_screen,participant_filter}.dart` | Mensagens, aviso offline novo, chip "aguardando internet", aviso de recusa | 6 |
| `apps/mobile/simtc/lib/ui/checklist/checklist_viewmodel.dart` | `_reserve` aceita a reserva offline | 6 |
| `apps/mobile/simtc/lib/ui/sync/{sync_screen,sync_queue_labels}.dart` | Seção de reservas pendentes/recusadas | 6 |
| `apps/mobile/simtc/test/...` | Testes de cada task | 3–6 |
| `CLAUDE.md`, `apps/backend/CLAUDE.md`, `apps/mobile/simtc/CLAUDE.md` | Regra nova e endpoint novo | 7 |

---

### Task 1: Linha de base (Haiku)

**Files:** Create `.superpowers/sdd/2026-12-01-atribuicao-offline/baseline.md`

- [ ] **Step 1:** `apps/backend`: `npx jest` e `npm run type-check`; `apps/mobile/simtc`: `flutter analyze` e `flutter test`. Gravar em `baseline.md`, por comando, totais e a lista **nominal** de suítes/testes que falham (primeira linha do erro). Não consertar nada.
- [ ] **Step 2:** Devolver só o resumo. Sem commit.

### Task 2: Backend — `assign-offline` (Fase A, sessão principal em Opus)

**Files:** Create `dto/assign-offline.dto.ts`; Modify `sync-refused.exception.ts`, `practical-assessments.service.ts`, `practical-assessments.controller.ts`; Test `apps/backend/test/practical-assessments.service.spec.ts`

**Interfaces — Produces:** o contrato da seção "Contrato"; `assignOffline(dto: AssignOfflineDto, consultantIdFromJwt?: string, userId?: string): Promise<Array<{ participantId: string; status: 'fulfilled' | 'rejected'; error?: string; code?: string }>>`.

- [ ] **Step 1: Testes (falham primeiro).** No spec, seguindo o padrão de mocks do `describe('assignParticipants')`:
  - um `describe('assignOffline')` com um caso por linha da "Regra do servidor" (1 a 8), cada um conferindo `status`/`code` e se houve ou não `updateMany`;
  - `PENDENTE` com `known: null` e sem avaliação → `fulfilled`, `updateMany` com o filtro `assessment is null`;
  - `NAO_RECOMENDADO` com `known` igual (mesmo instante, string com `.000Z` vs `Date`) → `fulfilled`; com `known` 1 ms diferente → `ALREADY_ASSESSED`; com `known: null` e avaliação existente → `ALREADY_ASSESSED`;
  - `CONCLUIDO` aceito; `CANCELADO` e `PLANEJADO` → `SESSION_CLOSED`;
  - `updateMany` com `count: 0` → `TAKEN`;
  - lote misto (um aceito, um `TAKEN`, um `NOT_FOUND`) → 3 resultados na ordem do pedido; id repetido aparece uma vez;
  - usuário sem perfil de consultor → rejeita o pedido inteiro (como o `assign`).
  - DTO (padrão do `describe('UpdateAssessmentTimesDto')`): `claims` vazio é inválido; `knownAssessmentStartTime` `null`, ausente e ISO válido passam; texto não-ISO falha; campo desconhecido no item falha (aqui o `validate` precisa receber `{ whitelist: true, forbidNonWhitelisted: true }`, as opções do `main.ts` — o helper `check` do spec atual não passa opções).
  - Controller (padrão de `'PracticalAssessmentsController: quem lê uma avaliação'`): a rota exige `ADMIN`/`CONSULTANT` (CLIENT barrado) e passa `user.consultantId`/`user.sub`.
- [ ] **Step 2:** `npx jest practical-assessments` → FAIL.
- [ ] **Step 3:** Implementar conforme "Contrato" e "Regra do servidor". DTO com `@IsArray`, `@ArrayMinSize(1)`, `@ArrayMaxSize(200)`, `@ValidateNested({ each: true })`, `@Type(() => OfflineClaimDto)`; item com `@IsString()` no id e `@IsOptional() @IsISO8601()` no `known` (aceita `null`). Cada item numa `$transaction` própria; recusas montadas sem lançar exceção (o resultado é dado, não erro). Comentários no padrão do arquivo (por quê, com a data 01/12/2026).
- [ ] **Step 4:** `npx jest` e `npm run type-check` em `apps/backend` → sem falha nova em relação à linha de base. Subir `npm run start:dev` e conferir no Swagger (`/docs`) que a rota aparece.
- [ ] **Step 5:** Commit `feat(backend): atribuicao offline de participantes com checagem da avaliacao vista` (`-- <caminhos>`).

### Task 3: Mobile — drift v9 e modelos (Sonnet; revisão Opus)

**Files:** Modify `lib/data/services/local/tables.dart`, `app_database.dart` (+ `.g.dart` regenerado), `lib/data/models/session_participant.dart`, `lib/data/repositories/participant_repository.dart` (só o `_write`); Test `test/data/services/local/app_database_test.dart`, `test/data/models/session_participant_test.dart`

**Interfaces — Produces:**
- `Participants.assessmentStartTime` — `TextColumn`, nullable, a string ISO de `assessment.startTime` como veio do servidor.
- `enum OfflineAssignmentStatus { pending, refused }` em `tables.dart`.
- Tabela `OfflineAssignments`: `participantId` (PK), `sessionId`, `ownerUserId`, `consultantId`, `consultantName`, `participantName`, `knownAssessmentStartTime` (texto, nullable), `status` (`textEnum<OfflineAssignmentStatus>`), `refusalCode` (nullable), `refusalMessage` (nullable), `createdAt`, `lastAttemptAt` (nullable), `attemptCount` (default 0). **Sem FK.**
- `SessionParticipant.assessmentStartTime` (`String?`, de `json['assessment']['startTime']` e da linha) e `SessionParticipant.offlinePending` (`bool`, default `false`, nunca vem do servidor).

- [ ] **Step 1: Testes (falham).** Migração 8→9 no padrão existente do `app_database_test` (participantes, avaliações locais e itens de antes continuam; `assessmentStartTime` nulo; tabela nova vazia). `clearSessionsCache` e `clearDownloadedData` **não** apagam reservas; `clearAll` apaga. `SessionParticipant.fromJson` guarda o `startTime` idêntico à string recebida; `fromRow` lê de volta.
- [ ] **Step 2:** Implementar. `schemaVersion` 9; no `onUpgrade`, `if (from < 9)` com `addColumn(participants, participants.assessmentStartTime)` e `createTable(offlineAssignments)`, comentário datado; registrar a tabela no `@DriftDatabase`; `clearAll` apaga `offlineAssignments`. No `ParticipantRepository._write`, gravar `assessmentStartTime`.
- [ ] **Step 3 (Haiku):** `dart run build_runner build --delete-conflicting-outputs`; devolver só erros.
- [ ] **Step 4:** `flutter analyze` e `flutter test test/data` → sem falha nova.
- [ ] **Step 5:** Revisão em Opus (migração, ausência de FK, precisão do `startTime`).
- [ ] **Step 6:** Commit `feat(mobile): tabela de atribuicoes offline e inicio da avaliacao no cache (drift v9)` (inclui o `.g.dart`).

### Task 4: Mobile — `ParticipantRepository` (Sonnet; revisão Opus)

**Files:** Modify `lib/data/repositories/participant_repository.dart`, `lib/app_providers.dart`; Test `test/data/repositories/participant_repository_test.dart`

**Interfaces:**
- Consumes: Task 3.
- Produces:
  - construtor ganha `String? Function()? currentUserId` (o `AppDependencies` passa `() => authRepository.currentUser?.id`, como no `AssessmentSyncService`);
  - `enum AssignOutcome { confirmed, pendingOffline }`; `assign(...)` passa a devolver `Result<AssignOutcome>` (mesmos parâmetros);
  - `watchBySession`, `watchParticipant`, `findParticipant` aplicam a sobreposição das reservas `pending` do usuário logado;
  - `unassign(participantId)`: com reserva `pending` do usuário logado, apaga a reserva e devolve sucesso sem rede;
  - `Stream<List<OfflineAssignment>> watchOfflineAssignments(String ownerUserId)`, `Future<List<OfflineAssignment>> loadPendingAssignments(String ownerUserId)`, `Future<void> confirmOfflineAssignment(String participantId)` (grava a linha do participante como o `assign` online, `markSessionChanged`, apaga a reserva — numa transação, para a linha não piscar "Pendente"), `Future<void> refuseOfflineAssignment(String participantId, {required String code, required String message})`, `Future<void> dismissRefusedAssignment(String participantId)`, `Future<void> recordAssignmentAttempt(String participantId, DateTime at)`.
- [ ] **Step 1: Testes (falham).** Com `ApiClient` falso:
  - online: igual a hoje, devolve `confirmed`;
  - erro de rede + `PENDENTE` + sessão `EM_ANDAMENTO` → `pendingOffline`, reserva gravada com `known: null`, e `watchBySession` mostra o participante `emAvaliacao`, `isWith(meu)`, `offlinePending: true`;
  - erro de rede + `NAO_RECOMENDADO` com `assessmentStartTime` → reserva com o `known` igual à string; sobreposição mantém `score` (`hasPreviousAssessment`);
  - erro de rede + `NAO_RECOMENDADO` sem `assessmentStartTime`, ou sessão não `EM_ANDAMENTO`, ou `SOMENTE_TEORICA`, ou `EM_AVALIACAO` com outro → `Failure` com a mensagem de rede, nada gravado;
  - 409 → `Failure` como hoje, nada gravado;
  - `syncSession` com reserva pendente: a sobreposição continua depois do download;
  - reserva de outro `ownerUserId` não sobrepõe;
  - `unassign` com reserva pendente não chama a API e apaga a reserva;
  - `confirmOfflineAssignment` deixa a linha `emAvaliacao` comigo e sem `offlinePending`, em nenhum momento `pendente` (conferir pelo stream).
- [ ] **Step 2:** Implementar. A sobreposição é uma função pura (`SessionParticipant` + reserva → `SessionParticipant`), testável à parte. Atualizar os chamadores de `assign` para o novo tipo **sem mudar comportamento** (o tratamento do `pendingOffline` nas telas é a Task 6; aqui eles tratam como sucesso).
- [ ] **Step 3:** `flutter analyze` e `flutter test` → sem falha nova.
- [ ] **Step 4:** Revisão em Opus (condições da saída offline, sobreposição, transação do confirmar).
- [ ] **Step 5:** Commit `feat(mobile): atribuir participante sem internet com reserva local`.

### Task 5: Mobile — `AssessmentSyncService` (Sonnet; revisão Opus)

**Files:** Modify `lib/data/services/assessment_sync_service.dart`, `lib/data/repositories/assessment_repository.dart`; Test `test/data/services/assessment_sync_service_test.dart`, `test/data/repositories/assessment_repository_test.dart`, `test/support/fake_assessment_sync_service.dart` (se a interface pública mudar)

**Interfaces — Produces:** `SendFailure.assignmentRefused` (texto: "outro consultor ficou com o participante"), incluído em `SendFailure.refusals`; `bool get hasPendingAssignments`; `static const assignOfflinePath = '/practical-assessments/assign-offline'`.

- [ ] **Step 1: Testes (falham).**
  - rodada com reservas pendentes: o `POST assign-offline` sai **antes** do `POST sync`, com `knownAssessmentStartTime` igual ao gravado;
  - aceita → `confirmOfflineAssignment` e a avaliação do participante entra no mesmo lote do `sync` dessa rodada;
  - recusada (`TAKEN`/`ALREADY_ASSESSED`/outros) → `refuseOfflineAssignment` com o código; avaliação confirmada do participante fica `error` com `assignmentRefused` e **não** vai no `sync`; a sessão entra em `_sessionsToRefresh`;
  - erro de rede, 5xx e **404** → reserva continua `pending` (`recordAssignmentAttempt`), avaliação segurada, retentativa agendada;
  - 401 e troca de usuário no meio → mesmo comportamento da fila (nada marcado);
  - aceita para uma reserva que foi apagada no meio (desatribuída localmente) → chama `POST /unassign` e marca a sessão para baixar;
  - reserva nova `pending` gravada no banco dispara `syncNow` (como item novo `pendingSync`);
  - `loadQueue` não devolve avaliação de participante com reserva `pending` ou `refused` do mesmo dono.
- [ ] **Step 2:** Implementar: em `_sendQueue`, depois dos checks de usuário/rede e antes do `loadQueue`, `_sendAssignments(userId)`; assinar `watchOfflineAssignments` no `_follow` (gatilho e `hasPendingAssignments`, com `notifyListeners`); `saveSendResults` recebe `assignmentRefused` para as confirmadas. Resposta lida item a item com o mesmo cuidado do `_outcomeByParticipant` (item ausente na resposta = falha de envio, tenta de novo).
- [ ] **Step 3:** `flutter analyze` e `flutter test` → sem falha nova.
- [ ] **Step 4:** Revisão em Opus (ordem reserva→sync, nada perdido em rede/404, nada enviado no nome de outro usuário).
- [ ] **Step 5:** Commit `feat(mobile): envia atribuicoes offline antes da fila de avaliacoes`.

### Task 6: Mobile — telas e textos (Sonnet)

**Files:** Modify `lib/ui/session_detail/{session_detail_viewmodel,session_detail_screen,participant_filter}.dart`, `lib/ui/checklist/checklist_viewmodel.dart`, `lib/ui/sync/{sync_screen,sync_queue_labels}.dart`, `lib/app_providers.dart`; Test os testes existentes dessas telas/viewmodels em `test/ui/`

- [ ] **Step 1: Testes (falham).**
  - detalhe: `assign` com `pendingOffline` mostra "Atribuído a você. Sem internet: será confirmado quando a conexão voltar." e **não** dispara o re-sync; `confirmed` segue como hoje;
  - `canAssign` continua exigindo a sessão `EM_ANDAMENTO` (não muda); o aviso offline do detalhe passa a ser "Sem conexão: dá para atribuir e avaliar. A atribuição é confirmada quando a internet voltar — se outro consultor pegar a pessoa antes, ela é recusada.";
  - chip: `offlinePending` → "Avaliando · você · aguardando internet" / "Reavaliando · você · aguardando internet";
  - reserva recusada da sessão aparece como aviso no detalhe ("Sua atribuição de {nome} foi recusada: {motivo}") com "OK" → `dismissRefusedAssignment`;
  - checklist: `_reserve` com `pendingOffline` segue para abrir a avaliação (reavaliação offline funciona);
  - aba Sincronizar: seção "Atribuições aguardando internet" (nome + "aguardando") e recusadas (nome + motivo + "OK"); sem reservas, a seção não aparece;
  - `isQueueIdle` em `app_providers.dart` é falso com `hasPendingAssignments`.
- [ ] **Step 2:** Implementar com os componentes que já existem (`InlineNotice`, `StatusChip`, linhas da aba Sincronizar); textos do motivo por `code`, no `sync_queue_labels.dart`: `TAKEN` → "outro consultor ficou com o participante"; `ALREADY_ASSESSED` → "o participante foi avaliado por outro consultor"; `SESSION_CLOSED` → "o treinamento não aceita mais avaliações"; demais → "recusada pelo servidor".
- [ ] **Step 3:** `flutter analyze` e `flutter test` (inclui `app_contrast_test`) → sem falha nova.
- [ ] **Step 4:** Commit `feat(mobile): telas da atribuicao offline e aviso de recusa`.

### Task 7: Documentação (sessão principal)

**Files:** Modify `CLAUDE.md` (seção "Regras de negócio que cruzam os apps", item "Atribuição antes do campo"), `apps/backend/CLAUDE.md` (regra 2 de "Avaliação offline-first" e a lista de endpoints de `practical-assessments`), `apps/mobile/simtc/CLAUDE.md` (lista de endpoints que o app usa, na seção de versões; e a nota de offline-first)

- [ ] **Step 1:** Registrar: a atribuição pode ser offline; confirmada por `assign-offline` antes do `sync`; regra do `startTime` visto; recusar e avisar; endpoint novo na lista do contrato com o app instalado.
- [ ] **Step 2:** Commit `docs(repo): registra a atribuicao offline nos claude.md`.

### Task 8: Revisão final e verificação (Opus + Haiku)

- [ ] **Step 1 (Haiku):** Rodar as suítes da Task 1 e devolver só as falhas; comparar com `baseline.md`. `git diff --stat` do intervalo de commits da feature; conferir que nenhum arquivo de outra feature entrou.
- [ ] **Step 2:** `superpowers:requesting-code-review` com revisor Opus, sem acesso ao raciocínio do implementador, contra "Decisões e regras" e o Review Focus.
- [ ] **Step 3:** `superpowers:verification-before-completion`. Teste manual (João), backend local + **dois aparelhos** (ou aparelho + painel web como segundo consultor):
  1. A em modo avião atribui um pendente, avalia e confirma; volta a rede → reserva confirmada, avaliação enviada, linha vira Aprovado/Reavaliar.
  2. A em modo avião atribui X; B (online) atribui X → quando A volta, recusa `TAKEN`, aviso no detalhe e na aba Sincronizar, "Descartar" na avaliação.
  3. Reavaliação: A em modo avião abre "Reavaliar" de um Não recomendado e avalia; B (online) reavalia o mesmo e envia → A recebe `ALREADY_ASSESSED`. Repetir sem o B → aceito.
  4. A em modo avião atribui e desatribui → nada vai ao servidor.
  5. ADMIN conclui a sessão enquanto A está offline → reserva e avaliação de A aceitas.
  6. APK novo contra backend antigo (ou rota desligada) → reservas ficam "aguardando", nada perdido.
- [ ] **Step 4:** Registrar no fim deste plano: **ordem de deploy** backend → APK; a versão do app não precisa ser obrigatória; publicar seguindo "Versões e publicação" de `apps/mobile/simtc/CLAUDE.md`.

---

## Registro da execução (01/12/2026)

- **Ordem de deploy:** backend → APK. A versão do app não precisa ser obrigatória. Publicar seguindo "Versões e publicação" de `apps/mobile/simtc/CLAUDE.md`. Sem migration no servidor.
- **Ajustes ao contrato feitos na revisão:** (1) regra 8: com `count !== 1`, o servidor relê e aceita se o participante já está `EM_AVALIACAO` com o próprio consultor (reenvio sobreposto); (2) um item com erro inesperado é **omitido** da resposta (nunca `rejected`), e o app tenta de novo; (3) a gravação condicional também confere o status da sessão; (4) o app envia as reservas em lotes de 20.
- **Recusa antiga:** iniciar ou confirmar uma avaliação apaga a recusa antiga do próprio consultor quando o participante voltou para ele.
- **Pendente:** teste manual da Task 8, Step 3 (dois aparelhos).

# Editar avaliação concluída — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:executing-plans (recomendada: as tarefas dependem das interfaces umas das outras) ou superpowers:subagent-driven-development. Modelos: tarefas de backend e de sincronização no **sonnet**; revisão final no **opus** (regra de negócio compartilhada). Passos com checkbox (`- [ ]`).

**Objetivo:** o consultor que avaliou (ou o ADMIN) corrige faltas e observações de uma avaliação já concluída, inclusive sem internet, enquanto o treinamento estiver em andamento.

**Arquitetura:** coluna `revision` na avaliação (sobe quando as faltas mudam); `POST /practical-assessments/:id/edit` substitui as faltas com checagem de revisão, recalcula nota/status e apaga relatório e certificado; no app, a linha local da avaliação ganha o estado de edição (`editedFromRevision`) e a fila de envio passa a mandar essas linhas ao endpoint novo.

**Tech stack:** NestJS 10 + Prisma 7 + Jest (backend); Flutter 3.41 + Drift + provider (app).

**Spec:** `docs/superpowers/specs/2026-12-01-editar-avaliacao-concluida-design.md`

## Restrições globais

- Comandos do backend em `apps/backend`; do app em `apps/mobile/simtc`.
- **Nunca** `prisma migrate reset` nem `db push` em banco remoto. Migration: `npm run prisma:migrate:dev` (raiz) contra o **dev**, revisar o SQL, commitar a pasta; depois `npm run prisma:generate`.
- Commits: uma linha, português, `tipo(escopo): mensagem`, **sem `Co-Authored-By`**, um por responsabilidade, na ordem backend → mobile. Adicionar só os arquivos da tarefa (a árvore tem mudanças não commitadas de outras frentes: `participant_repository.dart`, `status_chip.dart`, `participant_filter.dart`, `participant_row.dart`, testes de `session_detail` e arquivos soltos na raiz; não usar `git restore`, `checkout`, `stash` nem `git add -A`).
- `shared-types`: **sem mudança** (a revisão e o endpoint não aparecem em tipo compartilhado hoje; a web não usa).
- Contrato com o app instalado: só campos e endpoint novos. O `POST /sync` continua aceitando o corpo de hoje; a resposta ganha campos.
- Códigos de recusa da edição (strings que o app replica, não mudar depois): `NOT_OWNER`, `SESSION_CLOSED`, `IN_REASSESSMENT`, `REVISION_CONFLICT`, `NOT_FOUND`.
- Observação: até 500 caracteres, normalizada por `normalizeObservation` (já existe).
- Dados reais no dev: não exportar nem colar.
- Sem `minSupportedVersionCode` novo (versão opcional do app).

## Foco da revisão

1. Reenvio da mesma edição (resposta perdida) não vira `REVISION_CONFLICT` nem sobe a `revision` duas vezes (Tarefa 2).
2. O admin corrigir horário (`PATCH :id/times`) não muda a `revision` e não recusa a edição (Tarefa 1).
3. Falha ao apagar arquivo do Storage não derruba nem desfaz uma edição aceita (Tarefa 2).
4. Cache de participantes com revisão mais nova que a da linha local: as faltas locais estão velhas, a edição não pode usar a revisão do cache com elas (Tarefa 5).
5. Edição recusada nunca é reenviada nem some em silêncio; o consultor vê o motivo (Tarefas 4 e 6).
6. App antigo ainda envia `POST /sync` normalmente com a resposta nova (Tarefa 1).

---

### Task 1: Backend — `revision` na avaliação e resposta do `/sync`

**Arquivos:**
- Modificar: `apps/backend/prisma/schema.prisma` (modelo `PracticalAssessment`), `apps/backend/src/practical-assessments/practical-assessments.service.ts`
- Criar: pasta de migration em `apps/backend/prisma/migrations/` (nome `..._add_assessment_revision`)
- Teste: `apps/backend/test/practical-assessments.service.spec.ts`

**Interfaces:**
- Produz: `PracticalAssessment.revision: Int @default(0)`; cada item aceito do `syncFromMobile` volta `{ trainingParticipantId, status: 'fulfilled', assessmentId: string, revision: number }` (recusados: como hoje).

- [ ] **Passo 1: Escrever os testes que falham** (em `describe('syncFromMobile')`, ao lado dos existentes; seguir o estilo dos mocks de `mockPrisma`)
  - `'a primeira avaliação grava com revision 0 e o item aceito devolve assessmentId e revision 0'`
  - `'a reavaliação sobe a revision em 1 (update com revision: { increment: 1 })'` — a asserção olha o `data` do `practicalAssessment.update`.
  - `'o reenvio já aceito devolve o assessmentId e a revision atuais, sem gravar'` (caso `alreadySaved`).
  - `'updateTimes não toca na revision'`: o `data` do update de `updateTimes` não contém `revision`.
  - `'o item recusado continua sem assessmentId nem revision'`.
- [ ] **Passo 2: Ver falhar** — `cd apps/backend && npx jest test/practical-assessments.service.spec.ts`. Esperado: falham os novos.
- [ ] **Passo 3: Implementar.** `revision Int @default(0)` no schema; `npm run prisma:migrate:dev` com nome `add_assessment_revision` (SQL esperado: `ADD COLUMN "revision" INTEGER NOT NULL DEFAULT 0`; revisar); `npm run prisma:generate`. No `syncOne`, o `update` da reavaliação ganha `revision: { increment: 1 }`. `syncFromMobile` mapeia `fulfilled` para incluir `assessmentId` (`r.value.id`) e `revision` (`r.value.revision`); o `syncOne` precisa devolver a avaliação com `revision` já atualizada (conferir que o objeto retornado pelo `update`/`create` tem o campo; após `applyScore` o `score` pode estar defasado no objeto, o que já é assim hoje).
- [ ] **Passo 4: Ver passar** — mesmo comando, e `npx tsc --noEmit`. Esperado: verde, sem erro de tipo.
- [ ] **Passo 5: Commit**

```bash
git add apps/backend/prisma apps/backend/src/practical-assessments/practical-assessments.service.ts apps/backend/test/practical-assessments.service.spec.ts
git commit -m "feat(backend): avaliacao ganha revision e o sync devolve assessmentId e revision"
```

---

### Task 2: Backend — `POST /practical-assessments/:id/edit`

**Arquivos:**
- Criar: `apps/backend/src/practical-assessments/dto/edit-assessment.dto.ts`
- Modificar: `apps/backend/src/practical-assessments/sync-refused.exception.ts`, `practical-assessments.service.ts`, `practical-assessments.controller.ts`, `practical-assessments.module.ts` (importar o módulo do Storage, conferir como `certificates.module.ts` o faz)
- Teste: `apps/backend/test/practical-assessments.service.spec.ts`

**Interfaces:**
- Consome: `revision` e `normalizeObservation` (Tarefa 1 e existente); `applyScore(tx, assessmentId, items, trainingParticipantId)`; `StorageService.delete(bucket, path)`.
- Produz:
  - `EditAssessmentDto` (`class`): `knownRevision: number` (`@IsInt() @Min(0)`), `items: EditAssessmentItemDto[]` (`@IsArray() @ValidateNested({ each: true }) @Type(...)`, `@ArrayMaxSize(200)`), `EditAssessmentItemDto { infractionNoteId: string (@IsString() @IsNotEmpty()); observation?: string | null (@IsOptional()) }`.
  - Constantes em `sync-refused.exception.ts`: `EDIT_REFUSAL_NOT_OWNER`, `EDIT_REFUSAL_SESSION_CLOSED`, `EDIT_REFUSAL_IN_REASSESSMENT`, `EDIT_REFUSAL_REVISION_CONFLICT`, `EDIT_REFUSAL_NOT_FOUND` (valores = os códigos das Restrições) e `class AssessmentEditRefusedException extends HttpException` com `(status: 404 | 409, code: string, message: string)` e **corpo** `{ statusCode, message, code }` (o app lê `code` do corpo do erro).
  - `PracticalAssessmentsService.editAssessment(id: string, dto: EditAssessmentDto, consultantIdFromJwt: string | undefined, userId: string, role: UserRole): Promise<{ assessmentId: string; revision: number; score: number; participantStatus: string }>`.
  - Rota `POST :id/edit`, `@UseGuards(RolesGuard) @Roles(ADMIN, CONSULTANT)`, passando `user.consultantId`, `user.sub`, `user.role`.

- [ ] **Passo 1: Escrever os testes que falham** (novo `describe('editAssessment')`; assertivas nos efeitos, não nos mocks internos)
  - `'o dono edita: troca as faltas, sobe a revision, recalcula a nota e o status'` — itens antigos apagados, novos criados, `applyScore` chamado, retorno com `revision` nova.
  - `'a edição pode virar Aprovado em Não recomendado e o contrário'` (nota abaixo/acima de 70).
  - `'ADMIN edita avaliação de outro consultor'`.
  - `'consultor que não avaliou: NOT_OWNER (409, code no corpo)'`.
  - `'sessão CONCLUIDO ou CANCELADO: SESSION_CLOSED'`.
  - `'participante EM_AVALIACAO: IN_REASSESSMENT'`.
  - `'knownRevision diferente da atual: REVISION_CONFLICT'`.
  - `'reenvio: revision atual = knownRevision + 1 com faltas idênticas devolve sucesso sem gravar'` e `'... com faltas diferentes: REVISION_CONFLICT'`.
  - `'avaliação inexistente: 404 com code NOT_FOUND'`.
  - `'nota que não existe: 400'`.
  - `'a gravação é condicional à revision (updateMany) e perder a corrida vira REVISION_CONFLICT'`.
  - `'apaga o certificado (linha) e zera reportPdfUrl e reportGeneratedAt na mesma transação'`.
  - `'apaga os arquivos do Storage depois da transação; falha ao apagar não derruba a resposta'`.
  - `'observação é normalizada e truncada como no sync'`.
  - DTO: `'EditAssessmentDto recusa knownRevision negativo e item sem infractionNoteId'`.
  - Controller: `'POST :id/edit exige ADMIN ou CONSULTANT (RolesGuard) e passa consultantId, userId e role do token'`.
  - `'o participante SOMENTE_TEORICA ou sem avaliação nunca chega aqui'`: sem avaliação é 404; não precisa de teste extra para teórica.
- [ ] **Passo 2: Ver falhar** — `npx jest test/practical-assessments.service.spec.ts`.
- [ ] **Passo 3: Implementar** `editAssessment`: ler a avaliação (com `trainingParticipant { status, training { status } }`); aplicar as regras na ordem da spec (404 → `NOT_OWNER` → `SESSION_CLOSED` → `IN_REASSESSMENT` → revisão/reenvio → notas inexistentes 400). Dono: `assessment.consultantId === resolved consultantId` (resolver como o `sync`, via `resolveConsultantId`), ou `role === UserRole.ADMIN`. Transação (`SYNC_TRANSACTION_OPTIONS`): `practicalAssessment.updateMany({ where: { id, revision: knownRevision }, data: { revision: { increment: 1 } } })` com `count === 0` → `REVISION_CONFLICT`; `assessmentItem.deleteMany` + `createMany` (observação normalizada); `applyScore`; `certificate.deleteMany({ where: { trainingParticipantId } })`; `practicalAssessment.update` zerando `reportPdfUrl` e `reportGeneratedAt`. Guardar, antes da transação, os caminhos dos arquivos (`pdfUrl.split('/certificates/')[1]`, `reportPdfUrl.split('/reports/')[1]`); depois do commit, `storage.delete(...).catch(() => null)` em cada um. Erro inesperado propaga (o app tenta de novo).
- [ ] **Passo 4: Ver passar** — mesmo comando e `npx tsc --noEmit`; depois a suíte do backend inteira: `npx jest`. Esperado: tudo verde.
- [ ] **Passo 5: Commit**

```bash
git add apps/backend/src/practical-assessments apps/backend/test/practical-assessments.service.spec.ts
git commit -m "feat(backend): endpoint para o consultor editar as faltas de uma avaliacao concluida"
```

---

### Task 3: App — esquema local (v10) e leitura dos campos novos

**Arquivos:**
- Modificar: `apps/mobile/simtc/lib/data/services/local/tables.dart`, `app_database.dart` (+ `app_database.g.dart` gerado), `lib/data/models/session_participant.dart`, `lib/data/repositories/participant_repository.dart` (gravação do cache)
- Teste: `test/data/models/`, `test/data/repositories/participant_repository_test.dart`, teste de migração existente do banco (seguir o padrão dos `from < N` anteriores)

**Interfaces:**
- Produz:
  - `Participants`: `assessmentId` (texto, nulo) e `assessmentRevision` (inteiro, nulo).
  - `LocalAssessments`: `remoteAssessmentId` (texto, nulo), `syncedRevision` (inteiro, nulo), `editedFromRevision` (inteiro, nulo). Nulo em `editedFromRevision` = avaliação normal.
  - `SessionParticipant`: campos `assessmentId` (`String?`) e `assessmentRevision` (`int?`), lidos de `json['assessment']['id']` e `['revision']`, também em `fromRow`.
  - `schemaVersion` 10, com migração que adiciona as cinco colunas.

- [ ] **Passo 1: Escrever os testes que falham:** `'SessionParticipant.fromJson lê assessmentId e assessmentRevision'`; `'sem avaliação, os dois são nulos'`; `'o cache grava e devolve os dois campos'`; `'migrar da v9 para a v10 mantém as linhas e deixa as colunas novas nulas'`.
- [ ] **Passo 2: Ver falhar** — `flutter test test/data`.
- [ ] **Passo 3: Implementar** as colunas, a migração (`from < 10`, `addColumn` para cada), os campos do modelo e a gravação em `participant_repository.dart` (junto de `assessmentStartTime`). Rodar `dart run build_runner build --delete-conflicting-outputs`.
- [ ] **Passo 4: Ver passar** — `flutter test` (suíte inteira) e `flutter analyze`. Esperado: verde, sem avisos.
- [ ] **Passo 5: Commit**

```bash
git add lib/data/services/local lib/data/models/session_participant.dart test/data
git commit -m "feat(mobile): esquema local guarda id e revisao da avaliacao e o estado de edicao"
```
(`participant_repository.dart` tem mudanças não commitadas de outra frente: usar `git add -p` e levar só os hunks desta tarefa.)

---

### Task 4: App — envio: guardar `assessmentId`/`revision` e enviar as edições

**Arquivos:**
- Modificar: `lib/data/services/assessment_sync_service.dart`, `lib/data/repositories/assessment_repository.dart`, `lib/data/services/api/api_exception.dart` (só se ainda não expõe o `code` do corpo)
- Teste: `test/data/services/assessment_sync_service_test.dart`, `test/data/repositories/assessment_repository_test.dart`

**Interfaces:**
- Consome: colunas da Tarefa 3; resposta do `/sync` com `assessmentId` e `revision` (Tarefa 1); `POST /practical-assessments/:id/edit` (Tarefa 2).
- Produz:
  - `AssessmentRepository.loadQueue(ownerUserId)` passa a **excluir** linhas com `editedFromRevision != null`; novo `Future<List<LocalAssessment>> loadEditQueue(String ownerUserId)` com só essas (`pendingSync`/`error`, na ordem de confirmação). `watchQueue`/`_queueOf` continuam trazendo as duas (a aba Sincronizar mostra tudo).
  - `saveSendResults` ganha parâmetro opcional `Map<String, ({String assessmentId, int revision})> accepted` (por id local): ao aceitar, grava `remoteAssessmentId` e `syncedRevision`.
  - `Future<void> saveEditResult(String localAssessmentId, {required int newRevision, required DateTime at})`: aceito → `syncStatus = synced`, `syncedRevision = newRevision`, `editedFromRevision = null`, `lastError = null`.
  - Motivos novos em `SendFailure` (texto exato): `editNotOwner = 'você não é mais o avaliador desta avaliação'`, `editSessionClosed = 'o treinamento já foi concluído'`, `editInReassessment = 'o participante está em reavaliação'`, `editRevisionConflict = 'a avaliação mudou no servidor'`, `editNotFound = 'a avaliação não existe mais'`; todos entram em `SendFailure.refusals`.
  - O serviço envia cada edição em `POST /practical-assessments/{remoteAssessmentId}/edit` com `{ knownRevision: editedFromRevision, items: [...mesmos itens do syncPayload...] }` (extrair do `syncPayload` a montagem da lista de itens para reuso).

- [ ] **Passo 1: Escrever os testes que falham**
  - Repositório: `'loadQueue não traz linhas de edição e loadEditQueue só traz elas'`; `'saveSendResults com accepted grava remoteAssessmentId e syncedRevision'`; `'saveEditResult volta a linha para synced e limpa editedFromRevision'`.
  - Serviço: `'o /sync aceito guarda assessmentId e revision na linha'`; `'uma edição vai para /practical-assessments/{id}/edit com knownRevision e as faltas'`; `'edição aceita: linha synced, sessão marcada para baixar de novo'`; `'409 com code REVISION_CONFLICT: linha em error com o motivo, não é reenviada na rodada seguinte'` (uma recusa fica em `error` com motivo de `refusals`, e `loadEditQueue` não a devolve de novo para envio automático: **filtrar fora dos motivos de recusa**, como o `sync` já faz com as dele); `'404 NOT_FOUND vira editNotFound'`; `'sem rede ou timeout: a edição continua na fila, sem motivo de recusa'`; `'edição de outro usuário (token) nunca sai com o token de quem está logado'`; `'edição sem remoteAssessmentId não é enviada e fica com erro editNotFound'` (caso inesperado: nunca montar URL sem id).
- [ ] **Passo 2: Ver falhar** — `flutter test test/data/services/assessment_sync_service_test.dart test/data/repositories/assessment_repository_test.dart`.
- [ ] **Passo 3: Implementar** no `_sendQueue`: depois do `/sync` normal, `_sendEdits(userId)` (uma por vez, ordem de confirmação; mesmas guardas de usuário/rede do `/sync`). Códigos lidos do corpo do `ApiException` (status 404 ou 409).
- [ ] **Passo 4: Ver passar** — os dois arquivos, depois `flutter test` e `flutter analyze`.
- [ ] **Passo 5: Commit**

```bash
git add lib/data/services/assessment_sync_service.dart lib/data/repositories/assessment_repository.dart lib/data/services/api test/data
git commit -m "feat(mobile): fila de envio manda as edicoes ao endpoint novo e guarda id e revisao"
```

---

### Task 5: App — começar a editar e o checklist em modo de edição

**Arquivos:**
- Modificar: `lib/data/repositories/assessment_repository.dart`, `lib/ui/checklist/checklist_viewmodel.dart`, `lib/ui/checklist/checklist_screen.dart`
- Teste: `test/data/repositories/assessment_repository_test.dart`, `test/ui/checklist/checklist_viewmodel_test.dart` (ou o arquivo de teste do VM existente), `test/ui/checklist/checklist_screen_test.dart`

**Interfaces:**
- Consome: colunas da Tarefa 3.
- Produz:
  - `enum EditStart { ready, needsInternet }` e `Future<EditStart> AssessmentRepository.startEdit({required String ownerUserId, required String trainingParticipantId, required String sessionId, required String? participantName})`, com a regra da spec:
    - linha local `pendingSync`/`error`: vira `draft` mantendo `editedFromRevision` como está (nulo continua nulo: segue como avaliação normal); `ready`.
    - linha local `synced` com `remoteAssessmentId` e `syncedRevision` **iguais** ao `assessmentId`/`assessmentRevision` do cache do participante: vira `draft` com `editedFromRevision = syncedRevision`; `ready`.
    - qualquer outro caso (sem linha local, sem ids, ou `syncedRevision` diferente da revisão do cache, ou outro dono): precisa baixar as faltas. Com internet, usa a leitura `GET by-participant` que o `ParticipantRepository` já faz (~linha 595) para criar a linha local (`synced`→`draft`, itens do servidor mapeados para `LocalAssessmentItems`, `editedFromRevision` = `revision` da resposta, `remoteAssessmentId` = `id`); sem internet, `needsInternet`. Ao baixar, a linha antiga do participante é substituída.
  - `ChecklistViewModel`: `bool get isEditing` (linha com `editedFromRevision != null`). Com `isEditing`: `_needsReservation` é falso (participante `APROVADO`/`NAO_RECOMENDADO` não bloqueia), `isReleased` falso, `canUnassign` falso; `canDiscard` verdadeiro e o diálogo diz "Descartar a edição?" / "As alterações serão apagadas e vale a avaliação enviada." (descartar apaga a linha local).
  - `findCurrent` devolve a linha de edição (já é `draft`, então não cai em `_startsOver`).
  - Aviso fixo no checklist enquanto `isEditing`: "Editando avaliação enviada" (`InlineNotice`), mais a nota de que o relatório e o certificado serão gerados de novo.

- [ ] **Passo 1: Escrever os testes que falham**
  - Repositório: um teste por ramo de `startEdit` (`pendingSync` vira draft sem mexer em `editedFromRevision`; `synced` com ids iguais ao cache; ids ausentes com e sem internet; **revisão do cache mais nova que `syncedRevision` baixa de novo e usa a revisão baixada**; outro dono baixa de novo); `'startEdit baixado grava as faltas do servidor como itens locais'`.
  - VM: `'em edição, o participante APROVADO não é "liberado" e as marcações valem'`; `'em edição não há Desatribuir'`; `'descartar edição apaga a linha local'`.
  - Tela: `'o aviso "Editando avaliação enviada" aparece'`; marcar e desmarcar funciona como no rascunho; `'finalizar leva à conferência e confirmar põe na fila como edição (editedFromRevision preservado)'`.
- [ ] **Passo 2: Ver falhar** — `flutter test test/data/repositories test/ui/checklist`.
- [ ] **Passo 3: Implementar.** `confirm()` não muda (preserva `editedFromRevision` porque só escreve as colunas que já escreve). Onde o VM carrega a linha, expor `editedFromRevision`.
- [ ] **Passo 4: Ver passar** — os arquivos acima, depois `flutter test` e `flutter analyze`.
- [ ] **Passo 5: Commit**

```bash
git add lib/data/repositories/assessment_repository.dart lib/ui/checklist test/data/repositories test/ui/checklist
git commit -m "feat(mobile): checklist abre em modo de edicao para avaliacao ja concluida"
```

---

### Task 6: App — botão "Editar avaliação" no Resultado e avisos na aba Sincronizar

**Arquivos:**
- Modificar: `lib/ui/result/result_viewmodel.dart`, `lib/ui/result/result_screen.dart`, `lib/ui/sync/sync_screen.dart`, `lib/ui/sync/sync_queue_labels.dart`
- Teste: `test/ui/result/`, `test/ui/sync/`

**Interfaces:**
- Consome: `AssessmentRepository.startEdit` e `EditStart` (Tarefa 5), `SendFailure.edit*` (Tarefa 4), `SessionParticipant.assessedByConsultantId`.
- Produz: `ResultViewModel.canEdit` e `Future<EditStart> startEdit()`; botão "Editar avaliação" no rodapé do Resultado; rótulos da aba Sincronizar.

Regras de `canEdit` (todas verdadeiras): não é `justConfirmed`; sessão `EM_ANDAMENTO` (cache); participante `APROVADO` ou `NAO_RECOMENDADO` (na linha local ainda em fila, vale o que a linha local diz); dono: `assessedByConsultantId == consultantId` **ou** o usuário é ADMIN (ler o papel do `AuthUser`, passar ao VM como parâmetro `isAdmin`); para avaliação ainda na fila, o `ownerUserId` da linha é o do usuário. Com `canEdit`, o "Reavaliar" continua só se `canReevaluate`; **no máximo dois botões**: "Reavaliar" (principal) e "Editar avaliação" (secundário, `AppSecondaryButton`); com só um deles, ele é o principal. Com edição já na fila (`editedFromRevision != null`), "Reavaliar" some e o texto mostra "Edição na fila de envio".

Fluxo do toque: `startEdit()`; `ready` → abre o checklist (mesma rota e `fromResult: true` do "Reavaliar"); `needsInternet` → mensagem "Para editar esta avaliação, conecte-se uma vez para baixar as faltas." (`InlineNotice` ou `showTransientMessage`, o padrão da tela).

Aba Sincronizar: uma linha com `editedFromRevision` é rotulada "Edição de avaliação" (no lugar do nome/rótulo de avaliação normal); recusada mostra o motivo (`SendFailure.edit*`) e o botão **"Descartar edição"** (usa `discardFailed` com os motivos de `refusals`).

- [ ] **Passo 1: Escrever os testes que falham**
  - VM: `canEdit` verdadeiro para o dono com sessão em andamento e participante aprovado; falso para: sessão concluída, participante `EM_AVALIACAO`, outro consultor, `justConfirmed`; verdadeiro para ADMIN de outro consultor.
  - Tela: `'o dono vê "Editar avaliação" no Resultado de Aprovado'`; `'em Não recomendado aparecem Reavaliar e Editar avaliação'`; `'sem internet e sem dados no aparelho: mostra o aviso e não abre o checklist'`; `'tocar abre o checklist em edição'`; `'com edição na fila, Reavaliar some'`.
  - Aba Sincronizar: `'edição na fila aparece como "Edição de avaliação"'`; `'edição recusada mostra o motivo e "Descartar edição"; descartar apaga a linha'`.
- [ ] **Passo 2: Ver falhar** — `flutter test test/ui/result test/ui/sync`.
- [ ] **Passo 3: Implementar** (reutilizar `claimOpen`, `AppSecondaryButton`, `InlineNotice`).
- [ ] **Passo 4: Ver passar** — os arquivos acima, depois `flutter test` e `flutter analyze`.
- [ ] **Passo 5: Commit**

```bash
git add lib/ui/result lib/ui/sync test/ui/result test/ui/sync
git commit -m "feat(mobile): botao editar avaliacao no resultado e avisos da edicao na aba sincronizar"
```

---

### Task 7: Documentação e verificação final

**Arquivos:**
- Modificar: `apps/backend/CLAUDE.md` (seção PracticalAssessments e regra 2 do fluxo), `apps/mobile/simtc/CLAUDE.md` (offline-first e lista de endpoints do Passo 5 de "Versões e publicação": acrescentar `/practical-assessments/:id/edit`; `schemaVersion` 10), `CLAUDE.md` da raiz (uma linha na regra "Atribuição antes da avaliação").

- [ ] **Passo 1:** Atualizar os três arquivos com: a coluna `revision`; o endpoint e seus códigos; a resposta nova do `/sync`; a edição offline (`editedFromRevision`, fila separada, limitação de descartar sem internet); o relatório e o certificado apagados; a regra "recusa quando a sessão não está em andamento".
- [ ] **Passo 2: Verificação completa**
  - `cd apps/backend && npx jest && npx tsc --noEmit`
  - `cd apps/mobile/simtc && flutter test && flutter analyze`
  Esperado: tudo verde, sem avisos.
- [ ] **Passo 3: Commit**

```bash
git add apps/backend/CLAUDE.md apps/mobile/simtc/CLAUDE.md CLAUDE.md
git commit -m "docs(repo): edicao de avaliacao concluida nos CLAUDE.md"
```

- [ ] **Passo 4 (João):** deploy do backend **antes** de publicar o app; conferir no aparelho: concluir, editar uma falta, ver na aba Sincronizar, ver o relatório sumir na web.

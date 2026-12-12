# Consultor edita o participante; horário na edição da avaliação — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:executing-plans (inline, recomendado) ou superpowers:subagent-driven-development. Passos em checkbox (`- [ ]`). Commits: uma linha, português, minúsculas, sem `Co-Authored-By`; só os arquivos da tarefa (`git add <caminhos>`), nunca `git add -A`.

**Objetivo:** o consultor corrige os dados do participante pelo ⋮ do card (treinamentos dele, em andamento), e a edição de uma avaliação concluída passa a levar também a hora de início e de fim.

**Arquitetura:** o backend libera `PATCH /participants/:id` para CONSULTANT, com checagem de atribuição e status; `POST /practical-assessments/:id/edit` ganha `startTime`/`endTime` opcionais; `PATCH /:id/times` sobe a `revision`. O app mostra o ⋮ ao consultor, destrava os relógios da conferência na edição, manda o horário no corpo da edição e grava o `startTime` devolvido no cache do participante.

**Stack:** NestJS 10 + Prisma 7 (jest), Flutter 3.41 (Drift, provider, mocktail).

**Spec:** `docs/superpowers/specs/2026-12-02-consultor-edita-participante-e-horario-design.md`

## Restrições globais

- Compatível com o app instalado: campos novos opcionais; nada removido nem renomeado.
- Mensagens ao usuário em português.
- CONSULTANT sem atribuição no treinamento → 403 "Você não está atribuído a este treinamento."; treinamento fora de `EM_ANDAMENTO` → 403 "Este treinamento não está em andamento: o participante não pode mais ser editado."
- Edição com fim ≤ início → 400 "A hora de término precisa ser depois da hora de início".
- `Participants.assessmentStartTime` guarda a **string do servidor**, nunca `DateTime`.
- Não mexer em `apps/web`.

## Foco da revisão

1. Consultor com `consultantId` ausente no JWT → 403, nunca 500, e nunca passa.
2. A edição só com o horário (mesmas faltas) grava, sobe a `revision` e apaga os documentos; o reenvio dela é idempotente.
3. Corpo da edição sem horário (app antigo) → o horário gravado não muda.
4. A correção de horário pela web, feita depois de o aparelho cachear a avaliação, não é desfeita pela edição do aparelho (`revision` sobe no `/times`).
5. O ⋮ do consultor não aparece em treinamento planejado ou concluído, e "Desatribuir" nunca aparece para ele.

---

### Task 1: backend — consultor no `PATCH /participants/:id`

**Arquivos:**
- Modificar: `apps/backend/src/participants/participants.controller.ts` (rota `@Patch('participants/:participantId')`)
- Modificar: `apps/backend/src/participants/participants.service.ts` (`updateParticipantData`)
- Teste: `apps/backend/test/participants.service.spec.ts` (`describe('updateParticipantData')`)

**Interfaces:**
- Produz: `updateParticipantData(trainingParticipantId: string, dto: UpdateParticipantDataDto, user?: JwtPayload)`; sem `user` ou com ADMIN, como hoje.

- [ ] **Passo 1: testes que falham.** No `describe('updateParticipantData')`, `record()` ganha `training: { status: 'EM_ANDAMENTO', consultants: [{ consultantId: 'c-1' }] }`. Casos novos:
  - `consultor atribuído, treinamento em andamento: grava` → `service.updateParticipantData('tp1', { name: 'Ana Paula' }, { role: 'CONSULTANT', consultantId: 'c-1', sub: 'u-1' })` chama `participant.update`.
  - `consultor não atribuído: 403 e nada grava` → `consultantId: 'c-9'` rejeita com `ForbiddenException` e a mensagem da restrição global; `participant.update` não é chamado.
  - `consultor com o treinamento concluído: 403` → `training.status: 'CONCLUIDO'`.
  - `consultor sem consultantId no token: 403`.
  - `admin edita treinamento concluído: grava` → `{ role: 'ADMIN' }` e `training.status: 'CONCLUIDO'`.
  - O `findUnique` passa a incluir `training: { select: { status: true, consultants: { select: { consultantId: true } } } }` (conferir com `expect.objectContaining` no `include`).
- [ ] **Passo 2:** `npx jest test/participants.service.spec.ts -t updateParticipantData` (em `apps/backend`). Esperado: os casos do consultor falham.
- [ ] **Passo 3: implementar.** Controller: `@Roles(UserRole.ADMIN, UserRole.CONSULTANT)`, `@CurrentUser() user: JwtPayload` repassado ao serviço; `ApiOperation` passa a citar o consultor. Serviço: depois do 404, se `user?.role === 'CONSULTANT'`, confere a atribuição (`training.consultants` contém `user.consultantId`, que precisa existir) e depois o status, lançando `ForbiddenException` com as mensagens da restrição global.
- [ ] **Passo 4:** `npx jest test/participants.service.spec.ts` e `npx tsc --noEmit -p tsconfig.json`. Esperado: tudo verde, sem erro de tipo.
- [ ] **Passo 5: commit** `feat(backend): consultor edita dados do participante dos treinamentos dele em andamento`

### Task 2: backend — horário na edição e `revision` no `/times`

**Arquivos:**
- Modificar: `apps/backend/src/practical-assessments/dto/edit-assessment.dto.ts`
- Modificar: `apps/backend/src/practical-assessments/practical-assessments.service.ts` (`EditAssessmentResult`, `editAssessment`, `updateTimes`)
- Teste: `apps/backend/test/practical-assessments.service.spec.ts`

**Interfaces:**
- Produz: `EditAssessmentDto.startTime?: string`, `EditAssessmentDto.endTime?: string` (`@IsOptional() @IsISO8601()`); `EditAssessmentResult.startTime: string` (ISO do gravado).

- [ ] **Passo 1: testes que falham** (junto dos testes de edição, perto do "reenvio de uma edição já aplicada"):
  - `edição com horário grava início e fim na mesma transação e devolve o startTime`: o `update` da avaliação recebe `startTime`/`endTime` como `Date`; o resultado traz `startTime` em ISO.
  - `edição sem horário não mexe no horário gravado`: nenhum `update` com `startTime`/`endTime`.
  - `fim antes do início (efetivos) → 400`: `BadRequestException`, nada gravado. Inclui só `endTime` anterior ao `startTime` gravado.
  - `só o horário mudou: grava, sobe a revision e apaga os documentos` (mesmas faltas, `revision === known`).
  - `reenvio idempotente exige o mesmo horário`: `revision === known + 1`, mesmas faltas e `startTime` diferente do gravado → **não** é reenvio (cai em `REVISION_CONFLICT`); com o mesmo horário → sucesso sem gravar.
  - `updateTimes sobe a revision`: o `update` recebe `revision: { increment: 1 }`.
- [ ] **Passo 2:** `npx jest test/practical-assessments.service.spec.ts`. Esperado: os novos falham.
- [ ] **Passo 3: implementar.**
  - DTO com os dois campos.
  - Em `editAssessment`, ler `startTime`/`endTime` da avaliação.
  - Calcular os efetivos e validar antes da transação (400).
  - A condição do reenvio passa a exigir também o horário igual ao gravado, quando ele veio.
  - Na transação, gravar `startTime`/`endTime` no `update` que já zera os PDFs.
  - Devolver `startTime: saved.startTime.toISOString()`. No ramo de reenvio, o gravado.
  - `updateTimes` ganha `revision: { increment: 1 }`.
  - Atualizar o doc-comment do método e o `ApiOperation` da rota `:id/edit` ("faltas e horário").
- [ ] **Passo 4:** `npx jest` (suíte inteira do backend) e `npx tsc --noEmit -p tsconfig.json`. Esperado: verde.
- [ ] **Passo 5: commit** `feat(backend): edicao da avaliacao aceita hora de inicio e fim e a correcao de horario sobe a revisao`

### Task 3: app — ⋮ com "Editar participante" para o consultor

**Arquivos:**
- Modificar: `apps/mobile/simtc/lib/ui/session_detail/session_detail_viewmodel.dart`
- Modificar: `apps/mobile/simtc/lib/ui/session_detail/session_detail_screen.dart` (`_buildAdminMenu` e a chamada em ~985)
- Teste: `apps/mobile/simtc/test/ui/session_detail/session_detail_viewmodel_test.dart`, `.../session_detail_screen_test.dart`

**Interfaces:**
- Produz: `bool showsRowMenu(SessionParticipant p)` (substitui `showsAdminMenu`) = `isAdmin || canEditParticipant`; `bool get canEditParticipant` = `isAdmin || evaluationOpen`.

- [ ] **Passo 1: testes que falham.**
  - VM: `consultor vê o ⋮ em toda linha com o treinamento em andamento` (`showsRowMenu` true, `canUnassign` false); `consultor não vê o ⋮ em treinamento planejado` (false). Trocar `showsAdminMenu` por `showsRowMenu` nos testes existentes; o caso da linha 521 (consultor, participante com outro) passa a esperar `true` com a sessão em andamento.
  - Tela: `consultor: o ⋮ tem só "Editar participante" e abre a edição`; `consultor sem internet: o item fica apagado`.
- [ ] **Passo 2:** `flutter test test/ui/session_detail`. Esperado: os novos falham.
- [ ] **Passo 3: implementar.**
  - Renomear para `showsRowMenu` e acrescentar `canEditParticipant`.
  - No menu: `editEnabled = _viewModel.canEditParticipant && !isOffline && unassigning == null`.
  - Atualizar os doc-comments que dizem "só ADMIN".
- [ ] **Passo 4:** `flutter analyze` e `flutter test test/ui/session_detail test/ui/edit_participant`. Esperado: limpo e verde.
- [ ] **Passo 5: commit** `feat(mobile): consultor edita o participante pelo menu do card`

### Task 4: app — horário na edição da avaliação

**Arquivos:**
- Modificar: `apps/mobile/simtc/lib/ui/summary/summary_viewmodel.dart` (`setStartClock`, `setEndClock`, doc de `isEditing`)
- Modificar: `apps/mobile/simtc/lib/ui/summary/summary_screen.dart` (`_buildClockFields`)
- Modificar: `apps/mobile/simtc/lib/data/repositories/assessment_repository.dart` (`editPayload`, `saveEditResult`)
- Modificar: `apps/mobile/simtc/lib/data/services/assessment_sync_service.dart` (`_sendEdits`)
- Teste: `test/ui/summary/summary_viewmodel_test.dart` (e o de tela, se houver um que confira os relógios travados), `test/data/repositories/assessment_repository_test.dart`, `test/data/services/assessment_sync_service_test.dart`

**Interfaces:**
- Consome: `startTime` (ISO) na resposta do `POST /:id/edit` (Tarefa 2).
- Produz: `editPayload` com `'startTime'` e `'endTime'` (UTC ISO, como o `syncPayload`); `saveEditResult(id, {required int newRevision, required DateTime at, String? serverStartTime})`.

- [ ] **Passo 1: testes que falham.**
  - Summary: os testes que conferem o relógio travado na edição passam a conferir que `setStartClock`/`setEndClock` mudam o horário e que `timesError` vale igual.
  - Repositório: `editPayload` leva `startTime` e `endTime` em UTC ISO; `saveEditResult` com `serverStartTime` grava `Participants.assessmentStartTime` com a string exata (ex.: `'2026-12-02T11:12:00.123Z'`).
  - Sync: com a resposta `{revision: 3, startTime: '...'}`, o participante fica com aquele `assessmentStartTime`.
- [ ] **Passo 2:** `flutter test test/ui/summary test/data`. Esperado: os novos falham.
- [ ] **Passo 3: implementar.**
  - Tirar `|| isEditing` dos setters e `&& !_viewModel.isEditing` do `enabled`. O `isEditing` fica (outros usos).
  - Montar o horário no `editPayload`.
  - No `_sendEdits`, ler `response.data?['startTime'] as String?` e repassar a `saveEditResult`, que grava o participante quando não for nulo.
- [ ] **Passo 4:** `flutter analyze` e `flutter test` (suíte inteira). Esperado: limpo e verde.
- [ ] **Passo 5: commit** `feat(mobile): edicao da avaliacao deixa ajustar a hora de inicio e de fim`

### Task 5: documentação (dentro da última tarefa, sem commit próprio se os arquivos forem ignorados)

- `CLAUDE.md` da raiz ("Editar dados do participante" e "Corrigir avaliação concluída"), `apps/backend/CLAUDE.md` (permissões dos dois endpoints, `revision` no `/times`) e `apps/mobile/simtc/CLAUDE.md` (⋮ do consultor; horário na edição; contrato: `startTime` na resposta do `/:id/edit`).
- Conferir com `git check-ignore` se esses arquivos são versionados. Se forem, commit `docs(repo): consultor edita participante e horario na edicao da avaliacao`.

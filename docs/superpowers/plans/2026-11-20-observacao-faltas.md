# Observação do instrutor nas faltas — Plano de Implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: usar superpowers:subagent-driven-development, uma task por vez, um commit por task, ledger/briefs/reports em `.superpowers/sdd/2026-11-20-observacao-faltas/`. Tasks 4 ∥ 5 ∥ 6 em paralelo via superpowers:dispatching-parallel-agents (depois da Task 3 commitada); 7 e 8 seguem a 6. Os passos usam checkbox (`- [ ]`). Sessão principal em **Opus**; não criar `.claude/agents/`; o modelo é escolhido no despacho. Só delegar quando compensa:
>
> | Task | Fase | Quem faz | Modelo |
> |---|---|---|---|
> | 1 — Linha de base | setup | Subagente | Haiku |
> | 2 — Contrato em `shared-types` | 0 | Sessão principal | Opus |
> | 3 — Schema + migration | A (parte 1) | Sessão principal (SQL) + Haiku (`migrate deploy`, `generate`) | Opus / Haiku |
> | 4 — Service + PDF + specs | A (parte 2) | Subagente implementador | Sonnet |
> | 5 — Drawer web | B | Subagente implementador | Sonnet |
> | 6 — Mobile: drift v7 + repositório | C | Subagente implementador (Sonnet) + **revisão em Opus** | Sonnet / Opus |
> | 7 — Mobile: viewmodel + seções | C | Subagente implementador | Sonnet |
> | 8 — Mobile: telas (checklist, resumo, resultado) | C | Subagente implementador | Sonnet |
> | 9 — Revisão final + Fase D | fecho | Revisor (Opus) + Haiku para rodar suítes | Opus / Haiku |
>
> Ordem: 1 → 2 → 3 → (4 ∥ 5 ∥ 6→7→8) → 9. Correções de revisão de 1–5 linhas e mensagens de commit: sessão principal.

**Goal:** O instrutor pode registrar uma observação opcional (até 500 caracteres) em cada falta marcada, no web e no app, e ela aparece no PDF do relatório de avaliação e na tela de resultado do app.

**Architecture:** Novo campo `observation` (texto, nullable) em `AssessmentItem`, enviado dentro de cada item do `POST /practical-assessments/sync`. O servidor normaliza (trim, `\r\n`→`\n`, vazio→`null`, trunca em 500, nunca recusa) e grava junto no `create` dos itens. O PDF renderiza o texto escapado. No mobile, coluna nova no drift (v7), `setObservation` no repositório e edição em bottom sheet gravando offline. A nota não muda.

**Tech Stack:** NestJS + Prisma + Handlebars (jest); Next.js + CSS Modules; Flutter + drift + provider; `@simtc/shared-types`.

**Spec:** `brainstorm-observacao-faltas.md` (raiz do repo). Fonte de verdade; executores leem as seções indicadas em cada task.

## Global Constraints

- **Código escrito uma vez:** sem protótipo, spike, script em `/tmp` nem versão provisória. Cada trecho nasce no arquivo e no lugar definitivos. Dúvida de API de lib (drift `addColumn`/`DoUpdate`, Handlebars) se resolve lendo o código-fonte/`.d.ts` do pacote. Testes escritos ficam no repo. Verificar (`type-check`, `jest`, `flutter analyze`, `flutter test`, `npm run start:dev`) é obrigatório e não é protótipo. Erro achado é corrigido no lugar, sem reescrever a feature.
- **O plano não traz a implementação pronta:** descreve arquivos, assinaturas, comportamento, bordas e critérios de teste. Exceções: contrato da Fase 0 e SQL da migration.
- **Árvore suja:** há arquivos não commitados de outras features (ex.: `brainstorm-*.md`, `prompt-*.md`, e possivelmente tipos de veículo, tópicos por curso, mobile). Nunca `git add -A`/`git add .`, nunca `git restore/checkout/stash`. Commitar só os arquivos desta feature: `git add <caminhos>` e `git commit -m "..." -- <caminhos>` (protege o commit quando tasks rodam em paralelo), conferindo `git diff --cached --stat`.
- **Banco:** nunca `prisma migrate reset`, `db push` nem `migrate dev`. Migration criada à mão em `apps/backend/prisma/migrations/20261120120000_add_assessment_item_observation/migration.sql` com `ALTER TABLE "AssessmentItem" ADD COLUMN "observation" TEXT;`, aplicada com `npm run prisma:migrate:deploy` e depois `npm run prisma:generate`.
- **Nome do campo é `observation`**, nunca `comment`: `InfractionNote.comment` é o texto fixo do catálogo (caixa amarela no app, `body` no PDF). Não misturar em código, tipos nem rótulos.
- **Regras do campo:** opcional; só existe em falta marcada; até 500 caracteres (`ASSESSMENT_OBSERVATION_MAX_LENGTH` no shared-types, `kAssessmentObservationMaxLength` no Dart); trim; vazio → `null`. **O servidor trunca acima de 500, nunca recusa a avaliação.** Trocar a nota (B↔PM↔M) **mantém** a observação. Desmarcar a falta **apaga** a observação, com confirmação se houver texto.
- **A nota não muda:** `applyScore`, `calculateCategoryScore` e `calculateOverallScore` ficam intocados.
- **PDF:** `{{ }}` escapado (nunca `{{{ }}}`), `white-space: pre-line`, rótulo "Observação do instrutor:", estilo distinto do `body-text`.
- **Aviso na UI (web e mobile):** "Esta observação aparece no relatório enviado ao cliente."
- **Mobile:** `schemaVersion` 6 → 7, `addColumn` dentro do `transaction()` existente do `onUpgrade`; **não alterar o `DoUpdate` do `mark()`**. Edição em bottom sheet, gravando no banco local na hora. `_buildInfractionRow` e `_buildWideInfractionRow` precisam da feature. Tokens `AppColors`/`AppTypography`/`AppIcons`; `app_contrast_test` continua passando.
- **Ordem de deploy:** backend + migration → web → APK novo (APK novo com backend antigo perde as observações em silêncio).
- Testes pré-existentes que já falham (bcrypt em `users`/`auth.service.spec.ts`, providers em `participants.service.spec.ts`) não são regressão: a Task 1 registra a linha de base e a Task 9 compara.
- Commits em português, sem acento, `tipo(escopo): descricao`, uma linha. Sem `Co-Authored-By` (regra do usuário).
- Texto ao usuário em português, com acento.

## Review Focus

1. Reavaliação (`deleteMany` + recriação na mesma transação) grava a observação nova e não deixa a antiga; item sem o campo vira `null` — testes na Task 4, Step 1.
2. `normalizeObservation` trunca em vez de recusar; tipos não-string não quebram o sync de um lote (os outros itens do `Promise.allSettled` seguem) — Task 4, Step 1.
3. PDF: texto com `<b>`, `&`, aspas e quebras de linha sai escapado e com as quebras preservadas — Task 4, Step 3.
4. Web: trocar B→PM preserva a observação; desmarcar com texto pede confirmação; textarea com `maxLength` e contador — Task 5 (sem runner no web: conferência manual no Step 4 + item obrigatório do revisor).
5. Mobile: migração 6→7 preserva itens; `mark()` mantém a observação; `unmark()` remove; `syncPayload` só envia `observation` quando não nula; travas `isConfirmed`/`isReleased`/`_busy` valem para `setObservation`; resultado lê `observation` **do item**, não de `infractionNote` — Tasks 6, 7 e 8.

---

## Estrutura de arquivos

| Arquivo | Responsabilidade | Task |
|---|---|---|
| `packages/shared-types/src/dtos/assessment.dto.ts`, `src/index.ts` | Constante + campo `observation` no item do sync | 2 |
| `apps/backend/prisma/schema.prisma`, `prisma/migrations/20261120120000_add_assessment_item_observation/migration.sql` | Coluna | 3 |
| `apps/backend/src/practical-assessments/practical-assessments.service.ts` | `normalizeObservation` + gravar nos 2 `items.create` | 4 |
| `apps/backend/src/certificates/certificates.service.ts`, `templates/assessment-report.html` | `buildScoreData` repassa `observation`; bloco + CSS `.instructor-note` | 4 |
| `apps/backend/test/practical-assessments.service.spec.ts`, `certificates.service.spec.ts` | Testes | 4 |
| `apps/web/src/features/training-sessions/assessment-drawer.tsx` + `.module.css` | UI da observação | 5 |
| `apps/mobile/simtc/lib/data/services/local/{tables,app_database}.dart` (+ `.g.dart` regenerado) | Coluna drift, v7 | 6 |
| `apps/mobile/simtc/lib/data/repositories/assessment_repository.dart` | `setObservation`, `syncPayload` | 6 |
| `apps/mobile/simtc/lib/ui/checklist/{checklist_sections,checklist_viewmodel}.dart` | `ChecklistInfraction.observation`, `setObservation`, confirmação | 7 |
| `apps/mobile/simtc/lib/ui/checklist/checklist_screen.dart` | Botão, `_InstructorObservation`, bottom sheet, diálogo, 2 layouts | 8 |
| `apps/mobile/simtc/lib/ui/summary/summary_screen.dart`, `lib/data/models/remote_assessment.dart`, `lib/ui/result/result_details.dart` | "· N obs.", parse e exibição no resultado | 8 |
| `apps/mobile/simtc/test/...` (repositório, `app_database_test`, viewmodel, `checklist_screen_test`, `result_details_test`) | Testes | 6, 7, 8 |

---

### Task 1: Linha de base (Haiku)

**Files:** Create `.superpowers/sdd/2026-11-20-observacao-faltas/baseline.md`

- [ ] **Step 1:** `apps/backend`: `npx jest` e `npm run type-check`; `apps/web`: `npm run type-check`; `apps/mobile/simtc`: `flutter analyze` e `flutter test`. Gravar em `baseline.md`, por comando, totais e a lista **nominal** de suítes/testes que falham (primeira linha do erro). Não consertar nada.
- [ ] **Step 2:** Devolver só o resumo. Sem commit de código (o `baseline.md` fica no ledger, fora do commit de feature).

### Task 2: Contrato compartilhado — Fase 0 (sessão principal)

**Files:** Modify `packages/shared-types/src/dtos/assessment.dto.ts`, `packages/shared-types/src/index.ts`

**Interfaces — Produces:** `ASSESSMENT_OBSERVATION_MAX_LENGTH = 500` (exportada pelo pacote); `SyncPracticalAssessmentDto.items[].observation?: string | null`.

- [ ] **Step 1:** Em `assessment.dto.ts`, exportar `export const ASSESSMENT_OBSERVATION_MAX_LENGTH = 500;` e acrescentar `observation?: string | null` (com doc "Observação do instrutor sobre esta falta. Sai no PDF do relatório.") ao item de `items`, exatamente como na seção 3 do brainstorm. Exportar a constante no `index.ts`.
- [ ] **Step 2:** `npm run build` em `packages/shared-types`. Esperado: sucesso.
- [ ] **Step 3:** `git add` dos dois arquivos → `git commit -m "feat(shared-types): contrato da observacao do instrutor nas faltas" -- <caminhos>`.

### Task 3: Schema e migration (Opus + Haiku)

**Files:** Modify `apps/backend/prisma/schema.prisma` (model `AssessmentItem`: `observation String?`); Create `apps/backend/prisma/migrations/20261120120000_add_assessment_item_observation/migration.sql`

- [ ] **Step 1 (Opus):** Acrescentar `observation String?` ao model e criar a migration com a única linha `ALTER TABLE "AssessmentItem" ADD COLUMN "observation" TEXT;`.
- [ ] **Step 2 (Haiku):** `npm run prisma:migrate:deploy` e `npm run prisma:generate` em `apps/backend`. Esperado: migration aplicada, client regenerado, `npm run type-check` sem erro novo. Se o Prisma acusar drift ou oferecer reset, **parar e reportar** (nunca aceitar reset).
- [ ] **Step 3:** Commit `feat(backend): coluna observation em AssessmentItem` com `schema.prisma` + pasta da migration (conferir `git diff --cached --stat`: sem outros hunks do `schema.prisma` de outras features; se houver, usar `git add -p`).

### Task 4: Backend — service, PDF e specs (Fase A, Sonnet)

**Files:**
- Modify: `apps/backend/src/practical-assessments/practical-assessments.service.ts` (`syncOne`), `apps/backend/src/certificates/certificates.service.ts` (`buildScoreData`), `apps/backend/src/certificates/templates/assessment-report.html`
- Test: `apps/backend/test/practical-assessments.service.spec.ts`, `apps/backend/test/certificates.service.spec.ts`

**Interfaces:**
- Consumes: Task 2 (DTO) e Task 3 (client Prisma com `observation`).
- Produces: `normalizeObservation(raw: unknown): string | null` (função pura, exportada do módulo do service ou do arquivo vizinho, para ser testável); infração do PDF passa a `{ order, title, body, observation: string | null }`.

- [ ] **Step 1: Testes do service (falham primeiro).** Em `practical-assessments.service.spec.ts`:
  - `normalizeObservation`: `null`/`undefined`/`42`/`{}` → `null`; `"   "` → `null`; `"  texto  "` → `"texto"`; `"a\r\nb"` → `"a\nb"`; string de 600 caracteres → string de 500 (não lança).
  - primeira avaliação: `create` dos itens recebe `{ infractionNoteId, observation: 'texto' }`.
  - reavaliação: item antigo com observação, DTO novo sem o campo → o `create` pós-`deleteMany` recebe `observation: null`.
  - lote com um item de `observation` não-string e outro válido: ambos sincronizam (não rejeita).
- [ ] **Step 2:** `npx jest practical-assessments` → FAIL.
- [ ] **Step 3:** Implementar `normalizeObservation` conforme seção 4.2 do brainstorm (ordem: não-string→null, normalizar `\r\n`, trim, vazio→null, truncar em `ASSESSMENT_OBSERVATION_MAX_LENGTH`) e gravar `observation: normalizeObservation(item.observation)` nos **dois** `items.create` de `syncOne`. `applyScore` intocado.
- [ ] **Step 4:** `npx jest practical-assessments` → PASS.
- [ ] **Step 5: Testes do PDF.** Em `certificates.service.spec.ts`, seguindo o padrão do spec (mock do render ou `(service as any).buildScoreData`): `buildScoreData` repassa `observation` da infração; sem observação → `null`; continua ordenando por `order`. Teste de render do template: texto `a <b>x</b> & "q"\nlinha2` aparece escapado (`&lt;b&gt;`, `&amp;`, `&quot;`) e sem `<b>` cru; e o bloco `.instructor-note` não aparece quando `observation` é `null`.
- [ ] **Step 6:** Implementar em `buildScoreData` (`observation: item.observation ?? null`, repassado também no `.map` final) e no template o bloco da seção 4.3 (`{{#if this.observation}}` … `{{this.observation}}`, **nunca** `{{{ }}}`), com CSS `.instructor-note`: `white-space: pre-line`, borda esquerda fina na cor da marca, fonte do `body-text` levemente menor ou itálico, `.instructor-note-label` em negrito.
- [ ] **Step 7:** `npx jest` e `npm run type-check` em `apps/backend`; subir `npm run start:dev` e conferir que inicia. Comparar com a linha de base: nenhuma falha nova.
- [ ] **Step 8:** Commit `feat(backend): grava observacao do instrutor e a exibe no relatorio de avaliacao` com os 5 arquivos (`-- <caminhos>`).

### Task 5: Web — drawer (Fase B, Sonnet)

**Files:** Modify `apps/web/src/features/training-sessions/assessment-drawer.tsx`, `assessment-drawer.module.css` (ou o `.module.css` do drawer)

**Interfaces:** Consumes `ASSESSMENT_OBSERVATION_MAX_LENGTH` e o campo `observation` do DTO (Task 2). Produces: `SelectedNote.observation?: string`; `setObservation(infractionId: string, text: string): void`.

- [ ] **Step 1:** `SelectedNote` ganha `observation?: string`. Em `toggleNote`: trocar de nota faz `next.set(id, { ...novo, observation: current?.observation })`; desmarcar com observação preenchida abre confirmação reutilizando o padrão de diálogo do drawer (o de `showCancelConfirm`, **não** `window.confirm`), texto "Remover a falta e a observação?"; desmarcar sem observação segue como hoje.
- [ ] **Step 2:** `setObservation(infractionId, text)` atualiza só o campo do item. Na linha da infração **selecionada**, abaixo de B/PM/M: sem texto e fechado → botão discreto "+ Adicionar observação"; aberto ou com texto → `<textarea maxLength={ASSESSMENT_OBSERVATION_MAX_LENGTH}>`, rótulo "Observação do instrutor", contador `n/500` e dica "Esta observação aparece no relatório enviado ao cliente."; infração não marcada: nada. CSS nos tokens existentes.
- [ ] **Step 3:** `handleConfirm` manda `observation: sel.observation?.trim() || undefined` em cada item. `AssessmentConfirmDialog`: mostrar "N observações" ao lado do total de faltas (só contador).
- [ ] **Step 4:** `npm run type-check` e lint em `apps/web`. Conferência manual (o web não tem runner): marcar B, escrever, trocar para PM (texto permanece), desmarcar (pede confirmação; cancelar mantém), confirmar e ver o payload com `observation`.
- [ ] **Step 5:** Commit `feat(web): observacao do instrutor por falta no lancamento da avaliacao` (`-- <caminhos>`).

### Task 6: Mobile — drift v7 e repositório (Fase C, Sonnet; revisão Opus)

**Files:** Modify `apps/mobile/simtc/lib/data/services/local/tables.dart`, `app_database.dart` (+ `app_database.g.dart` regenerado), `lib/data/repositories/assessment_repository.dart`; Test: `test/data/services/local/app_database_test.dart` (ou o caminho existente), teste do repositório existente em `test/data/repositories/`.

**Interfaces — Produces:** `const kAssessmentObservationMaxLength = 500;` (com comentário apontando `ASSESSMENT_OBSERVATION_MAX_LENGTH` do shared-types); coluna `LocalAssessmentItems.observation` (`TextColumn`, nullable); `Future<List<LocalAssessmentItem>> setObservation({required String localAssessmentId, required String infractionId, String? observation})` — mesmo tipo de retorno de `mark`/`unmark` (confirmar lendo o código).

- [ ] **Step 1: Testes (falham).**
  - migração 6→7 (padrão existente do `app_database_test`): item marcado antes da migração continua lá com `observation == null`.
  - repositório: `setObservation` grava com trim; vazio/whitespace → `null`; 600 caracteres → 500; sem item (infração desmarcada) → não faz nada e não lança; `mark()` trocando a nota **preserva** a observação; `unmark()` remove a linha (e a observação); `syncPayload` inclui `observation` só quando não nula.
- [ ] **Step 2:** Implementar: coluna em `tables.dart`; `schemaVersion` 7; `if (from < 7) await m.addColumn(localAssessmentItems, localAssessmentItems.observation);` dentro do `transaction()` do `onUpgrade`, com comentário no padrão dos outros passos; **não tocar o `DoUpdate` do `mark()`**. Implementar `setObservation` (normaliza, `update … where localAssessmentId & infractionId`, devolve `loadItems`) e o `if (item.observation != null) 'observation': item.observation` no `syncPayload`.
- [ ] **Step 3 (Haiku):** `dart run build_runner build --delete-conflicting-outputs`; devolver só erros.
- [ ] **Step 4:** `flutter analyze` e `flutter test test/data` → PASS.
- [ ] **Step 5:** Revisão em Opus desta task (migração + `mark`/`setObservation`) antes de seguir para a 7.
- [ ] **Step 6:** Commit `feat(mobile): coluna e repositorio da observacao do instrutor (drift v7)` (inclui o `.g.dart`).

### Task 7: Mobile — viewmodel e seções (Sonnet)

**Files:** Modify `apps/mobile/simtc/lib/ui/checklist/checklist_sections.dart`, `checklist_viewmodel.dart`; Test: `test/ui/checklist/checklist_viewmodel_test.dart` (e teste de `buildChecklistSections` se existir)

**Interfaces:** Consumes `AssessmentRepository.setObservation` (Task 6). Produces: `ChecklistInfraction.observation` (`String?`); `Future<void> ChecklistViewModel.setObservation(String infractionId, String text)`; `bool ChecklistViewModel.needsUnmarkConfirmation(String infractionId, String noteId)` (true quando o toque desmarcaria a nota atual e há observação).

- [ ] **Step 1: Testes (falham).** `setObservation` não grava com `isConfirmed`, `isReleased` ou `_busy`; erro do repositório liga `saveFailed` ("Não salvo") e sucesso o limpa (igual ao `toggleNote`); `needsUnmarkConfirmation` é true só ao tocar a nota **já marcada** com observação, false ao trocar de nota ou sem observação; `buildChecklistSections` preenche `observation` a partir do item local.
- [ ] **Step 2:** Implementar com as mesmas travas e tratamento de erro do `toggleNote` (`checklist_viewmodel.dart:562`). A regra fica no viewmodel; o diálogo, na tela (Task 8).
- [ ] **Step 3:** `flutter analyze` + `flutter test test/ui/checklist` → PASS.
- [ ] **Step 4:** Commit `feat(mobile): viewmodel da observacao do instrutor no checklist`.

### Task 8: Mobile — telas (Sonnet)

**Files:** Modify `lib/ui/checklist/checklist_screen.dart` (`_buildInfractionRow`:960, `_buildWideInfractionRow`:1006, `_NoteComment`:1249), `lib/ui/summary/summary_screen.dart`, `lib/data/models/remote_assessment.dart`, `lib/ui/result/result_details.dart` (+ `AppIcons` se faltar ícone); Test: `test/ui/checklist/checklist_screen_test.dart`, `test/ui/result/result_details_test.dart` (e teste do resumo, se existir)

**Interfaces:** Consumes `ChecklistInfraction.observation`, `ChecklistViewModel.setObservation`, `needsUnmarkConfirmation` (Task 7). Produces: widget privado `_InstructorObservation` (visual distinto da caixa amarela do `_NoteComment`); `RemoteAssessmentItem.observation` (`String?`, lido de `json['observation']` **do item**).

- [ ] **Step 1: Testes (falham).** Checklist: botão "Adicionar observação" só aparece com a falta marcada; bottom sheet salva (chama `setObservation`), "Remover" só com texto existente; avaliação confirmada/liberada mostra `_InstructorObservation` sem ação de toque; desmarcar com observação abre o diálogo e só desmarca após confirmar; os mesmos comportamentos no layout de tablet. Resultado: `RemoteAssessmentItem.fromJson` lê `observation` do item (e `null` quando ausente, sem confundir com `infractionNote.comment`).
- [ ] **Step 2:** Implementar nos **dois** layouts, abaixo do `_NoteComment`: sem observação → `TextButton.icon` "Adicionar observação"; com observação → `_InstructorObservation` (rótulo "Observação do instrutor"; toque abre a edição, exceto confirmada/liberada). Bottom sheet: título "Observação — item {order}", `TextField` multilinha com `autofocus`, `maxLength: kAssessmentObservationMaxLength` com contador, dica "Esta observação aparece no relatório enviado ao cliente.", botões Salvar / Remover (só se houver texto) / fechar; grava local na hora. Diálogo "Remover a falta e a observação?" antes de `toggleNote` quando `needsUnmarkConfirmation`. Só `AppColors`/`AppTypography`/`AppIcons`.
- [ ] **Step 3:** Resumo: "· N obs." na linha do tópico quando houver. Resultado: `RemoteAssessmentItem` + `result_details.dart` mostram a observação abaixo do `comment` com o mesmo estilo.
- [ ] **Step 4:** `flutter analyze`, `flutter test` (inclui `app_contrast_test`) → sem falha nova em relação à linha de base.
- [ ] **Step 5:** Commit `feat(mobile): editar e exibir observacao do instrutor no checklist, resumo e resultado`.

### Task 9: Revisão final e verificação — Fase D (Opus + Haiku)

- [ ] **Step 1 (Haiku):** Rodar todas as suítes da Task 1 e devolver só as falhas; comparar com `baseline.md`. `git diff --stat` do intervalo de commits da feature; conferir que nenhum arquivo de outra feature entrou.
- [ ] **Step 2:** `superpowers:requesting-code-review` com revisor Opus, sem acesso ao raciocínio do implementador, contra o brainstorm e o Review Focus (item 4 — web — obrigatório, pois não há runner).
- [ ] **Step 3:** `superpowers:verification-before-completion`. Fase D manual (usuário): (1) Web: avaliar com 2 observações (uma com quebra de linha e `<b>teste</b>`), trocar a nota de uma, desmarcar outra (confirmação), confirmar. (2) App em device físico: avaliar offline com observação, matar o app, reabrir (observação permanece), voltar a rede, sincronizar. (3) Gerar o relatório dos dois participantes e conferir o PDF (texto escapado, quebras preservadas). (4) Abrir o resultado no app e ver a observação.
- [ ] **Step 4:** Registrar: **ordem de deploy** backend + migration → web → APK novo; e que a migration também deve ser aplicada no Supabase de produção se o corte dev→prod já tiver acontecido.

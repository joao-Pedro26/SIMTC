# Brainstorm — Observação do instrutor no lançamento das faltas

> 20/11/2026. Pedido do tio: "uma opção no lançamento das faltas para que o instrutor possa ter uma opção para fazer alguma observação caso seja preciso."
> Mexe em backend, web e mobile (e no PDF do relatório de avaliação).

---

## 1. Decisões confirmadas

| # | Decisão | Escolha |
|---|---------|---------|
| D1 | Onde a observação fica | **Por falta marcada.** Só existe depois que o instrutor marca B/PM/M naquela infração. Uma observação por falta. |
| D2 | Sai no PDF? | **Sim.** Aparece no relatório de avaliação (que vai para o cliente/participante), logo abaixo do texto da infração. |
| D3 | Obrigatória? | **Não.** É opcional, inclusive para nota M. |
| D4 | Tamanho | Texto livre, **até 500 caracteres**, quebras de linha permitidas. |
| D5 | Afeta a nota? | **Não.** O cálculo (`calculateCategoryScore` / `calculateOverallScore`) não muda. |

Decorrências (propostas neste brainstorm; dá para mudar antes de implementar):

- **Trocar a nota mantém a observação.** Se o instrutor marcou PM, escreveu a observação e depois trocou para M, a observação continua. No mobile isso já sai de graça: o `mark()` faz upsert e só atualiza `infractionNoteId`.
- **Desmarcar apaga a observação.** A falta deixa de existir, então a observação vai junto. Se houver texto, pedir confirmação antes ("Remover a falta e a observação?"). Se o campo estiver vazio, desmarca direto, como hoje.
- **Aviso fixo no campo:** "Esta observação aparece no relatório enviado ao cliente." O instrutor precisa saber que o texto é público.
- **Nome do campo: `observation`, não `comment`.** `InfractionNote.comment` já existe: é o texto fixo do catálogo que sai no PDF e aparece na caixa amarela do app (`_NoteComment`). São coisas diferentes e não podem se confundir no código nem na tela.

---

## 2. Como funciona hoje (o que o código mostra)

- **Banco:** `AssessmentItem { id, assessmentId, infractionNoteId }`. A linha só existe quando uma nota é marcada. Não há texto livre.
- **Sync:** `POST /practical-assessments/sync` recebe `SyncPracticalAssessmentDto[]` (interface em `packages/shared-types/src/dtos/assessment.dto.ts`). Como é **array de interface**, o `ValidationPipe` (whitelist) não valida nada aqui, então a validação do campo novo tem que ser feita à mão no service.
- **Reavaliação:** `syncOne` faz `deleteMany` dos itens e recria tudo a partir do DTO, dentro de uma transação. Para o campo novo basta gravar junto no `create`.
- **PDF:** `CertificatesService.buildScoreData()` monta `topicSections[].infractions[] = { title, body }` (`body = note.comment`), e o template `certificates/templates/assessment-report.html` renderiza `{{this.title}}` + `{{this.body}}`.
- **Web:** `apps/web/src/features/training-sessions/assessment-drawer.tsx` guarda `selections: Map<infractionId, SelectedNote>` em memória. Hoje trocar de nota **substitui o objeto inteiro** (`next.set(...)`), então é preciso preservar a observação explicitamente.
- **Mobile:** drift `LocalAssessmentItems` (schema v6), `AssessmentRepository.mark/unmark/syncPayload`, `ChecklistViewModel.toggleNote`, linha da infração em `checklist_screen.dart` (`_buildInfractionRow` e `_buildWideInfractionRow` para tablet), `RemoteAssessmentItem` para a tela de resultado.

---

## 3. Contrato (Fase 0, `packages/shared-types`)

```ts
// dtos/assessment.dto.ts
export const ASSESSMENT_OBSERVATION_MAX_LENGTH = 500;

export interface SyncPracticalAssessmentDto {
  // ...igual
  items: {
    infractionNoteId: string;
    /** Observação do instrutor sobre esta falta. Sai no PDF do relatório. */
    observation?: string | null;
  }[];
}
```

Exportar a constante no `index.ts`. O mobile não importa shared-types: lá a constante é repetida (`kAssessmentObservationMaxLength = 500`), com um comentário apontando a origem.

---

## 4. Backend

### 4.1 Schema + migration

```prisma
model AssessmentItem {
  id               String  @id @default(cuid())
  assessmentId     String
  infractionNoteId String
  observation      String?   // texto livre do instrutor — sai no PDF
  ...
}
```

Migration `20261120120000_add_assessment_item_observation`:

```sql
ALTER TABLE "AssessmentItem" ADD COLUMN "observation" TEXT;
```

Cuidados (ver memória de drift):

- **Nunca** `migrate reset` nem `db push`. Escrever o SQL à mão na pasta da migration e aplicar com `prisma migrate deploy`, depois `prisma generate`. Não usar `migrate dev`, que pode detectar drift e oferecer reset.
- **Migração dev→prod do Supabase ainda pendente** (corte na VPS). Se a migration for aplicada no dev antes de refazer o dump, ela vai junto no dump. Se o corte acontecer antes, rodar `migrate deploy` também no prod.

### 4.2 `PracticalAssessmentsService.syncOne`

- Helper puro `normalizeObservation(raw: unknown): string | null`:
  - não-string, `null` ou `undefined` → `null`;
  - `trim()`; vazio → `null`;
  - normalizar `\r\n` → `\n`;
  - **mais de 500 caracteres: truncar, não recusar.** A avaliação pode ter sido feita offline e enviada horas depois. Recusar por tamanho faria a avaliação de campo se perder (mesmo raciocínio da Fase 8D-1). O cliente já bloqueia em 500, então o truncamento no servidor é só defesa.
- Nos dois `items.create` (reavaliação e primeira avaliação): `{ infractionNoteId, observation: normalizeObservation(item.observation) }`.
- `applyScore` não muda.
- Os `include` de `findOne` e `findByParticipant` já devolvem os campos escalares do item, então `observation` vem automaticamente. O mobile lê isso na tela de resultado.
- **Compatibilidade:** APK antigo não manda o campo → `null`. App novo falando com backend antigo: o campo seria ignorado e as observações se perderiam. Por isso, **subir o backend antes de distribuir o APK novo**.

### 4.3 PDF (`certificates.service.ts` + `assessment-report.html`)

- `buildScoreData`: a infração passa a ser `{ order, title, body, observation }` com `observation: item.observation ?? null`, e o `.map` final repassa `observation`.
- Template, depois do `body`:

```hbs
{{#if this.observation}}
<div class="instructor-note">
  <span class="instructor-note-label">Observação do instrutor:</span>
  {{this.observation}}
</div>
{{/if}}
```

- Usar `{{ }}` (escapado) e **nunca `{{{ }}}`**: o texto é livre e não pode injetar HTML no PDF.
- CSS `.instructor-note`: `white-space: pre-line` (respeita as quebras de linha), borda à esquerda fina na cor da marca, fonte igual à do `body-text`, levemente menor ou em itálico. O texto flui dentro de `.content-flow` e o `min-height` da página já aguenta conteúdo maior (ver comentário no topo do template).
- Relatórios já gerados não mudam. Para avaliações refeitas, o ADMIN gera de novo como hoje.

### 4.4 Testes (backend)

Os testes ficam em `apps/backend/test/` (jest `testMatch: test/**/*.spec.ts`). Estender os specs que já existem:

- `test/practical-assessments.service.spec.ts`: a primeira avaliação grava `observation`; a reavaliação substitui (item antigo com observação → novo sem → `null`); item sem o campo → `null`; casos do `normalizeObservation` (null/undefined/número → null; `"  "` → null; trim; `\r\n`; 600 caracteres → 500).
- `test/certificates.service.spec.ts` (hoje não cobre `buildScoreData`, que é `private`; testar pelo dado que chega ao template, seguindo como o spec já moca o render, ou por `(service as any).buildScoreData` se o spec já usar esse padrão): `buildScoreData` repassa a observação da infração; sem observação → `null`; continua ordenando por `order`.

---

## 5. Web (`assessment-drawer.tsx`)

- `SelectedNote` ganha `observation?: string`.
- `toggleNote`:
  - **trocar de nota:** `next.set(id, { ...novo, observation: current?.observation })`;
  - **desmarcar com observação preenchida:** pedir confirmação. Usar o mesmo padrão de diálogo já usado no drawer (o `showCancelConfirm`), e não `window.confirm`;
  - desmarcar sem observação: como hoje.
- `setObservation(infractionId, text)` atualiza só o campo do item.
- **UI**, na linha da infração selecionada, abaixo dos botões B/PM/M:
  - sem observação: link/botão discreto "+ Adicionar observação";
  - aberto ou com texto: `<textarea maxLength={ASSESSMENT_OBSERVATION_MAX_LENGTH}>` com contador `123/500`, rótulo "Observação do instrutor" e a dica "Aparece no relatório enviado ao cliente.";
  - infração não marcada: nada aparece.
- `handleConfirm`: `items` passa a mandar `observation: sel.observation?.trim() || undefined`.
- `AssessmentConfirmDialog`: opcional, mostrar "N observações" ao lado do total de faltas. O diálogo hoje só mostra notas por tópico, então isso é só um contador.
- CSS no `.module.css` do drawer, seguindo os tokens existentes.

---

## 6. Mobile (Flutter, `apps/mobile/simtc`)

### 6.1 Banco local (drift)

- `LocalAssessmentItems.observation` → `TextColumn get observation => text().nullable()();`
- `schemaVersion` 6 → **7**; no `onUpgrade`, dentro do `transaction()` que já existe: `if (from < 7) await m.addColumn(localAssessmentItems, localAssessmentItems.observation);` com comentário no padrão dos outros passos.
- Rodar `build_runner` (o `.g.dart` muda).
- Teste de migração 6 → 7 em `test/data/services/local/app_database_test.dart`, seguindo o padrão existente: item marcado antes da migração continua lá, com `observation == null`.

### 6.2 `AssessmentRepository`

- `mark()`: **não mexer no `DoUpdate`**. Ele só atualiza `infractionNoteId`/`updatedAt`, então trocar a nota preserva a observação. Cobrir com teste.
- `unmark()`: apaga a linha → a observação vai junto (comportamento desejado).
- Novo `setObservation({localAssessmentId, infractionId, String? observation})`: normaliza (trim, vazio → null, corta em 500), faz `update ... where localAssessmentId & infractionId` e devolve `loadItems(...)` (mesmo contrato do `mark`/`unmark`). Se não houver item (infração desmarcada nesse meio-tempo), não faz nada.
- `syncPayload()`: `{'infractionNoteId': ..., if (item.observation != null) 'observation': item.observation}`.

### 6.3 `ChecklistViewModel` / `checklist_sections.dart`

- `ChecklistInfraction` ganha `observation` (String?), preenchido em `buildChecklistSections` a partir do item local.
- `setObservation(infractionId, text)`: mesmas travas do `toggleNote` (`isConfirmed`, `isReleased`, `_busy`), mesmo tratamento de erro (`_saveFailed` + "Não salvo").
- `toggleNote` para desmarcar quando há observação: o viewmodel expõe `needsUnmarkConfirmation(infractionId, noteId)` (ou similar). A tela pergunta e só então chama o `toggleNote`. A regra fica no viewmodel e o diálogo fica na tela.

### 6.4 Tela do checklist (`checklist_screen.dart`)

- Em `_buildInfractionRow` **e** `_buildWideInfractionRow`, abaixo do `_NoteComment` (caixa amarela do catálogo):
  - infração marcada, sem observação: `TextButton.icon` "Adicionar observação" (ícone de lápis/nota);
  - com observação: novo widget `_InstructorObservation`, visualmente **diferente** da caixa amarela (fundo neutro ou da cor da marca, rótulo "Observação do instrutor"), mostrando o texto. Tocar abre a edição;
  - avaliação confirmada ou liberada: o widget aparece, mas só para leitura (sem toque).
- **Edição em bottom sheet** (melhor que um `TextField` inline numa lista longa, por causa do teclado e do scroll):
  - título "Observação — item {order}", `TextField` multilinha com `autofocus`, `maxLength: 500` com contador, dica "Aparece no relatório enviado ao cliente.";
  - botões **Salvar**, **Remover** (só se já existir texto) e fechar;
  - grava no banco local na hora (offline, como as marcações).
- Diálogo de confirmação ao desmarcar uma falta que tem observação.
- Ícone novo em `AppIcons`, se preciso; cores e tipografia nos tokens (`AppColors`/`AppTypography`), respeitando o teste de contraste (`app_contrast_test.dart`).

### 6.5 Resumo e resultado

- **Resumo (Confirmar):** hoje mostra contagem por tópico. Acrescentar "· N obs." na linha do tópico quando houver. É opcional e barato.
- **Resultado** (`RemoteAssessmentItem` + `result_details.dart` + `result_screen.dart`): ler `json['observation']` **do item** (não de dentro de `infractionNote`) e mostrar abaixo do `comment` com o mesmo estilo `_InstructorObservation` (ou um equivalente em texto).

### 6.6 Testes (mobile)

`assessment_repository_test` (setObservation, preservação ao trocar a nota, remoção ao desmarcar, payload com/sem observation), `checklist_viewmodel_test` (travas, erro de gravação, confirmação ao desmarcar), `checklist_screen_test` (botão aparece só com marcação, bottom sheet salva, só leitura quando confirmada, layout de tablet), `result_details_test` (parse do campo), `app_database_test` (migração).

---

## 7. Fases e paralelismo

| Fase | Escopo | Depende de |
|------|--------|------------|
| 0 | Contrato em `shared-types` + build do pacote | — |
| A | Backend: schema, migration (SQL à mão + `migrate deploy` + `generate`), service, PDF, testes | 0 |
| B | Web: drawer | 0 |
| C | Mobile: drift v7, repositório, viewmodel, telas, resultado, testes, `build_runner` | 0 (contrato JSON) |
| D | Verificação ponta a ponta: avaliar no web e no app com observação → gerar o PDF → conferir o texto escapado e as quebras de linha | A, B, C |

A, B e C mexem em arquivos disjuntos e podem rodar em paralelo depois da Fase 0.

**Ordem de deploy:** backend (com a migration) → web → APK novo.

---

## 8. Fora do escopo / para perguntar ao tio depois

- Frases prontas ("Não sinalizou", "Corrigiu após orientação"...) como atalhos. Dá para adicionar depois sem mudar o modelo.
- Observação geral da avaliação (fora de uma falta específica): ficou de fora por decisão (D1).
- Foto anexada à falta.
- Esconder a observação do PDF caso a caso. Hoje toda observação sai no PDF (D2).
- Mostrar a observação no portal do CLIENT fora do PDF: o cliente já a vê pelo PDF.

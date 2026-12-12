# Visualizar a avaliação prática — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:subagent-driven-development (implementadores em **haiku**, revisão em **sonnet**) ou superpowers:executing-plans. Passos com checkbox (`- [ ]`).
> **Proibido** `git restore`, `git checkout -- <arquivo>`, `git stash` e `git add -A`/`git add .`: há trabalho não commitado de outras features na árvore. Compare o `git status` inteiro com a linha de base depois de cada tarefa.

**Objetivo:** no Gerenciar Sessão de um treinamento concluído, abrir a avaliação prática de um participante na tela do avaliador, só para leitura.

**Arquitetura:** o backend passa a devolver o nome do consultor em `GET /practical-assessments/by-participant/:id`. O `AssessmentDrawer` ganha a prop `readOnly`, que carrega a avaliação salva e trava a edição. O `SessionManagementDrawer` abre esse modo ao clicar na linha do participante.

**Stack:** NestJS + Prisma + Jest (backend); Next.js + CSS Modules (web, sem testes automatizados).

**Spec:** `docs/superpowers/specs/2026-11-22-visualizar-avaliacao-design.md`

## Restrições globais

- Textos da interface em português, com acentos.
- Commits: `<tipo>(<escopo>): <mensagem>`, uma linha, minúsculas, sem ponto, **sem `Co-Authored-By`**. Ordem: backend → web.
- Contrato com o app: o app Android usa `by-participant` (`apps/mobile/simtc/lib/data/repositories/participant_repository.dart:296`). Só **acrescentar** campos, nunca mudar nem tirar.
- A nota geral mostrada é a **salva** (`assessment.score`), não um recálculo.
- O fluxo de avaliar (sem `readOnly`) não muda de comportamento.

## Arquivos com trabalho não commitado (feature "data e horários da avaliação")

`practical-assessments.service.ts`, `practical-assessments.service.spec.ts`, `assessment-drawer.tsx` e `session-management-drawer.tsx` já têm alterações de outra feature, ainda não commitadas. **Essa feature precisa ser commitada antes dos commits deste plano**, senão os dois trabalhos vão misturados no mesmo commit. Se, na hora de commitar, ela ainda não estiver commitada: pare e pergunte ao João.

## Pontos de atenção na revisão

1. **Clique no seletor de tipo dentro da linha clicável.** O admin vê o `<select>` de tipo de participação em toda linha. Clicar ou usar o teclado nele não pode abrir a avaliação (precisa de `stopPropagation`).
2. **Falta salva num tópico que não está mais vinculado ao curso:** o tópico aparece na lista lateral, e a falta não some.
3. **Avaliação que não vem** (404, `null` ou erro de rede): a tela mostra uma mensagem de erro, sem ficar carregando para sempre e sem quebrar.
4. **Avaliação sem `endTime` ou com o consultor removido** (`consultant: null`): a linha de cabeçalho mostra só o início e "Consultor removido".
5. **ESC, X e "Fechar" no modo leitura** fecham direto, sem o diálogo "Cancelar avaliação?". No modo avaliar, o ESC continua pedindo confirmação.

---

### Task 1: backend devolve quem avaliou

**Arquivos:**
- Modificar: `apps/backend/src/practical-assessments/practical-assessments.service.ts` (`findByParticipant`, ~linha 285)
- Testar: `apps/backend/test/practical-assessments.service.spec.ts` (novo `describe` depois de `PracticalAssessmentsService.findOne (Fase 8D-1)`, ~linha 788)
- Modificar: `apps/backend/CLAUDE.md` (seção PracticalAssessments)

**Interfaces:**
- Produz: a resposta de `GET /practical-assessments/by-participant/:id` ganha `consultant: { id: string; name: string } | null`, ao lado de `items` (que continua igual).

- [ ] **Passo 1: escrever o teste que falha**

```ts
describe('PracticalAssessmentsService.findByParticipant', () => {
  it('inclui o nome de quem avaliou, sem tirar os itens', async () => {
    const findUnique = jest.fn().mockResolvedValue(null);
    const service = new PracticalAssessmentsService(
      { practicalAssessment: { findUnique } } as unknown as PrismaService,
    );

    await service.findByParticipant('tp-1');

    const args = findUnique.mock.calls[0][0];
    expect(args.where).toEqual({ trainingParticipantId: 'tp-1' });
    expect(args.include.consultant).toEqual({ select: { id: true, name: true } });
    expect(args.include.items).toEqual({
      include: { infractionNote: { include: { infraction: { include: { category: true } } } } },
    });
  });
});
```

- [ ] **Passo 2: rodar e ver falhar**

Rodar (em `apps/backend`): `npx jest test/practical-assessments.service.spec.ts -t "findByParticipant"`
Esperado: FALHA (`args.include.consultant` é `undefined`).

- [ ] **Passo 3: implementar.** No `include` de `findByParticipant`, acrescentar `consultant: { select: { id: true, name: true } }`.

- [ ] **Passo 4: rodar os testes e o tipo**

Rodar (em `apps/backend`): `npx jest test/practical-assessments.service.spec.ts` e `npm run type-check`
Esperado: todos passam, sem erro de tipo.

- [ ] **Passo 5: atualizar o `apps/backend/CLAUDE.md`.** Na seção PracticalAssessments, acrescentar: `✅ (2026-11-22) GET by-participant/:id devolve também consultant { id, name } (quem avaliou; null se removido). Usado pela visualização da avaliação no Gerenciar Sessão.`

- [ ] **Passo 6: commit** (veja o aviso sobre os arquivos com trabalho não commitado)

```bash
git add apps/backend/src/practical-assessments/practical-assessments.service.ts apps/backend/test/practical-assessments.service.spec.ts apps/backend/CLAUDE.md
git commit -m "feat(backend): devolve quem avaliou na avaliacao por participante"
```

---

### Task 2: modo leitura da avaliação no web

**Arquivos:**
- Criar: `apps/web/src/features/training-sessions/saved-assessment.ts`
- Modificar: `apps/web/src/features/training-sessions/assessment-drawer.tsx`
- Modificar: `apps/web/src/features/training-sessions/assessment-drawer.module.css`
- Modificar: `apps/web/src/features/training-sessions/session-management-drawer.tsx` e `session-management-drawer.module.css`
- Modificar: `apps/web/CLAUDE.md`

**Interfaces:**
- Consome: a resposta da Tarefa 1.
- Produz, em `saved-assessment.ts`:

```ts
export interface SavedAssessmentItem {
  id: string
  observation: string | null
  infractionNote: {
    id: string
    noteType: 'B' | 'PM' | 'M'
    deduction: number
    infraction: { id: string; categoryId: string }
  }
}
export interface SavedAssessment {
  id: string
  score: number | null
  date: string
  startTime: string
  endTime: string | null
  consultant: { id: string; name: string } | null
  items: SavedAssessmentItem[]
}
/** Uma entrada por infração: chave = infraction.id; categoryId = infraction.categoryId. */
export function selectionsFromSaved(items: SavedAssessmentItem[]): Map<string, SelectedNote>
/** Tópicos do curso (regra de `categoriesForCourse`) + os que têm falta salva e não estão nessa lista, nessa ordem. */
export function categoriesForReview<C extends { id: string; courseIds?: string[] }>(
  all: C[], courseId: string, items: SavedAssessmentItem[],
): C[]
```

Para os tipos serem compartilhados, `SelectedNote` e `categoriesForCourse` saem do `assessment-drawer.tsx` e passam para `saved-assessment.ts`, exportados. O drawer passa a importá-los de lá.

- [ ] **Passo 1: criar `saved-assessment.ts`** com os tipos e as duas funções acima.

- [ ] **Passo 2: `AssessmentDrawer` com a prop `readOnly?: boolean`** (padrão `false`). Com `readOnly`:
  - **Ao abrir:** busca em paralelo `/assessment-categories` e `/practical-assessments/by-participant/${trainingParticipantId}`. Usa `categoriesForReview` para montar os tópicos e `selectionsFromSaved` para as seleções. Não marca `startTimeRef`.
  - **Erro de carga:** se a avaliação vier `null` ou a busca falhar, mostra o `errorState` com "Não foi possível carregar a avaliação."
  - **Título:** `Avaliação — {participantName}`. Abaixo dele, uma linha (classe nova `.modalSubtitle`) no formato `Avaliado por {consultant?.name ?? 'Consultor removido'} · {dd/mm/aaaa}, {início}–{fim}`, com os valores de `assessmentTimesFromSaved`. Sem `end`, mostra só o início.
  - **Botões B/PM/M:** `disabled`, sem `onClick`.
  - **Observação:** sem textarea, contador nem "+ Adicionar observação". Se houver texto, mostra o rótulo "Observação do instrutor" e o texto num `<p className={styles.observationText}>`, com quebras de linha preservadas (`white-space: pre-wrap`).
  - **Rodapé:** as notas por tópico continuam recalculadas como hoje. "Geral" mostra `saved.score` (cai no recálculo só se vier `null`), seguido do rótulo de `getApprovalLabel` daquela nota. Um único botão "Fechar" (`styles.cancelBtn`) chama `onClose`.
  - **Fechar:** X, "Fechar" e ESC chamam `onClose` direto, sem o diálogo "Cancelar avaliação?".
  - **Reset ao fechar:** o efeito que zera o estado também limpa a avaliação carregada.

- [ ] **Passo 3: CSS em `assessment-drawer.module.css`.**
  - Os três `:hover` de `.noteBtnB`, `.noteBtnPM` e `.noteBtnM` passam a ser `:hover:not(:disabled)`.
  - `.noteBtn:disabled` com `cursor: default`, e `.noteBtn:disabled:not(.noteBtnSelected)` com `opacity: 0.4`.
  - Classes novas: `.modalSubtitle` (texto pequeno, cor `--text-muted`) e `.observationText`.

- [ ] **Passo 4: `SessionManagementDrawer` abre o modo leitura.**
  - Estado novo: `reviewParticipant: BackendParticipant | null`.
  - Uma linha é clicável quando `session.status === 'CONCLUIDO' && p.participationType !== 'SOMENTE_TEORICA' && p.assessment != null`. Nesse caso, a linha ganha:
    - a classe nova `.participantRowClickable` (cursor pointer, fundo no hover, contorno no `:focus-visible`);
    - `role="button"`, `tabIndex={0}` e `aria-label={\`Ver avaliação de ${nome}\`}`;
    - `onClick` e `onKeyDown` (Enter ou espaço, com `preventDefault`), que fazem `setReviewParticipant(p)`;
    - um ícone `Eye` (lucide, tamanho 15) no fim de `.participantRight`.
  - O `<select>` de tipo recebe `onClick` e `onKeyDown` com `e.stopPropagation()`.
  - Renderiza um segundo `<AssessmentDrawer readOnly open ...>` para o `reviewParticipant`, com `participantName`, `trainingParticipantId` e `courseId` dele. `onClose` e `onSaved` fazem `setReviewParticipant(null)`.

- [ ] **Passo 5: atualizar o `apps/web/CLAUDE.md`.** Embaixo do item de data e horários, acrescentar: `- Visualizar a avaliação: no Gerenciar Sessão de um treinamento CONCLUIDO, clicar no participante com avaliação abre o AssessmentDrawer com readOnly (dados de GET /practical-assessments/by-participant/:id; nota geral = a salva). Helpers em features/training-sessions/saved-assessment.ts.`

- [ ] **Passo 6: verificar** (em `apps/web`): `npm run type-check`, `npm run lint` e `npm run build`
Esperado: os três sem erro.

- [ ] **Passo 7: conferência manual pelo João** (`npm run dev:backend` e `npm run dev:web`), uma vez como admin e uma como consultor:
  - Num treinamento concluído, clicar num aprovado e num não recomendado: as faltas aparecem marcadas, as observações aparecem como texto, a nota geral bate com a da aba Participantes, e o cabeçalho mostra o consultor e os horários.
  - Participante só de teoria não abre nada.
  - Como admin, mexer no seletor de tipo não abre a avaliação.
  - ESC fecha direto.
  - Num treinamento em andamento, o "Avaliar" continua como antes (com o diálogo de cancelar).

- [ ] **Passo 8: commit** (veja o aviso sobre os arquivos com trabalho não commitado)

```bash
git add apps/web/src/features/training-sessions/saved-assessment.ts apps/web/src/features/training-sessions/assessment-drawer.tsx apps/web/src/features/training-sessions/assessment-drawer.module.css apps/web/src/features/training-sessions/session-management-drawer.tsx apps/web/src/features/training-sessions/session-management-drawer.module.css apps/web/CLAUDE.md
git commit -m "feat(web): visualiza a avaliacao do participante no gerenciar sessao de treinamento concluido"
```

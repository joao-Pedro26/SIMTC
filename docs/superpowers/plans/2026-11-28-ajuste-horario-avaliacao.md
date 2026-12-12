# Ajuste do horário da avaliação ao finalizar — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: use superpowers:subagent-driven-development (recomendado) ou superpowers:executing-plans para executar este plano tarefa por tarefa. Os passos usam checkbox (`- [ ]`). Implementadores: **haiku** (Task 1) e **sonnet** (Task 2); revisão final em **opus**. Proibido `git restore`/`git checkout -- `/`git stash`/`git reset`/`git clean`: há arquivos soltos no repositório que não são seus — compare o `git status` inteiro com a linha de base depois de cada subagente.

**Objetivo:** na tela 1.6 "Conferir e finalizar", o consultor ajusta a hora de início e de fim da avaliação antes de confirmar; o "Confirmar" grava os horários ajustados.

**Arquitetura:** só o app. O `SummaryViewModel` guarda início e fim em memória (valores iniciais de hoje), valida e passa os dois ao `AssessmentRepository.confirm`, que passa a aceitar `startTime`. A tela ganha dois campos só leitura que abrem o `showTimePicker`, dentro de `_buildActions` (assim aparecem no rodapé e na coluna do tablet em paisagem).

**Stack:** Flutter 3.41 / Dart 3.11, Drift, provider, flutter_test.

**Spec:** `docs/superpowers/specs/2026-11-28-ajuste-horario-avaliacao-design.md`

## Restrições globais

- Data não é editável. Backend e web não mudam.
- Textos exatos: rótulos `Início` e `Fim`; dica `Ajuste se a avaliação começou ou terminou em outro horário: é o que sai no relatório.`; erros `A hora de término precisa ser depois da hora de início.` e `A hora de término não pode ser depois de agora.`
- Ajustar troca só hora e minuto, mantém o dia de cada horário, zera segundos e milissegundos. Sem ajuste, o valor original segue intacto.
- Nada é gravado antes do "Confirmar" (o `startTime` do rascunho entra na regra de "uma avaliação por vez").
- Seletor em 24h.
- Commits: uma linha, português, sem acento nesta sequência, sem corpo, **sem `Co-Authored-By`**.

## Foco da revisão

1. Virada da meia-noite: início ontem 23:50, tela aberta hoje 00:10; ajustar o fim para 00:05 fica hoje 00:05 e é válido → teste na Task 1.
2. Fim ajustado para o minuto atual é válido: `now` = 08:31:45, fim 08:31 → sem erro → teste na Task 1.
3. Mexer no início e sair sem confirmar não muda o `startTime` do rascunho no banco → teste na Task 1.
4. Sem mexer em nada, o "Confirmar" grava o início original (com segundos) e o fim = hora em que a tela abriu → teste existente continua passando (Task 1).
5. Tablet em paisagem: os campos aparecem junto do "Confirmar" do fim da coluna → teste na Task 2.

---

### Task 1: início e fim ajustáveis no viewmodel e no confirm

**Arquivos (relativos a `apps/mobile/simtc`):**
- Modificar: `lib/data/repositories/assessment_repository.dart` (`confirm`, ~linha 327), `lib/ui/summary/summary_viewmodel.dart`
- Teste: `test/data/repositories/assessment_repository_test.dart`, `test/ui/summary/summary_viewmodel_test.dart`

**Interfaces:**
- Produz: `AssessmentRepository.confirm(String id, {required String? participantName, required double score, DateTime? startTime, DateTime? endTime})` — `startTime` nulo não mexe na coluna; não nulo grava. Atualizar o comentário do método.
- Produz, no `SummaryViewModel`:
  - `DateTime? get startTime` / `DateTime? get endTime` — os valores atuais (iniciais: `startTime` do rascunho e a hora em que a tela abriu, o `_endedAt` de hoje).
  - `void setStartClock(int hour, int minute)` / `void setEndClock(int hour, int minute)` — trocam hora e minuto mantendo o dia, segundos e milissegundos zerados; limpam `errorMessage`; notificam.
  - `String? get timesError` — `A hora de término precisa ser depois da hora de início.` se `!endTime.isAfter(startTime)`; senão `A hora de término não pode ser depois de agora.` se `endTime.isAfter(_now())`; senão nulo. Nulo sem rascunho.
  - `canConfirm` passa a exigir `timesError == null`.
  - `timesLabel` usa os valores ajustados.
  - `confirm()` passa `startTime` e `endTime` atuais ao repositório.
  - Atualizar o comentário da classe e do `timesLabel` (decisão de 28/11/2026: o consultor ajusta antes de confirmar).

- [ ] **Step 1: testes.**
  - `assessment_repository_test.dart`: `confirm(..., startTime: t)` grava `t`; `confirm` sem `startTime` mantém o início do rascunho.
  - `summary_viewmodel_test.dart` (com o `now` injetável):
    - `setEndClock(8, 25)` → `endTime` no mesmo dia, `08:25:00.000`, e `timesLabel` mostra `Fim 08:25`.
    - fim antes do início (`setEndClock` para antes do início) → `timesError` `A hora de término precisa ser depois da hora de início.` e `canConfirm` falso.
    - fim depois de agora → `A hora de término não pode ser depois de agora.` e `canConfirm` falso.
    - `now` = 08:31:45, `setEndClock(8, 31)` → `timesError` nulo.
    - meia-noite: início ontem 23:50, tela aberta hoje 00:10, `setEndClock(0, 5)` → `endTime` hoje 00:05, `timesError` nulo.
    - `setStartClock` e `setEndClock` e depois `confirm()` → o banco tem início e fim ajustados.
    - `setStartClock` sem `confirm()` → `findByParticipant` devolve o `startTime` original.
- [ ] **Step 2:** `flutter test test/data/repositories/assessment_repository_test.dart test/ui/summary/summary_viewmodel_test.dart` → FALHA.
- [ ] **Step 3:** implementar.
- [ ] **Step 4:** os mesmos testes → PASSA; `flutter analyze` limpo; `flutter test` completo verde.
- [ ] **Step 5: commit**
```bash
git add lib/data/repositories/assessment_repository.dart lib/ui/summary/summary_viewmodel.dart test/data/repositories/assessment_repository_test.dart test/ui/summary/summary_viewmodel_test.dart
git commit -m "feat(mobile): grava inicio e fim ajustados ao confirmar a avaliacao"
```

### Task 2: campos de início e fim na tela "Conferir e finalizar"

**Arquivos:**
- Modificar: `lib/ui/summary/summary_screen.dart` (`_buildActions`), `lib/ui/core/theme/app_icons.dart` (novo `static const IconData time = Icons.access_time;`)
- Teste: `test/ui/summary/summary_screen_test.dart`

**Interfaces:**
- Consome (Task 1): `startTime`, `endTime`, `setStartClock`, `setEndClock`, `timesError`, `canConfirm`, `isConfirming`.
- Na tela, dentro de `_buildActions`, acima do erro e do botão: uma `Row` com dois `AppTextField` (`label: 'Início'` e `'Fim'`, `icon: AppIcons.time`, `readOnly: true`, `mono: true`, `enabled: !isConfirming`, `Key('campo-inicio')` e `Key('campo-fim')`), texto `HH:mm` do horário local; `errorText: timesError` no campo **Fim**; abaixo, a dica em `AppTypography.meta`. Tocar abre `showTimePicker` com `initialTime` do valor atual, `helpText` `Início da avaliação` / `Fim da avaliação`, forçando 24h (`builder` com `MediaQuery(... alwaysUse24HourFormat: true)`); escolher chama o `setXClock`. Mesmo padrão do `_buildDateField`/`_pickDate` de `session_edit_screen.dart`.

- [ ] **Step 1: testes** (`summary_screen_test.dart`):
  - os campos `Início` e `Fim` mostram os horários do rascunho e da abertura da tela.
  - escolher outro fim no seletor atualiza o campo e a linha `Início … · Fim …` do bloco da nota (dica: no teste, troque o seletor para o modo de digitação pelo botão do teclado e digite a hora).
  - fim antes do início mostra `A hora de término precisa ser depois da hora de início.` e o "Confirmar" fica desabilitado.
  - "Confirmar" depois do ajuste grava o fim ajustado (lido do banco do teste).
  - tablet retrato e paisagem: os dois campos aparecem (na paisagem, junto do "Confirmar" do fim da coluna).
  - o teste existente "tudo o que se toca tem 48 e rótulo (Fase 8C)" continua passando.
- [ ] **Step 2:** `flutter test test/ui/summary/summary_screen_test.dart` → FALHA.
- [ ] **Step 3:** implementar.
- [ ] **Step 4:** `flutter analyze` limpo; `flutter test` completo verde.
- [ ] **Step 5: commit**
```bash
git add lib/ui/summary/summary_screen.dart lib/ui/core/theme/app_icons.dart test/ui/summary/summary_screen_test.dart
git commit -m "feat(mobile): campos de inicio e fim na tela conferir e finalizar"
```

---

## Depois das tarefas

- Revisão final (opus) contra a spec.
- Validação no Android físico pelo João.
- Depois disso, a versão nova do app (CNH + ajuste de horário) segue o fluxo do `apps/mobile/simtc/CLAUDE.md`.

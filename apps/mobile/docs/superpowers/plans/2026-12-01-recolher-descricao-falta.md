# Descrição e observação recolhíveis no checklist — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:executing-plans (recomendada) ou superpowers:subagent-driven-development (implementador em haiku, revisão final em opus). Passos com checkbox (`- [ ]`).

**Objetivo:** no checklist, a descrição da nota e a observação do instrutor começam recolhidas em uma linha e abrem com um toque.

**Arquitetura:** estado só visual, em dois `Set<String>` de ids de infração no `_ChecklistScreenState`. Nada muda no ViewModel, no banco ou no backend.

**Stack:** Flutter 3.41, testes de widget.

**Spec:** `apps/mobile/docs/superpowers/specs/2026-12-01-recolher-descricao-falta-design.md`

## Restrições globais

- Caminhos relativos a `apps/mobile/simtc`; comandos rodam nessa pasta.
- A árvore já tem mudanças não commitadas que **não são deste plano** (`participant_repository.dart`, `status_chip.dart`, `participant_filter.dart`, `participant_row.dart` e dois testes de `session_detail`, além de arquivos soltos na raiz). Não usar `git restore`, `checkout`, `stash` nem `git add -A`; adicionar só os arquivos da tarefa.
- Commits: uma linha, português, `tipo(escopo): mensagem`, **sem `Co-Authored-By`**.
- Caixa recolhida: uma linha com reticências; altura mínima `AppSpacing.touchTarget`.
- A caixa inteira abre e fecha, com `AppIcons.expandMore` (recolhida) / `AppIcons.expandLess` (aberta). A seta aparece sempre.
- Leitor de tela: `Semantics(button: true, expanded: <aberta>)`.
- Fundo no `Material`, embaixo do `InkWell` (padrão da tela, para a ondulação aparecer).
- Fechar ou abrir categoria recolhe tudo; rolar e girar mantêm.
- Vale no celular, no tablet e em avaliação confirmada ou liberada.
- Tela de Resultado e botão "Adicionar observação" não mudam.

## Foco da revisão

1. Celular estreito (360) com fonte 2x: título, lápis e seta não estouram a linha (teste na Tarefa 2).
2. B → PM → B depois de abrir: volta recolhida (Tarefa 1).
3. "Cancelar" no diálogo de remover a falta: o que estava aberto continua aberto (Tarefa 2).
4. Remover a observação e escrever outra: a nova vem recolhida (Tarefa 2).
5. Girar o tablet com caixas abertas: continuam abertas (Tarefa 2).

---

### Task 1: Descrição da nota recolhível

**Arquivos:**
- Modificar: `lib/ui/checklist/checklist_screen.dart`
- Teste: `test/ui/checklist/checklist_screen_test.dart`

**Interfaces:**
- Produz: `final Set<String> _openComments` em `_ChecklistScreenState`; `void _collapseAll()` (dentro de `setState`, esvazia os conjuntos); `_NoteComment(String comment, {Key? key, required bool expanded, required VoidCallback onToggle})`, com `key: ValueKey('comment-${infraction.id}')`.

- [ ] **Passo 1: Escrever os testes que falham** (junto do teste "a observação da nota escolhida aparece embaixo dos botões")

```dart
  int? commentLines(WidgetTester tester) =>
      tester.widget<Text>(find.text(pmComment)).maxLines;
  final commentBox = find.byKey(const ValueKey('comment-inf-1'));

  Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('a descrição da nota começa recolhida e abre e fecha no toque', (tester) async {
    await pumpScreen(tester);
    await tapAndSettle(tester, find.text('PM'));

    expect(commentLines(tester), 1);
    expect(tester.getSize(commentBox).height, AppSpacing.touchTarget);
    expect(tester.getSemantics(commentBox),
        isSemantics(isButton: true, hasExpandedState: true, isExpanded: false));

    await tapAndSettle(tester, commentBox);
    expect(commentLines(tester), isNull);
    expect(tester.getSemantics(commentBox), isSemantics(isExpanded: true));

    await tapAndSettle(tester, commentBox);
    expect(commentLines(tester), 1);
  });

  testWidgets('trocar a nota recolhe a descrição, mesmo voltando à anterior', (tester) async {
    await pumpScreen(tester);
    await tapAndSettle(tester, find.text('PM'));
    await tapAndSettle(tester, commentBox);

    await tapAndSettle(tester, find.text('B'));
    await tapAndSettle(tester, find.text('PM'));

    expect(commentLines(tester), 1);
  });

  testWidgets('fechar e reabrir a categoria recolhe a descrição', (tester) async {
    await pumpScreen(tester);
    await tapAndSettle(tester, find.text('PM'));
    await tapAndSettle(tester, commentBox);

    await tapAndSettle(tester, find.text('Controle do Veículo'));
    await tapAndSettle(tester, find.text('Controle do Veículo'));

    expect(commentLines(tester), 1);
  });
```

No teste do tablet "com no máximo 620 em paisagem", trocar o finder de `comment` para `find.byKey(const ValueKey('comment-inf-1'))`; as asserções ficam. Importar `app_spacing.dart` se o teste ainda não importar.

No grupo `observação do instrutor`, acrescentar:

```dart
      testWidgets('avaliação confirmada: a descrição ainda abre', (tester) async {
        await pumpObs(tester, marked: 'note-pm', confirmed: true);
        await tester.tap(find.text(pmComment));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(find.text(pmComment)).maxLines, isNull);
      });
```

- [ ] **Passo 2: Ver falhar** — `flutter test test/ui/checklist/checklist_screen_test.dart`. Esperado: falham os novos e o do tablet (não existe `comment-inf-1`).

- [ ] **Passo 3: Implementar**
  - `_NoteComment` ganha `expanded` e `onToggle`; mantém cores, borda, ícone e estilo atuais; a seta fica à direita.
  - As duas linhas (`_buildInfractionRow` e `_buildWideInfractionRow`) passam o estado de `_openComments`.
  - `_onNoteTap`: depois de passar pela confirmação (se houver), tira o id de `_openComments`. No "Cancelar", não mexe.
  - `_collapseAll()` é chamado em `_openCategory` e no `onTap` do cabeçalho aberto.

- [ ] **Passo 4: Ver passar** — mesmo comando. Esperado: tudo verde.

- [ ] **Passo 5: Commit** (leva também a spec e este plano)

```bash
git add lib/ui/checklist/checklist_screen.dart test/ui/checklist/checklist_screen_test.dart ../docs/superpowers/specs/2026-12-01-recolher-descricao-falta-design.md ../docs/superpowers/plans/2026-12-01-recolher-descricao-falta.md
git commit -m "feat(mobile): descricao da falta comeca recolhida no checklist"
```

---

### Task 2: Observação do instrutor recolhível, com ícone de editar

**Arquivos:**
- Modificar: `lib/ui/core/widgets/instructor_observation.dart`, `lib/ui/checklist/checklist_screen.dart`
- Teste: `test/ui/checklist/checklist_screen_test.dart`

**Interfaces:**
- Consome: `_collapseAll()` da Tarefa 1.
- Produz: `InstructorObservation({Key? key, required String text, bool expanded = true, VoidCallback? onToggle, VoidCallback? onEdit})` (o `onTap` sai); `final Set<String> _openObservations` na tela, também esvaziado por `_collapseAll()`.

Comportamento do widget:

| Situação | O que mostra |
|---|---|
| `onToggle == null` (Resultado) | igual a hoje, com o lápis à esquerda |
| recolhível e fechada | `Text('Observação: $text', maxLines: 1)` e a seta |
| recolhível e aberta | `'Observação do instrutor'`, ícone de editar, seta; texto inteiro embaixo |

O ícone de editar é um `IconButton` com `AppIcons.edit` e `tooltip: 'Editar observação'`, só quando aberta e com `onEdit != null`. Não há lápis decorativo no modo recolhível.

- [ ] **Passo 1: Ajustar e escrever os testes** (grupo `observação do instrutor`, roda no celular e no tablet)

Auxiliares do grupo:

```dart
      const closed = 'Observação: Texto antigo';
      final box = find.byKey(const ValueKey('observation-inf-1'));
      final edit = find.byTooltip('Editar observação');

      Future<void> tapAndSettle(WidgetTester tester, Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }
```

Testes existentes:
- "o bottom sheet salva…": depois de salvar, a caixa vem recolhida: `find.text('Observação: Não sinalizou a conversão')` uma vez e `find.text('Observação do instrutor')` nenhuma.
- "tocar na observação abre a edição…" vira "o ícone abre a edição com o texto; "Remover" apaga": `tapAndSettle(box)`, `tapAndSettle(edit)`; o resto fica.
- "o fechar do bottom sheet não grava": abrir com `box`, depois `edit`.
- "trocar a nota mantém a observação…": esperar `find.text(closed)`.
- "avaliação confirmada: a observação aparece…" vira "confirmada: abre e fecha, sem ícone de editar": `find.text(closed)`; depois de `tapAndSettle(box)`, `find.text('Texto antigo')` aparece, `edit` não, e `find.text('Observação — item 1')` não.

Testes novos:

```dart
      testWidgets('a observação começa recolhida, abre e fecha no toque', (tester) async {
        await pumpObs(tester, marked: 'note-pm', observation: 'Texto antigo');
        expect(find.text(closed), findsOneWidget);
        expect(edit, findsNothing);
        expect(tester.getSemantics(box),
            isSemantics(isButton: true, hasExpandedState: true, isExpanded: false));

        await tapAndSettle(tester, box);
        expect(find.text('Observação do instrutor'), findsOneWidget);
        expect(find.text('Texto antigo'), findsOneWidget);
        expect(edit, findsOneWidget);
        expect(find.text('Observação — item 1'), findsNothing);
        expect(tester.widget<Text>(find.text(pmComment)).maxLines, 1,
            reason: 'a descrição abre separada');

        await tapAndSettle(tester, find.text('Observação do instrutor'));
        expect(find.text(closed), findsOneWidget);
      });

      testWidgets('editar mantém aberta; remover e escrever outra vem recolhida', (tester) async {
        await pumpObs(tester, marked: 'note-pm', observation: 'Texto antigo');
        await tapAndSettle(tester, box);

        await tapAndSettle(tester, edit);
        await typeObservation(tester, 'Novo');
        await tapAndSettle(tester, find.text('Salvar'));
        expect(find.text('Observação do instrutor'), findsOneWidget);

        await tapAndSettle(tester, edit);
        await tapAndSettle(tester, find.text('Remover'));
        await tapAndSettle(tester, find.text('Adicionar observação'));
        await typeObservation(tester, 'Outra');
        await tapAndSettle(tester, find.text('Salvar'));
        expect(find.text('Observação: Outra'), findsOneWidget);
      });

      testWidgets('"Cancelar" ao desmarcar não recolhe o que estava aberto', (tester) async {
        await pumpObs(tester, marked: 'note-pm', observation: 'Texto antigo');
        await tapAndSettle(tester, box);

        await tapAndSettle(tester, find.text('PM'));
        await tapAndSettle(tester, find.text('Cancelar'));

        expect(find.text('Observação do instrutor'), findsOneWidget);
      });

      testWidgets('fonte 2x em tela estreita não estoura a caixa aberta', (tester) async {
        await pumpObs(tester, marked: 'note-pm', observation: 'Texto antigo');
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();

        await tester.ensureVisible(box);
        await tapAndSettle(tester, box);

        expect(tester.takeException(), isNull);
      });
```

No grupo `no tablet`:

```dart
    testWidgets('girar mantém a descrição aberta', (tester) async {
      await pumpTablet(tester, _landscape);
      await tester.tap(find.text('PM'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('comment-inf-1')));
      await tester.pumpAndSettle();

      tester.view.physicalSize = _portrait;
      await tester.pumpAndSettle();

      expect(tester.widget<Text>(find.text(pmComment)).maxLines, isNull);
    });
```

- [ ] **Passo 2: Ver falhar** — `flutter test test/ui/checklist/checklist_screen_test.dart`.

- [ ] **Passo 3: Implementar** o widget conforme a tabela e, em `_buildObservation`:
  - `onToggle` sempre; `onEdit` nulo quando `readOnly`.
  - Ao salvar texto vazio ("Remover"), tirar o id de `_openObservations`. Editar um texto existente não mexe no conjunto.
  - O título e o texto recolhido ficam em `Expanded`, para não estourar a linha.
  - Atualizar os comentários de documentação do widget e de `_buildObservation`, que falam em "a caixa abre a edição".

- [ ] **Passo 4: Verificar tudo**

Run: `flutter test` e `flutter analyze`.
Esperado: testes verdes (inclusive os de `result`, sem alteração) e nenhum aviso novo. Se algo falhar nos arquivos não commitados que não são deste plano, relatar e não mexer.

- [ ] **Passo 5: Commit**

```bash
git add lib/ui/core/widgets/instructor_observation.dart lib/ui/checklist/checklist_screen.dart test/ui/checklist/checklist_screen_test.dart
git commit -m "feat(mobile): observacao do instrutor recolhivel com icone de editar"
```

- [ ] **Passo 6: Conferência no aparelho (João):** marcar várias faltas, abrir e fechar as caixas, editar uma observação.

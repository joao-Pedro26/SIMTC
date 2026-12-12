# CNH do participante no app — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: use superpowers:subagent-driven-development (recomendado) ou superpowers:executing-plans para executar este plano tarefa por tarefa. Os passos usam checkbox (`- [ ]`). Implementadores em **haiku** (Tarefas 1 e 2) e **sonnet** (Tarefas 3 a 5); revisão final em **opus**. Proibido `git restore`/`git checkout -- `/`git stash` no despacho: há arquivos soltos no repositório (`git status` de partida) que não podem sumir — compare o `git status` inteiro com a linha de base depois de cada subagente.

**Objetivo:** a lista do Detalhe da Sessão mostra a categoria e o vencimento da CNH no lugar do CPF (vencida em vermelho), e "Adicionar participante" pede a CNH (obrigatória), preenchida pelo cadastro quando o CPF já existe.

**Arquitetura:** o backend só passa a devolver a CNH na consulta de CPF. No app, a CNH entra no modelo `SessionParticipant` e no cache Drift (esquema 8) como texto `AAAA-MM-DD` (data de calendário, sem fuso); a linha da lista recebe o texto pronto; o formulário ganha um select (`AppSelectField`, novo no Design System) e um campo de data com máscara.

**Stack:** NestJS + Jest (backend); Flutter 3.41 / Dart 3.11, Drift, provider, flutter_test (app).

**Spec:** `docs/superpowers/specs/2026-11-28-cnh-participante-design.md`

## Restrições globais

- Categorias, nesta ordem: `A, B, C, D, E, AB, AC, AD, AE` (= `apps/backend/src/participants/cnh.constants.ts`).
- Vencimento trafega e é guardado como `AAAA-MM-DD`; na tela, `dd/mm/aaaa`. Nunca `toLocal()` numa data de calendário.
- Vencida = vencimento **antes** da data local de hoje. Vencer hoje é válida. Vencida não bloqueia nada.
- Textos exatos da linha: `Cat. AB · Vence 12/03/2027`, `Cat. AB · Vencida em 12/03/2025`, `CNH não informada`, `Cat. AB · Vencimento não informado`, `Vence 12/03/2027` (só a data).
- Rótulos do formulário: `Categoria da CNH` (dica `Selecione`) e `Vencimento da CNH` (dica `dd/mm/aaaa`). Erro da data: `Data inválida.`
- Commits: uma linha, português, sem acento nesta sequência, sem corpo, **sem `Co-Authored-By`**. Ordem: backend → mobile.
- Busca por CPF e tela de Resultado não mudam.
- Depois de mexer em `tables.dart`: `dart run build_runner build --delete-conflicting-outputs` e commitar o `app_database.g.dart`.

## Foco da revisão

1. Fuso: `cnhExpiration` `"2027-03-12T00:00:00.000Z"` num aparelho em UTC-3 tem de aparecer `12/03/2027`, não `11/03` → teste na Tarefa 2.
2. "Vence hoje": com `now` = 12/03/2027 23:59 local e vencimento `2027-03-12`, a linha diz `Vence`, não `Vencida` → teste na Tarefa 3.
3. Trocar o CPF depois do preenchimento pelo cadastro limpa a CNH que veio de lá, mas não a que o admin mexeu → teste na Tarefa 4.
4. Datas impossíveis (`31/02/2027`, `00/13/2027`, `12/03/0227`) dão `Data inválida.`; data incompleta não mostra erro e não libera o envio → teste na Tarefa 4.
5. Depois de adicionar, a linha nova no cache já tem a CNH (a lista mostra sem esperar o re-sync); "Salvar e adicionar outro" zera os dois campos → testes nas Tarefas 4 e 5.

---

### Task 1: backend devolve a CNH na consulta de CPF

**Arquivos:**
- Modificar: `apps/backend/src/participants/participants.service.ts` (`lookupByCpf`, ~linha 435)
- Teste: `apps/backend/test/participants-lookup.spec.ts`

**Interfaces:**
- Produz: resposta de `POST /training-sessions/:id/participants/lookup` com `cnhCategory: string | null` e `cnhExpiration: string | null` (`AAAA-MM-DD`, de `participant.cnhExpiration.toISOString().slice(0, 10)`).

- [ ] **Passo 1: ajustar os testes.** No caso "CPF sem cadastro", o `toEqual` passa a ter `cnhCategory: null, cnhExpiration: null`. Nos casos com cadastro, o mock do participante ganha `cnhCategory: 'AB', cnhExpiration: new Date('2027-03-12T00:00:00.000Z')` e o esperado `cnhCategory: 'AB', cnhExpiration: '2027-03-12'`. Novo teste `'cadastro sem CNH devolve os dois campos nulos'` (mock com `cnhCategory: null, cnhExpiration: null`).
- [ ] **Passo 2:** `cd apps/backend && npx jest test/participants-lookup.spec.ts` → FALHA nos novos campos.
- [ ] **Passo 3:** implementar em `lookupByCpf` e atualizar o comentário do método ("nome, e-mail e CNH").
- [ ] **Passo 4:** `npx jest test/participants-lookup.spec.ts` → PASSA; `npx tsc --noEmit -p tsconfig.json` sem erros.
- [ ] **Passo 5: commit**
```bash
git add apps/backend/src/participants/participants.service.ts apps/backend/test/participants-lookup.spec.ts
git commit -m "feat(backend): devolve a cnh na consulta de cpf da sessao"
```

### Task 2: CNH no modelo e no cache do app

**Arquivos:**
- Criar: `apps/mobile/simtc/lib/utils/calendar_date.dart`, `apps/mobile/simtc/lib/data/models/cnh.dart`
- Modificar: `lib/data/models/session_participant.dart`, `lib/data/services/local/tables.dart` (`Participants`), `lib/data/services/local/app_database.dart` (`schemaVersion` 8 + `if (from < 8)`), `lib/data/services/local/app_database.g.dart` (gerado), `lib/data/repositories/participant_repository.dart` (insert do `syncSession`, ~linha 210)
- Teste: `test/utils/calendar_date_test.dart` (novo), `test/data/models/session_participant_test.dart`, `test/data/services/local/app_database_test.dart`, `test/data/repositories/participant_repository_test.dart`

(caminhos relativos a `apps/mobile/simtc`)

**Interfaces:**
- Produz, em `lib/utils/calendar_date.dart`:
  - `String? calendarDateFromApi(Object? value)` — ISO da API (`"2027-03-12T00:00:00.000Z"` ou `"2027-03-12"`) → `"2027-03-12"`, lendo em UTC; nulo para nulo/ilegível.
  - `String? calendarDateFromBr(String text)` — `"12/03/2027"` → `"2027-03-12"`; nulo se não tiver 10 caracteres no formato, se a data não existir (ida e volta por `DateTime`) ou se o ano estiver fora de 2000–2099.
  - `String brDateFromCalendar(String date)` — `"2027-03-12"` → `"12/03/2027"`.
  - `bool isCalendarDateBefore(String date, DateTime now)` — compara com o dia local de `now`.
- Produz, em `lib/data/models/cnh.dart`: `const List<String> cnhCategories = ['A','B','C','D','E','AB','AC','AD','AE'];` (comentário apontando para `cnh.constants.ts`).
- Produz: `SessionParticipant.cnhCategory` (`String?`) e `SessionParticipant.cnhExpiration` (`String?`, `AAAA-MM-DD`), parâmetros nomeados opcionais do construtor; `fromJson` lê de `participant`; `fromRow` lê das colunas `cnhCategory` / `cnhExpiration` (`TextColumn`, anuláveis) da tabela `Participants`.

- [ ] **Passo 1: testes.**
  - `calendar_date_test.dart`: `calendarDateFromApi('2027-03-12T00:00:00.000Z') == '2027-03-12'`; `calendarDateFromApi('2027-03-12') == '2027-03-12'`; `calendarDateFromApi(null)` e `('xx')` nulos; `calendarDateFromBr('12/03/2027') == '2027-03-12'`; nulos para `'31/02/2027'`, `'00/13/2027'`, `'12/03/0227'`, `'12/03/20'`; `brDateFromCalendar('2027-03-12') == '12/03/2027'`; `isCalendarDateBefore('2027-03-11', DateTime(2027, 3, 12, 0, 1))` verdadeiro e `('2027-03-12', DateTime(2027, 3, 12, 23, 59))` falso.
  - `session_participant_test.dart`: `fromJson` com `participant: {cnhCategory: 'AB', cnhExpiration: '2027-03-12T00:00:00.000Z'}` → `'AB'` e `'2027-03-12'`; sem os campos → ambos nulos.
  - `app_database_test.dart`: no teste "migra do esquema 2 para o atual…", acrescentar `expect(participant.cnhCategory, isNull); expect(participant.cnhExpiration, isNull);`.
  - `participant_repository_test.dart`: o sync de uma sessão com participante com CNH grava e devolve (pelo `watch`/leitura do cache) `cnhCategory 'AB'` e `cnhExpiration '2027-03-12'`.
- [ ] **Passo 2:** `flutter test test/utils/calendar_date_test.dart test/data` → FALHA.
- [ ] **Passo 3:** implementar; colunas novas em `Participants` com comentário ("data de calendário, texto `AAAA-MM-DD`, sem fuso"); migração `if (from < 8)` com dois `addColumn` e comentário de data (28/11/2026); rodar o `build_runner`; gravar as duas colunas no insert do `syncSession`.
- [ ] **Passo 4:** `flutter test test/utils test/data` → PASSA; `flutter analyze` sem problemas.
- [ ] **Passo 5: commit**
```bash
git add lib/utils/calendar_date.dart lib/data test/utils/calendar_date_test.dart test/data
git commit -m "feat(mobile): guarda categoria e vencimento da cnh no cache dos participantes"
```

### Task 3: a lista mostra a CNH no lugar do CPF

**Arquivos:**
- Criar: `lib/ui/core/cnh_labels.dart`
- Modificar: `lib/ui/session_detail/participant_row.dart`, `lib/ui/session_detail/session_detail_screen.dart` (`_buildParticipant`, ~linha 924)
- Teste: `test/ui/core/cnh_labels_test.dart` (novo), `test/ui/session_detail/session_detail_screen_test.dart`

**Interfaces:**
- Consome: `SessionParticipant.cnhCategory/cnhExpiration`, `brDateFromCalendar`, `isCalendarDateBefore` (Tarefa 2); `_viewModel.now`.
- Produz: `({String text, bool expired}) cnhLabel(String? category, String? expiration, DateTime now)` com os textos das Restrições globais.
- Produz: `ParticipantRow` troca `required String maskedCpf` por `required String cnh` e `bool cnhExpired = false`. Vencida: `AppTypography.code.copyWith(color: AppColors.dangerInk)`. Atualizar o comentário do topo da classe ("nome, CNH…").

- [ ] **Passo 1: testes.**
  - `cnh_labels_test.dart` (com `now = DateTime(2027, 3, 12, 23, 59)`): `('AB','2027-03-13')` → `Cat. AB · Vence 13/03/2027`, não vencida; `('AB','2027-03-12')` → `Cat. AB · Vence 12/03/2027`, não vencida; `('AB','2025-03-12')` → `Cat. AB · Vencida em 12/03/2025`, vencida; `(null,null)` → `CNH não informada`; `('AB',null)` → `Cat. AB · Vencimento não informado`; `(null,'2027-03-13')` → `Vence 13/03/2027`.
  - `session_detail_screen_test.dart`: a linha mostra `Cat. AB · Vence …` e **não** mostra `042.118.***-**`; participante com CNH vencida mostra o texto com a cor `AppColors.dangerInk`; a busca por `042118` continua achando a linha. Ajustar os testes existentes que procuram o CPF mascarado na linha.
- [ ] **Passo 2:** `flutter test test/ui/core/cnh_labels_test.dart test/ui/session_detail` → FALHA.
- [ ] **Passo 3:** implementar; a tela calcula `cnhLabel(...)` com `_viewModel.now` e passa `cnh`/`cnhExpired`.
- [ ] **Passo 4:** `flutter test` (todos) → PASSA; `flutter analyze` limpo.
- [ ] **Passo 5: commit**
```bash
git add lib/ui/core/cnh_labels.dart lib/ui/session_detail test/ui/core/cnh_labels_test.dart test/ui/session_detail
git commit -m "feat(mobile): mostra categoria e vencimento da cnh na lista de participantes"
```

### Task 4: regra da CNH no "Adicionar participante" (consulta, envio, viewmodel)

**Arquivos:**
- Modificar: `lib/data/models/cpf_lookup.dart`, `lib/data/repositories/participant_repository.dart` (`add`), `lib/ui/add_participant/add_participant_viewmodel.dart`
- Teste: `test/data/models/cpf_lookup_test.dart`, `test/data/repositories/participant_repository_test.dart`, `test/ui/add_participant/add_participant_viewmodel_test.dart`

**Interfaces:**
- Consome: `calendarDateFromApi`, `calendarDateFromBr`, `brDateFromCalendar`, `cnhCategories` (Tarefa 2).
- Produz: `CpfLookup.cnhCategory` (só se estiver em `cnhCategories`, senão nulo) e `CpfLookup.cnhExpiration` (`AAAA-MM-DD`, via `calendarDateFromApi`).
- Produz: `ParticipantRepository.add(..., required String cnhCategory, required String cnhExpiration)` — manda `cnhCategory` e `cnhExpiration` (`AAAA-MM-DD`) no corpo; a linha do cache e o `SessionParticipant` de retorno (inclusive o de `id` vazio) levam os dois.
- Produz, no viewmodel: `String? get cnhCategory`, `String get cnhExpirationText` (o texto mascarado, `dd/mm/aaaa`), `void setCnhCategory(String? value)`, `void setCnhExpiration(String text)`, `String? get cnhExpirationError` (`Data inválida.` só com 10 caracteres e `calendarDateFromBr` nulo).
  - `canSubmit` passa a exigir categoria e `calendarDateFromBr(cnhExpirationText) != null`.
  - `hasInput` conta os dois campos.
  - Preenchimento pelo cadastro: mesmo esquema de `_autoName`/`_autoEmail` (`_autoCnhCategory`, `_autoCnhExpirationText` em `dd/mm/aaaa`), limpos por `_clearRegistryFill` se não editados, zerados em `_reset`.
  - `registryNotice`: itens preenchidos na ordem nome, e-mail, CNH. Um item: `nome preenchido` / `e-mail preenchido` / `CNH preenchida`. Mais de um: `"<a> e <b> preenchidos"` ou `"<a>, <b> e <c> preenchidos"`. O texto `nome e e-mail preenchidos` existente não muda.

- [ ] **Passo 1: testes.**
  - `cpf_lookup_test.dart`: lê `cnhCategory: 'AB'` e `cnhExpiration: '2027-03-12'`; categoria fora da lista (`'Z'`) vira nula; ausentes → nulos.
  - `participant_repository_test.dart`: `add` manda `cnhCategory: 'AB'` e `cnhExpiration: '2027-03-12'` no corpo e a linha no cache tem os dois.
  - `add_participant_viewmodel_test.dart`:
    - `canSubmit` falso com CPF disponível e nome, mas sem categoria ou com data incompleta (`'12/03/20'`); verdadeiro com `'AB'` e `'12/03/2027'`.
    - `cnhExpirationError` `Data inválida.` para `'31/02/2027'`, `'00/13/2027'` e `'12/03/0227'`; nulo para `'12/03/20'` e `'12/03/2025'` (vencida é aceita).
    - consulta com cadastro devolvendo CNH preenche `cnhCategory == 'AB'` e `cnhExpirationText == '12/03/2027'`; aviso `Já cadastrado em outro treinamento: nome, e-mail e CNH preenchidos. Altere se precisar.`
    - trocar o CPF limpa a CNH vinda do cadastro; se o admin trocou a categoria antes, a categoria fica.
    - `submit(addAnother: true)` zera categoria e data.
    - `submit` manda os dois no corpo do POST (conferido no fake da API que os testes do viewmodel já usam).
    - Ajustar os testes existentes que esperam `canSubmit` verdadeiro sem CNH (preencher a CNH num helper).
- [ ] **Passo 2:** `flutter test test/data test/ui/add_participant/add_participant_viewmodel_test.dart` → FALHA.
- [ ] **Passo 3:** implementar; atualizar o comentário da classe do viewmodel (a consulta devolve também a CNH; a CNH é obrigatória, decisão de 28/11/2026).
- [ ] **Passo 4:** `flutter test test/data test/ui/add_participant/add_participant_viewmodel_test.dart` → PASSA; `flutter analyze` limpo (a tela ainda não chama os setters novos, e ainda compila porque `add` só é chamado pelo viewmodel).
- [ ] **Passo 5: commit**
```bash
git add lib/data/models/cpf_lookup.dart lib/data/repositories/participant_repository.dart lib/ui/add_participant/add_participant_viewmodel.dart test/data test/ui/add_participant/add_participant_viewmodel_test.dart
git commit -m "feat(mobile): cnh obrigatoria e preenchida pelo cadastro no adicionar participante"
```

### Task 5: campos de CNH na tela "Adicionar participante"

**Arquivos:**
- Criar: `lib/ui/core/widgets/app_select_field.dart`, `lib/ui/core/date_input_formatter.dart`
- Modificar: `lib/ui/add_participant/add_participant_screen.dart` (`_buildBody`, depois de `_buildEmailField()`)
- Teste: `test/ui/core/widgets/app_select_field_test.dart`, `test/ui/core/date_input_formatter_test.dart` (novos), `test/ui/add_participant/add_participant_screen_test.dart`

**Interfaces:**
- Consome: os getters/setters do viewmodel (Tarefa 4) e `cnhCategories` (Tarefa 2).
- Produz: `AppSelectField<T>({required String label, required T? value, required List<T> options, required String Function(T) optionLabel, required ValueChanged<T> onChanged, String? hintText, IconData? icon, bool enabled = true})` — visual do `AppTextField` (rótulo acima, mesma caixa e bordas) com `AppIcons.chevronDown` (novo, `Icons.expand_more`) à direita; tocar abre um `MenuAnchor` ancorado no campo, com uma opção por item (alvo ≥ 48dp); desabilitado não abre. Sem regra de negócio.
- Produz: `DateInputFormatter` (`TextInputFormatter`): só dígitos, no máximo 8, formata `dd/mm/aaaa` enquanto digita, cursor no mesmo esquema do `CpfInputFormatter`.
- Na tela: `AppSelectField<String>` (`Categoria da CNH`, dica `Selecione`) e `AppTextField` (`Vencimento da CNH`, dica `dd/mm/aaaa`, `keyboardType: TextInputType.number`, `DateInputFormatter`, `errorText: cnhExpirationError`, `mono: true`), ambos travados enquanto `isCheckingCpf` (como nome e e-mail). O controller da data acompanha o viewmodel quando a consulta preenche ou o reset limpa (mesmo esquema do nome/e-mail na tela).

- [ ] **Passo 1: testes.**
  - `date_input_formatter_test.dart`: `'12032027'` → `'12/03/2027'`; `'1203'` → `'12/03'`; `'120320271'` → `'12/03/2027'`; letras descartadas.
  - `app_select_field_test.dart`: sem valor mostra a dica; tocar abre as opções; escolher `'AB'` chama `onChanged('AB')`; `enabled: false` não abre.
  - `add_participant_screen_test.dart`: o botão "Adicionar participante" só habilita com categoria e data válidas; `'31/02/2027'` mostra `Data inválida.`; o preenchimento pelo cadastro aparece nos dois campos; "Salvar e adicionar outro" limpa os dois; os dois campos aparecem e funcionam também no layout de tablet. Ajustar os testes existentes que adicionam sem CNH.
- [ ] **Passo 2:** `flutter test test/ui/core test/ui/add_participant` → FALHA.
- [ ] **Passo 3:** implementar.
- [ ] **Passo 4:** `flutter test` (todos) → PASSA; `flutter analyze` limpo.
- [ ] **Passo 5: commit**
```bash
git add lib/ui/core/widgets/app_select_field.dart lib/ui/core/date_input_formatter.dart lib/ui/core/theme/app_icons.dart lib/ui/add_participant/add_participant_screen.dart test/ui/core test/ui/add_participant/add_participant_screen_test.dart
git commit -m "feat(mobile): campos de categoria e vencimento da cnh no adicionar participante"
```

---

## Depois das tarefas

- Revisão final do branch (opus) contra a spec.
- Validação no Android físico pelo João: lista com CNH válida, vencida e sem CNH; adicionar com CPF novo e com CPF já cadastrado (backend local com a Tarefa 1).
- Publicar o APK fica para quando o João pedir (fluxo do `apps/mobile/simtc/CLAUDE.md`); o deploy do backend vai antes ou junto.

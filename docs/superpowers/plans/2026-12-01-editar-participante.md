# Editar dados do participante — Implementation Plan

> **Para agentes:** use superpowers:executing-plans (execução inline, recomendada: 7 tarefas curtas e dependentes) ou superpowers:subagent-driven-development. Passos com checkbox (`- [ ]`). Modelos, se despachar: Tarefas 1–2 (regra de negócio e documentos apagados) em Opus; 3–6 em Sonnet; 7 em Haiku. Revisão final do branch em Opus. Commits: uma linha, português, sem `Co-Authored-By`, na ordem backend → web → mobile; só os arquivos da tarefa (há edições alheias soltas em `apps/mobile/simtc/lib/ui/session_detail/participant_*`, `status_chip.dart`, `participant_repository.dart` e dois testes de `session_detail`: não incluir no commit de quem não é seu, e **cuidado**: as Tarefas 5 e 6 mexem em dois desses arquivos, então use `git add -p`/stage parcial como na Tarefa 3 da feature anterior).

**Goal:** O ADMIN corrige nome, e-mail, categoria e validade da CNH de um participante, no app (⋮ do card) e na web (lápis na linha, com preview da assinatura), apagando certificado e relatório que ficariam com dado errado.

**Architecture:** `PATCH /participants/:participantId` edita o cadastro `Participant` (compartilhado por CPF) a partir do id do `TrainingParticipant`; `GET /participants/:participantId/signature` devolve URL assinada para o preview. Web: janela `EditParticipantModal` aberta pelo lápis, que absorve os ícones de horário e de assinatura. App: tela de edição como diálogo admin (`participants/:participantId/edit`), só online.

**Tech Stack:** NestJS 10 + Prisma 7 + class-validator + Jest; Next.js (App Router) sem runner de testes (verificação: `npm run type-check` e `next build`); Flutter 3.41 + provider + go_router + Drift.

**Spec:** `docs/superpowers/specs/2026-12-01-editar-participante-design.md`

## Global Constraints

- Só ADMIN edita (backend `@Roles(UserRole.ADMIN)`; app: ⋮ só para ADMIN; web: ícone só com `!readOnly`).
- CPF nunca é editável. Validade de CNH vencida é aceita. Categorias: `CNH_CATEGORIES` (`A,B,C,D,E,AB,AC,AD,AE`) nos três lugares (`cnh.constants.ts`, `validate-cpf.ts`, `lib/data/models/cnh.dart`).
- Campo ausente no `PATCH` = não muda; `null` limpa `email`, `cnhCategory` e `cnhExpiration`; `name` nunca é `null` nem vazio.
- Documentos (certificado + relatório) são apagados **só** do `TrainingParticipant` editado, **só** se `name`, `cnhCategory` ou `cnhExpiration` mudaram de fato. Só e-mail mudou: nada é apagado.
- Contrato com o app instalado: só endpoints novos; não exige `minSupportedVersionCode`; backend sobe antes do app.
- Arquivos do Storage: apagar depois do commit, melhor esforço, com log de aviso (padrão de `editAssessment`). Preview da assinatura: URL assinada de 300 s, nunca cacheada (`Cache-Control: no-store`).
- Não escrever CPF completo, CNH ou dados reais em testes, logs ou docs.

## Review Focus

1. Mudar só o e-mail não apaga certificado nem relatório (Tarefa 1).
2. `undefined` ≠ `null`: campo ausente não muda; `null` limpa; `name: null` e `name: ''` são 400 (Tarefa 1).
3. Data impossível (`2026-02-30`) ou ano de 3 dígitos é 400, não 500 nem data trocada (Tarefa 1).
4. Os documentos de **outro** treinamento da mesma pessoa não são apagados (Tarefa 1).
5. Sem internet no app: o cache local não muda e a mensagem diz "conecte-se"; nome do cache muda só depois do 200 do servidor (Tarefas 5 e 6).

---

### Task 1: Backend — `PATCH /participants/:participantId`

**Files:**
- Create: `apps/backend/src/participants/dto/update-participant-data.dto.ts`
- Modify: `apps/backend/src/participants/participants.service.ts`, `apps/backend/src/participants/participants.controller.ts`
- Test: `apps/backend/test/participants.service.spec.ts` (novo `describe('updateParticipantData')`)

**Interfaces:**
- Produces: `class UpdateParticipantDataDto { name?: string; email?: string | null; cnhCategory?: string | null; cnhExpiration?: string | null }`; `ParticipantsService.updateParticipantData(trainingParticipantId: string, dto: UpdateParticipantDataDto): Promise<ReturnType<typeof withPublicParticipant<...>> & { documentsCleared: boolean }>` (mesmo formato de `updateParticipationType`, mais `documentsCleared`); rota `PATCH participants/:participantId`, `@Roles(UserRole.ADMIN)`.
- Contrato HTTP: corpo `{ name?, email?, cnhCategory?, cnhExpiration? }` (`cnhExpiration` como `AAAA-MM-DD`); 200 com o `TrainingParticipant` (com `participant` sem `signaturePath`, `hasSignature`) + `documentsCleared`; 404 `Participante não encontrado`; 400 em corpo vazio/inválido.

- [ ] **Step 1: Escrever os testes que falham** em `participants.service.spec.ts`, usando o `mockPrisma` do arquivo (acrescentar `certificate: { deleteMany }` e `practicalAssessment: { updateMany }` ao mock, e `trainingParticipant.findUnique` já existe). Nomes e asserções:
  - `'muda nome, categoria e validade e apaga certificado e relatório do participante deste treinamento'`: registro com `participant {name:'Ana', cnhCategory:'B', cnhExpiration: 2026-01-10}`, `certificate {pdfUrl:'https://s/storage/v1/object/public/certificates/tp1/a.pdf'}`, `assessment {id:'pa1', reportPdfUrl:'https://s/.../reports/pa1/r.pdf'}`; chama com `{name:'Ana Paula', cnhExpiration:'2027-03-12'}` → `participant.update` com `name:'Ana Paula'` e `cnhExpiration: new Date('2027-03-12')`; `certificate.deleteMany({ where:{ trainingParticipantId:'tp1' } })`; `practicalAssessment.updateMany` com `reportPdfUrl:null, reportGeneratedAt:null` filtrando por `trainingParticipantId:'tp1'`; `mockStorage.delete` chamado com `('certificates','tp1/a.pdf')` e `('reports','pa1/r.pdf')` **depois** do `$transaction`; resposta `documentsCleared: true`.
  - `'só o e-mail mudou: não apaga documento nenhum'` (`documentsCleared:false`, `certificate.deleteMany` e `storage.delete` não chamados).
  - `'valores iguais aos gravados contam como "não mudou"'` (mesmo nome com espaços nas pontas e mesma data → sem apagar).
  - `'null limpa e-mail e CNH; campo ausente não aparece no update'` (`data` do `participant.update` só tem as chaves enviadas).
  - `'sem documentos gerados: documentsCleared é false mesmo mudando o nome'`.
  - `'404 quando o participante não existe'`; `'400 para corpo sem nenhum campo'`.
  - DTO (via `plainToInstance` + `validate`, como o teste do `AddParticipantDto`): `name:''` inválido, `name:null` inválido, `email:'x'` inválido, `email:null` válido, `cnhCategory:'Z'` inválido, `cnhCategory:null` válido, `cnhExpiration:'2026-02-30'` inválido, `'0200-01-01'` inválido, `'2027-03-12'` válido.
  - `'ParticipantsController: PATCH :participantId só ADMIN'` (mesmo padrão do teste de `removeSignature`: `GUARDS_METADATA` e `ROLES_KEY` contêm `UserRole.ADMIN`).
- [ ] **Step 2:** `cd apps/backend && npx jest test/participants.service.spec.ts` — Expected: os novos FALHAM (método e DTO inexistentes), os antigos passam.
- [ ] **Step 3: Implementar `UpdateParticipantDataDto`** (`class`, `class-validator`, padrão do `AddParticipantDto`): `name` com `@ValidateIf(v => v !== undefined)` + `@IsString @IsNotEmpty` (trim via `@Transform`) + `@MaxLength(200)`; `email` com `@ValidateIf(v => v != null)` + `@IsEmail`; `cnhCategory` com `@ValidateIf(v => v != null)` + `@IsIn(CNH_CATEGORIES)`; `cnhExpiration` com `@ValidateIf(v => v != null)` + validador que exige `AAAA-MM-DD`, ano ≥ 1900 e data real (round-trip `new Date(v).toISOString().slice(0,10) === v`). Mesmo critério de data do `AddParticipantDto` se ele já tiver um; reaproveitar.
- [ ] **Step 4: Implementar `updateParticipantData(...)`** no service: carrega `trainingParticipant` (404 se não achar) com `participant`, `certificate` e `assessment`; corpo sem campo definido → `BadRequestException('Nenhum dado para atualizar')`; calcula `docsAffected` (nome trimado, categoria ou data diferentes dos gravados; data comparada como `AAAA-MM-DD`); numa `$transaction`: `participant.update` só com as chaves presentes (`cnhExpiration` string → `new Date(...)`, `null` → `null`) e, se `docsAffected` e (há certificado ou `assessment.reportPdfUrl`), `certificate.deleteMany` + `practicalAssessment.updateMany` (relatório zerado); depois do commit, apaga os arquivos (`certificates`/`reports`, caminho = parte da URL depois de `/certificates/` e `/reports/`, como em `editAssessment`) com `.catch` + `Logger.warn`; devolve `withPublicParticipant(<registro recarregado com participant>)` + `documentsCleared`.
- [ ] **Step 5: Controller:** `@Patch('participants/:participantId')` com `JwtAuthGuard, RolesGuard`, `@Roles(UserRole.ADMIN)`, `@ApiOperation`, corpo `UpdateParticipantDataDto`. Declarar **depois** de `@Patch('participants/:participantId/type')` não é necessário (rotas distintas), mas conferir que não conflita com `GET participants/import/template`.
- [ ] **Step 6:** `npx jest test/participants.service.spec.ts && npx jest && npx tsc --noEmit` — Expected: tudo verde (480+ testes), sem erro de tipo.
- [ ] **Step 7: Commit:** `git add apps/backend/src/participants apps/backend/test/participants.service.spec.ts && git commit -m "feat(backend): admin edita nome, email e cnh do participante e apaga os documentos gerados"`

### Task 2: Backend — `GET /participants/:participantId/signature`

**Files:**
- Modify: `apps/backend/src/participants/participants.service.ts`, `apps/backend/src/participants/participants.controller.ts`
- Test: `apps/backend/test/participants.service.spec.ts`

**Interfaces:**
- Consumes: `StorageService.getSignedUrl(bucket, path, expiresIn)`, `SIGNATURE_BUCKET`.
- Produces: `ParticipantsService.getSignaturePreview(trainingParticipantId: string): Promise<{ url: string | null }>`; rota `GET participants/:participantId/signature` (ADMIN, `Cache-Control: no-store`).

- [ ] **Step 1: Testes que falham:** `'devolve a URL assinada de 300 s da assinatura salva'` (`getSignedUrl` chamado com `('signatures', path, 300)`); `'sem assinatura: { url: null } e não assina nada'`; `'falha ao assinar vira { url: null }, sem erro'`; `'404 quando o participante não existe'`; `'só ADMIN'` (metadados do controller).
- [ ] **Step 2:** `npx jest test/participants.service.spec.ts` — Expected: os novos FALHAM.
- [ ] **Step 3: Implementar** o método (lê `participant.signaturePath` por `trainingParticipant.findUnique`; erro de `getSignedUrl` capturado) e a rota com `@Header('Cache-Control', 'no-store')`. Constante nova `SIGNATURE_ADMIN_PREVIEW_TTL_SECONDS = 300` ao lado de `SIGNATURE_PREVIEW_TTL_SECONDS`.
- [ ] **Step 4:** `npx jest && npx tsc --noEmit` — Expected: verde.
- [ ] **Step 5: Commit:** `git add apps/backend/src/participants apps/backend/test/participants.service.spec.ts && git commit -m "feat(backend): admin le a assinatura do participante por url assinada de curta duracao"`

### Task 3: Web — `EditParticipantModal`

**Files:**
- Create: `apps/web/src/features/training-sessions/edit-participant-modal.tsx`, `apps/web/src/features/training-sessions/edit-participant-modal.module.css`
- Reaproveita: `assessment-confirm-dialog.module.css` (overlay, dialog, title, actions, cancelBtn, confirmBtn, savingRow), `CNH_CATEGORIES`, `clientApi`.

**Interfaces:**
- Produces: `export function EditParticipantModal(props: { participant: TrainingParticipant; canEdit: boolean; hasAssessmentToEdit: boolean; onClose: () => void; onSaved: (documentsCleared: boolean) => void; onEditTimes: () => void; onRemoveSignature: () => void })`. `participant` é sempre a versão atual da lista (a aba a passa por id, então some o preview quando `hasSignature` vira `false`). `canEdit` = regra atual da aba (`PLANEJADO`/`EM_ANDAMENTO`): controla só "Remover assinatura". `hasAssessmentToEdit` = `canEditTimes && !!participant.assessment && participant.status !== 'EM_AVALIACAO'`.
- Chamadas: `PATCH /participants/${participant.id}` e `GET /participants/${participant.id}/signature` → `{ url: string | null }`.

- [ ] **Step 1: Implementar o componente.** Título "Editar participante — {nome}". Campos: nome (obrigatório), e-mail (opcional), categoria da CNH (`<select>` com `CNH_CATEGORIES` e opção vazia), validade da CNH (`<input type="date">`, valor `AAAA-MM-DD`; ano com 4 dígitos começando em `20`, mesma regra de `isValidExpiration` do `use-add-participant-form.ts`; vencida é aceita, e se vencida mostra uma dica "CNH vencida" em vermelho, sem bloquear). Valores iniciais de `participant` (e-mail/CNH vazios viram `''`). "Salvar" só habilita com nome preenchido, e-mail vazio ou com `@`, validade vazia ou válida e algo diferente do original; manda **só os campos alterados**, com `''` → `null` para e-mail, categoria e validade (nome nunca vira `null`). Sucesso: `onSaved(response.documentsCleared)`. Erro: mensagem no modal (`role="alert"`), sem fechar. Esc fecha (não durante o salvamento). CPF aparece só como texto mascarado (`formatCpf`), não editável.
- [ ] **Step 2: Preview da assinatura.** Se `participant.hasSignature`, no `useEffect` busca a URL e mostra `<img>` (alt "Assinatura de {nome}") num quadro branco com borda e legenda "Assinatura da inscrição"; durante a busca, um espaço reservado de mesma altura; `url: null` ou erro → "Não foi possível carregar a assinatura."; ignorar resposta que chegue depois de desmontar ou de `hasSignature` virar `false`. Sem assinatura, a seção não renderiza.
- [ ] **Step 3: "Outras correções".** Seção só se `hasAssessmentToEdit || (participant.hasSignature && canEdit)`: botão "Corrigir data e horário da avaliação" (chama `onEditTimes`, `title` com `formatAssessmentWhen` movido para um util exportado do próprio modal ou de `@/lib/assessment-times`) e botão "Remover assinatura" (chama `onRemoveSignature`), ambos desabilitados durante o salvamento.
- [ ] **Step 4:** `cd apps/web && npm run type-check` — Expected: sem erros.
- [ ] **Step 5: Commit:** `git add apps/web/src/features/training-sessions/edit-participant-modal.tsx apps/web/src/features/training-sessions/edit-participant-modal.module.css && git commit -m "feat(web): janela de editar participante com preview da assinatura"`

### Task 4: Web — lápis na linha e limpeza dos ícones

**Files:**
- Modify: `apps/web/src/features/training-sessions/participants-tab.tsx`, `apps/web/src/features/training-sessions/participants-tab.module.css`

**Interfaces:**
- Consumes: `EditParticipantModal` (Tarefa 3), `AssessmentTimesModal`, `removeSignature(p)` e `confirm` já existentes na aba.

- [ ] **Step 1: Alterar a aba:** remover do status o botão do relógio (`timesBtn`) e, da coluna de ações, o botão da caneta (`signatureBtn`); acrescentar o botão do lápis (`Pencil` do lucide-react, classe nova `editBtn`, `title="Editar participante"`, `aria-label` com o nome) antes da lixeira. A coluna de ações aparece para `!readOnly` (hoje só com `canEdit`): o lápis vale em qualquer status da sessão, como o relógio valia; checkbox, tipo e lixeira continuam atrás de `canEdit`. Ajustar `totalCols` e o `<th>` da coluna. Estado `editTargetId: string | null`; a janela recebe o participante **atual** de `session.participants` por id. `onEditTimes` fecha a edição e seta `timesTarget`; `onRemoveSignature` chama `removeSignature(p)` (a janela de edição continua aberta e o preview some quando o `onRefresh` traz `hasSignature:false`); `onSaved(documentsCleared)` fecha, mostra `toast.success` ("Dados atualizados." ou "Dados atualizados. Certificado e relatório apagados: gere os documentos de novo.") e `await onRefresh()`.
- [ ] **Step 2:** Remover imports e CSS mortos (`Clock`, `PenLine`, `.timesBtn`, `.signatureBtn`); manter `formatAssessmentWhen` onde a Tarefa 3 o deixou.
- [ ] **Step 3:** `cd apps/web && npm run type-check && npx next build` — Expected: sem erros e sem avisos de variáveis não usadas.
- [ ] **Step 4: Commit:** `git add apps/web/src/features/training-sessions && git commit -m "feat(web): lapis de editar participante substitui os icones de horario e assinatura"`

### Task 5: App — dados e repositório

**Files:**
- Modify: `apps/mobile/simtc/lib/data/models/session_participant.dart`, `apps/mobile/simtc/lib/data/repositories/participant_repository.dart` (⚠️ já tem 4 linhas alheias não commitadas: stage parcial), possivelmente o ponto onde o `syncSession` monta o `ParticipantsCompanion`.
- Test: `test/data/models/session_participant_test.dart`, `test/data/repositories/participant_repository_test.dart`

**Interfaces:**
- Produces: `SessionParticipant.email` (`String?`, lido de `participant['email']` no `fromJson` e de `row.email` no `fromRow`); `Future<Result<bool>> ParticipantRepository.updateData(String participantId, {required String name, required String? email, required String? cnhCategory, required String? cnhExpiration})` — `Success(documentsCleared)`; falha com `Failure(error, mensagem)`.
- Consome: `PATCH /participants/{id}` (Tarefa 1).

- [ ] **Step 1: Testes que falham:** `fromJson`/`fromRow` trazem `email`; `updateData` — (a) 200 com `documentsCleared:true`: o cache (`participants`) passa a ter o novo nome, e-mail e CNH e o `markSessionChanged(sessionId)` é chamado, `Success(true)`; (b) `PATCH` enviado com os quatro campos (`email`/CNH `null` quando vazios) em `/participants/{id}`; (c) `ApiException` de rede: `Failure` com `error.message` ("conecte-se…") e **cache intocado**; (d) 400/404: `Failure` com a mensagem do servidor; (e) outro erro: mensagem genérica `Não foi possível salvar o participante. Tente de novo.`; (f) resposta sem `documentsCleared` vale `false`.
- [ ] **Step 2:** `cd apps/mobile/simtc && flutter test test/data` — Expected: novos FALHAM.
- [ ] **Step 3: Implementar.** Conferir que o `syncSession` já grava `email` na tabela (a coluna existe); se não, gravar de `participant['email']`. Atualização do cache só depois do 200; falha ao gravar o cache não vira erro (o próximo sync corrige), como no `unassign`.
- [ ] **Step 4:** `flutter test && flutter analyze` — Expected: verde, sem avisos.
- [ ] **Step 5: Commit** (stage parcial no repositório): `git commit -m "feat(mobile): repositorio edita os dados do participante e guarda o email"`

### Task 6: App — tela de edição e menu ⋮

**Files:**
- Create: `lib/ui/edit_participant/edit_participant_screen.dart`, `lib/ui/edit_participant/edit_participant_viewmodel.dart`
- Modify: `lib/router.dart` (`AppRoutes.editParticipant(sessionId, participantId)` e rota filha `participants/:participantId/edit` com `_adminPage` e `AdminDialogSize.addParticipant`), `lib/app_providers.dart` só se algo novo precisar ser injetado, `lib/ui/session_detail/session_detail_viewmodel.dart`, `lib/ui/session_detail/session_detail_screen.dart` e `lib/ui/session_detail/participant_row.dart` (⚠️ os dois últimos têm edições alheias: stage parcial)
- Test: `test/ui/edit_participant/*`, `test/ui/session_detail/session_detail_screen_test.dart` (+ `participant_row` se houver teste)

**Interfaces:**
- Consumes: `ParticipantRepository.updateData` e `SessionParticipant.email/cnhCategory/cnhExpiration` (Tarefa 5), `cnhCategories`, `isValidEmail`, utilitários de data de calendário já usados no formulário de adicionar (`utils/calendar_date.dart`), `ConnectivityService`.
- Produces: `EditParticipantViewModel({required String sessionId, required String participantId, required ParticipantRepository participantRepository, required ConnectivityService connectivity})` com `name/email/cnhCategory/cnhExpirationText`, `canSave`, `isSaving`, `errorMessage`, `Future<bool> save()` (`true` = salvo; guarda `documentsCleared` para a tela mostrar o aviso); `SessionDetailViewModel.showsAdminMenu(p) => isAdmin` e `canUnassign(p)` (a regra antiga: ADMIN e situação `other`), com `unassignAsAdmin` passando a conferir `canUnassign`.

- [ ] **Step 1: Testes que falham.**
  - VM: campos iniciais vêm do participante do cache (CNH de `AAAA-MM-DD` para `dd/mm/aaaa`); `canSave` exige nome, e-mail vazio ou válido, e CNH ou vazia ou categoria + data completas e válidas, e alguma mudança; validade vencida é aceita; `save()` sem rede não chama o repositório e deixa `errorMessage` "Conecte-se para editar o participante."; `save()` ok devolve `true` e expõe `documentsCleared`; falha do servidor mantém a tela aberta com a mensagem; duplo toque em Salvar chama o repositório uma vez.
  - Tela: renderiza os quatro campos com os valores; CPF mascarado como texto; "Salvar" desabilitado até haver mudança; CNH vencida aparece em vermelho; ao salvar com `documentsCleared`, a tela fecha devolvendo `true` e a lista mostra "Certificado e relatório apagados; gere de novo no painel.".
  - Lista: ADMIN vê o ⋮ em **toda** linha (não só de quem está com outro consultor); consultor não vê; o ⋮ fica **acima da seta** (a seta continua onde a linha abre algo) — a linha `other` (sem `onTap`) segue sem seta, como hoje; o menu de linha própria tem só "Editar participante"; o de linha `other` tem "Desatribuir participante" e "Editar participante"; sem conexão o item "Editar participante" fica desabilitado (a faixa de offline já explica); "Desatribuir" mantém a regra antiga (`_adminActionsEnabled`, incluindo sessão encerrada). Os testes antigos do ⋮ (chaves `menu-<id>`, `desatribuindo-<id>`) continuam passando.
- [ ] **Step 2:** `flutter test test/ui/edit_participant test/ui/session_detail` — Expected: novos FALHAM.
- [ ] **Step 3: Implementar.** Reaproveitar os campos do `add_participant_screen.dart` (nome, e-mail, seletor de categoria, campo de data com máscara `dd/mm/aaaa`); se forem widgets privados, extrair para `lib/ui/core/widgets/` sem mudar o comportamento da tela de adicionar (os testes dela têm de continuar verdes). Rota abre por `_pushAdmin`, como `participants/new`; ao voltar com `true`, a lista mostra a mensagem do `documentsCleared` (se houver) e dispara `refresh()`. `ParticipantRow`: com `menu != null`, o lado direito vira uma `Column` com o ⋮ (alvo de 48 dp) em cima e a seta embaixo quando `onTap != null`; sem `onTap`, só o menu.
- [ ] **Step 4:** `flutter test && flutter analyze` — Expected: tudo verde, sem avisos.
- [ ] **Step 5: Commit** (stage parcial nos arquivos da lista): `git commit -m "feat(mobile): admin edita o participante pelo menu do card"`

### Task 7: Documentação e verificação final

**Files:**
- Modify: `apps/backend/CLAUDE.md` (PATCH e GET novos, regra dos documentos apagados), `apps/web/CLAUDE.md` (lápis e janela), `apps/mobile/simtc/CLAUDE.md` (edição de participante, endpoints do Passo 5 de "Versões e publicação": acrescentar `PATCH /participants/:id` e `GET /participants/:id/signature` não — o app só usa o `PATCH`), `CLAUDE.md` da raiz (uma linha em "Regras de negócio que cruzam os apps"). Esses arquivos estão no `.gitignore`: ficam só em disco, sem commit (avisar o João).

- [ ] **Step 1:** Atualizar os quatro arquivos.
- [ ] **Step 2: Verificação completa:** `cd apps/backend && npx jest && npx tsc --noEmit`; `cd apps/web && npm run type-check && npx next build`; `cd apps/mobile/simtc && flutter test && flutter analyze` — Expected: tudo verde, sem avisos.
- [ ] **Step 3 (João):** deploy do backend antes de publicar o app; conferir na web (lápis, preview, salvar nome e ver certificado sumir) e no aparelho (⋮ sobre a seta, editar CNH vencida, sem internet).

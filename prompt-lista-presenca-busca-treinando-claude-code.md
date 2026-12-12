<papel>
Você vai implementar duas features da seção "Análise" do web no monorepo SIMTC (backend NestJS + web Next.js):

1. **Lista de presença em PDF**: o admin gera a lista e ela fica guardada; o cliente baixa a mesma lista no portal.
2. **Busca de treinando por CPF ou nome.**

O app mobile **não muda**.

Use o plugin **superpowers** no mesmo padrão já usado neste repo: planos em `docs/superpowers/plans/`; ledger, briefs e reports em `.superpowers/sdd/`.

Rode a sessão principal com **Opus** (selecione em `/model`). O Opus também faz tudo que pede o modelo mais forte: risco e revisão.

Não crie arquivos de agente (`.claude/agents/`). Quando precisar de subagente, use as skills do superpowers e escolha o modelo no próprio despacho.
</papel>

<leia_primeiro>
1. `CLAUDE.md` da raiz, `apps/backend/CLAUDE.md` e `apps/web/CLAUDE.md`.
2. `brainstorm-lista-presenca-busca-treinando.md`: spec das duas features, com decisões D1–D7, schema, endpoints, conteúdo do PDF, telas, commits e verificação. **É a fonte de verdade.**
3. `docs/superpowers/plans/2026-12-07-nomes-arquivos-download.md` e `docs/superpowers/plans/2026-12-01-editar-participante.md`: modelo de estrutura de plano deste repo.
   - Cabeçalho "Para agentes", Objetivo, Arquitetura, Stack, Spec.
   - Restrições e Pontos de atenção na revisão.
   - Tasks com checkbox.
4. Só os trechos necessários de:
   - `apps/backend/prisma/schema.prisma` (`TrainingSession`, `Participant`, `TrainingParticipant`, `Course`).
   - `apps/backend/src/reports/` (controller, service e module).
   - `apps/backend/src/certificates/certificates.module.ts`.
   - `apps/backend/src/certificates/pdf-generator.service.ts`: `renderAssessmentReport`, `limiter`, `compileTemplate`, `getAssetDataUrl`.
   - `apps/backend/src/certificates/certificates.service.ts`:
     - assinatura do participante inline em `generateOne`, por volta da linha 148;
     - `resolveConsultantSignatureUrl`;
     - upload do relatório, com troca de caminho e exclusão do anterior, por volta das linhas 338–348;
     - `getAssessmentReportDownloadUrl`, por volta da linha 471.
   - `apps/backend/src/certificates/document-names.util.ts` e `templates/assessment-report.html` (cabeçalho, rodapé e `@page`).
   - `apps/backend/src/training-sessions/training-sessions.service.ts` (`deleteSession`).
   - `apps/backend/src/participants/participant-view.util.ts` (`withPublicParticipant`).
   - `apps/backend/test/reports.service.spec.ts` e `apps/backend/test/pdf-generator.service.spec.ts`.
   - `apps/web/src/app/(admin)/reports/page.tsx` e `apps/web/src/app/(admin)/reports/[id]/page.tsx`.
   - `apps/web/src/app/(client)/my-company/trainings/[id]/training-detail-client.tsx`: padrão `download-url` + `window.open`.
   - `apps/web/src/components/sidebar/sidebar.tsx` e um modal existente do web, para reaproveitar componentes e estilo.
</leia_primeiro>

<fluxo>
1. **Plano:** use `superpowers:writing-plans` para gerar `docs/superpowers/plans/2026-12-07-lista-presenca-busca-treinando.md` a partir do brainstorm, quebrando as fases abaixo em tasks. No cabeçalho "Para agentes", indique `superpowers:subagent-driven-development` e o **modelo de cada task** (tabela abaixo). Mostre o plano ao usuário e espere aprovação antes de codar.
2. **Execução:** `superpowers:subagent-driven-development`, uma task por vez, um commit por task, ledger em `.superpowers/sdd/2026-12-07-lista-presenca-busca-treinando/`. Para o paralelismo indicado abaixo, use `superpowers:dispatching-parallel-agents`.
3. **Fechamento:** `superpowers:requesting-code-review`, com revisor em Opus e sem acesso ao raciocínio do implementador. Depois, `superpowers:verification-before-completion` antes de declarar pronto.

**Fases:**

- **Fase 0 (sessão principal):** schema e migration de `TrainingSession.attendanceListUrl String?` e `attendanceListGeneratedAt DateTime?`. Depois, `prisma:generate`.
- **Fase A (backend, lista):**
  - export do `PdfGeneratorService`;
  - helper de assinatura do participante;
  - template `attendance-list.html` e `renderAttendanceList`;
  - nome de arquivo no `document-names.util.ts`;
  - DTO, `generateAttendanceList` e `getAttendanceListDownloadUrl`;
  - limpeza do arquivo em `deleteSession`;
  - testes.
- **Fase B (backend, busca):** `GET /reports/participants/search` e os testes.
- **Fase C (web, admin):** em `/reports/[id]`, o botão, o modal (itens + presentes), a linha "gerada em ... · Baixar" e o aviso de substituição.
- **Fase D (web, portal):** o botão "Lista de presença" em `/my-company/trainings/[id]`, só quando a lista existe.
- **Fase E (web, busca):** a página `/reports/participants` e o item "Buscar Treinando" no sidebar (ADMIN).
- **Fase F:** verificação ponta a ponta contra a linha de base e o roteiro manual (ver `<encerramento>`).
</fluxo>

<codigo_escrito_uma_vez>
Regra do usuário. Vale para o plano e para todos os subagentes:

- **Nada de código descartável.** Não escreva protótipo, spike, script de teste em `/tmp` nem versão provisória para depois apagar e reescrever. Cada trecho é escrito **uma vez, no arquivo e no lugar definitivos**.
- **O plano não traz a implementação pronta.** Ele descreve arquivos, assinaturas e tipos, comportamento esperado, casos de borda e critérios de teste, sem blocos de código completos. A exceção é o SQL da migration, que já é o código final.
- **Dúvida sobre API de lib** (Handlebars, Puppeteer `PDFOptions`, Prisma `mode: 'insensitive'`) se resolve lendo o código-fonte ou o `.d.ts` do pacote, não com experimento.
- **Testes não são descartáveis:** ficam no repo como parte da entrega.
- **Verificar não é prototipar:** continua obrigatório rodar `type-check`, `jest` e `next build`, e subir `npm run dev:backend` para gerar um PDF real.
- **Se estiver errado, corrige no lugar**, sem reescrever a feature do zero.
</codigo_escrito_uma_vez>

<modelos_e_quando_delegar>
Delegue **só quando compensa**: um subagente relê tudo do zero, então uma tarefa pequena de decisão sai mais barata feita na sessão principal.

| Trabalho | Quem faz | Modelo |
|---|---|---|
| Fase 0 (schema, migration, generate), correções de revisão de 1–5 linhas, mensagens de commit | Sessão principal, sem subagente | Opus |
| Microtarefas mecânicas: linha de base de testes, rodar `type-check`, `jest` ou `next build` e devolver só as falhas, `git diff --stat` | Subagente | **Haiku** |
| Fases A, B, C, D e E | Subagente implementador | Sonnet |
| Revisão final do diff contra o brainstorm | Subagente revisor | Opus |

**Paralelismo**, só depois que a Fase 0 estiver commitada:

- **A ∥ C** e **B ∥ E**: backend e web, arquivos disjuntos. O contrato dos endpoints está no brainstorm.
- **B só depois de A**: as duas mexem em `reports.controller.ts`, `reports.service.ts` e `reports.service.spec.ts`.
- **D depois de C**: D reaproveita o tipo e o texto do download.
- A Fase F fica por último.
</modelos_e_quando_delegar>

<global_constraints>
Copie para as "Restrições" do plano:

**Código e commits**
- **Código escrito uma vez** (ver bloco acima).
- **Árvore suja:** o `git status` tem muitos arquivos `M` que são só fim de linha (CRLF), inclusive o `schema.prisma`. Também há pelo menos uma mudança real não commitada de outro trabalho, em `certificates/templates/assessment-report.html`. Regras:
  - nunca `git add -A` nem `git add .`;
  - nunca `git restore`, `checkout` ou `stash`;
  - commitar só os arquivos e hunks desta feature (`git add <caminho>` ou `git add -p`), conferindo `git diff --cached --stat`. No `schema.prisma`, use `git add -p` e só os hunks dos dois campos.
- Commits: uma linha, em português, sem acento, `tipo(escopo): descricao`, **sem `Co-Authored-By`**. Use a sequência da seção 5 do brainstorm.
- Testes pré-existentes que já falham não são regressão. Registre a linha de base na primeira task (Haiku) e compare no fim.

**Banco**
- Nunca `prisma migrate reset` nem `db push`.
- Migration contra o **dev**: `npm run prisma:migrate:dev -- --create-only --name add_training_session_attendance_list`. Revise o SQL: só pode haver os dois `ADD COLUMN` em `"TrainingSession"`, `TEXT` e `TIMESTAMP(3)`, ambos nulos. Aplique com `npm run prisma:migrate:deploy` e depois `npm run prisma:generate`.
- **Se o Prisma acusar drift ou oferecer reset, aborte.** Nesse caso, crie a pasta `prisma/migrations/20261207120000_add_training_session_attendance_list/migration.sql` à mão, com o mesmo SQL, e aplique com `migrate:deploy`.

**Storage e PDF**
- **Storage:** bucket `reports`, caminho `{sessionId}/lista-presenca-{timestamp}.pdf`. Grave os campos no banco **antes** de apagar o arquivo anterior (best-effort, `.catch(() => null)`), no mesmo padrão do relatório de avaliação. O download é por signed URL de 300 s, com o nome vindo do `document-names.util.ts` (`AAAA-MM-DD-Empresa-lista-presenca.pdf`, data em UTC; sem data, só `Empresa-lista-presenca.pdf`).
- **`PdfGeneratorService`:** exporte do `CertificatesModule` e importe o módulo no `ReportsModule`. **Nunca** liste o service de novo em `providers`: isso criaria um segundo Chromium e um segundo limitador, e o VPS de produção tem 1 vCPU. O render da lista passa pelo mesmo `limiter`.
- **Assinatura do participante:** extraia o trecho inline de `generateOne` para um helper usado pelo certificado e pela lista. O certificado não pode mudar de comportamento. Gere as signed URLs com concorrência pequena, usando `import pLimit = require('p-limit')`: o backend não tem `esModuleInterop`, então um import default quebra em runtime. Sem assinatura, ou com falha no Storage, a linha sai em branco e o PDF sai mesmo assim.
- **Template:**
  - texto com `{{ }}` escapado, nunca `{{{ }}}`; itens livres e nomes podem ter `<`, `&` e aspas;
  - A4 retrato;
  - `thead { display: table-header-group }` e `tr { break-inside: avoid }`;
  - "Página X de Y" no rodapé nativo do Chromium;
  - colunas **só Nº, Nome e Assinatura**: sem CPF e sem assinatura do instrutor (D3, D4). O instrutor aparece só pelo nome, no cabeçalho.

**Regras da lista**
- A data é a `TrainingSession.date`, **sem edição** (D5): o modal só mostra a data. Sem data → 400 e botão desabilitado, com a dica "Cadastre a data do treinamento".
- Treinamento `CANCELADO` → 400 e botão desabilitado.
- Os presentes vêm em `trainingParticipantIds`, com pelo menos 1. O backend busca por `trainingSessionId` + ids; **qualquer id fora do treinamento → 400**. Nome, ordem e assinatura nunca vêm da tela.
- Itens: no máximo 40, até 300 caracteres cada, com trim; vazios são descartados.
- A ordem dos nomes é `Intl.Collator('pt-BR')`, no backend.
- Presença e itens **não são guardados** (D7), e desmarcar alguém não muda status nem certificado.
- **Permissões:**
  - geração: só ADMIN, com `@Roles(UserRole.ADMIN)`;
  - download: ADMIN, ou CLIENT só da própria empresa (403 fora dela, 404 sem lista);
  - busca: só ADMIN.
  - O `ReportsController` hoje aceita CLIENT e CONSULTANT nos endpoints existentes. Não mude esses endpoints.

**Regras da busca**
- 11 dígitos, depois de `replace(/\D/g, '')` → `findUnique` por CPF.
- Qualquer outro texto: trim, pelo menos 3 letras (senão 400), `contains` + `mode: 'insensitive'`, `take: 20`.
- A resposta passa por `withPublicParticipant` e nunca expõe `signaturePath`.

**Contrato e deploy**
- **Contrato com o app:** os campos novos em `TrainingSession` são opcionais, o app os ignora, e nenhum endpoint existente muda de formato. Sem versão nova do APK.
- **Ordem de deploy**, para registrar no plano: backend (a migration roda no `prisma migrate deploy` do container) → web.
</global_constraints>

<review_focus>
Copie para os "Pontos de atenção na revisão" do plano:

1. `PdfGeneratorService` continua **uma instância só**: exportado, não declarado de novo no `ReportsModule`.
2. Os ids de presentes são validados contra o treinamento. Um id de outro treinamento dá 400, e nenhum nome dele aparece no PDF nem na resposta.
3. Na regeração, o novo caminho é gravado **antes** de o anterior ser apagado. Uma falha ao apagar não derruba a geração. `deleteSession` também apaga a lista do bucket `reports`.
4. Download do CLIENT: 403 para treinamento de outra empresa, 404 sem lista. O botão do portal só aparece com `attendanceListUrl`.
5. PDF:
   - nome com acento fica na ordem certa;
   - item com `<b>` e `&` sai escapado;
   - quem não tem assinatura sai com a linha em branco;
   - uma turma de 40+ quebra a página sem cortar linha e repete o cabeçalho da tabela.
6. A extração do helper de assinatura do participante **não muda o certificado**. Exigir que os testes do `certificates.service.spec.ts` continuem passando sem alteração de expectativa.
7. Busca: CPF com máscara é normalizado; nome com menos de 3 letras dá 400; `signaturePath` não vaza; CONSULTANT e CLIENT recebem 403.
</review_focus>

<encerramento>
Entregue ao usuário:

- a lista de commits;
- a verificação real contra a linha de base (`type-check`, `jest`, `next build`);
- os achados do revisor que ficaram em aberto;
- o roteiro de teste manual abaixo.

**Roteiro de teste manual:**

1. Web admin, num treinamento com data e pelo menos 30 inscritos, incluindo alguém sem assinatura (importado por planilha):
   - desmarcar 2 itens e 3 participantes;
   - adicionar um item livre com `&`;
   - gerar e conferir o PDF: ordem, ausentes fora, linha em branco, quebra de página.
2. Gerar de novo: o aviso de substituição aparece, a data "gerada em" muda e o arquivo antigo some do bucket `reports` no Supabase do dev.
3. Treinamento sem data e treinamento `CANCELADO`: o botão fica desabilitado, com a dica.
4. Portal do cliente, logado como CLIENT da empresa: o botão aparece e baixa a mesma lista. Em treinamento sem lista, o botão não aparece. Pedir o `download-url` de outra empresa dá 403.
5. Buscar Treinando:
   - CPF com e sem máscara;
   - parte do nome;
   - nome de 2 letras (dá erro);
   - clicar num treinamento abre `/reports/[id]`.
6. Excluir um treinamento de teste com lista gerada: o arquivo sai do bucket.
7. Lembrete: a migration chega à produção no deploy do backend, pelo EasyPanel.
</encerramento>

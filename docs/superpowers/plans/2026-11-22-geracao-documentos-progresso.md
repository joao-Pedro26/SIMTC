# Geração de documentos com progresso e retomada — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

> **Para agentes:** tasks em ordem (1 → 4), cada uma depende da anterior. Implementador: haiku (sonnet se travar). Revisor: sonnet/opus. A Task 5 é QA manual do João.

**Goal:** "Gerar Documentos" vira uma tarefa em background no servidor, com progresso "X de Y", que grava cada documento assim que fica pronto, sobrevive a fechar o modal/aba e, se o servidor reiniciar, deixa salvos os já gerados e pendentes os demais.

**Architecture:** Novo tipo `GENERATE_DOCUMENTS` no `BulkOperationJob` (mesma infra do envio em lote e do ZIP: job solto no event loop, progresso no Postgres, polling em `GET /jobs/:jobId`). O `JobsService` marca como `FAILED` os jobs órfãos ao subir. Na web, um hook de polling (`useBulkJob`) é compartilhado entre o modal e a aba, que acompanha a geração mesmo com o modal fechado.

**Tech Stack:** NestJS 10, Prisma 7, Jest; Next.js 14 (App Router), React 18, CSS Modules.

**Spec:** `docs/superpowers/specs/2026-11-22-geracao-documentos-progresso-design.md`

## Global Constraints

- Sem seleção, gera para **todos** os participantes da sessão (inclusive quem já tem documento). Com seleção, só os selecionados.
- Certificado: `status === 'APROVADO'` ou `participationType === 'SOMENTE_TEORICA'`. Relatório: participante com `assessment`.
- Só ADMIN dispara; só com a sessão `CONCLUIDO`.
- Uma geração ativa (`PENDING`/`RUNNING`) por sessão. **Desvio do spec (decisão no plano):** em vez de 409, o início devolve 202 `{ jobId, alreadyRunning: true }` com o job existente. Motivo: o `clientApi` da web só preserva `message` do erro, e o efeito pedido (abrir o progresso do job em andamento) fica direto.
- Processamento em grupos de 2 participantes; `recordItemResult` chamado em sequência depois de cada grupo (ele faz lê-concatena-grava, não pode ser paralelo).
- Mensagem de job órfão de `GENERATE_DOCUMENTS`, exata: `Interrompido porque o servidor reiniciou. Os documentos já gerados foram salvos; gere novamente os pendentes.` Para os outros tipos: `Interrompido porque o servidor reiniciou. O que já foi processado foi mantido; rode a ação de novo para os itens que faltaram.`
- Textos da web, exatos: `Gerar Documentos`, `Gerar selecionados (N)`, `Gerando… X de Y` (sem dados ainda: `Gerando…`), título do modal `Gerando certificados e relatórios`, nota com o job rodando `Pode fechar: a geração continua no servidor.`
- Endpoints antigos `generate-certificates` / `generate-assessment-reports` ficam como estão. App mobile não muda.
- Backend sem `esModuleInterop`; DTO é `class` com `class-validator`; specs em `apps/backend/test/`. Rodar testes no Windows.
- Migration só com `npm run prisma:migrate:dev` contra o **dev**. Proibido `migrate reset` e `db push`.
- O working tree tem arquivos do usuário fora desta tarefa (mobile, brainstorms, planos, specs), alguns já modificados. Ficam **exatamente como estão**. Proibido `git restore`, `git checkout -- <arq>`, `git stash`, `git reset`, `git clean`. `git add` só com caminhos explícitos.
- Commits: `tipo(escopo): mensagem` em português, uma linha, minúsculas, sem ponto final, **sem `Co-Authored-By`**.

## Review Focus

1. **Dois cliques ou duas abas** gerando a mesma turma: o segundo início recebe o mesmo `jobId` com `alreadyRunning: true`, nunca um segundo job. Teste na Task 3.
2. **Servidor reinicia no meio:** o job vira `FAILED` com a mensagem de órfão. Ao reabrir a aba, `.../active` devolve `{ jobId: null }` e o botão volta ao normal. Teste na Task 2.
3. **Participante removido da sessão** entre o clique e o processamento (ou id de outra sessão): resultado `failed` "Participante não encontrado nesta sessão", e o lote segue. Teste na Task 3.
4. **Relatório falha e certificado gera:** resultado `failed` com motivo começando por `relatório:`, e o certificado gerado fica salvo (nada é desfeito). Teste na Task 3.
5. **Upload falha ao gerar de novo:** o PDF antigo não é apagado e o banco continua apontando para ele. Teste na Task 1.

---

### Task 1: Gerar de novo sem perder o PDF antigo e certificado vazio como pendente

**Files:**
- Modify: `apps/backend/src/certificates/certificates.service.ts` (`generateOne`, `generateOneAssessmentReport`, `findByTrainingSession`)
- Test: `apps/backend/test/certificates.service.spec.ts`

**Interfaces:**
- Produces: mesmas assinaturas de hoje. Muda só a ordem interna e o `findByTrainingSession` passa a devolver `certificate: null` quando `pdfUrl` está vazio.

- [ ] **Step 1: Escrever os testes que falham** (novo `describe('troca do PDF ao gerar de novo')`; o mock de `prisma` ganha `practicalAssessment: { update }`, `reportConclusionText: { findFirst }`, `assessmentCategory: { findMany }` e `trainingParticipant.findMany`)
  - `certificado: sobe o novo e grava no banco antes de apagar o antigo`: `upsert` devolve `{ id: 'cert1', pdfUrl: 'https://storage/certificates/s1/old.pdf' }`; espera `storage.delete` com `('certificates', 's1/old.pdf')` e `upload.mock.invocationCallOrder[0] < certificate.update.mock.invocationCallOrder[0] < delete.mock.invocationCallOrder[0]`.
  - `certificado: sem PDF anterior não apaga nada`: `upsert` com `pdfUrl: ''` → `storage.delete` não chamado.
  - `certificado: se o upload falhar, o antigo fica`: `upload` rejeita → `generateCertificateForParticipant` rejeita; `delete` e `certificate.update` não chamados.
  - `relatório: sobe o novo e grava no banco antes de apagar o antigo`: participante com `assessment: { id: 'a1', reportPdfUrl: 'https://storage/reports/s1/old.pdf', items: [] }`, sessão com `courseId`, `city`, `state`, `consultants: []`; `assessmentCategory.findMany` → `[]`; `reportConclusionText.findFirst` → `{ text: 'x' }`; mesma ordem `upload < practicalAssessment.update < delete('reports', 's1/old.pdf')`.
  - `relatório: se o upload falhar, o antigo fica`: `delete` e `practicalAssessment.update` não chamados.
  - `findByTrainingSession: certificado sem pdfUrl volta como null`: chamado com usuário ADMIN; `findMany` devolve um participante com `certificate: { id: 'c1', pdfUrl: '' }` e outro com `certificate: { id: 'c2', pdfUrl: 'https://x/certificates/a.pdf' }`; espera `[0].certificate` `null` e `[1].certificate.id === 'c2'`.

- [ ] **Step 2: Rodar e ver falhar**
  Run: `cd apps/backend && npx jest test/certificates.service.spec.ts`
  Expected: FAIL nos testes de ordem e no `findByTrainingSession`.

- [ ] **Step 3: Implementar**
  Nos dois geradores: guardar a URL antiga, renderizar → `upload` → `update` no banco → só então `storage.delete` do antigo, best-effort (`.catch(() => null)`) e só se houver caminho antigo. Em `findByTrainingSession`, `certificate: tp.certificate?.pdfUrl ? { ... } : null`.

- [ ] **Step 4: Rodar e ver passar**
  Run: `cd apps/backend && npx jest test/certificates.service.spec.ts`
  Expected: PASS (inclusive os testes antigos de assinatura).

- [ ] **Step 5: Commit**
```bash
git add apps/backend/src/certificates/certificates.service.ts apps/backend/test/certificates.service.spec.ts
git commit -m "fix(backend): apaga o pdf antigo so depois de gravar o novo e trata certificado sem arquivo como pendente"
```

---

### Task 2: Tipo de job `GENERATE_DOCUMENTS`, job ativo por sessão e limpeza de órfãos

**Files:**
- Modify: `apps/backend/prisma/schema.prisma` (enum `BulkJobType`)
- Create: `apps/backend/prisma/migrations/<timestamp>_add_generate_documents_job_type/migration.sql` (gerada pelo Prisma)
- Modify: `apps/backend/src/jobs/jobs.service.ts`
- Test: `apps/backend/test/jobs.service.spec.ts` (novo)

**Interfaces:**
- Produces:
  - `export type BulkJobType = 'DELETE_PARTICIPANTS' | 'SEND_CERTIFICATES' | 'DOWNLOAD_ZIP' | 'GENERATE_DOCUMENTS'`
  - `export const ORPHANED_GENERATE_DOCUMENTS_MESSAGE: string` e `export const ORPHANED_JOB_MESSAGE: string` (textos das Global Constraints)
  - `JobsService.findActiveJob(trainingSessionId: string, type: BulkJobType): Promise<BulkOperationJob | null>`: `findFirst` com `status in ['PENDING','RUNNING']`, `orderBy createdAt desc`
  - `JobsService.failOrphanedJobs(): Promise<number>`: `updateMany` de `PENDING`/`RUNNING` para `FAILED`, uma chamada para `GENERATE_DOCUMENTS` com a mensagem própria e outra para os demais tipos (`type: { not: 'GENERATE_DOCUMENTS' }`); devolve a soma dos `count`
  - `JobsService` implementa `OnApplicationBootstrap` chamando `failOrphanedJobs()` (log com `Logger` quando `count > 0`)

- [ ] **Step 1: Schema e migration**
  Adicionar `GENERATE_DOCUMENTS` ao enum. Rodar `cd apps/backend && npm run prisma:migrate:dev -- --name add_generate_documents_job_type` e conferir que o SQL é só `ALTER TYPE "BulkJobType" ADD VALUE 'GENERATE_DOCUMENTS';`. Depois `npm run prisma:generate`.

- [ ] **Step 2: Escrever os testes que falham** (`test/jobs.service.spec.ts`, prisma mockado com `bulkOperationJob: { findFirst, updateMany }`)
  - `findActiveJob busca só PENDING/RUNNING do tipo na sessão`: espera `findFirst` com `where: { trainingSessionId: 's1', type: 'GENERATE_DOCUMENTS', status: { in: ['PENDING', 'RUNNING'] } }` e `orderBy: { createdAt: 'desc' }`.
  - `failOrphanedJobs marca geração órfã com a mensagem dos documentos`: espera `updateMany` com `where: { status: { in: ['PENDING','RUNNING'] }, type: 'GENERATE_DOCUMENTS' }` e `data: { status: 'FAILED', errorMessage: ORPHANED_GENERATE_DOCUMENTS_MESSAGE }`.
  - `failOrphanedJobs marca os outros tipos com a mensagem genérica`: `where.type` `{ not: 'GENERATE_DOCUMENTS' }`, `errorMessage: ORPHANED_JOB_MESSAGE`.
  - `failOrphanedJobs devolve o total`: `updateMany` → `{ count: 2 }` e `{ count: 1 }` → `3`.
  - `onApplicationBootstrap chama failOrphanedJobs`.

- [ ] **Step 3: Rodar e ver falhar**
  Run: `cd apps/backend && npx jest test/jobs.service.spec.ts` — Expected: FAIL (métodos não existem).

- [ ] **Step 4: Implementar** os itens de "Produces" em `jobs.service.ts`.

- [ ] **Step 5: Rodar e ver passar**
  Run: `cd apps/backend && npx jest test/jobs.service.spec.ts && npm run type-check` — Expected: PASS e sem erros de tipo.

- [ ] **Step 6: Commit**
```bash
git add apps/backend/prisma/schema.prisma apps/backend/prisma/migrations/<pasta-gerada> apps/backend/src/jobs/jobs.service.ts apps/backend/test/jobs.service.spec.ts
git commit -m "feat(backend): tipo de job para gerar documentos e jobs orfaos marcados como interrompidos ao subir"
```

---

### Task 3: Job de geração de documentos e endpoints

**Files:**
- Modify: `apps/backend/src/participants/bulk-actions.service.ts`
- Modify: `apps/backend/src/participants/bulk-actions.controller.ts`
- Test: `apps/backend/test/bulk-actions.service.spec.ts`
- Modify: `apps/backend/CLAUDE.md` (Participants: ações em lote; Schema: `BulkJobType`; Infra/Jobs: limpeza ao subir; data 2026-11-22)

**Interfaces:**
- Consumes: `JobsService.findActiveJob`, `createJob`, `markRunning`, `recordItemResult`, `completeJob`, `failJob` (Task 2); `CertificatesService.generateCertificateForParticipant`, `generateReportForParticipant`.
- Produces (HTTP, usado pela Task 4):
  - `POST /api/training-sessions/:sessionId/participants/bulk-generate-documents` — ADMIN, body `BulkParticipantIdsDto`, 202 → `{ jobId: string; alreadyRunning: boolean }`. 404 `Sessão não encontrada`; 400 `Conclua o treinamento antes de gerar os documentos` se não `CONCLUIDO`.
  - `GET /api/training-sessions/:sessionId/participants/bulk-generate-documents/active` — ADMIN, 200 → `{ jobId: string | null }`.
- Produces (service):
  - `startBulkGenerateDocuments(trainingSessionId: string, participantIds: string[], user: JwtPayload): Promise<{ jobId: string; alreadyRunning: boolean }>`
  - `getActiveGenerateDocumentsJob(trainingSessionId: string): Promise<{ jobId: string | null }>`
  - privados `processBulkGenerateDocuments(jobId: string, trainingSessionId: string, participantIds: string[]): Promise<void>` e `generateDocumentsForOne(trainingParticipantId: string, trainingSessionId: string): Promise<BulkItemResult>`

- [ ] **Step 1: Escrever os testes que falham** (mock: `mockJobs.findActiveJob`; `mockPrisma.trainingSession.findUnique` já existe)
  - `startBulkGenerateDocuments recusa sessão que não está CONCLUIDO`: `{ status: 'EM_ANDAMENTO' }` → rejeita `BadRequestException`, `createJob` não chamado.
  - `startBulkGenerateDocuments devolve o job em andamento em vez de criar outro`: `findActiveJob` → `{ id: 'job-ativo' }` → `{ jobId: 'job-ativo', alreadyRunning: true }`, `createJob` não chamado.
  - `startBulkGenerateDocuments cria o job com o total de ids`: sem ativo, `processBulkGenerateDocuments` espionado → `{ jobId: 'job-1', alreadyRunning: false }` e `createJob` com `type: 'GENERATE_DOCUMENTS'`, `totalItems: 2`.
  - `generateDocumentsForOne gera os dois para aprovado com avaliação`: `findUnique` → `{ id: 'tp-1', trainingSessionId: 's1', status: 'APROVADO', participationType: 'TEORICA_E_PRATICA', participant: { name: 'Ana' }, assessment: { id: 'a1' } }` → os dois geradores chamados com `'tp-1'`, resultado `{ participantId: 'tp-1', name: 'Ana', status: 'success' }`.
  - `... só certificado para SOMENTE_TEORICA sem avaliação` → `generateReportForParticipant` não chamado, `success`.
  - `... só relatório para NAO_RECOMENDADO` → `generateCertificateForParticipant` não chamado, `success`.
  - `... pula quem não tem documento a gerar`: `PENDENTE`, `TEORICA_E_PRATICA`, sem avaliação → `{ status: 'skipped', reason: 'Sem documento a gerar: não aprovado e sem avaliação prática' }`.
  - `... falha parcial mantém o que gerou`: relatório rejeita `new Error('sem textos')` → `status: 'failed'`, `reason: 'relatório: sem textos'`, certificado chamado.
  - `... participante de outra sessão`: `trainingSessionId: 's2'` (e também `null`) → `{ status: 'failed', reason: 'Participante não encontrado nesta sessão' }`, nenhum gerador chamado.
  - `processBulkGenerateDocuments processa todos e conclui`: 3 ids → `markRunning`, `recordItemResult` 3x, `completeJob('job-1')`.
  - `processBulkGenerateDocuments marca o job como falho se algo inesperado estourar`: `recordItemResult` rejeita `new Error('db caiu')` → `failJob('job-1', 'db caiu')`, e a promise não rejeita.

- [ ] **Step 2: Rodar e ver falhar**
  Run: `cd apps/backend && npx jest test/bulk-actions.service.spec.ts` — Expected: FAIL nos testes novos.

- [ ] **Step 3: Implementar** o service (grupos de 2 com `Promise.all`, depois `recordItemResult` em sequência; o corpo de `process...` dentro de `try/catch` que chama `failJob(jobId, err.message ?? 'Falha ao gerar documentos')`) e as duas rotas no controller com `@Roles(UserRole.ADMIN)`. A rota `GET .../active` é declarada no mesmo controller (prefixo `training-sessions/:sessionId/participants`). Motivos com mais de um problema são unidos por `'; '` (`certificado: ...; relatório: ...`).

- [ ] **Step 4: Rodar a suíte inteira**
  Run: `cd apps/backend && npm test && npm run type-check` — Expected: tudo PASS, sem erros de tipo.

- [ ] **Step 5: Atualizar `apps/backend/CLAUDE.md`** com as rotas, o tipo `GENERATE_DOCUMENTS`, a limpeza de órfãos no bootstrap e a contagem de migrations (22, última `..._add_generate_documents_job_type`).

- [ ] **Step 6: Commit**
```bash
git add apps/backend/src/participants/bulk-actions.service.ts apps/backend/src/participants/bulk-actions.controller.ts apps/backend/test/bulk-actions.service.spec.ts apps/backend/CLAUDE.md
git commit -m "feat(backend): geracao de certificados e relatorios em job com progresso por participante"
```

---

### Task 4: Web — progresso, "Gerar selecionados" e acompanhamento com o modal fechado

**Files:**
- Create: `apps/web/src/lib/use-bulk-job.ts`
- Modify: `apps/web/src/components/ui/bulk-job-modal/bulk-job-progress-modal.tsx`
- Modify: `apps/web/src/features/training-sessions/documents-tab.tsx`
- Modify: `apps/web/src/features/training-sessions/training-session-detail-tabs.tsx:89-90`
- Modify: `apps/web/CLAUDE.md` (lista de `src/lib/`: `use-bulk-job.ts`)

**Interfaces:**
- Consumes: as rotas da Task 3; `GET /jobs/:jobId` (já existe).
- Produces:
  - `use-bulk-job.ts` exporta `BulkJobKind` (com `'GENERATE_DOCUMENTS'`), `BulkJobStatus`, `BulkItemResult`, `BulkJob` (movidos do modal) e `useBulkJob(jobId: string | null): { job: BulkJob | null; pollError: string }`: com `jobId` nulo não faz nada; senão faz polling a cada 1500 ms até `COMPLETED`/`FAILED`, e reinicia o estado quando o `jobId` muda.
  - `BulkJobProgressModal` ganha `closableWhileRunning?: boolean` (padrão `false`) e `runningNote?: string` (padrão o texto atual `Isso pode levar alguns instantes — não feche esta janela.`); passa a usar `useBulkJob`; `onFinished` continua disparando uma única vez.

- [ ] **Step 1: Hook e modal**
  Extrair o polling do modal para `useBulkJob`, sem mudar o comportamento do envio, do ZIP e da exclusão. Com `closableWhileRunning`, o "Fechar" fica habilitado durante a execução.

- [ ] **Step 2: Mapeamento do status do certificado**
  `certificateGenerated: !!tp.certificate?.pdfUrl` e `certificateId: tp.certificate?.pdfUrl ? tp.certificate.id : null`.

- [ ] **Step 3: Aba Documentos**
  - Estado: `genJobId: string | null`, `genModalOpen: boolean`. Hooks declarados **antes** do `return` antecipado de sessão não concluída.
  - Ao montar (sessão `CONCLUIDO` e não `readOnly`): `GET .../bulk-generate-documents/active`; se vier `jobId`, guarda em `genJobId` com o modal fechado.
  - `useBulkJob(genJobId && !genModalOpen ? genJobId : null)`, para não duplicar o polling do modal. Quando esse job chega a `COMPLETED`: `genJobId = null`, limpa a seleção, `onRefresh()`, `toast.success('Documentos gerados.')`. Em `FAILED`: igual, mas `toast.error(job.errorMessage ?? 'A geração de documentos foi interrompida.')`.
  - Clique: com `genJobId` ativo, só reabre o modal. Senão faz `POST .../bulk-generate-documents` com `selectedIds`, ou com `allParticipantIds` se não há seleção; guarda o `jobId` (novo ou o `alreadyRunning`) e abre o modal. Erro vai para `generateError`, como hoje.
  - Rótulo: com `genJobId` → spinner + `Gerando… X de Y` (sem dados: `Gerando…`); com seleção → `Gerar selecionados (N)`; senão `Gerar Documentos`.
  - Modal: `title="Gerando certificados e relatórios"`, `closableWhileRunning`, `runningNote="Pode fechar: a geração continua no servidor."`; `onFinished` limpa a seleção e chama `onRefresh()`. No `onClose`: fecha o modal e chama `onRefresh()`; se o job já terminou (`onFinished` já disparou), zera `genJobId`; senão mantém, e a aba volta a acompanhar pelo hook.
  - Remover `handleGenerateAll` e o estado `generating`.

- [ ] **Step 4: Verificar**
  Run: `cd apps/web && npm run type-check && npm run build` — Expected: sem erros; build conclui.

- [ ] **Step 5: Commit**
```bash
git add apps/web/src/lib/use-bulk-job.ts apps/web/src/components/ui/bulk-job-modal/bulk-job-progress-modal.tsx apps/web/src/features/training-sessions/documents-tab.tsx apps/web/src/features/training-sessions/training-session-detail-tabs.tsx apps/web/CLAUDE.md
git commit -m "feat(web): geracao de documentos com progresso, selecionados e acompanhamento com o modal fechado"
```

---

### Task 5: QA manual no dev (João)

- [ ] Turma concluída, sem seleção: "Gerar Documentos" → modal com "X de Y" → resumo com sucesso/pulado e motivos.
- [ ] Fechar o modal no meio: o botão mostra `Gerando… X de Y`; clicar reabre o modal; ao terminar, toast e ícones atualizados.
- [ ] Recarregar a página no meio: o botão volta em `Gerando…` (job ativo encontrado).
- [ ] Derrubar o backend no meio e subir de novo: o botão volta ao normal; já gerados verdes, demais com relógio; o job mostra a mensagem de interrompido.
- [ ] Selecionar dois participantes → `Gerar selecionados (2)` gera só eles.
- [ ] Enviar em lote, ZIP e exclusão em lote continuam com o modal travado até o fim, como antes.

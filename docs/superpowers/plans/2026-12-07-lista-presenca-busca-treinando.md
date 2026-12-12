# Lista de presença em PDF e busca de treinando — plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:subagent-driven-development, uma task por vez; paralelismo (A ∥ C, B ∥ E) com superpowers:dispatching-parallel-agents. Passos com checkbox (`- [ ]`). Ledger, briefs e reports em `.superpowers/sdd/2026-12-07-lista-presenca-busca-treinando/`.
>
> | Task | Quem | Modelo |
> |---|---|---|
> | 1. Linha de base | subagente | Haiku |
> | 2. Fase 0: schema e migration | sessão principal | Opus |
> | 3. Fase A: lista no backend | subagente implementador | Sonnet |
> | 4. Fase B: busca no backend | subagente implementador | Sonnet |
> | 5. Fase C: lista no admin web | subagente implementador | Sonnet |
> | 6. Fase D: lista no portal | subagente implementador | Sonnet |
> | 7. Fase E: tela de busca | subagente implementador | Sonnet |
> | 8. Fase F: docs, verificação e revisão final | sessão principal + Haiku (rodar suítes) + revisor Opus | — |
>
> **Ordem:** 1 → 2 (commit) → **3 ∥ 5** → 4 (depois de 3) **∥ 7** → 6 (depois de 5) → 8.
> **Quem commita é a sessão principal**, depois de revisar o diff da task: os implementadores **não** rodam `git add` nem `git commit` (dois subagentes em paralelo no mesmo índice misturariam arquivos). Os commits saem na ordem da seção 5 do brainstorm (1 → 6); uma task web pronta antes da hora espera o commit do backend de que depende.
> Revisão de cada task: a sessão principal (Opus) lê o diff contra a task e os Pontos de atenção. Revisão final do branch: subagente Opus, sem acesso ao raciocínio dos implementadores (Task 8).

**Objetivo:** o admin gera e guarda a lista de presença em PDF de um treinamento (o cliente baixa a mesma lista no portal) e busca um treinando por CPF ou nome.

**Arquitetura:** backend NestJS ganha três endpoints em `ReportsController` (gerar lista, URL de download, busca), um template Handlebars novo renderizado pelo `PdfGeneratorService` compartilhado (exportado do `CertificatesModule`) e dois campos opcionais em `TrainingSession`. A web ganha o modal de geração em `/reports/[id]`, o botão no portal do cliente e a página `/reports/participants`. App mobile e `shared-types` não mudam.

**Stack:** NestJS 10, Prisma 7, class-validator, Handlebars, Puppeteer, supabase-js, Jest; Next.js (App Router) com CSS Modules, sem runner de testes (verificação por `type-check` e `next build`).

**Spec:** `brainstorm-lista-presenca-busca-treinando.md` (decisões D1–D7; fonte de verdade).

---

## Restrições

**Código escrito uma vez**
- Nada de protótipo, spike, script em `/tmp` ou versão provisória: cada trecho é escrito uma vez, no arquivo e no lugar definitivos. Errado → corrige no lugar.
- Dúvida de API de lib (Handlebars, `PDFOptions` do Puppeteer, `mode: 'insensitive'` do Prisma) se resolve lendo o `.d.ts`/código do pacote em `node_modules`, não com experimento.
- Testes ficam no repo. Verificar (type-check, jest, next build, PDF real no dev) continua obrigatório.

**Árvore suja e commits**
- Nunca `git add -A` / `git add .`; nunca `git restore`, `checkout` ou `stash`.
- Commitar só os arquivos/hunks da task (`git add <caminho>` ou `git add -p`), conferindo `git diff --cached --stat`. No `schema.prisma`, `git add -p` só com os hunks dos dois campos.
- `apps/backend/src/certificates/templates/assessment-report.html` tem mudança alheia não commitada: **não tocar nem stagear**.
- Commits: uma linha, português, sem acento, `tipo(escopo): descricao`, **sem `Co-Authored-By`**. Mensagens fixas em cada task (seção 5 do brainstorm).
- Testes que já falham na linha de base (Task 1) não são regressão; compare no fim.

**Banco**
- Nunca `prisma migrate reset` nem `db push`.
- Migration contra o **dev**: `npm run prisma:migrate:dev -- --create-only --name add_training_session_attendance_list`; revisar o SQL (só os dois `ADD COLUMN` em `"TrainingSession"`, `TEXT` e `TIMESTAMP(3)`, nulos); aplicar com `npm run prisma:migrate:deploy`; depois `npm run prisma:generate`.
- **Se o Prisma acusar drift ou oferecer reset: abortar** e criar à mão `apps/backend/prisma/migrations/20261207120000_add_training_session_attendance_list/migration.sql` com o mesmo SQL, aplicando com `migrate:deploy`.

**Storage e PDF**
- Bucket `reports`, caminho `{sessionId}/lista-presenca-{timestamp}.pdf`. Grava os campos no banco **antes** de apagar o anterior (best-effort, `.catch(() => null)`), como o relatório de avaliação.
- Download por signed URL de 300 s, nome `AAAA-MM-DD-Empresa-lista-presenca.pdf` (data em UTC; sem data, `Empresa-lista-presenca.pdf`) vindo de `document-names.util.ts`.
- `PdfGeneratorService`: exportar do `CertificatesModule` e importar o módulo no `ReportsModule`. **Nunca** listar o service de novo em `providers` (segundo Chromium + segundo limitador; o VPS tem 1 vCPU). O render da lista passa pelo mesmo `limiter`.
- Assinatura do participante: o trecho inline de `CertificatesService.generateOne` vira um helper usado pelo certificado e pela lista; o certificado não muda de comportamento. Concorrência pequena com `import pLimit = require('p-limit')` (sem `esModuleInterop`: import default quebra em runtime). Sem assinatura ou falha no Storage → linha em branco, PDF sai.
- Template: só `{{ }}` (escapado), **nenhum `{{{ }}}`**; A4 retrato; `thead { display: table-header-group }` e `tr { break-inside: avoid }`; "Página X de Y" no rodapé nativo do Chromium; colunas **só Nº, Nome e Assinatura** (sem CPF, sem assinatura do instrutor; o instrutor aparece só pelo nome no cabeçalho).

**Regras da lista**
- Data = `TrainingSession.date`, sem edição. Sem data → 400 e botão desabilitado com a dica "Cadastre a data do treinamento". `CANCELADO` → 400 e botão desabilitado.
- `trainingParticipantIds` com pelo menos 1; o backend busca por `trainingSessionId` + ids; **qualquer id fora do treinamento → 400**. Nome, ordem e assinatura nunca vêm da tela.
- Itens: no máximo 40, até 300 caracteres cada, com trim; vazios descartados.
- Ordem dos nomes: `Intl.Collator('pt-BR')`, no backend.
- Presença e itens não são guardados; desmarcar alguém não muda status nem certificado.
- Permissões: gerar só ADMIN (`@Roles(UserRole.ADMIN)`); download ADMIN ou CLIENT da própria empresa (403 fora dela, 404 sem lista); busca só ADMIN. **Os endpoints existentes do `ReportsController` não mudam** (continuam aceitando CLIENT e CONSULTANT).

**Regras da busca**
- 11 dígitos depois de `replace(/\D/g, '')` → `findUnique` por CPF.
- Outro texto: trim, pelo menos 3 caracteres (senão 400), `contains` + `mode: 'insensitive'`, `take: 20`.
- Resposta sem `signaturePath` (via `participant-view.util.ts`).

**Contrato e deploy**
- Campos novos opcionais, ignorados pelo app; nenhum endpoint existente muda de formato. Sem APK novo.
- Ordem de deploy: backend (a migration roda no `prisma migrate deploy` do container, pelo EasyPanel) → web.

## Pontos de atenção na revisão

1. `PdfGeneratorService` continua uma instância só: exportado, não declarado de novo no `ReportsModule` (Task 3, teste de metadados do módulo).
2. Ids de presentes validados contra o treinamento: id de outro treinamento → 400, e nenhum nome dele aparece no PDF nem na resposta (Task 3).
3. Na regeração, o novo caminho é gravado antes de apagar o anterior; falha ao apagar não derruba a geração; `deleteSession` também apaga a lista do bucket `reports` (Task 3).
4. Download do CLIENT: 403 para outra empresa, 404 sem lista; o botão do portal só aparece com `attendanceListUrl` (Tasks 3 e 6).
5. PDF: nome com acento na ordem certa; item com `<b>` e `&` escapado; sem assinatura → linha em branco; turma de 40+ quebra a página sem cortar linha e repete o cabeçalho da tabela (Task 3 por teste; quebra real conferida no PDF gerado na Task 8).
6. A extração do helper de assinatura **não muda o certificado**: `certificates.service.spec.ts` passa sem alterar nenhuma expectativa (Task 3).
7. Busca: CPF com máscara normalizado; nome com menos de 3 caracteres → 400; `signaturePath` não vaza; CONSULTANT e CLIENT → 403 (Task 4).
8. O download logo depois de gerar usa `window.open` depois de um `await` longo: se o navegador bloquear o pop-up, a linha "gerada em … · Baixar" continua lá para baixar com um clique (Task 5; conferir no roteiro manual).

---

### Task 1: Linha de base (Haiku)

**Arquivos:** só leitura; grava `.superpowers/sdd/2026-12-07-lista-presenca-busca-treinando/baseline.md` e `git-status-baseline.txt`.

- [ ] `git status --porcelain > .superpowers/sdd/2026-12-07-lista-presenca-busca-treinando/git-status-baseline.txt`.
- [ ] Em `apps/backend`: `npm run type-check` e `npx jest` → anotar no `baseline.md` o total de suítes/testes e **o nome de cada teste que falha** (com a 1ª linha do erro).
- [ ] Em `apps/web`: `npm run type-check` e `npx next build` → anotar resultado e erros.
- [ ] Não alterar nenhum arquivo do repo. Sem commit.

### Task 2: Fase 0 — schema e migration (sessão principal)

**Arquivos:** `apps/backend/prisma/schema.prisma`, `apps/backend/prisma/migrations/<timestamp>_add_training_session_attendance_list/migration.sql`.

- [ ] Em `model TrainingSession`, depois de `updatedAt`: `attendanceListUrl String?` (comentário: PDF da lista de presença no bucket `reports`) e `attendanceListGeneratedAt DateTime?`.
- [ ] `npm run prisma:migrate:dev -- --create-only --name add_training_session_attendance_list` (em `apps/backend`). Drift ou oferta de reset → abortar e seguir a rota manual das Restrições.
- [ ] Conferir que o SQL é exatamente:

```sql
-- AlterTable
ALTER TABLE "TrainingSession" ADD COLUMN     "attendanceListGeneratedAt" TIMESTAMP(3),
ADD COLUMN     "attendanceListUrl" TEXT;
```

- [ ] `npm run prisma:migrate:deploy` e `npm run prisma:generate`; `npm run type-check` passa.
- [ ] Commit (`git add -p` no schema + `git add` da pasta da migration): `feat(backend): guarda a lista de presenca do treinamento no schema`

### Task 3: Fase A — lista de presença no backend (Sonnet)

**Arquivos:**
- Criar: `apps/backend/src/certificates/signature-urls.util.ts`, `apps/backend/src/certificates/templates/attendance-list.html`, `apps/backend/src/reports/dto/generate-attendance-list.dto.ts`, `apps/backend/test/attendance-list.template.spec.ts`
- Mudar: `src/certificates/certificates.module.ts`, `src/certificates/certificates.service.ts` (só `generateOne`), `src/certificates/pdf-generator.service.ts`, `src/certificates/document-names.util.ts`, `src/reports/reports.module.ts`, `src/reports/reports.service.ts`, `src/reports/reports.controller.ts`, `src/training-sessions/training-sessions.service.ts` (`deleteSession`)
- Testes: `test/reports.service.spec.ts`, `test/pdf-generator.service.spec.ts`, `test/document-names.util.spec.ts`, `test/training-sessions.service.spec.ts`; `test/certificates.service.spec.ts` **sem mudar expectativas**

**Interfaces (produz):**

```ts
// signature-urls.util.ts
export const SIGNATURE_URL_TTL_SECONDS = 300;
export function participantSignatureUrl(
  storage: Pick<StorageService, 'getSignedUrl'>,
  signaturePath: string | null | undefined,
): Promise<string | null>; // sem caminho: null sem chamar o storage; falha: null

// document-names.util.ts
export function attendanceListFileName(date: Date | null, companyName: string): string; // fallback da empresa: 'treinamento'

// pdf-generator.service.ts
export interface AttendanceListData {
  companyName: string;
  courseName: string;
  date: string;            // 'dd/mm/aaaa' (formatCalendarDate)
  location: string;        // 'Cidade/UF'
  theoryHours: string;     // '8 horas' / '1,5 horas' (toLocaleString('pt-BR'))
  instructorName: string | null; // responsável do treinamento; null se removido
  items: string[];
  rows: Array<{ number: number; name: string; signatureUrl: string | null }>;
}
renderAttendanceList(data: AttendanceListData): Promise<Buffer>;

// dto
export class GenerateAttendanceListDto { items: string[]; trainingParticipantIds: string[] }

// reports.service.ts — construtor passa a ser (prisma, pdfGenerator: PdfGeneratorService, storage: StorageService)
generateAttendanceList(id: string, dto: GenerateAttendanceListDto): Promise<{ attendanceListGeneratedAt: Date }>;
getAttendanceListDownloadUrl(id: string, user: JwtPayload): Promise<{ url: string }>;
```

Rotas (contrato usado pelas Tasks 5 e 6):
- `POST /reports/training-sessions/:id/attendance-list` — ADMIN; corpo `{ items, trainingParticipantIds }`; 201 `{ attendanceListGeneratedAt }`.
- `GET /reports/training-sessions/:id/attendance-list/download-url` — ADMIN, CLIENT; `{ url }`.
- `GET /reports/training-sessions/:id` passa a trazer `attendanceListUrl` e `attendanceListGeneratedAt` sem mudar a consulta (são escalares da sessão).

- [ ] **Testes que falham.**
  - `document-names.util.spec.ts`: `attendanceListFileName(new Date('2026-12-02T00:00:00Z'), 'CMPC')` → `'2026-12-02-CMPC-lista-presenca.pdf'`; `attendanceListFileName(null, 'Transportes São José S/A')` → `'Transportes_Sao_Jose_SA-lista-presenca.pdf'`; `attendanceListFileName(null, '***')` → `'treinamento-lista-presenca.pdf'`.
  - `pdf-generator.service.spec.ts` (fakes do arquivo): `renderAttendanceList` usa `format: 'A4'`, `landscape: false`, `displayHeaderFooter: true`, e o `footerTemplate` contém `class="pageNumber"` e `class="totalPages"`; certificado + lista abrem **um** Chromium só (`mockLaunch` 1 vez).
  - `attendance-list.template.spec.ts` (compila o HTML com `Handlebars.compile`, como os testes do `assessment-report.html` em `certificates.service.spec.ts`): o arquivo-fonte não contém `{{{`; item `'<b>Freios</b> & ABS'` sai como `&lt;b&gt;Freios&lt;/b&gt; &amp; ABS` e o HTML não contém `<b>Freios`; nome `'Ana "Zé" <x>'` sai escapado; linha com `signatureUrl` tem `<img` com o src; linha com `signatureUrl: null` não tem `<img` (busca pela marcação da linha, não pelo CSS); cabeçalhos `Nº`, `Nome`, `Assinatura` e nenhum `CPF`; CSS contém `display: table-header-group` e `break-inside: avoid`; com `items: []` o bloco "Conteúdo abordado" não aparece; empresa, curso, data, local, carga horária e instrutor aparecem.
  - `reports.service.spec.ts` (novo `describe('generateAttendanceList')`, mocks de `prisma.trainingSession.findUnique/update`, `prisma.trainingParticipant.findMany`, `pdfGenerator.renderAttendanceList`, `storage.upload/delete/getSignedUrl`; o teste antigo só ganha os dois argumentos novos no construtor):
    - `'gera so com os presentes, em ordem alfabetica pt-BR'`: presentes `Zuleica`, `Ângela`, `Bruno`, `álvaro` → `rows` com nomes `['álvaro', 'Ângela', 'Bruno', 'Zuleica']` e `number` 1..4; `findMany` chamado com `where: { trainingSessionId: 's1', id: { in: [...] } }`.
    - `'sem assinatura a linha sai em branco e falha no storage tambem'`: um sem `signaturePath` (não chama `getSignedUrl` para ele) e um com `getSignedUrl` rejeitando → os dois com `signatureUrl: null`; o PDF sai; quem tem assinatura → `getSignedUrl('signatures', path, 300)`.
    - `'itens com trim, vazios descartados'` (o DTO já entrega limpo; o service repassa `dto.items` ao render).
    - `'400 para treinamento CANCELADO'`, `'400 para treinamento sem data'`, `'404 para treinamento inexistente'`: nada é renderizado nem enviado.
    - `'400 quando algum id nao e deste treinamento'`: `findMany` devolve menos registros que os ids pedidos → `BadRequestException`; `renderAttendanceList` não é chamado; a mensagem não contém nome de participante.
    - `'ids repetidos contam uma vez'`.
    - `'sobe em reports/{id}/lista-presenca-{timestamp}.pdf, grava e so depois apaga a anterior'`: sessão com `attendanceListUrl: 'https://x/storage/v1/object/public/reports/s1/lista-presenca-1.pdf'` → `upload('reports', expect.stringMatching(/^s1\/lista-presenca-\d+\.pdf$/), buffer, 'application/pdf')`; `trainingSession.update` com `attendanceListUrl` e `attendanceListGeneratedAt`; `storage.delete('reports', 's1/lista-presenca-1.pdf')` chamado **depois** do `update` (`invocationCallOrder`); devolve `{ attendanceListGeneratedAt }`.
    - `'falha ao apagar a anterior nao derruba a geracao'`.
    - DTO (`plainToInstance` + `validate`): 41 itens inválido; item de 301 caracteres inválido; `['  a  ', '', '   ']` vira `['a']`; `trainingParticipantIds: []` inválido; item não-string inválido.
  - `describe('getAttendanceListDownloadUrl')`: ADMIN → `getSignedUrl('reports', 's1/lista-presenca-1.pdf', 300, '2026-12-02-CMPC-lista-presenca.pdf')`; CLIENT de outra empresa → 403 (mesmo sem lista); CLIENT da empresa → URL; sem lista → 404; sessão inexistente → 404.
  - Metadados: `Reflect.getMetadata('exports', CertificatesModule)` contém `PdfGeneratorService`; `Reflect.getMetadata('providers', ReportsModule)` **não** contém `PdfGeneratorService` e `imports` contém `CertificatesModule`; `ROLES_KEY` da rota de gerar = `[ADMIN]`, da de download = `[ADMIN, CLIENT]`, e as duas têm `RolesGuard` em `GUARDS_METADATA` (padrão do teste de `removeSignature` em `participants.service.spec.ts`); as rotas antigas continuam sem `@Roles`.
  - `training-sessions.service.spec.ts` (no `build` do `describe` de `deleteSession`, a sessão devolvida pelo `findUnique` ganha `attendanceListUrl`): `'deleteSession apaga a lista de presenca do bucket reports, depois do commit'` → `storage.delete('reports', 's1/lista-presenca-1.pdf')` depois do `$transaction`; sessão sem lista não chama `delete('reports', …)`.
- [ ] `npx jest reports.service pdf-generator attendance-list document-names training-sessions.service` (em `apps/backend`) → os novos falham.
- [ ] **Implementar**, nesta ordem:
  - `signature-urls.util.ts` com `participantSignatureUrl` (`storage.getSignedUrl(SIGNATURE_BUCKET, path, SIGNATURE_URL_TTL_SECONDS).catch(() => null)`); `generateOne` passa a usá-lo no lugar do trecho inline (o `signaturePath` continua fora dos dados do template). `resolveConsultantSignatureUrl` não muda.
  - `attendanceListFileName` no util de nomes (`sanitizeName(companyName, 'treinamento')`, data `toISOString().slice(0, 10)`).
  - `attendance-list.html`: `@page { size: A4 portrait; margin: … }` com margem de baixo suficiente para o rodapé nativo; cabeçalho com logo (`simLogoDataUrl`, via `{{ }}`), título "Lista de Presença", empresa, curso, data, local, "Carga horária teórica" e "Instrutor" (omitido se `null`); bloco "Conteúdo abordado" em `<ul>` só com itens; tabela Nº/Nome/Assinatura com linhas de altura fixa ~1,4 cm, imagem da assinatura contida na célula (`max-height`, `object-fit: contain`), `thead { display: table-header-group }`, `tr { break-inside: avoid }`.
  - `PdfGeneratorService.renderAttendanceList`: `this.limiter(() => …Internal(data))`, template compilado uma vez em campo próprio, logo `getAssetDataUrl('simLogoDataUrl', 'sim-logo.png')` (mesmo arquivo e chave do certificado), `renderPdf` com A4 retrato, `printBackground`, `displayHeaderFooter: true`, `headerTemplate: '<span></span>'` e um `footerTemplate` com `Página <span class="pageNumber"></span> de <span class="totalPages"></span>` (estilo inline, centralizado, 9pt).
  - `CertificatesModule`: `exports: [CertificatesService, PdfGeneratorService]`. `ReportsModule`: `imports: [CertificatesModule, StorageModule]`, `providers: [ReportsService]` só.
  - DTO: `items` com `@IsArray`, `@Transform` (trim de cada string, descarta vazias; não-string passa intacto para o validador recusar), `@ArrayMaxSize(40)`, `@IsString({ each: true })`, `@MaxLength(300, { each: true })`; `trainingParticipantIds` com `@IsArray`, `@ArrayMinSize(1)`, `@ArrayMaxSize(500)`, `@IsString({ each: true })`.
  - `generateAttendanceList`: 1) `trainingSession.findUnique` com `company`, `course`, `responsibleConsultant` (404 `Treinamento não encontrado`); 2) `CANCELADO` → 400 `Treinamento cancelado não gera lista de presença`; sem `date` → 400 `Cadastre a data do treinamento`; 3) ids sem repetição; `trainingParticipant.findMany({ where: { trainingSessionId: id, id: { in } }, include: { participant: { select: { name: true, signaturePath: true } } } })`; contagem diferente → 400 `Algum participante não pertence a este treinamento. Atualize a página e tente de novo.`; 4) ordena com `new Intl.Collator('pt-BR').compare` no nome; 5) assinaturas com `pLimit(4)` + `participantSignatureUrl`; 6) `renderAttendanceList` (`formatCalendarDate` da data, `${city}/${state}`, `${theoryHours.toLocaleString('pt-BR')} horas`); 7) upload; 8) `trainingSession.update` com URL e `generatedAt = new Date()`; 9) se havia URL anterior com caminho diferente, `storage.delete('reports', antigo).catch(() => null)`; 10) devolve `{ attendanceListGeneratedAt }`.
  - `getAttendanceListDownloadUrl`: `findUnique` com `companyId`, `date`, `attendanceListUrl`, `company.name`; 404 sem sessão; CLIENT com `companyId` diferente → 403 `Acesso negado` (antes do 404 de lista); sem `attendanceListUrl` → 404 `Lista de presença ainda não gerada`; `getSignedUrl('reports', caminho depois de '/reports/', 300, attendanceListFileName(...))`.
  - Controller: duas rotas novas com `@UseGuards(RolesGuard)` + `@Roles(...)` **no método** (o `JwtAuthGuard` da classe roda antes; as rotas antigas não mudam), `@ApiOperation`, `@Body() dto: GenerateAttendanceListDto`, `@CurrentUser()` no download.
  - `deleteSession`: guarda a sessão de `loadTrainingSession(id)` e, depois do `$transaction`, apaga `attendanceListUrl.split('/reports/')[1]` do bucket `reports` junto dos relatórios (mesmo `Promise.allSettled`).
- [ ] `npx jest && npm run type-check` (em `apps/backend`) → tudo verde, exceto as falhas da linha de base; `certificates.service.spec.ts` sem nenhuma expectativa alterada (`git diff test/certificates.service.spec.ts` vazio).
- [ ] Entregar sem commit. Sessão principal: `feat(backend): gera e guarda lista de presenca em pdf por treinamento`

### Task 4: Fase B — busca de treinando no backend (Sonnet; depois da Task 3)

**Arquivos:**
- Criar: `apps/backend/src/reports/dto/search-participants-query.dto.ts`
- Mudar: `src/reports/reports.service.ts`, `src/reports/reports.controller.ts`
- Teste: `test/reports.service.spec.ts` (novo `describe('searchParticipants')`)

**Interfaces (produz):**
- `class SearchParticipantsQueryDto { q: string }` (`@IsString`, `@MaxLength(100)`; ausente → 400).
- `ReportsService.searchParticipants(q: string): Promise<ParticipantSearchResult[]>`, rota `GET /reports/participants/search?q=` (ADMIN, `RolesGuard` no método).
- Contrato (usado pela Task 7): array (CPF sem cadastro → `[]`), cada item = `Participant` sem `signaturePath`/`signatureUpdatedAt`, com `hasSignature` (`toPublicParticipant` de `participant-view.util.ts`, a versão para o participante na raiz) e
  `trainings: Array<{ id; participationType; status; assessment: { score: number | null } | null; certificate: { id: string } | null; training: { id; date: string | null; city; state; status; company: { id; name }; course: { id; name } } }>`,
  ordenado pela data do treinamento, mais recente primeiro, sem data por último. Busca por nome ordenada por nome (`orderBy: { name: 'asc' }`), `take: 20`.

- [ ] **Testes que falham:**
  - `'CPF com mascara vira so digitos e usa findUnique'`: `q = '123.456.789-00'` → `participant.findUnique({ where: { cpf: '12345678900' }, include: … })`; `findMany` não chamado.
  - `'CPF sem cadastro devolve lista vazia'`.
  - `'nome: trim, contains insensitive, take 20'`: `q = '  silva '` → `findMany` com `where: { name: { contains: 'silva', mode: 'insensitive' } }`, `take: 20`.
  - `'nome com menos de 3 caracteres da 400'`: `'ab'` e `'  a '` → `BadRequestException`, sem consulta.
  - `'nao expoe signaturePath e devolve hasSignature'`.
  - `'treinamentos do mais recente ao mais antigo, sem data por ultimo'`.
  - Metadados: rota de busca com `RolesGuard` e `ROLES_KEY = [ADMIN]` (CONSULTANT e CLIENT ficam com 403 no guard).
- [ ] `npx jest reports.service` → os novos falham.
- [ ] Implementar: `digits = q.replace(/\D/g, '')`; `digits.length === 11` → CPF; senão `q.trim()` com `length < 3` → 400 `Digite pelo menos 3 letras do nome ou o CPF completo`. `include: { trainings: { include: { training: { select: id, date, city, state, status, company { id, name }, course { id, name } } }, assessment: { select: { score: true } }, certificate: { select: { id: true } } } }`. Ordenação dos treinamentos em JS. Rota declarada como `@Get('participants/search')` com `@Query() query: SearchParticipantsQueryDto`.
- [ ] `npx jest && npm run type-check` → verde (fora a linha de base).
- [ ] Entregar sem commit. Sessão principal: `feat(backend): busca treinando por cpf ou nome nos relatorios`

### Task 5: Fase C — gerar a lista no admin web (Sonnet; paralela à Task 3)

**Arquivos:**
- Criar: `apps/web/src/features/reports/attendance-list.ts`, `apps/web/src/features/reports/attendance-list-modal.tsx`, `apps/web/src/features/reports/attendance-list-modal.module.css`
- Mudar: `apps/web/src/app/(admin)/reports/[id]/page.tsx`, `apps/web/src/app/(admin)/reports/[id]/page.module.css`

**Interfaces:**
- Consome: as rotas da Task 3 (contrato acima).
- Produz (usado pela Task 6), em `attendance-list.ts`:
  - `downloadAttendanceList(sessionId: string): Promise<void>` — `clientApi.get<{ url: string }>(\`/reports/training-sessions/${sessionId}/attendance-list/download-url\`)` e `window.open(url, '_blank', 'noopener,noreferrer')`, mesmo padrão do portal; erro propaga.
  - `ATTENDANCE_LIST_LABEL = 'Lista de presença'`.
  - `formatGeneratedAt(iso: string): string` → `'07/12/2026 14:32'` (fuso do navegador).
  - `contentItemsToChecklist(contentItems: unknown): string[]` — cada linha `{ left, right? }` vira os textos não vazios (com trim) de `left` e depois `right`, na ordem das linhas; valor que não é array → `[]`.
  - `ATTENDANCE_MAX_ITEMS = 40`, `ATTENDANCE_MAX_ITEM_LENGTH = 300`.
- `AttendanceListModal(props: { session: { id; date: string | null; course: { contentItems?: unknown }; participants: Array<{ id: string; participant: { name: string; hasSignature: boolean } }>; attendanceListGeneratedAt: string | null }; onClose: () => void; onGenerated: () => void })`.

- [ ] Tipos da página: `SessionDetail` ganha `attendanceListUrl?: string | null`, `attendanceListGeneratedAt?: string | null`, `course.contentItems?: unknown`; `participant` ganha `hasSignature: boolean`.
- [ ] Cabeçalho de `/reports/[id]`: botão "Gerar lista de presença" (estilo dos botões da página). Desabilitado com `title` e dica visível: sem `date` → "Cadastre a data do treinamento"; `CANCELADO` → "Treinamento cancelado"; sem inscritos → "Nenhum participante inscrito". Com `attendanceListUrl`: linha "Lista de presença gerada em {formatGeneratedAt} · Baixar" (o "Baixar" chama `downloadAttendanceList`; erro vira mensagem na página).
- [ ] Modal (visual de `features/training-sessions/assessment-confirm-dialog.module.css` / `edit-participant-modal`: overlay, diálogo, título, ações; Esc fecha fora do envio):
  - "Data do treinamento: dd/mm/aaaa", só texto.
  - Com lista existente, aviso: "Gerar de novo substitui a lista atual, inclusive a que o cliente vê no portal."
  - **Itens abordados:** checklist de `contentItemsToChecklist(course.contentItems)`, todos marcados; campo "Adicionar item" (`maxLength` 300, Enter ou botão adiciona marcado; vazio não adiciona); contador "N de 40 itens marcados" e, acima de 40, aviso e "Gerar PDF" desabilitado. Curso sem conteúdo: checklist vazio, só o campo.
  - **Participantes presentes:** checklist dos inscritos em ordem `Intl.Collator('pt-BR')`, todos marcados; "Marcar todos" / "Desmarcar todos"; contador "32 de 35 presentes"; etiqueta "sem assinatura" quando `!hasSignature`.
  - "Gerar PDF" desabilitado com zero presentes ou durante o envio (com spinner). Envia `POST …/attendance-list` com os itens marcados (na ordem da tela) e os `id` (do `TrainingParticipant`) marcados. Sucesso: `onGenerated()` (a página recarrega `GET /reports/training-sessions/:id`, fecha o modal e chama `downloadAttendanceList`). Erro: mensagem do backend no modal (`role="alert"`), sem fechar.
- [ ] `cd apps/web && npm run type-check` → sem erros novos.
- [ ] Entregar sem commit. Sessão principal roda `npx next build` (ou Haiku) e commita: `feat(web): gera lista de presenca no relatorio do treinamento`

### Task 6: Fase D — lista no portal do cliente (Sonnet; depois da Task 5)

**Arquivos:** `apps/web/src/app/(client)/my-company/trainings/[id]/types.ts`, `.../training-detail-client.tsx`, `.../training-detail.module.css` (se precisar de estilo).

**Interfaces:** consome `downloadAttendanceList` e `ATTENDANCE_LIST_LABEL` (Task 5).

- [ ] `SessionDetail` ganha `attendanceListUrl?: string | null` (o `page.tsx` já busca `GET /reports/training-sessions/:id`; nada muda lá).
- [ ] No cabeçalho (`styles.header`), botão "Lista de presença" **só** quando `session.attendanceListUrl`; clique usa `downloadingId` (`'attendance-list'`) para desabilitar e mostrar carregando, chama `downloadAttendanceList(session.id)`, `showToast('Download iniciado.')`, erro em `setError(...)` como os outros downloads. Sem lista, nada aparece (sem texto).
- [ ] `npm run type-check` → sem erros novos.
- [ ] Entregar sem commit. Sessão principal: `next build` e `feat(web): cliente baixa a lista de presenca no portal`

### Task 7: Fase E — tela Buscar Treinando (Sonnet; paralela à Task 4)

**Arquivos:**
- Criar: `apps/web/src/app/(admin)/reports/participants/page.tsx`, `apps/web/src/app/(admin)/reports/participants/page.module.css`
- Mudar: `apps/web/src/components/sidebar/sidebar.tsx`

**Interfaces:** consome `GET /reports/participants/search?q=` (contrato da Task 4; tipos locais na página). O middleware já restringe `/reports` a ADMIN; `/reports/participants` (rota estática) tem precedência sobre `/reports/[id]`.

- [ ] Sidebar: em "Análise", depois de "Relatórios", `{ name: 'Buscar Treinando', href: '/reports/participants', icon: UserSearch, roles: ['ADMIN'] }` (`UserSearch` existe no `lucide-react` instalado). Ajustar o destaque: com o caminho em `/reports/participants`, só "Buscar Treinando" fica ativo (o item ativo é o de `href` mais longo que casa com o caminho, não todos os que casam).
- [ ] Página (`'use client'`, `PageTitle` "Buscar Treinando", visual de `reports/page.tsx` e `report-table.module.css`): campo com placeholder "CPF ou nome do treinando" e botão "Buscar"; busca no Enter/botão, não a cada tecla. Validação local igual à do backend (11 dígitos → CPF; senão ≥ 3 caracteres, senão a dica "Digite pelo menos 3 letras do nome ou o CPF completo" sem chamar a API). `encodeURIComponent` no `q`.
- [ ] Resultado: um card por pessoa (nome, CPF com `formatCpf` de `@/lib/utils`, e-mail ou "—", CNH "categoria · validade dd/mm/aaaa" ou "—") e a tabela Empresa | Curso | Data | Local | Tipo | Status | Nota | Certificado (mesmos rótulos e badges de `/reports/[id]`: "Teoria"/"Teoria + Prática", status do participante, nota arredondada com `getApprovalLabel` ou "Teoria", "Gerado"/"—"). Linha clicável (e acessível por teclado) → `router.push('/reports/' + training.id)`. Pessoa sem treinamentos: "Nenhum treinamento." Nenhuma pessoa: "Nenhum treinando encontrado." Busca por nome com 20 resultados: "Mostrando os 20 primeiros. Refine a busca." Erro da API: mensagem em vermelho.
- [ ] `npm run type-check` → sem erros novos.
- [ ] Entregar sem commit. Sessão principal: `next build` e `feat(web): tela de busca de treinando na secao analise`

### Task 8: Fase F — documentação, verificação e revisão final

- [ ] **Docs (sessão principal; os CLAUDE.md estão no `.gitignore`: ficam só em disco, sem commit):** `apps/backend/CLAUDE.md` — Reports com os três endpoints (2026-12-07), schema (`attendanceListUrl`, `attendanceListGeneratedAt`), contagem de migrations, Certificates (`PdfGeneratorService` exportado; helper de assinatura), TrainingSessions (`deleteSession` apaga a lista), anotação da pendência de PDFs órfãos na exclusão de empresa; `apps/web/CLAUDE.md` — rota `/reports/participants`, modal da lista e botão do portal.
- [ ] **Suítes (Haiku):** `apps/backend`: `npx jest` e `npm run type-check`; `apps/web`: `npm run type-check` e `npx next build`. Comparar com `baseline.md` e com `git-status-baseline.txt` (nenhum arquivo alheio mudou ou foi commitado).
- [ ] **PDF real (sessão principal):** `npm run dev:backend` contra o dev; gerar a lista de um treinamento com data e 40+ inscritos (ou o maior disponível), incluindo alguém sem assinatura e um item com `&`; abrir o PDF e conferir ordem, ausentes fora, linha em branco, quebra de página sem linha cortada, cabeçalho da tabela repetido e "Página X de Y". Não copiar dados pessoais para fora.
- [ ] **Revisão final (subagente Opus, `superpowers:requesting-code-review`)**: diff `<commit antes da Task 2>..HEAD` contra o brainstorm e os Pontos de atenção, sem o raciocínio dos implementadores. Correções de 1–5 linhas na sessão principal; maiores voltam para um implementador.
- [ ] **`superpowers:verification-before-completion`** e entrega ao João: lista de commits, verificação contra a linha de base, achados em aberto e o roteiro manual (prompt da sessão, seção encerramento), com o lembrete de que a migration chega à produção no deploy do backend pelo EasyPanel, antes do web.

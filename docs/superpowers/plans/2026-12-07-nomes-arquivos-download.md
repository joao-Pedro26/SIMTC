# Nomes dos arquivos ao baixar documentos — plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: superpowers:executing-plans (execução na própria sessão) ou superpowers:subagent-driven-development. Passos com checkbox (`- [ ]`).

**Objetivo:** ZIP `AAAA-MM-DD-Empresa.zip` com `Nome-certificado.pdf` / `Nome-relatorio.pdf`, mesmo nome no download individual, e o ZIP restrito a participantes do próprio treinamento.

**Arquitetura:** tudo no backend. Uma única regra de nomes em um utilitário, usada pelo ZIP, pelo cabeçalho do job e pela URL assinada do Supabase. Web e app não mudam.

**Tech:** NestJS 10, Prisma 7, archiver, supabase-js, Jest.

**Spec:** `docs/superpowers/specs/2026-12-07-nomes-arquivos-download-design.md`

## Restrições

- Nomes: sem acentos nem símbolos, espaços viram `_`, maiúsculas como no cadastro. Vale para pessoa e empresa.
- Data do ZIP = `TrainingSession.date` lida em UTC; sem data, só `Empresa.zip`. PDFs soltos na raiz do ZIP.
- Não mudar anexos de e-mail, caminhos no Storage nem o formato das respostas dos endpoints.
- Testes em `apps/backend/test/`, rodados no Windows a partir de `apps/backend`.
- Commits em português, uma linha, **sem `Co-Authored-By`**. Não commitar os arquivos soltos que já estavam no `git status`.

## Pontos de atenção na revisão

1. Homônimos que diferem só em maiúsculas (`ROSA SILVA` / `Rosa Silva`): Windows e Mac sobrescreveriam; precisam de sufixo (Tarefa 2).
2. Empresa com `/`, `.` ou acentos no nome (`Transportes São José S/A`): nome de arquivo válido (Tarefa 2).
3. Nome composto só de símbolos: cai em um nome padrão, nunca vazio (Tarefa 2).
4. Participante de outro treinamento no pedido: nada é gerado nem baixado, e o nome da pessoa não aparece no resultado (Tarefa 1).
5. Job sem sessão encontrada na hora de baixar: o ZIP sai como `documentos.zip`, sem erro (Tarefa 2).

---

### Task 1: ZIP só com participantes do treinamento

**Arquivos:** `apps/backend/src/participants/bulk-actions.service.ts`, `apps/backend/test/bulk-actions.service.spec.ts`

**Interfaces:** produz `processBulkDownload(jobId, trainingSessionId, participantIds)` e `collectParticipantFiles(trainingParticipantId, trainingSessionId)`.

- [ ] **Teste que falha**, no `describe('collectParticipantFiles')`; nos testes que já existem ali, acrescentar `trainingSessionId: 'sess-1'` ao mock e o 2º argumento `'sess-1'` à chamada:

```ts
it('recusa participante de outro treinamento sem gerar, baixar nem revelar o nome', async () => {
  mockPrisma.trainingParticipant.findUnique.mockResolvedValue({
    trainingSessionId: 'sess-outra',
    participant: { name: 'Helena' },
    certificate: { pdfUrl: 'https://x/certificates/abc.pdf' },
    assessment: null,
  });

  const r = await (service as any).collectParticipantFiles('tp-9', 'sess-1');

  expect(r.result).toEqual({
    participantId: 'tp-9',
    name: 'tp-9',
    status: 'failed',
    reason: 'Participante não encontrado nesta sessão',
  });
  expect(r.certificateBuffer).toBeNull();
  expect(r.reportBuffer).toBeNull();
  expect(mockStorage.download).not.toHaveBeenCalled();
  expect(mockCertificates.generateCertificateForParticipant).not.toHaveBeenCalled();
});
```

- [ ] `npx jest bulk-actions` → o teste novo falha.
- [ ] Implementar: `startBulkDownload` repassa `trainingSessionId`; `collectParticipantFiles` devolve a falha acima antes de qualquer geração ou download.
- [ ] `npx jest bulk-actions` → tudo passa.
- [ ] Commit: `fix(backend): zip de documentos aceita so participantes do proprio treinamento`

### Task 2: nomes no ZIP

**Arquivos:**
- Criar: `apps/backend/src/certificates/document-names.util.ts`, `apps/backend/test/document-names.util.spec.ts`
- Mudar: `src/participants/bulk-actions.service.ts`, `src/jobs/jobs.service.ts`, `src/jobs/jobs.controller.ts`, `src/main.ts`, `test/jobs.service.spec.ts`

**Interfaces (produz):**

```ts
sanitizeName(name: string, fallback: string): string
documentFileName(baseName: string, kind: 'certificado' | 'relatorio'): string // `${baseName}-${kind}.pdf`
uniqueBaseName(personName: string, id: string, used: Set<string>): string      // sanitiza (fallback 'participante'), compara em minúsculas, sufixo `_${id.slice(-6)}`, registra em `used`
zipFileName(date: Date | null, companyName: string): string                    // fallback da empresa: 'documentos'
// JobsService
getZipFileName(trainingSessionId: string | null): Promise<string>              // sem sessão: 'documentos.zip'
```

- [ ] **Testes que falham:**

```ts
expect(sanitizeName('João da Silva', 'x')).toBe('Joao_da_Silva');
expect(sanitizeName('  ***  ', 'participante')).toBe('participante');
expect(documentFileName('Joao', 'certificado')).toBe('Joao-certificado.pdf');
expect(documentFileName('Joao', 'relatorio')).toBe('Joao-relatorio.pdf');

const used = new Set<string>();
expect(uniqueBaseName('ROSA SILVA', 'tp-aaaaaa', used)).toBe('ROSA_SILVA');
expect(uniqueBaseName('Rosa Silva', 'tp-bbbbbb', used)).toBe('Rosa_Silva_bbbbbb');

expect(zipFileName(new Date('2026-12-02T00:00:00Z'), 'CMPC')).toBe('2026-12-02-CMPC.zip');
expect(zipFileName(null, 'CMPC')).toBe('CMPC.zip');
expect(zipFileName(null, 'Transportes São José S/A')).toBe('Transportes_Sao_Jose_SA.zip');
```

Em `jobs.service.spec.ts`: `getZipFileName('s1')` com sessão `{ date: new Date('2026-12-02T00:00:00Z'), company: { name: 'CMPC' } }` → `'2026-12-02-CMPC.zip'`; sessão `null` e id `null` → `'documentos.zip'`.

- [ ] `npx jest document-names jobs.service` → falham.
- [ ] Implementar o utilitário (mesma regra do atual `sanitizeFolderName`, que é removido) e `getZipFileName`.
- [ ] `processBulkDownload`: `collectParticipantFiles` passa a devolver `personName` no lugar de `folderName`; entradas na raiz com `documentFileName(uniqueBaseName(...), ...)`, o mesmo nome-base nos dois PDFs da pessoa.
- [ ] `jobs.controller.ts`: `fileName = await this.service.getZipFileName(job.trainingSessionId)`.
- [ ] `main.ts`: `exposedHeaders: ['Content-Disposition']` no `enableCors`.
- [ ] `npx jest document-names jobs.service bulk-actions` → passa.
- [ ] Commit: `feat(backend): zip leva data e empresa no nome e os pdfs levam o nome da pessoa`

### Task 3: nome no download individual

**Arquivos:** `src/storage/storage.service.ts`, `src/certificates/certificates.service.ts`, `test/certificates.service.spec.ts`, `apps/backend/CLAUDE.md`

**Interfaces:** consome `sanitizeName` e `documentFileName`; produz `getSignedUrl(bucket: string, path: string, expiresIn?: number, downloadName?: string)`. Sem `downloadName`, o comportamento atual não muda (as assinaturas usam este método).

- [ ] **Testes que falham** (acrescentar `findUnique` a `mockPrisma.practicalAssessment`), com usuário `ADMIN` e participante `'João da Silva'`:
  - `getDownloadUrl` com `pdfUrl: 'https://x/certificates/s1/a.pdf'` chama `getSignedUrl('certificates', 's1/a.pdf', 300, 'Joao_da_Silva-certificado.pdf')`.
  - `getAssessmentReportDownloadUrl` com `reportPdfUrl: 'https://x/reports/s1/r.pdf'` chama `getSignedUrl('reports', 's1/r.pdf', 300, 'Joao_da_Silva-relatorio.pdf')`.
- [ ] `npx jest certificates.service` → falham.
- [ ] Implementar: incluir `participant: { select: { name: true } }` nas duas consultas; `getSignedUrl` passa `{ download: downloadName }` ao `createSignedUrl` só quando houver nome.
- [ ] Atualizar `apps/backend/CLAUDE.md` (Participants/ações em lote e Certificates), com data 2026-12-07: nomes dos arquivos, download direto e a checagem de sessão no ZIP.
- [ ] `npm test` e `npm run type-check` → tudo passa.
- [ ] Commit: `feat(backend): download individual salva o pdf com o nome da pessoa`

## Depois do deploy (conferência manual do João)

Baixar um ZIP e um PDF individual no painel e no portal: conferir os nomes e que a aba aberta pelo individual fecha sozinha com o download.

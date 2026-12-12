# Assinatura do consultor avaliador no relatório — Plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: usar superpowers:executing-plans (recomendado aqui: uma tarefa só) ou superpowers:subagent-driven-development. Passos com checkbox (`- [ ]`).

**Objetivo:** o relatório de Avaliação Técnica mostra o consultor que avaliou o participante, com assinatura, nome, credencial Detran e registro MTE.

**Arquitetura:** o `CertificatesService` passa a carregar `PracticalAssessment.consultant` na geração do relatório (em vez do responsável do treinamento) e resolve a assinatura por URL assinada, pelo mesmo caminho do certificado. O template `assessment-report.html` desenha o bloco.

**Stack:** NestJS 10, Prisma 7, Handlebars, Puppeteer, Jest.

**Spec:** `docs/superpowers/specs/2026-12-07-assinatura-consultor-relatorio-design.md`

## Restrições globais

- Só `apps/backend`. Sem migration, sem mudança de endpoint; certificado, web e app não mudam.
- Avaliação sem consultor: **só cidade e data**; nunca o responsável do treinamento.
- Sem assinatura (ou falha no Storage): espaço e linha em branco, o PDF sai mesmo assim.
- Sem credencial ou registro MTE: a linha não aparece. Telefone e e-mail nunca aparecem.
- Textos: `Credencial Detran-SP <número>`; o `regMte` sai como está cadastrado (igual à assinatura da página 1 do certificado).
- Commit de uma linha, em português, sem `Co-Authored-By`. Testes rodam no Windows.
- Não usar `git restore`, `checkout` nem `stash`: há arquivos soltos não versionados na raiz e em `docs/`.

## Pontos de atenção para a revisão

1. Relatório cuja página 2 já está cheia: o bloco (agora cerca de 90pt mais alto) vai **inteiro** para a folha seguinte, sem se dividir.
2. Assinatura muito larga ou muito alta: é reduzida mantendo a proporção, sem passar da largura do bloco.
3. `signatureUrl` antigo gravado como URL completa: continua resolvendo (teste na tarefa).
4. Nome de consultor com `<` ou `&`: sai escapado (teste na tarefa).
5. Reavaliação por outro consultor: gerar de novo mostra o novo avaliador (decorre de ler `assessment.consultant`).

---

### Task 1: avaliador e assinatura no relatório

**Arquivos:**
- Modificar: `apps/backend/src/certificates/certificates.service.ts` (`generateReportForParticipant`, `generateOne`, `generateAssessmentReports`, `generateOneAssessmentReport`)
- Modificar: `apps/backend/src/certificates/templates/assessment-report.html` (CSS `.signature-block` e o bloco no fim)
- Modificar: `apps/backend/CLAUDE.md` (seção "Certificates e relatórios" e regra de negócio 4)
- Testar: `apps/backend/test/certificates.service.spec.ts`

**Interfaces:**
- Produz: `private resolveConsultantSignatureUrl(consultant: { signatureUrl?: string | null } | null | undefined): Promise<string | null>` — extraído do trecho que hoje está em `generateOne` (URL completa ou caminho, bucket `signatures`, 300 s, falha vira `null`); usado pelo certificado e pelo relatório.
- Dados do template do relatório: saem `consultantName` e `credentialDetran`; entra `consultant: { name, credentialDetran, regMte, signatureUrl } | null`. `consultantCity` e `signatureDate` ficam.

- [ ] **Passo 1: escrever os testes que falham**

Dentro do `describe('CertificatesService')`:

```ts
describe('relatório: consultor que avaliou', () => {
  const evaluator = {
    id: 'cons2',
    name: 'Avaliador',
    signatureUrl: CONSULTANT_SIGNATURE_PATH,
    credentialDetran: '123',
    regMte: 'MTE 456',
    email: 'a@x.com',
    phone: '11999999999',
  };

  function setup(consultant: Record<string, unknown> | null) {
    mockPrisma.trainingParticipant.findUniqueOrThrow.mockResolvedValue(
      buildTrainingParticipant({ assessment: { id: 'a1', reportPdfUrl: null, items: [], consultant } }),
    );
    mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue({
      ...buildSession('consultants/responsavel/1.png'),
      courseId: 'course1',
      city: 'Campinas',
      state: 'SP',
    });
    mockPrisma.assessmentCategory.findMany.mockResolvedValue([]);
    mockPrisma.reportConclusionText.findFirst.mockResolvedValue({ text: 'x' });
    mockPdfGenerator.renderAssessmentReport.mockResolvedValue(Buffer.from('pdf'));
  }

  const rendered = () => mockPdfGenerator.renderAssessmentReport.mock.calls[0][0];

  it('usa o avaliador, e não o responsável do treinamento', async () => {
    setup(evaluator);
    await service.generateReportForParticipant('tp1');
    expect(rendered().consultant).toEqual({
      name: 'Avaliador',
      credentialDetran: '123',
      regMte: 'MTE 456',
      signatureUrl: `https://signed/${CONSULTANT_SIGNATURE_PATH}`,
    });
    expect(mockStorage.getSignedUrl).toHaveBeenCalledWith('signatures', CONSULTANT_SIGNATURE_PATH, 300);
    const include = mockPrisma.trainingParticipant.findUniqueOrThrow.mock.calls[0][0].include;
    expect(include.assessment.include.consultant).toBe(true);
  });

  it('assinatura gravada como URL completa também resolve', async () => {
    setup({ ...evaluator, signatureUrl: `https://x/storage/v1/object/signatures/${CONSULTANT_SIGNATURE_PATH}` });
    await service.generateReportForParticipant('tp1');
    expect(rendered().consultant.signatureUrl).toBe(`https://signed/${CONSULTANT_SIGNATURE_PATH}`);
  });

  it('falha no storage: o PDF sai sem a imagem', async () => {
    setup(evaluator);
    mockStorage.getSignedUrl.mockRejectedValue(new Error('storage offline'));
    await service.generateReportForParticipant('tp1');
    expect(rendered().consultant.signatureUrl).toBeNull();
  });

  it('avaliador excluído: consultant null, sem cair no responsável', async () => {
    setup(null);
    await service.generateReportForParticipant('tp1');
    expect(rendered().consultant).toBeNull();
    expect(mockStorage.getSignedUrl).not.toHaveBeenCalled();
  });

  it('geração da sessão inteira também carrega o avaliador', async () => {
    mockPrisma.trainingSession.findUniqueOrThrow.mockResolvedValue({ ...buildSession(), participants: [] });
    await service.generateAssessmentReports('s1');
    const include = mockPrisma.trainingSession.findUniqueOrThrow.mock.calls[0][0].include;
    expect(include.participants.include.assessment.include.consultant).toBe(true);
  });
});

describe('template assessment-report: assinatura', () => {
  const tpl = Handlebars.compile(
    fs.readFileSync(path.join(__dirname, '..', 'src', 'certificates', 'templates', 'assessment-report.html'), 'utf-8'),
  );
  const render = (consultant: Record<string, unknown> | null) =>
    tpl({ consultantCity: 'Campinas', signatureDate: '5 de dezembro de 2026', consultant });
  // O CSS do template também cita as classes: as buscas são pela marcação.
  const full = { name: 'Ana', credentialDetran: '123', regMte: 'MTE 456', signatureUrl: 'https://signed/a.png' };

  it('mostra imagem, linha, nome, credencial e registro', () => {
    const html = render(full);
    expect(html).toContain('<img class="signer-img" src="https://signed/a.png"');
    expect(html).toContain('<div class="signer-line"></div>');
    expect(html).toContain('Ana');
    expect(html).toContain('Credencial Detran-SP 123');
    expect(html).toContain('MTE 456');
  });

  it('sem assinatura, credencial e registro: só a linha e o nome', () => {
    const html = render({ name: 'Ana', credentialDetran: null, regMte: null, signatureUrl: null });
    expect(html).not.toContain('<img class="signer-img"');
    expect(html).toContain('<div class="signer-line"></div>');
    expect(html).not.toContain('Credencial Detran-SP');
  });

  it('sem consultor: só cidade e data', () => {
    const html = render(null);
    expect(html).toContain('Campinas, 5 de dezembro de 2026');
    expect(html).not.toContain('<div class="signer">');
    expect(html).not.toContain('<div class="signer-line">');
  });

  it('escapa o nome', () => {
    expect(render({ ...full, name: 'A <b>&' })).toContain('A &lt;b&gt;&amp;');
  });
});
```

- [ ] **Passo 2: rodar e ver falhar**

Em `apps/backend`: `npx jest test/certificates.service.spec.ts`
Esperado: os testes novos falham (`consultant` indefinido, marcação ausente); os antigos passam.

- [ ] **Passo 3: serviço**

- Extrair `resolveConsultantSignatureUrl` e usá-lo em `generateOne`.
- Nas duas consultas do relatório, incluir `assessment.include.consultant: true` e remover o `responsibleConsultant: true` (o relatório não usa mais). Não mexer nas consultas do certificado.
- Em `generateOneAssessmentReport`, montar `consultant` a partir de `assessment.consultant`, só com os quatro campos (nunca repassar e-mail, telefone ou o caminho da assinatura), ou `null`.

- [ ] **Passo 4: template**

```html
<div class="signature-block">
  {{consultantCity}}, {{signatureDate}}
  {{#if consultant}}
  <br>
  <div class="signer">
    {{#if consultant.signatureUrl}}<img class="signer-img" src="{{{consultant.signatureUrl}}}" alt="Assinatura">{{/if}}
    <div class="signer-line"></div>
    <div>{{consultant.name}}</div>
    {{#if consultant.credentialDetran}}<div>Credencial Detran-SP {{consultant.credentialDetran}}</div>{{/if}}
    {{#if consultant.regMte}}<div>{{consultant.regMte}}</div>{{/if}}
  </div>
  {{/if}}
</div>
```

CSS: `.signature-block` ganha `break-inside: avoid` (mantém o alinhamento à direita); `.signer` é `inline-block`, 220pt de largura, centralizado; `.signer-img` com altura 60pt, `max-width: 100%`, `object-fit: contain`, em bloco, com 2pt embaixo; `.signer-line` com borda superior de 0.5pt preta e 62pt de margem em cima, zerada por `.signer-img + .signer-line` (mesmo truque do `certificate.html`).

A espera pela imagem já está garantida: `renderInPage` usa `waitUntil: 'networkidle0'`. Não mexer em `pdf-generator.service.ts`.

- [ ] **Passo 5: rodar tudo**

Em `apps/backend`: `npx jest test/certificates.service.spec.ts`, depois `npm test` e `npm run type-check`.
Esperado: tudo passa, sem erro de tipo.

- [ ] **Passo 6: atualizar `apps/backend/CLAUDE.md`**

Em "Certificates e relatórios", item ✅ datado de 2026-12-07: o relatório é assinado por quem avaliou (assinatura, nome, credencial, MTE); avaliação sem consultor sai só com cidade e data; o certificado continua com o responsável.

- [ ] **Passo 7: commit**

```bash
git add apps/backend/src/certificates/certificates.service.ts apps/backend/src/certificates/templates/assessment-report.html apps/backend/test/certificates.service.spec.ts apps/backend/CLAUDE.md
git commit -m "feat(backend): relatorio de avaliacao leva dados e assinatura do consultor que avaliou"
```

- [ ] **Passo 8: conferência visual (João, no dev)**

Com `npm run dev:backend` e `npm run dev:web`, num treinamento concluído, gerar os documentos na aba Documentos e abrir um relatório de quem foi avaliado por um consultor que **não** é o responsável. Conferir: nome e assinatura certos, proporção da imagem, bloco inteiro numa folha e nenhuma folha extra em branco.

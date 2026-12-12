# Brainstorm — Lista de presença em PDF e busca de treinando por CPF

> 07/12/2026. Dois pedidos do tio por áudio, os dois para a seção **Análise** do web.
> Mexe em backend e web (admin e portal do cliente). **Não mexe no app.** A mudança no contrato é compatível: só endpoints novos e dois campos opcionais em `TrainingSession`.

Trechos dos áudios:

> "colocar ali listas de presença [...] pegar o treinamento, o dia que o treinamento foi feito e aí tem um campo pra eu colocar os itens que foram abordados [...] puxar o item que foi abordado lá do treinamento teórico [...] o nome das pessoas em ordem alfabética e ao lado da assinatura [...] mandar uma lista de presença no formato PDF pro cliente."

> "busca por treinando [...] fazer uma busca colocando um CPF da pessoa [...] e aí aparece que treinamento ela participou, quando ela participou [...] o cliente manda pra mim [...] eu peço pra mandar o CPF e aí eu faço uma busca."

---

## 1. Decisões (João, 07/12/2026)

| # | Decisão | Escolha |
|---|---------|---------|
| D1 | Assinatura na lista | **Assinatura digital** que a pessoa faz no formulário do QR Code (`Participant.signaturePath`), a mesma do certificado. |
| D2 | Quem sai na lista | **O admin marca e desmarca os participantes** antes de gerar. Quem foi desmarcado (faltou) **não sai no PDF**. |
| D3 | CPF na lista | **Não.** As colunas são só Nº, Nome e Assinatura. |
| D4 | Assinatura do instrutor | **Não.** |
| D5 | Treinamento de mais de um dia | Acontece às vezes, mas **fica como está**: uma data por treinamento, sem mudar nada. |
| D6 | Cliente baixa a lista no portal | **Sim.** O PDF que o admin gerou **fica guardado** no Storage, e o cliente baixa **esse arquivo**. O portal não gera nada. |
| D7 | Guardar os itens e os presentes escolhidos | **Não.** Para gerar de novo, o admin marca tudo de novo. |

Por que D6 é "guardar o PDF": o admin escolhe os itens e quem estava presente, e essas escolhas não ficam salvas (D7). Se o portal gerasse a lista sozinho, ela sairia com todos os inscritos, inclusive quem faltou, e **com a assinatura digital deles**, como se estivessem lá.

Propostas deste brainstorm (dá para mudar antes de implementar):

- **Sem assinatura digital → linha em branco** para assinar à mão. Acontece com quem entrou pela planilha de importação ou teve a assinatura removida.
- **Itens abordados vêm do conteúdo programático do curso** (`Course.contentItems`, o mesmo do verso do certificado), todos já marcados. O admin desmarca o que não foi dado e pode acrescentar itens livres.
- **Todos os inscritos vêm marcados**, tanto os de "somente teórica" quanto os de "teórica + prática", porque todos assistem à parte teórica.
- **A presença não muda nada no participante.** Desmarcar alguém não altera o status nem o certificado da pessoa. A lista é só um documento.
- **A data é a do treinamento, sem edição** (D5). Treinamento sem data não gera lista: aparece o aviso "Cadastre a data do treinamento".
- **Uma lista por treinamento.** Gerar de novo substitui a anterior, inclusive a que o cliente vê.
- **Ordem alfabética com acento certo** (`Intl.Collator('pt-BR')`): "Ângela" fica junto do "A", não no fim.
- **A busca de treinando é só para o ADMIN**, porque mostra pessoas de todas as empresas.

---

## 2. Como funciona hoje (o que o código mostra)

- **Seção Análise** (`apps/web/src/components/sidebar/sidebar.tsx`): só tem "Relatórios" (ADMIN).
  - `/reports`: tabela de treinamentos com busca por empresa ou curso.
  - `/reports/[id]`: cabeçalho (empresa, curso, data, local, consultor, status) e tabela de participantes (nome, CPF, tipo, status, nota, certificado). **Não tem nenhum download.**
- **Portal do cliente:** `/my-company/trainings/[id]` usa o mesmo `GET /reports/training-sessions/:id`, com o filtro por `companyId`. Os dois campos novos de `TrainingSession` chegam lá sem mudar a consulta.
- **Backend** `ReportsService` (`apps/backend/src/reports/`): `getTrainingSessions`, `getSessionReport`, `getCompanyHistory`.
- **Dados que a lista usa, todos já no banco:**
  - `TrainingSession`: `date` (uma só data), `city`, `state`, `company`, `course`, `responsibleConsultant`.
  - `Course`: `contentItems: Json` (`{ left, right?, leftBold?, rightBold? }[]`) e `theoryHours`.
  - `Participant`: `name`, `cpf` (único, **só dígitos**: o service faz `replace(/\D/g, '')`), `signaturePath`.
- **Assinatura:** existe uma por pessoa, não uma por inscrição, e cada nova inscrição pelo QR Code a substitui. É o mesmo comportamento do certificado. O `CertificatesService` (~linha 150) gera uma signed URL de 300 s do bucket `signatures` e, se falhar, segue sem assinatura.
- **Padrão de PDF guardado** (o relatório de avaliação, em `CertificatesService` ~linhas 338–348 e 471–511):
  1. sobe para o bucket `reports` com um caminho que muda a cada geração (`{sessionId}/...-{timestamp}.pdf`);
  2. grava a URL;
  3. apaga o arquivo anterior depois de gravar o novo;
  4. o download é por **signed URL de 300 s**, com checagem de acesso: CLIENT só da própria empresa.

  A lista segue exatamente esse padrão.
- **Exclusão de treinamento** (`TrainingSessionsService.deleteSession`, ~linha 310): apaga do Storage os PDFs de relatório e de certificado. O arquivo da lista entra junto.
- **PDF:** `PdfGeneratorService` (`apps/backend/src/certificates/pdf-generator.service.ts`) usa um Chromium compartilhado, templates Handlebars em `certificates/templates/` e o limitador `PDF_RENDER_CONCURRENCY`. A lista entra como um terceiro template, no mesmo limitador.

---

## 3. Lista de presença

### 3.1 Schema e migration

```prisma
model TrainingSession {
  // ...igual
  attendanceListUrl         String?   // PDF da lista de presença no bucket `reports`
  attendanceListGeneratedAt DateTime?
}
```

Os dois campos são opcionais, sem backfill. O app ignora campos que não conhece. Migration pelo `npm run prisma:migrate:dev` contra o dev, depois `prisma:generate`.

### 3.2 Admin: fluxo na tela (`/reports/[id]`)

1. O botão **"Gerar lista de presença"** fica no cabeçalho do treinamento. Fica desabilitado, com dica, se o treinamento não tiver data ou estiver `CANCELADO`.
2. O botão abre um modal com:
   - a **data do treinamento**, só para conferir;
   - **Itens abordados**: checklist com os `contentItems` do curso, todos marcados, mais "Adicionar item" para texto livre. Se o curso não tiver conteúdo cadastrado, o checklist vem vazio e o admin digita os itens.
   - **Participantes presentes**:
     - checklist dos inscritos em ordem alfabética, todos marcados;
     - "Marcar todos" / "Desmarcar todos" e o contador "32 de 35 presentes";
     - etiqueta "sem assinatura" em quem vai sair com linha em branco. O `hasSignature` já vem do `withPublicParticipant`, então não precisa de chamada nova.
3. "Gerar PDF" fica desabilitado com zero presentes. Ao clicar:
   - o backend gera e guarda o PDF;
   - a tela baixa o arquivo na hora;
   - o cabeçalho passa a mostrar "Lista de presença gerada em 07/12/2026 14:32 · Baixar".
4. Se já existir uma lista, o modal avisa: "Gerar de novo substitui a lista atual, inclusive a que o cliente vê no portal."

### 3.3 Cliente: portal (`/my-company/trainings/[id]`)

- O botão **"Lista de presença"** aparece só quando `attendanceListUrl` existe e baixa o arquivo guardado.
- Sem lista gerada, o botão não aparece. Não precisa de texto explicando.

### 3.4 Endpoints

```
POST /reports/training-sessions/:id/attendance-list                 (ADMIN)
body: { items: string[], trainingParticipantIds: string[] }
→ { attendanceListGeneratedAt }   (gera, guarda e grava os campos)

GET  /reports/training-sessions/:id/attendance-list/download-url    (ADMIN, CLIENT da empresa)
→ { url }                         (signed URL de 300 s, com nome de arquivo AAAA-MM-DD-Empresa-lista-presenca.pdf)
```

- O nome do arquivo segue a regra única de `certificates/document-names.util.ts` (`sanitizeName`, data em UTC como o `zipFileName`). Fica nesse util uma função nova para a lista.
- O caminho `.../download-url` e o uso `window.open(url)` são o padrão de `/certificates/:id/download-url` e `/assessment-reports/:id/download-url`.

- DTO com `class-validator`:
  - no máximo 40 itens, de até 300 caracteres cada;
  - `trainingParticipantIds` com pelo menos 1 id.
- Erros 400:
  - treinamento `CANCELADO`;
  - treinamento sem `date`;
  - algum id que não é deste treinamento (por exemplo, um participante excluído enquanto o modal estava aberto).
- O backend **busca os presentes por `trainingSessionId` + ids**. Nome, ordem e assinatura nunca vêm da tela.
- O download dá 404 se ainda não houver lista, e 403 para um CLIENT de outra empresa. É a mesma checagem de `getAssessmentReportDownloadUrl`.
- O web baixa pela signed URL, como já faz com relatório e certificado.

### 3.5 Conteúdo do PDF (A4 retrato)

- **Cabeçalho:** logo da SIM, o título "Lista de Presença", empresa, curso, data, local (cidade/UF), carga horária teórica e o instrutor (só o nome do consultor responsável, sem assinatura).
- **Bloco "Conteúdo abordado":** os itens escolhidos, em lista.
- **Tabela:**

| Nº | Nome | Assinatura |
|---|---|---|

  - Linhas com altura fixa (~1,4 cm), para caber a imagem da assinatura ou a assinatura à mão.
  - `thead { display: table-header-group }` repete o cabeçalho da tabela em cada folha.
  - `tr { break-inside: avoid }` impede que uma linha seja cortada entre duas folhas.
- **Rodapé:** "Página X de Y", com o rodapé nativo do Chromium, como no relatório de avaliação.

### 3.6 Backend, peça por peça

- `certificates/templates/attendance-list.html`: o template novo.
- `PdfGeneratorService.renderAttendanceList(data)`: o mesmo padrão de `renderAssessmentReport`, passando pelo `limiter`.
- `PdfGeneratorService` hoje é provider só do `CertificatesModule`. **Exportar** de lá e importar o módulo no `ReportsModule`. Nunca declarar o service de novo em `providers`: isso criaria um segundo Chromium e um segundo limitador.
- Gerar a signed URL de assinatura do participante: o trecho está inline no `CertificatesService.generateOne` (~linha 148). Extrair para um helper compartilhado, ao lado do `resolveConsultantSignatureUrl`, em vez de copiar o código. Rodar em paralelo com `pLimit` pequeno: uma turma de 40 pessoas faz 40 chamadas ao Storage.
- `ReportsService.generateAttendanceList(id, dto)` faz, em ordem:
  1. valida;
  2. busca e ordena os presentes;
  3. renderiza;
  4. faz upload em `reports/{sessionId}/lista-presenca-{timestamp}.pdf`;
  5. grava os campos;
  6. apaga o arquivo anterior (best-effort).
- `ReportsService.getAttendanceListDownloadUrl(id, user)`.
- `TrainingSessionsService.deleteSession`: incluir `attendanceListUrl` na limpeza do bucket `reports`.

Fora do escopo, mas vale anotar: a exclusão de **empresa** (`CompaniesService`) apaga os treinamentos dela, mas só limpa assinaturas do Storage. PDFs de relatório e certificado já ficam órfãos lá hoje, e a lista vai ficar também. Corrigir isso é uma tarefa à parte.

---

## 4. Busca de treinando

### 4.1 Tela

- Item novo no menu: **Análise → Buscar Treinando** (`/reports/participants`, ADMIN).
- Um campo de busca:
  - texto com 11 dígitos (com ou sem máscara) → **CPF exato**;
  - qualquer outro texto → **nome** (contém, sem diferenciar maiúsculas), com pelo menos 3 letras.
- **Resultado:** um card por pessoa (nome, CPF mascarado `123.456.789-00`, e-mail, CNH) e, embaixo, a tabela dos treinamentos dela, do mais recente para o mais antigo:

| Empresa | Curso | Data | Local | Tipo | Status | Nota | Certificado |
|---|---|---|---|---|---|---|---|

- Clicar na linha leva para `/reports/[id]` daquele treinamento.

### 4.2 Endpoint

```
GET /reports/participants/search?q=...     (ADMIN)
```

- CPF: `findUnique({ where: { cpf } })`.
- Nome: `findMany({ where: { name: { contains: q, mode: 'insensitive' } }, take: 20 })`.
- `include: trainings → training (company, course), assessment (score), certificate`.
- Usa `withPublicParticipant` para não expor o `signaturePath`.

Para a busca por nome ignorar acentos ("Joao" achar "João"), precisaria da extensão `unaccent` no Postgres. Fica de fora agora: para CPF, que é o caso do tio, não faz diferença.

---

## 5. Ordem e verificação

Commits, um por responsabilidade:

1. `feat(backend): guarda a lista de presenca do treinamento no schema`: schema e migration.
2. `feat(backend): gera e guarda lista de presenca em pdf por treinamento`: template, endpoints e limpeza na exclusão.
3. `feat(backend): busca treinando por cpf ou nome nos relatorios`
4. `feat(web): gera lista de presenca no relatorio do treinamento`
5. `feat(web): cliente baixa a lista de presenca no portal`
6. `feat(web): tela de busca de treinando na secao analise`

Não muda `shared-types` nem o app.

**Verificação:**

- `tsc` e `jest` no backend. Testes do service:
  - ordem alfabética com acento;
  - só os presentes marcados saem;
  - participante sem assinatura sai com linha em branco;
  - erros 400: `CANCELADO`, sem data, lista de presentes vazia e id de outro treinamento;
  - gerar de novo apaga o arquivo anterior;
  - download: 404 sem lista, 403 para CLIENT de outra empresa;
  - busca: CPF com máscara é normalizado, e nome com menos de 3 letras dá 400.
- `next build` no web.
- No dev, gerar um PDF real de uma turma grande (mais de uma folha) e conferir:
  - quebra de página e cabeçalho repetido;
  - assinaturas;
  - linha em branco para quem não tem assinatura.
- Baixar a lista logado como CLIENT no portal.

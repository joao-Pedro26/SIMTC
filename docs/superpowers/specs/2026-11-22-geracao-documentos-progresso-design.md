# Geração de documentos com progresso e retomada — design

## Intenção
Na aba **Documentos** do detalhe do treinamento (`apps/web/src/features/training-sessions/documents-tab.tsx`), o botão "Gerar Documentos" hoje dispara duas requisições síncronas (`generate-certificates` e `generate-assessment-reports`) e só mostra "Gerando..." até as duas voltarem. Em turma grande não se sabe quanto falta, e uma interrupção deixa o estado confuso.

O João quer:
- ver o progresso da geração (como no envio em lote e no ZIP: "X de Y", e o resultado por participante no fim);
- se a geração for interrompida no meio, o que já foi gerado fica salvo, e quem faltou continua **pendente** (relógio) até gerar de novo.

## Objetivos
- **Sem seleção**, "Gerar Documentos" gera (ou gera de novo) para **todos** os participantes da sessão, inclusive quem já tem documento.
- **Com um ou mais selecionados**, o botão vira "Gerar selecionados (N)" e gera só para eles.
- A geração roda como **tarefa em background no servidor** (`BulkOperationJob`), um participante de cada vez, e cada documento é gravado assim que fica pronto.
- Modal de progresso com polling (o `BulkJobProgressModal` que já existe). **Pode fechar com a geração em andamento**: ela continua no servidor.
- Ao voltar para a aba com uma geração em andamento na sessão, o botão mostra "Gerando… X de Y" e reabre o modal com um clique.
- Se o servidor reiniciar no meio, a tarefa é marcada como interrompida, os documentos já gerados ficam salvos e os demais continuam pendentes.

## Não-objetivos
- "Gerar só os pendentes" automático. Para isso o João seleciona os pendentes e usa "Gerar selecionados".
- Remover ou mudar `POST /training-sessions/:id/generate-certificates` e `.../generate-assessment-reports`. Continuam existindo e são usados pela página antiga `app/(admin)/training-sessions/[id]/documents/documents-client.tsx`, que nada mais aponta. Fica como está.
- Fila externa (Redis/BullMQ). Segue o padrão atual de job solto no event loop.
- Mudar o app mobile. Nada do contrato que ele usa muda.

## Abordagens consideradas
1. **Tarefa no servidor (`BulkOperationJob`, tipo novo `GENERATE_DOCUMENTS`)**: mesmo padrão do envio em lote e do ZIP. Fechar a aba não para a geração; precisa de migration e de cuidar da tarefa que fica "em andamento" se o servidor reiniciar. **Escolhida pelo João.**
2. Repetição pelo navegador, um participante por requisição: sem migration, fechar a aba para de fato. Mas depende do navegador aberto e fica diferente das outras ações em lote. Descartada.

## Comportamento

### O que cada participante gera
Mesmas regras de hoje:
- **Certificado**: `status = APROVADO` ou `participationType = SOMENTE_TEORICA`.
- **Relatório de Avaliação Técnica**: quem tem `PracticalAssessment`.

Resultado por participante (`BulkItemResult`):
- gerou tudo o que lhe cabe → `success`;
- não cabe nenhum documento (ex.: `TEORICA_E_PRATICA` sem avaliação) → `skipped`, motivo "Sem avaliação prática e não aprovado: nenhum documento a gerar" (texto final é decisão do builder, desde que diga o porquê);
- algum dos documentos falhou → `failed`, com o motivo dizendo qual falhou ("certificado: <erro>"). O documento que deu certo fica salvo.
- id que não pertence à sessão → `failed`, "Participante não encontrado nesta sessão".

### Regras do job
- Só **ADMIN** dispara (o botão já é escondido no `readOnly`). Só com a sessão **`CONCLUIDO`** (mesmo bloqueio da aba); fora disso, 400.
- **Uma geração por sessão de cada vez.** Se já existe job `GENERATE_DOCUMENTS` `PENDING`/`RUNNING` na sessão, o início responde **409** com o `jobId` existente na mensagem/corpo, e a web abre o modal desse job em vez de mostrar erro.
- Processamento em grupos de **2 participantes** (o `PdfGeneratorService` já limita o Puppeteer a 2 renderizações simultâneas, `pLimit(2)`). Cada participante tem o resultado registrado (`recordItemResult`) assim que termina.
- **Reinício do servidor:** ao subir (`onModuleInit`/`onApplicationBootstrap` do `JobsService`), todo job `PENDING`/`RUNNING` é marcado `FAILED` com `errorMessage` "Interrompido porque o servidor reiniciou. Os documentos já gerados foram salvos; gere novamente os pendentes." Vale para todos os tipos de job: um job solto não sobrevive a um reinício, então nenhum deve ficar "em andamento" para sempre. É seguro porque produção roda um único container.

### Interrupção sem perder arquivo (correção que a interrupção expõe)
- Hoje `generateOne` e `generateOneAssessmentReport` **apagam o PDF antigo antes** de subir o novo e gravar no banco. Nova ordem: **renderizar → subir o novo → gravar a URL nova no banco → apagar o antigo** (best-effort, `.catch(() => null)`). Interromper em qualquer ponto deixa o banco apontando para um arquivo que existe.
- Hoje o `Certificate` é criado com `pdfUrl: ''` **antes** de o PDF existir (o id entra no template), e a tela considera "gerado" qualquer certificado com registro. Correção: um certificado com `pdfUrl` vazio é **pendente** em todo lugar que mostra o status:
  - `training-session-detail-tabs.tsx`: `certificateGenerated`/`certificateId` só quando há `pdfUrl`;
  - `CertificatesService.findByTrainingSession` (usado pelo portal do cliente): devolve `certificate: null` quando não há `pdfUrl`.

### Tela
- Toolbar da aba:
  - sem seleção: botão primário "Gerar Documentos";
  - com seleção: "Gerar selecionados (N)", ao lado de "Enviar selecionados" e "Baixar ZIP";
  - com geração em andamento na sessão: o botão vira "Gerando… X de Y" (spinner) e, ao clicar, reabre o modal. Para isso a aba consulta, ao abrir, se há job ativo de geração na sessão.
- Sem seleção, a web manda os ids de todos os participantes da sessão (`BulkParticipantIdsDto`, igual às outras ações). Com seleção, só os selecionados.
- Modal: título "Gerando certificados e relatórios". Durante a geração, o botão "Fechar" fica **habilitado** e a nota diz "Pode fechar: a geração continua no servidor." (para os outros tipos de job o modal continua como hoje). No fim, mostra o resumo e a lista de resultados, como já faz.
- Atualização da tabela: `onRefresh()` quando o job termina (já é assim no `onFinished`) e também ao fechar o modal com o job ainda rodando, para os ícones refletirem o que já foi salvo. Seleção é limpa ao terminar, como nas outras ações.
- O texto "X / Y certificados gerados" passa a contar só certificados com PDF (efeito da correção acima).

## Mudanças (por app, na ordem dos commits)

**backend**
- `prisma/schema.prisma`: `GENERATE_DOCUMENTS` em `BulkJobType`. Migration criada com `npm run prisma:migrate:dev` contra o **dev** (só `ALTER TYPE ... ADD VALUE`), revisada e commitada. `npm run prisma:generate`.
- `jobs.service.ts`: tipo novo em `BulkJobType`; marcar jobs órfãos como `FAILED` ao subir; método para achar o job ativo de um tipo numa sessão.
- `bulk-actions.controller.ts` / `bulk-actions.service.ts`:
  - `POST /training-sessions/:sessionId/participants/bulk-generate-documents` (ADMIN, 202 `{ jobId }`; 400 se a sessão não está `CONCLUIDO`; 409 com `jobId` se já há geração ativa);
  - `GET /training-sessions/:sessionId/participants/bulk-generate-documents/active` (ADMIN, `{ jobId: string | null }`).
- `certificates.service.ts`: nova ordem upload → banco → apagar antigo nos dois geradores; `findByTrainingSession` sem certificado vazio. Se ajudar, um método que gera os dois documentos de um participante e devolve o resultado (o builder decide onde fica).
- Testes Jest em `test/`: o job de geração (elegibilidade, sucesso, pulado, falha parcial, id de outra sessão), o 409, a limpeza de jobs órfãos e a nova ordem de upload/apagar. Ajustar `certificates.service.spec.ts`.
- `apps/backend/CLAUDE.md`: registrar o endpoint novo, o tipo de job e a limpeza ao subir.

**web**
- `bulk-job-progress-modal.tsx`: `GENERATE_DOCUMENTS` no tipo; fechar habilitado e nota própria para esse tipo (ou prop explícita, decisão do builder).
- `documents-tab.tsx`: trocar `handleGenerateAll` pelo job; botão "Gerar selecionados (N)"; consulta do job ativo ao abrir; tratar o 409 abrindo o modal do job existente; refresh ao fechar.
- `training-session-detail-tabs.tsx`: status do certificado só com `pdfUrl`.
- `apps/web/CLAUDE.md`, se o modal ganhar opção nova.

Commits: `backend` (migration + job + correções + testes) → `web`. `shared-types` não muda (o tipo do job não está lá).

## Verificação
- Backend: `npm run type-check` e `npm test` em `apps/backend`.
- Web: `npm run build` em `apps/web`.
- Manual no dev: gerar uma turma inteira, acompanhar "X de Y", fechar o modal no meio e voltar (botão mostra "Gerando…"); derrubar o backend no meio, subir de novo e ver o job "interrompido" com os já gerados verdes e os demais pendentes; gerar só selecionados.

## Decisões minhas (para o João conferir)
- Grupos de 2 participantes por vez.
- A limpeza no reinício vale para todos os tipos de job, não só a geração.
- Geração exige sessão `CONCLUIDO` também no backend.
- Clicar em gerar com uma geração já rodando abre o progresso dela em vez de dar erro.
- O portal do cliente também deixa de mostrar certificado sem PDF.

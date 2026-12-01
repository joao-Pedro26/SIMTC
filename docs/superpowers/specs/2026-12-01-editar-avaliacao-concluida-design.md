# Editar faltas e observações de uma avaliação concluída

**Data:** 01/12/2026 · **Apps:** shared-types, backend, mobile (web: sem mudança prevista)

## Intenção

Em campo, o instrutor lançou uma falta errada, concluiu a avaliação e não conseguiu mais corrigir. Hoje a avaliação confirmada é só leitura no app. O único caminho é o "Reavaliar", que só existe para "Não recomendado" e recomeça do zero. Quem foi Aprovado não tem correção nenhuma (o servidor recusa reavaliar aprovado).

Quer-se que o instrutor corrija **faltas e observações** das avaliações que ele fez, enquanto o treinamento estiver em andamento, **inclusive sem internet** (decisão do João: o campo costuma estar sem sinal).

## Objetivos

- Botão "Editar avaliação" no Resultado, para quem avaliou, com a sessão em andamento.
- Funciona offline: a correção entra na fila de envio, como a avaliação.
- O servidor recalcula nota e status (Aprovado ↔ Não recomendado) e **apaga o relatório e o certificado já gerados**, para o admin gerar de novo na web (decisão do João).

## Não objetivos

- Editar horário/data (já existe `PATCH /practical-assessments/:id/times`, ADMIN).
- Editar avaliação em sessão concluída ou cancelada.
- Editar por CLIENT, pelo web, ou participante `SOMENTE_TEORICA`.
- Regenerar ou reenviar documentos automaticamente.
- Forçar atualização do app: quem não atualizar só não tem o botão.

## Anti-objetivos (seria falha mesmo funcionando)

- Sobrescrever a avaliação de outro consultor, ou uma reavaliação mais nova.
- Perder em silêncio uma correção que o instrutor fez.
- Deixar certificado ou relatório antigo valendo depois que a nota mudou.
- Quebrar o app já instalado (contrato com o app: só campos e endpoint novos, nada removido).

## Restrições

- Offline-first; o app fica semanas sem atualizar (mudanças compatíveis).
- Pontuação continua em `packages/shared-types/src/scoring.ts` (e `scoring.dart`); não muda.
- Ordem dos commits: `shared-types` (com `dist`) → `backend` → `mobile`. Migration só contra o **dev**, SQL revisado; chega à produção no deploy.
- DTO novo do backend é `class` com `class-validator`.
- Dados reais no dev: não exportar nem colar.

## Abordagens

1. **Endpoint novo + fila atual** (escolhida): `POST /practical-assessments/:id/edit`; no app, a mesma linha da avaliação ganha um estado de edição pendente e reaproveita checklist, resumo e fila. Pouco código novo; nada muda para o app antigo.
2. Estender o `/sync`: ele exige a reserva (`EM_AVALIACAO`) e o app antigo o usa; risco maior de quebrar.
3. Fila própria só para edições: isola, mas duplica o checklist e a fila.

## Servidor

**Versão da avaliação.** Coluna nova `PracticalAssessment.revision Int @default(0)`. Sobe em 1 quando as **faltas** mudam: no `sync` de reavaliação e na edição. **Não** sobe no `PATCH :id/times`: o admin corrige horário toda hora, e isso não pode recusar a correção de faltas do consultor. O `GET` de participantes da sessão já devolve a avaliação inteira (`include: { assessment: true }`), então `revision` e `consultantId` chegam ao app sem mudar nada além do schema.

**Resposta do `sync` (aditivo).** Cada item aceito passa a trazer `assessmentId` e `revision` (hoje a resposta só traz `trainingParticipantId`, `status`, `error` e `code`; o app antigo ignora os campos novos). Sem isso o aparelho não saberia a quem corrigir logo depois do envio.

**`POST /practical-assessments/:id/edit`** (ADMIN, CONSULTANT). Corpo (`class`): `knownRevision` (int ≥ 0) e `items` (`infractionNoteId`, `observation?`, até 500 caracteres, normalizada como no `sync`). As faltas enviadas **substituem** as atuais.

Regras, nesta ordem, cada recusa com `code`:
- Avaliação não existe → 404.
- Quem edita precisa ser o consultor gravado na avaliação (`consultantId`), ou ADMIN → `NOT_OWNER`.
- Sessão diferente de `EM_ANDAMENTO` → `SESSION_CLOSED`. **Escolha minha, a confirmar:** diferente do `sync`, a edição que chega depois de o admin concluir o treinamento é recusada, porque nesse ponto o admin pode já ter gerado e enviado os certificados, e a edição os apagaria. O consultor é avisado de que a correção não foi aplicada.
- Participante `EM_AVALIACAO` (alguém reservou para reavaliar) → `IN_REASSESSMENT`.
- `revision` atual diferente de `knownRevision` → `REVISION_CONFLICT`. **Exceção (reenvio):** se a revisão atual é `knownRevision + 1` e as faltas gravadas são idênticas às enviadas (mesmos `infractionNoteId` e observações), responde sucesso sem gravar: o envio anterior foi aceito e a resposta se perdeu.
- Notas inexistentes → 400.

Quem avaliou é o `consultantId` gravado pelo `sync` (o consultor do token). A reavaliação por outro consultor troca esse campo e sobe a `revision`: a edição pendente do consultor anterior é recusada, `NOT_OWNER` vem antes de `REVISION_CONFLICT` e o aviso é genérico para os dois. ADMIN passa na regra de dono.

Aceita: numa transação, troca os itens, sobe `revision` por gravação condicional (`updateMany` com `revision` no filtro), recalcula nota e status (`applyScore`), apaga a linha do `Certificate` e zera `reportPdfUrl`/`reportGeneratedAt`. Depois da transação, apaga os arquivos do Storage (`certificates`, `reports`), sem derrubar a resposta se a exclusão falhar (padrão de `certificates.service.ts`). Resposta: `{ assessmentId, revision, score, participantStatus }`.

Avaliação que sumiu (404) é recusa definitiva para o app, com `code: 'NOT_FOUND'`. Erro inesperado propaga como erro (o app tenta de novo); `code` de recusa só para recusa definitiva, como no `assign-offline`. Os códigos vão num arquivo como `sync-refused.exception.ts` e o app os reconhece.

## App

**Quem vê "Editar avaliação" (Resultado):** consultor que avaliou (ou ADMIN), sessão `EM_ANDAMENTO` (do cache), participante `APROVADO` ou `NAO_RECOMENDADO`, fora do "Confirmar" recém-feito. Com uma edição ainda pendente, o botão continua e reabre a edição. O "Reavaliar" não aparece enquanto houver edição pendente.

**Dados.** `Participants` (cache) guarda também `assessmentId`, `assessmentRevision` e `assessmentConsultantId` (vindos do `GET` da sessão). `LocalAssessments` ganha `remoteAssessmentId` e `syncedRevision` (preenchidos quando o `sync` ou a edição é aceito, a partir da resposta) e `editedFromRevision` (nulo = avaliação normal; preenchido = edição de uma avaliação já aceita, com a revisão que o aparelho viu). Linhas `synced` de antes desta versão não têm os dois primeiros: caem no caso "precisa de internet uma vez". Schema do Drift sobe de versão, com migração.

**Começar a editar.**
- Avaliação ainda só no aparelho (na fila ou com erro): reabre a linha como rascunho, sem servidor, e continua sendo enviada como estava (`/sync`, sem `editedFromRevision`; a reserva offline pendente ou recusada não muda). Se a linha já era uma edição pendente, continua sendo edição, com o mesmo `editedFromRevision`.
- Avaliação já enviada e com os dados no aparelho: a linha `synced` vira rascunho de edição (`editedFromRevision` = revisão do cache). Funciona offline.
- Avaliação enviada sem os dados no aparelho (outro aparelho, cache limpo): precisa de internet uma vez para baixar as faltas (`GET by-participant`) e montar a linha local.

**Editar** usa o mesmo checklist (marcações, descrição recolhível, observações), com um aviso "Editando avaliação enviada". "Finalizar" passa pelo resumo como hoje; "Confirmar" põe na fila.

**Enviar.** O `AssessmentSyncService`, para linha com `editedFromRevision`, chama `/:id/edit` em vez de `/sync`. Sucesso: linha volta a `synced`; o cache do participante recebe a nova revisão, nota e status. Recusa definitiva (`NOT_OWNER`, `SESSION_CLOSED`, `IN_REASSESSMENT`, `REVISION_CONFLICT`): o consultor é avisado na aba Sincronizar e no Resultado, com o motivo em português, e a edição **não** é sobrescrita nem reenviada; "Descartar edição" apaga a linha local e o app passa a mostrar a versão do servidor.

"Descartar edição" com internet não baixa nada na hora: o Resultado já busca as faltas do servidor quando o aparelho não as tem.

**Limitação aceita:** descartar uma edição sem internet deixa o aparelho sem as faltas originais até a próxima conexão (o Resultado mostra só nota e status).

## Consequências aceitas

- Relatório e certificado são apagados (decisão do João). O que já foi enviado por e-mail não dá para recolher, e o cliente fica sem o documento no portal até o admin gerar de novo. As marcas "enviado ao participante/à empresa" somem junto com a linha do certificado.
- Quem passa a "Não recomendado" não mantém certificado.

## Compatibilidade e publicação

- Tudo é aditivo: coluna com padrão, endpoint novo, campos novos na resposta que o app antigo ignora.
- Versão do app: opcional (sem `minSupportedVersionCode` novo), segundo o Passo 5 do `apps/mobile/simtc/CLAUDE.md`. Deploy do backend antes de publicar o app.

## Deixado ao construtor

- Nomes de colunas e classes, textos exatos das mensagens e do aviso "Editando…".
- Como o Resultado e a linha do participante mostram "edição na fila".
- Estrutura dos testes (backend: serviço; app: ViewModel e telas).
- Ajustes na web só se ela não tratar bem "certificado/relatório não gerado".

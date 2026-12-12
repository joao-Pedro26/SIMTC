# Consultor edita o participante; horário na edição da avaliação — desenho

Data: 02/12/2026. Aprovado pelo João no mesmo dia (opção "a" para o alcance do consultor).

## Por quê

1. O consultor está no carro com o participante e é quem vê a CNH errada (a inscrição pública às vezes chega com a validade digitada errada). Hoje só o ADMIN corrige, pelo ⋮ do card no app ou pelo lápis na web.
2. A correção de uma avaliação concluída (01/12/2026) trava o horário: o `POST /practical-assessments/:id/edit` não recebe início nem fim. O consultor que errou o horário não tem como acertar.

## Objetivos

- O consultor corrige nome, e-mail, categoria e validade da CNH de qualquer participante **dos treinamentos em que está atribuído**, **só com o treinamento em andamento**. As regras são as mesmas do ADMIN: só online, CPF nunca muda, certificado e relatório desta inscrição são apagados se nome ou CNH mudarem.
- Na edição da avaliação, a conferência deixa ajustar a hora e o minuto do início e do fim (mesmo dia), como na avaliação normal. A correção vai pela mesma fila e funciona sem internet.

## Fora do escopo

- Web: o consultor continua só lendo cadastros, e nada muda lá.
- "Desatribuir participante" continua só do ADMIN.
- Mudar a **data** da avaliação na edição: só a hora e o minuto.

## Anti-objetivos

- Um consultor nunca edita participante de treinamento em que não está atribuído, nem de treinamento planejado, concluído ou cancelado.
- Uma edição de avaliação nunca desfaz uma correção de horário feita pelo ADMIN na web.
- O app instalado (1.2.0 e anteriores) continua funcionando sem atualizar.

## Abordagens consideradas

Só uma faz sentido para cada parte:

- **Participante:** liberar o mesmo `PATCH /participants/:id` para CONSULTANT, com a checagem no servidor. Um endpoint separado duplicaria a regra de apagar documentos sem ganho nenhum.
- **Horário:** campos opcionais no mesmo `POST /:id/edit`, e não o `PATCH /:id/times` do ADMIN. A edição precisa ser offline, atômica com as faltas e protegida pela `revision`, e o `/times` não é nenhuma das três coisas.

## Desenho

### Backend

- `PATCH /participants/:id`: `@Roles(ADMIN, CONSULTANT)`. Para o CONSULTANT, o serviço confere:
  - se o `consultantId` do token está entre os consultores do treinamento da inscrição;
  - se o treinamento está `EM_ANDAMENTO`.

  Se não, responde **403** com mensagem em português ("Você não está atribuído a este treinamento." / "Este treinamento não está em andamento: o participante não pode mais ser editado."). O ADMIN continua sem essas restrições.
- `POST /practical-assessments/:id/edit`:
  - `startTime` e `endTime` são opcionais (ISO 8601).
  - Presentes, substituem os gravados, na mesma transação das faltas.
  - O fim efetivo precisa ser depois do início efetivo, senão a resposta é **400**.
  - A resposta passa a levar `startTime` (ISO) além do que já levava.
  - O reenvio idempotente (`revision === known + 1` e mesmas faltas) também exige o mesmo horário, quando ele veio.
- `PATCH /practical-assessments/:id/times` (ADMIN, web) passa a **subir a `revision`**. *Decisão minha, depois da aprovação.* Sem isso, um aparelho com a avaliação em cache (mesma `revision`) reabriria a edição com o horário velho e o mandaria de volta, desfazendo a correção do admin. Com a `revision` nova, o app baixa a avaliação de novo ao abrir a edição, e uma edição já na fila é recusada (`REVISION_CONFLICT`) em vez de sobrescrever.

### App

- `SessionDetailViewModel`: o ⋮ aparece para o ADMIN (como hoje) e para o consultor com o treinamento em andamento (`evaluationOpen`). `canEditParticipant` = ADMIN, ou consultor com o treinamento em andamento. O item "Editar participante" continua só online. O consultor só vê esse item, porque `canUnassign` não muda.
- `SummaryViewModel`/`SummaryScreen`: na edição, os relógios voltam a funcionar. A mesma validação de sempre vale (fim depois do início e não depois de agora).
- `AssessmentRepository.editPayload` passa a levar `startTime` e `endTime` (UTC ISO), como o `syncPayload`.
- Com o 200 da edição, o app grava o `startTime` devolvido em `Participants.assessmentStartTime`, como **string do servidor** (nunca `DateTime`: ver a armadilha da atribuição offline). Sem isso, uma reavaliação offline do próprio aparelho, antes do próximo download, seria recusada pelo `assign-offline`.

### Compatibilidade

Os campos novos são opcionais e o 403 só vale para o CONSULTANT, que hoje recebe 403 do `RolesGuard` de qualquer jeito. Por isso a próxima versão do app não precisa ser obrigatória, mas o **deploy do backend tem de vir antes** de publicar o app.

### Efeito colateral aceito

Uma reavaliação reservada sem internet por **outro** aparelho que viu o horário antigo é recusada no `assign-offline`, e o consultor é avisado. É o comportamento seguro de sempre.

## O que fica para quem implementar

- Os nomes dos testes e as mensagens exatas, dentro das regras acima.
- Onde, no app, ler o `startTime` da resposta (o `_sendEdits` já lê a `revision` do mesmo corpo).

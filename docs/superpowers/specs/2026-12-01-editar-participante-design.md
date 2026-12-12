# Editar dados do participante (web e app) — design

Data: 2026-12-01. Pedido do Sebastião (via João): dois participantes digitaram a validade da CNH vencida na inscrição; o admin precisa corrigir dados errados depois.

## Intenção

O ADMIN corrige **nome, e-mail, categoria da CNH e validade da CNH** de um participante já inscrito, no app (menu ⋮ do card) e no painel web (ícone de editar na linha). Na web, a janela de edição também concentra as outras correções que hoje são ícones soltos na linha (horário da avaliação e remover assinatura).

## Objetivos / não-objetivos

- Objetivo: corrigir erro de digitação da inscrição sem apagar e reinscrever o participante.
- Objetivo: certificado e relatório gerados com dado errado não ficam valendo depois da correção.
- Não-objetivo: editar o CPF (é a chave única do cadastro).
- Não-objetivo: consultor editar participante (só ADMIN, no app e na web).
- Não-objetivo: edição offline no app (exige internet; sem rede, avisa).
- Anti-objetivo: bloquear data de CNH vencida (o erro é justamente digitação; o app já só destaca em vermelho).

## Abordagens

- **A (escolhida): editar o cadastro `Participant` pelo participante da sessão.** `PATCH /participants/:participantId` (ADMIN), onde o id é o do `TrainingParticipant`, como no `PATCH .../type`. Muda a pessoa em todos os treinamentos dela; é o que se quer, pois o erro é da pessoa.
- B: copiar o dado por treinamento (campos próprios no `TrainingParticipant`). Rejeitada: duplica dado, e o cadastro único por CPF perde o sentido.
- C: só web, sem app. Rejeitada: o pedido é poder corrigir em campo.

## Backend

- `PATCH participants/:participantId` (ADMIN). DTO `class` com `class-validator`: `name` (texto não vazio), `email` (e-mail válido ou `null` para limpar), `cnhCategory` (uma de `CNH_CATEGORIES` ou `null`), `cnhExpiration` (`AAAA-MM-DD`, qualquer data, ou `null`). Campo ausente não muda. 404 se o participante não existe; 400 se inválido.
- Se `name`, `cnhCategory` ou `cnhExpiration` **mudaram de fato**, apaga o certificado (`Certificate`) e zera `reportPdfUrl`/`reportGeneratedAt` **do participante neste treinamento**, na mesma transação, e apaga os arquivos do Storage depois do commit, em melhor esforço (mesmo padrão da edição de avaliação). Só e-mail mudou: não apaga nada.
- Resposta traz o participante atualizado e `documentsCleared: boolean`.
- `GET participants/:participantId/signature` (ADMIN): devolve `{ url: string | null }`, uma URL assinada de curta duração (`StorageService.getSignedUrl`, bucket `signatures`, 5 min) da assinatura salva, ou `null` se não há. Falha ao assinar vira `null`, sem erro. A resposta não é cacheada.
- Contrato com o app instalado: endpoint novo, nada existente muda. O app novo depende do deploy do backend; não exige `minSupportedVersionCode`.
- Mudar o e-mail muda a trava da inscrição pública (a inscrição de quem já tem assinatura compara o e-mail): vale o novo e-mail daí em diante.

## Web (`apps/web`, aba Participantes)

- Na linha: saem o relógio e a caneta; entra um ícone de lápis (editar participante); a lixeira continua. Mesmas regras de permissão de hoje (`canEdit`).
- O lápis abre a janela "Editar participante": campos nome, e-mail, categoria da CNH (seletor `CNH_CATEGORIES`), validade da CNH (data). "Salvar" chama o endpoint novo; se `documentsCleared`, o toast diz "Dados atualizados. Gere os documentos de novo."
- Ao abrir, se o participante tem assinatura salva (`hasSignature`), a janela busca a URL no endpoint novo e mostra o **preview da assinatura** (imagem sobre fundo branco, com borda, legenda "Assinatura da inscrição"); enquanto carrega, um espaço reservado; se falhar ou vier `null`, "Não foi possível carregar a assinatura.". Sem assinatura, a seção não aparece.
- Abaixo dos campos, seção "Outras correções", reaproveitando o que existe: botão "Corrigir data e horário da avaliação" (só com avaliação salva e status diferente de `EM_AVALIACAO`, como hoje; abre o `AssessmentTimesModal`) e "Remover assinatura" (só com assinatura salva; mesma confirmação de hoje; depois de remover, o preview some).

## App (`apps/mobile/simtc`)

- ADMIN: o menu ⋮ do card do participante (hoje só com "Desatribuir participante", e só em alguns casos) passa a existir sempre para o ADMIN e ganha "Editar participante". Consultor não vê.
- Abre um formulário (tela cheia no celular, diálogo largo no tablet) com os quatro campos, no design system existente (`lib/ui/core/`), seletor de categoria e de data; validade vencida aceita.
- "Salvar" chama o endpoint (precisa de internet; sem rede: "Conecte-se para editar o participante."). Em sucesso, atualiza a linha do cache local (nome, e-mail, CNH) e a lista se redesenha. Recusa/erro do servidor aparece no formulário sem fechar.
- Se `documentsCleared`, aviso curto: "Certificado e relatório apagados; gere de novo no painel."

## Decisões minhas (marcar se discordar)

1. Documentos apagados só **neste treinamento**; os de outros treinamentos da mesma pessoa ficam (são registro do que valia na época). *(Você decidiu apagar; o escopo é meu.)*
2. Mudança só de e-mail não apaga documentos.
3. Na web, horário e assinatura **ficam dentro da janela de edição**, não saem de vez.
4. Sem edição offline no app.

## Deixado ao construtor

Textos exatos, layout dos campos, se a lista do app já traz `email` (senão, acrescentar o campo à resposta da lista de forma aditiva), nomes de arquivos e de testes.

# CNH do participante no app — design

Data: 2026-11-28. Pedido do Sebastião, decidido com o João.

## Por quê

Ao começar uma avaliação, o consultor confere a CNH do participante (categoria e validade). Hoje a lista do Detalhe da Sessão mostra o CPF mascarado, que não serve para essa conferência.

## O que muda

### 1. Lista de participantes do Detalhe da Sessão (`participant_row.dart`)

- Sai o CPF mascarado, entra a CNH na mesma linha (estilo `AppTypography.code`):
  - válida: `Cat. AB · Vence 12/03/2027`
  - vencida (vencimento antes de hoje): `Cat. AB · Vencida em 12/03/2025`, em vermelho (cor de erro do tema). **Não bloqueia** a avaliação (opção B).
  - sem dados: `CNH não informada` (participante antigo ou cadastrado sem CNH).
  - só um dos dois: mostra o que tem (`Cat. AB · Vencimento não informado` / `Vence 12/03/2027`).
- Vencer hoje ainda conta como válida.
- A busca por CPF continua (o CPF mascarado segue no cache). A tela de Resultado continua mostrando o CPF.

### 2. Dados no app

- `SessionParticipant` ganha `cnhCategory` e `cnhExpiration`, lidos de `participant` em `GET /training-sessions/:id` (o backend já manda).
- O vencimento é **data de calendário**: lida em UTC (`2027-03-12T00:00:00.000Z` → 12/03/2027) e guardada no cache como texto `AAAA-MM-DD`, sem fuso. Não usar `toLocal()` (mostraria um dia antes).
- Tabela Drift `Participants`: duas colunas de texto anuláveis; `schemaVersion` 7 → 8 com `addColumn`. Sessões já baixadas ficam sem CNH até o próximo sync.

### 3. Adicionar participante (tela 1.11, só ADMIN)

- Dois campos novos, **obrigatórios**, depois do e-mail:
  - **Categoria da CNH**: select (menu suspenso ancorado no campo, com a aparência do `AppTextField`) com A, B, C, D, E, AB, AC, AD, AE — a lista de `cnh.constants.ts` do backend.
  - **Vencimento da CNH**: texto com máscara `dd/mm/aaaa`, teclado numérico. Precisa ser uma data real; data passada é aceita (a lista vai destacá-la).
- `canSubmit` passa a exigir os dois. Envio: `cnhCategory` e `cnhExpiration` (`AAAA-MM-DD`) no corpo do POST, que já os aceita.
- A linha que entra no cache após o envio já leva a CNH.
- "Salvar e adicionar outro" limpa os dois campos.

### 4. Preencher pelo cadastro (backend + app)

- `POST /training-sessions/:id/participants/lookup` passa a devolver também `cnhCategory` e `cnhExpiration` (`AAAA-MM-DD` ou nulo). Campos novos, compatíveis com o app instalado.
- O app preenche os dois como já faz com nome e e-mail (mesma regra: trocar o CPF limpa o que veio do cadastro se o admin não mexeu). O aviso "Já cadastrado…" passa a citar a CNH quando ela veio.

## Abordagens consideradas (select da categoria)

- **Menu suspenso ancorado no campo** (escolhida): ocupa uma linha, funciona igual no celular e no diálogo do tablet, as 9 opções curtas cabem sem rolagem.
- Bottom sheet com a lista: alvos maiores, mas abre por cima do diálogo do tablet e é mais pesado para 9 siglas.
- Grade de botões (como o QR Code): descartada pelo João, ocupa espaço demais.

## Fora do escopo

- Bloquear avaliação de CNH vencida.
- Editar a CNH de quem já está na sessão pelo app.
- Publicar versão nova do APK (segue o fluxo próprio do `apps/mobile/simtc/CLAUDE.md` quando o João pedir).

## Diverge do canvas

A tela 1.11 e a linha da lista do canvas não têm CNH. Divergência aprovada pelo João em 28/11/2026.

## Commits previstos

1. `feat(backend): devolve a cnh na consulta de cpf da sessao`
2. `feat(mobile): guarda categoria e vencimento da cnh no cache dos participantes`
3. `feat(mobile): mostra categoria e vencimento da cnh na lista de participantes`
4. `feat(mobile): cnh obrigatoria e preenchida pelo cadastro no adicionar participante`
5. `feat(mobile): campos de categoria e vencimento da cnh no adicionar participante`

Deploy: o backend precisa ir antes (ou junto) para o preenchimento funcionar; sem ele, o app só não preenche, e o resto funciona.

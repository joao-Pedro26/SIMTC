# Nomes dos arquivos ao baixar documentos — design curto

## Intenção
Organizar o que é baixado: uma pasta identificada por data e empresa, com os PDFs identificados pelo nome da pessoa (pedido com imagem de referência em 07/12/2026).

## Objetivos
- **ZIP em lote** (painel e portal do cliente): arquivo `AAAA-MM-DD-Empresa.zip`, com os PDFs soltos dentro:
  - `Nome_da_Pessoa-certificado.pdf`
  - `Nome_da_Pessoa-relatorio.pdf`
- **Download individual** de certificado e relatório: mesmo nome de arquivo. Passa a baixar direto, em vez de abrir na aba (aceito pelo João).

## Não-objetivos
- Anexos dos e-mails (continuam `certificado-<nome>.pdf` / `relatorio-<nome>.pdf`).
- Nomes no Storage (continuam únicos por upload) e app Android (não usa esses endpoints).

## Abordagens
1. **Nomear no backend (escolhida):** cabeçalho do ZIP e opção `download` da URL assinada do Supabase. Um lugar só, vale para todas as telas.
2. Nomear na web (baixar o PDF como blob e renomear): repetiria a regra em cada tela e o navegador trafegaria o arquivo por código nosso. Descartada.

ZIP sem pasta interna: ao extrair, o sistema já cria a pasta com o nome do ZIP; uma pasta dentro duplicaria o nível no Windows.

## Decisões (minhas, para conferir)
- Nomes sem acentos nem símbolos, espaços viram `_`, maiúsculas como no cadastro (regra atual das pastas). Vale para pessoa e empresa.
- Data = data do treinamento, lida em UTC. Sem data cadastrada: só `Empresa.zip`.
- Homônimos no mesmo ZIP: sufixo curto (`Nome_a1b2c3-certificado.pdf`), o mesmo nos dois arquivos da pessoa.

## Mudanças (só backend)
- Utilitário único com a regra dos nomes, com testes.
- `bulk-actions.service.ts`: nomes dentro do ZIP.
- `jobs.controller.ts`: nome do ZIP.
- `main.ts`: `exposedHeaders: ['Content-Disposition']` no CORS, senão a web não lê o nome.
- `storage.service.ts` e `certificates.service.ts`: nome do arquivo na URL assinada.
- `apps/backend/CLAUDE.md`: registrar o comportamento.

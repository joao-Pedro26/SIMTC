# Consultor que avaliou e assinatura no relatório de Avaliação Técnica

**Data:** 2026-12-07 · **Tamanho:** mudança pequena (só backend)

## Por quê

Pedido do Sebastião (05/12/2026): "No certificado o nome do instrutor principal, nos relatórios, o consultor que fez a avaliação", com os dados e a assinatura dele.

Hoje o relatório mostra o consultor **responsável pelo treinamento**, mesmo quando outro consultor avaliou, e não tem imagem de assinatura. O certificado já faz o que foi pedido.

## Objetivo

O fim do relatório mostra quem avaliou aquele participante, com o mesmo conteúdo do certificado:

```
                      <cidade do treinamento>, <data da avaliação>

                            [imagem da assinatura]
                          ─────────────────────────
                                   Nome do consultor
                      Credencial Detran-SP 00000
                                  <registro MTE>
```

## Fora do escopo

- Certificado: não muda.
- Banco, web, app e contratos de API: não mudam.
- Telefone e e-mail do consultor: não aparecem.
- Relatórios já gerados: não são refeitos sozinhos; o admin gera de novo na aba Documentos.

## Abordagens

1. **Ler o consultor da avaliação (`PracticalAssessment.consultant`) na geração do PDF.** Sem migration; mudança de cadastro vale na próxima geração, como no certificado. **Escolhida.**
2. Guardar cópia dos dados e da assinatura no momento da avaliação. O PDF nunca mudaria, mas exige migration e cópia de arquivos, e o certificado não faz isso.

## Comportamento

| Situação | O que sai |
|---|---|
| Avaliador com assinatura | cidade e data, assinatura, linha, nome, credencial Detran, registro MTE |
| Avaliador sem assinatura (ou falha no Storage) | o mesmo, com o espaço e a linha em branco para assinar à mão |
| Sem credencial ou sem registro MTE | a linha correspondente não aparece |
| Avaliador desativado | sai normalmente |
| Avaliador excluído (avaliação sem consultor) | **só cidade e data**; nunca o responsável do treinamento |

- Vale para os três caminhos de geração (lote síncrono, job de documentos e geração sob demanda por participante).
- O bloco de assinatura não se divide entre duas folhas.

## Fica com quem implementar

- Reaproveitar a resolução da URL assinada que o certificado já usa, em vez de duplicar.
- Garantir que a imagem carregou antes do Puppeteer imprimir.
- Alinhamento e tamanho da assinatura, dentro da área útil do `@page` atual.
- Testes em `apps/backend/test/` e atualização de `apps/backend/CLAUDE.md`.

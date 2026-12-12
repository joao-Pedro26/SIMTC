# Download do relatório na aba Documentos do treinamento — design curto

## Intenção
Na aba **Documentos** do detalhe do treinamento (painel admin/consultor, `apps/web/src/features/training-sessions/documents-tab.tsx`) hoje só dá para baixar o certificado de cada participante. O relatório de avaliação é gerado junto ("Gerar Documentos"), mas só sai no ZIP em lote. O usuário quer baixar o relatório individualmente, na mesma tela, com uma interface mais enxuta.

## Objetivos
- Coluna **"Documentos"** no lugar de "Certificado", com **um único ícone de status**:
  - verde = documentos gerados; cinza = pendente.
  - dica ao passar o mouse ("Documentos gerados" / "Documentos pendentes").
- Nas ações da linha, **um botão de baixar** que abre um **menu suspenso** com "Certificado" e "Relatório"; cada item busca a URL assinada e abre o PDF.
- O envio por e-mail individual continua como está (só certificado).

## Não-objetivos
- Mudar backend: `GET /training-sessions/:id` já devolve `assessment` completo (id + `reportPdfUrl`) e `GET /assessment-reports/:id/download-url` já existe com ownership check (ADMIN, CONSULTANT, CLIENT).
- Mudar ZIP em lote, envio em lote, resumo "X / Y certificados gerados" ou o portal do cliente.
- Criar componente de menu reutilizável no `components/ui` — o menu fica local à aba.

## Abordagens consideradas
1. Dois botões de baixar nas ações (certificado + relatório) — mais simples, sem componente novo.
2. **Um botão que abre menu com "Certificado" e "Relatório"** — linha mais limpa, dois cliques. **Escolhida pelo usuário.**
3. Um botão que baixa os dois — o navegador bloqueia a segunda janela; exigiria ZIP individual via job em lote. Descartada por peso.

## Comportamento (minhas decisões, para conferir)
- Certificado e relatório nem sempre coexistem: quem é **só teoria** tem só certificado; quem ficou **Não Recomendado** tem só relatório (o certificado é gerado só para APROVADO ou SOMENTE_TEORICA; o relatório, para todo participante com avaliação). Por isso:
  - o ícone de status fica **verde quando ao menos um documento existe**;
  - o menu lista **só os documentos que existem**;
  - o botão de baixar aparece só quando há ao menos um documento.
- Menu: abre abaixo do botão, fecha ao escolher um item, ao clicar fora ou com Esc. Durante a busca da URL o botão mostra spinner; erro vira toast (como hoje).
- Consultor (modo somente leitura) também baixa — já é assim hoje com o certificado.

## Mudanças
- `training-session-detail-tabs.tsx`: no mapeamento, adicionar `reportId` (id da avaliação, só quando `reportPdfUrl` existe) ao participante; tipo em `features/training-sessions/types`.
- `documents-tab.tsx`: coluna "Documentos" com ícone de status; botão de baixar com menu; `handleDownloadReport` chamando `/assessment-reports/:id/download-url`.
- `documents-tab.module.css`: estilos do ícone de status e do menu.

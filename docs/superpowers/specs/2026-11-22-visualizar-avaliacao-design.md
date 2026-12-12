# Visualizar a avaliação prática de um participante (treinamento concluído)

Data: 2026-11-22 · Tamanho: mudança pequena

## Por quê

Antes de gerar os documentos (o relatório de Avaliação Técnica), o admin ou o consultor quer conferir como foi a avaliação de cada participante: as faltas marcadas, as observações do instrutor e a nota. Hoje não há onde ver isso no web sem gerar o PDF.

## O que é

No **Gerenciar Sessão** (`session-management-drawer.tsx`) de um treinamento **CONCLUIDO**, clicar num participante que tem avaliação prática abre a própria tela do avaliador (`AssessmentDrawer`) **só para leitura**.

- **Quem:** ADMIN e CONSULTANT.
- **Quando:** só com a sessão `CONCLUIDO`, que é quando os documentos podem ser gerados (`documents-tab.tsx`).
- **Quais participantes:** os que têm avaliação salva. Participantes só de teoria ou sem avaliação não são clicáveis.
- **O que mostra:**
  - tópicos com a nota de cada um;
  - as faltas B/PM/M marcadas, destacadas como na avaliação;
  - as observações do instrutor, em texto;
  - a nota geral **salva** e o resultado (Aprovado/Não Recomendado);
  - quem avaliou, a data e os horários.

## Fora deste trabalho

- **Editar faltas ou observações:** a tela não salva nada. Data e horário continuam sendo corrigidos pelo relógio da aba Participantes.
- **Histórico de reavaliações:** a reavaliação substitui a avaliação anterior, então só existe a última.
- Treinamentos em andamento e a aba Participantes da tela cheia.

## Abordagens

1. **Modo leitura no próprio `AssessmentDrawer` (escolhida pelo João).** Assim a tela fica idêntica à do avaliador por construção, e mudanças futuras no checklist valem para os dois modos.
2. Componente separado reaproveitando o CSS: duplica o layout, e as duas telas se distanciariam com o tempo.
3. Extrair a parte visual do checklist para um componente comum: é o mais limpo, mas é a maior refatoração, num arquivo com trabalho ainda não commitado.

## Como

**Backend:** `findByParticipant` (`GET /practical-assessments/by-participant/:trainingParticipantId`) passa a incluir `consultant: { select: { id, name } }`. É campo novo, então não quebra o app instalado. Ganha um teste no `practical-assessments.service.spec.ts`.

**Web, `AssessmentDrawer`:** novo modo de leitura, ativado por uma prop (`readOnly`).

- Ao abrir, busca a avaliação pelo endpoint acima e monta as seleções a partir dos itens salvos (nota e observação de cada infração).
- Botões B/PM/M desabilitados, com a nota marcada em destaque. Sem "+ Adicionar observação". Observação em texto, sem textarea nem contador.
- Título "Avaliação — {nome}" (em vez de "Avaliando"), com uma linha mostrando quem avaliou, a data e os horários.
- Rodapé: notas por tópico, a nota geral salva (`assessment.score`) e o resultado (`getApprovalLabel`). Um único botão "Fechar".
- Fechar (botão, X ou ESC) não pede confirmação.
- O fluxo de avaliar continua como está hoje.

**Web, `SessionManagementDrawer`:** com `session.status === 'CONCLUIDO'` e `p.assessment != null`, a linha do participante fica clicável (cursor, hover, ícone de olho, acessível por teclado) e abre o drawer em modo leitura.

## Decisões minhas (para o João conferir)

- **Nota geral:** mostra a salva, não um recálculo. Se os tópicos ou as infrações do curso mudaram depois da avaliação, recalcular daria um número diferente do relatório. A nota de cada tópico é recalculada a partir das faltas salvas, porque o banco não guarda a nota por tópico.
- **Tópicos exibidos:** os do curso hoje, mais qualquer tópico que tenha falta salva e não esteja mais vinculado ao curso. Assim nenhuma falta some da tela.
- **Linha clicável inteira** com ícone de olho, em vez de um botão a mais. A linha não tem outra ação quando o treinamento está concluído.

## Verificação

- Backend: `tsc` e `jest`.
- Web: `type-check`, `lint` e `next build`.
- Web não tem testes automatizados: o João confere no navegador.

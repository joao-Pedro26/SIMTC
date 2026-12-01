# Descrição da falta recolhível no checklist

**Data:** 01/12/2026 · **App:** mobile

## Intenção

Problema visto em campo: cada falta marcada abre a descrição da nota (caixa amarela), a tela cresce e o consultor rola demais.

## Objetivo e limites

- A descrição da nota e a **observação do instrutor** aparecem **recolhidas** (uma linha) e o consultor abre e fecha com um toque.
- Fora do escopo: botão "Adicionar observação" (já é uma linha só), tela de Resultado, backend, web, pontuação, banco local.
- Divergência do canvas (quadro "1b", caixa sempre aberta): depende da aprovação deste documento.

## Abordagens

- **A) Já recolhida** (escolhida): reduz mais a rolagem; ler o texto inteiro custa um toque.
- B) Aberta, podendo recolher: exige recolher item por item.
- C) Só a última aberta: a tela se mexe a cada marcação.

## Comportamento

```
recolhida:  ▤ Deixou de sinalizar a mudan…        ⌄
aberta:     ▤ Deixou de sinalizar a mudança de    ⌃
              faixa em via movimentada.
```

- Tocar em qualquer ponto da caixa abre ou fecha. Cada item é independente.
- Trocar a nota do item (ex.: B → PM) mostra a nova descrição recolhida.
- Fechar a categoria, abrir outra ou sair da tela volta tudo para recolhido. Rolar a lista e girar o aparelho mantêm o que está aberto.
- Vale no celular e no tablet, e também na avaliação confirmada ou liberada (só leitura).
- A seta aparece sempre, mesmo quando o texto cabe em uma linha.
- O leitor de tela anuncia a caixa como botão, aberta ou fechada.

### Observação do instrutor

```
recolhida:  Observação: Parou sobre a faix…      ⌄

aberta:     Observação do instrutor          ✎   ⌃
            Parou sobre a faixa de pedestres
            e só sinalizou depois.
```

- Hoje o toque na caixa abre a edição. Passa a **abrir e fechar**, como na descrição; a edição vai para um **ícone de lápis** na linha do título, visível com a caixa aberta.
- O lápis decorativo que hoje fica à esquerda sai do checklist, para não haver dois. No Resultado ele continua.
- Na avaliação só leitura não há o ícone de editar.
- Depois de salvar, a observação nova aparece recolhida; uma edição mantém a caixa aberta.
- As regras de reset, rolagem, giro e leitor de tela são as mesmas da descrição. A observação abre e fecha separada da descrição do mesmo item.

## Como

- `lib/ui/checklist/checklist_screen.dart`: `_NoteComment` ganha o estado aberto/recolhido e o toque, com `AppIcons.expandMore`/`expandLess`.
- `lib/ui/core/widgets/instructor_observation.dart`: ganha o modo recolhível, opcional. Sem ele fica como hoje, e o Resultado não muda.
- O que está aberto fica na tela, não no ViewModel nem no banco: é só aparência.
- Testes de widget em `test/ui/checklist/checklist_screen_test.dart`: começam recolhidas, abrem e fecham no toque, troca de nota volta a recolher a descrição, edição pelo "Editar", modo só leitura. Os testes que hoje editam tocando na caixa são ajustados.

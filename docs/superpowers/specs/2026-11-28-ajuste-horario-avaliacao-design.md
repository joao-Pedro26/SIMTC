# Ajuste do horário da avaliação ao finalizar (app) — design

Data: 2026-11-28. Decidido com o João.

## Por quê

O consultor termina a avaliação, fica conversando com o participante e só vai para "Conferir e finalizar" depois. O fim gravado fica atrasado — e é ele que sai no relatório ("Hora início", "Hora término"). Também acontece de tocar em "Iniciar avaliação" antes da hora. O painel web já deixa ajustar no "Confirmar Avaliação".

## O que muda

Só o app. O `POST /practical-assessments/sync` já recebe `startTime` e `endTime` do app; backend e app instalado não mudam.

### Tela 1.6 "Conferir e finalizar" (`lib/ui/summary/`)

- No rodapé, acima do "Confirmar", dois campos lado a lado: **Início** e **Fim** (hora `HH:mm`, ícone de relógio). Tocar abre o seletor de hora do Android (`showTimePicker`, 24h).
- Valores iniciais, como hoje: início = hora do "Iniciar avaliação"; fim = hora em que a tela abriu.
- A linha "Início 08:12 · Fim 08:31" do bloco da nota acompanha os valores ajustados.
- Dica sob os campos: `Ajuste se a avaliação começou ou terminou em outro horário: é o que sai no relatório.`
- Validação (mesma regra do web, sem a data), com o "Confirmar" travado e a mensagem sob os campos:
  - `A hora de término precisa ser depois da hora de início.`
  - `A hora de término não pode ser depois de agora.`
- A data **não** é editável: continua a da sessão (opção B).
- Celular e tablet.

### Gravação

- O "Confirmar" grava `startTime` e `endTime` ajustados (segundos zerados quando o consultor mexeu no campo; o valor original intacto quando não mexeu). Antes disso nada é gravado: sair da tela sem confirmar descarta o ajuste (minha decisão — o rascunho usa o `startTime` na regra de "uma avaliação por vez", então ele não muda enquanto é rascunho).
- Trocar a hora mantém o dia de cada horário (troca só hora e minuto).
- O reenvio continua seguro: o servidor reconhece o reenvio pelo `startTime`, que já sai da fila com o valor ajustado.

## Abordagens consideradas

- **Dois campos acima do "Confirmar"** (escolhida): o horário fica à vista no último passo, quando o consultor percebe o atraso.
- Linha "Início · Fim" tocável com lápis: não muda o layout, mas passa despercebida — justamente o problema.
- Botão "Ajustar horário" com diálogo: um passo a mais, esconde o horário.

## Fora do escopo

- Editar a data; editar depois do "Confirmar" (na fila ou já enviada — o admin corrige pelo web).
- Backend, web, publicação do APK.

## Diverge do canvas

A tela 1.6 do canvas não tem os campos de horário. Divergência aprovada pelo João em 28/11/2026.

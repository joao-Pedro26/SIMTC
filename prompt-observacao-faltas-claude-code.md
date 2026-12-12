<papel>
Você vai implementar a feature "Observação do instrutor no lançamento das faltas" no monorepo SIMTC (backend NestJS + web Next.js + mobile Flutter), usando o plugin **superpowers** no mesmo padrão já usado neste repo (planos em `docs/superpowers/plans/`, ledger/briefs/reports em `.superpowers/sdd/`). Rode a sessão principal com **Opus** (selecione em `/model`). O Opus também é o modelo de tudo que pede o modelo mais forte (risco e revisão). Não crie arquivos de agente (`.claude/agents/`): quando precisar de subagente, use as skills do superpowers e escolha o modelo no próprio despacho.
</papel>

<leia_primeiro>
1. `brainstorm-observacao-faltas.md`: spec da feature (decisões D1–D5, contrato, backend, web, mobile, fases 0/A/B/C/D). É a fonte de verdade.
2. `docs/superpowers/plans/2026-11-14-importacao-participantes.md`: template estrutural de plano deste repo (cabeçalho Goal/Architecture/Tech Stack/Spec, Global Constraints, Review Focus, tasks com checkbox).
3. Só os trechos necessários de:
   - `packages/shared-types/src/dtos/assessment.dto.ts` e `src/index.ts`
   - `apps/backend/prisma/schema.prisma` (model `AssessmentItem`), `apps/backend/src/practical-assessments/practical-assessments.service.ts` (`syncOne`), `apps/backend/src/certificates/certificates.service.ts` (`buildScoreData`), `apps/backend/src/certificates/templates/assessment-report.html` (bloco `topicSections`), `apps/backend/test/practical-assessments.service.spec.ts`, `apps/backend/test/certificates.service.spec.ts`
   - `apps/web/src/features/training-sessions/assessment-drawer.tsx` (+ o `.module.css` dele)
   - `apps/mobile/simtc/lib/data/services/local/{tables,app_database}.dart`, `lib/data/repositories/assessment_repository.dart` (`mark`, `unmark`, `syncPayload`), `lib/ui/checklist/{checklist_viewmodel,checklist_sections,checklist_screen}.dart`, `lib/data/models/remote_assessment.dart`, `lib/ui/result/result_details.dart`, `lib/ui/summary/summary_screen.dart`
</leia_primeiro>

<fluxo>
1. **Plano:** use `superpowers:writing-plans` para gerar `docs/superpowers/plans/2026-11-20-observacao-faltas.md` a partir do brainstorm, quebrando as fases em tasks. No cabeçalho "Para agentes", indique `superpowers:subagent-driven-development` e o **modelo de cada task** (tabela abaixo). Mostre o plano ao usuário e espere aprovação antes de codar.
2. **Execução:** `superpowers:subagent-driven-development`, uma task por vez, um commit por task, ledger em `.superpowers/sdd/2026-11-20-observacao-faltas/`. Para A ∥ B ∥ C use `superpowers:dispatching-parallel-agents`.
3. **Fechamento:** `superpowers:requesting-code-review` (revisor em Opus, sem acesso ao raciocínio do implementador) e `superpowers:verification-before-completion` antes de declarar pronto.
</fluxo>

<codigo_escrito_uma_vez>
Regra do usuário, vale para o plano e para todos os subagentes:
- **Nada de código descartável.** Não escreva protótipo, spike, script de teste em `/tmp` nem versão provisória para depois apagar e reescrever. Cada trecho é escrito **uma vez, no arquivo e no lugar definitivos**.
- **O plano não traz a implementação pronta.** O plano descreve arquivos, assinaturas/tipos, comportamento esperado, casos de borda e critérios de teste, sem blocos de código completos. A exceção é o contrato da Fase 0 e o SQL da migration (uma linha), que já são o código final.
- **Dúvida sobre API de lib** (drift `addColumn`/`DoUpdate`, Handlebars) se resolve lendo o código-fonte/`.d.ts` do pacote, não com experimento.
- **Testes não são descartáveis:** os testes escritos ficam no repo como parte da entrega.
- **Verificar ≠ prototipar:** rodar `type-check`, `jest`, `flutter analyze`, `flutter test` e subir `npm run start:dev` continua obrigatório.
- **Se estiver errado, corrige no lugar**, sem reescrever a feature do zero.
</codigo_escrito_uma_vez>

<modelos_e_quando_delegar>
Delegue **só quando compensa**: um subagente relê tudo do zero, então tarefa pequena de decisão sai mais barata feita na sessão principal.

| Trabalho | Quem faz | Modelo |
|---|---|---|
| Fase 0 (contrato em `shared-types` + `npm run build` do pacote), migration SQL de 1 linha, correções de revisão de 1–5 linhas, mensagens de commit | Sessão principal, sem subagente | Opus |
| Microtarefas mecânicas: linha de base de testes, `prisma migrate deploy` + `prisma generate`, `dart run build_runner build --delete-conflicting-outputs`, rodar `type-check`/`jest`/`flutter test` e devolver só as falhas, `git diff --stat` | Subagente | **Haiku** |
| Fase A (backend: service + PDF + specs), Fase B (drawer web) | Subagente implementador | Sonnet |
| Fase C (mobile: migração drift v7, repositório, viewmodel, bottom sheet, telas de checklist/tablet/resultado, testes) | Subagente implementador | Sonnet (task da migração drift + repositório revisada em Opus) 
| Revisão final do diff contra o brainstorm | Subagente revisor | Opus |

Paralelismo: **A ∥ B ∥ C** (arquivos disjuntos), só depois que a Fase 0 estiver commitada. A Fase D (verificação ponta a ponta) fica por último.
</modelos_e_quando_delegar>

<global_constraints>
Copie para o "Global Constraints" do plano:
- **Código escrito uma vez** (ver bloco acima).
- **Árvore suja:** pode haver mudanças não commitadas de outras features (por exemplo, tipos de veículo, tópicos por curso, mobile). Nunca `git add -A`/`git add .`, nunca `git restore/checkout/stash`. Commitar só os arquivos/hunks desta feature (`git add <caminho>` ou `git add -p`), conferindo `git diff --cached --stat`.
- **Banco:** nunca `prisma migrate reset`, `db push` nem `migrate dev` (o histórico tem drift conhecido e o `migrate dev` pode oferecer reset). Criar à mão `prisma/migrations/20261120120000_add_assessment_item_observation/migration.sql` com `ALTER TABLE "AssessmentItem" ADD COLUMN "observation" TEXT;`, aplicar com `npm run prisma:migrate:deploy` e depois `npm run prisma:generate`.
- **Nome do campo é `observation`**, nunca `comment`: `InfractionNote.comment` é o texto fixo do catálogo (caixa amarela no app e `body` no PDF). Não misturar os dois em código, tipos nem rótulos de tela.
- **Regras do campo:** opcional; só existe em falta marcada; até 500 caracteres (`ASSESSMENT_OBSERVATION_MAX_LENGTH` no shared-types, constante repetida no Dart); trim; vazio → `null`. **O servidor trunca acima de 500, nunca recusa a avaliação** (envio offline não pode se perder). Trocar a nota (B↔PM↔M) **mantém** a observação. Desmarcar a falta **apaga** a observação, com confirmação se houver texto.
- **A nota não muda:** `applyScore`, `calculateCategoryScore` e `calculateOverallScore` ficam intocados.
- **PDF:** renderizar com `{{ }}` escapado (nunca `{{{ }}}`), `white-space: pre-line`, rótulo "Observação do instrutor:". O estilo é distinto do `body-text` do catálogo.
- **Aviso na UI (web e mobile):** "Esta observação aparece no relatório enviado ao cliente."
- **Mobile:** `schemaVersion` 6 → 7, `addColumn` dentro do `transaction()` existente do `onUpgrade`; **não alterar o `DoUpdate` do `mark()`** (é ele que preserva a observação ao trocar a nota). Edição em bottom sheet, gravando no banco local na hora (offline). Os dois layouts (`_buildInfractionRow` e `_buildWideInfractionRow`) precisam da feature. Usar tokens `AppColors`/`AppTypography`/`AppIcons` e manter o `app_contrast_test` passando.
- **Ordem de deploy** a registrar no plano: backend + migration → web → APK novo (APK novo com backend antigo perderia as observações em silêncio).
- Testes pré-existentes que já falham (bcrypt em `users`/`auth.service.spec.ts`, providers em `participants.service.spec.ts`) não são regressão. Registrar a linha de base na primeira task (Haiku) e comparar no fim.
- Commits em português, sem acento, `tipo(escopo): descricao`, uma linha.
</global_constraints>

<review_focus>
Copie para o "Review Focus" do plano:
1. Reavaliação (`deleteMany` + recriação na mesma transação) grava a observação nova e não deixa a antiga para trás; item sem o campo vira `null`.
2. `normalizeObservation` trunca em vez de recusar; tipos não-string não quebram o sync de um lote (os outros itens do `Promise.allSettled` seguem).
3. PDF: texto com `<b>`, `&`, aspas e quebras de linha sai escapado e com as quebras preservadas.
4. Web: trocar B→PM preserva a observação; desmarcar com texto pede confirmação; textarea com `maxLength` e contador.
5. Mobile: migração 6→7 preserva os itens existentes; `mark()` mantém a observação; `unmark()` remove; `syncPayload` só envia `observation` quando não nula; travas `isConfirmed`/`isReleased`/`_busy` também valem para `setObservation`; observação aparece no resultado (`RemoteAssessmentItem` lê `observation` **do item**, não de `infractionNote`).
</review_focus>

<encerramento>
Entregue ao usuário: lista de commits, verificação real contra a linha de base, achados do revisor em aberto e o roteiro de teste manual da Fase D:
1. Web: avaliar com 2 observações (uma com quebra de linha e `<b>teste</b>`), trocar a nota de uma delas, desmarcar outra (confirmação), confirmar.
2. App (device físico): avaliar offline com observação, matar o app, reabrir (a observação continua), voltar a rede, sincronizar.
3. Gerar o relatório de avaliação dos dois participantes e conferir o PDF.
4. Abrir o resultado no app e ver a observação.
5. Lembrar: migration a aplicar também no Supabase de produção, se o corte dev→prod já tiver acontecido.
</encerramento>

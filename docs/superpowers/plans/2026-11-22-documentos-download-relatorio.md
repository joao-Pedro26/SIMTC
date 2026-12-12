# Download do relatório na aba Documentos — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Na aba Documentos do detalhe do treinamento (admin/consultor), trocar a coluna "Certificado" por uma coluna "Documentos" com um ícone de status e oferecer um botão de baixar com menu "Certificado" / "Relatório".

**Architecture:** Só front (`apps/web`). O detalhe `GET /training-sessions/:id` já devolve `assessment` completo (com `id` e `reportPdfUrl`); o mapeamento passa a expor `reportId`. A aba usa `GET /certificates/:id/download-url` (já usado) e `GET /assessment-reports/:id/download-url` (já existe, ownership check para ADMIN/CONSULTANT/CLIENT). O menu é um componente local da aba.

**Tech Stack:** Next.js 14, React 18, CSS Modules, lucide-react 0.383.

**Spec:** `docs/superpowers/specs/2026-11-22-documentos-download-relatorio-design.md`

## Global Constraints

- Sem mudanças no backend, no ZIP em lote, no envio em lote, no resumo "X / Y certificados gerados" nem no portal do cliente.
- Textos em português, exatamente: cabeçalho `Documentos`; dicas `Documentos gerados` / `Documentos pendentes`; botão com `title="Baixar documentos"`; itens `Certificado` e `Relatório`; erros `Erro ao baixar certificado.` / `Erro ao baixar relatório.`.
- Ícone de status verde quando existe ao menos um documento (certificado **ou** relatório); cinza quando nenhum.
- Menu lista só os documentos que existem; botão de baixar só aparece se houver ao menos um.
- Envio individual por e-mail (`Send`) continua igual, só para o certificado.
- `apps/web` não tem framework de testes: verificação é `npm run type-check`, `npm run build` e QA manual.
- Working tree tem arquivos do usuário fora desta tarefa (mobile, brainstorms, planos). Não tocar neles; proibido `git restore`, `git checkout -- <arq>`, `git stash`, `git reset`, `git clean`. `git add` só com caminhos explícitos.
- Commits em português, `tipo(escopo): mensagem`, uma linha, sem ponto final, sem `Co-Authored-By`.

## Review Focus

1. **Menu nas últimas linhas da tabela:** `.tableWrapper` tem `overflow-y: auto`; um menu `position: absolute` dentro da célula seria cortado. O menu deve usar `position: fixed` com coordenadas do `getBoundingClientRect()` do botão, abrindo para cima quando não couber abaixo (`rect.bottom + alturaDoMenu > window.innerHeight`), e fechar em `scroll` (captura) e `resize`.
2. **Não Recomendado:** participante com relatório e sem certificado — ícone verde, menu só com "Relatório", sem botão de e-mail (o e-mail depende do certificado).
3. **Só teoria:** certificado sem relatório — menu só com "Certificado".
4. **Dois menus:** abrir o menu de outra linha fecha o anterior (estado único `openMenuFor: string | null` na aba).
5. **Clique fora / Esc:** fecha o menu; clicar num item fecha o menu antes de iniciar o download; durante o download o botão da linha mostra `Loader2` girando e fica desabilitado.

---

### Task 1: Expor `reportId` no participante da sessão

**Files:**
- Modify: `apps/web/src/features/training-sessions/types.ts` (interface do participante, junto de `certificateId`)
- Modify: `apps/web/src/features/training-sessions/training-session-detail-tabs.tsx:51` e `:89-91`
- Modify: `apps/web/src/features/training-sessions/mock-data.ts` (4 participantes)

**Interfaces:**
- Produces: campo `reportId: string | null` no participante de `TrainingSession['participants'][number]` — id da `PracticalAssessment` **somente** quando `reportPdfUrl` existe; senão `null`. É o id aceito por `/assessment-reports/:id/download-url`.

- [ ] **Step 1:** Em `types.ts`, adicionar `reportId: string | null` logo após `certificatePdfUrl`.
- [ ] **Step 2:** Em `BackendDetailSession`, tipar `assessment?: { id: string; score?: number | null; reportPdfUrl?: string | null } | null`. Em `mapDetailSession`, mapear `reportId: tp.assessment?.reportPdfUrl ? tp.assessment.id : null`.
- [ ] **Step 3:** Em `mock-data.ts`, adicionar `reportId: null` aos quatro participantes.
- [ ] **Step 4:** Rodar `npm run type-check` em `apps/web`. Esperado: sai sem erros.
- [ ] **Step 5: Commit**

```bash
git add apps/web/src/features/training-sessions/types.ts apps/web/src/features/training-sessions/training-session-detail-tabs.tsx apps/web/src/features/training-sessions/mock-data.ts
git commit -m "feat(web): expoe id do relatorio de avaliacao no detalhe do treinamento"
```

### Task 2: Coluna "Documentos" e menu de download

**Files:**
- Modify: `apps/web/src/features/training-sessions/documents-tab.tsx`
- Modify: `apps/web/src/features/training-sessions/documents-tab.module.css`

**Interfaces:**
- Consumes: `p.reportId: string | null` (Task 1), `p.certificateId`, `p.certificateGenerated`.
- Produces (local ao arquivo): `function DownloadMenu(props: { hasCertificate: boolean; hasReport: boolean; open: boolean; busy: boolean; onToggle: () => void; onClose: () => void; onPick: (doc: 'certificate' | 'report') => void }): JSX.Element`.

- [ ] **Step 1: Coluna de status.** Trocar o `<th>Certificado</th>` por `<th>Documentos</th>` (centralizado) e a célula por um único ícone `CheckCircle2` (lucide, `size={16}`) com classe `docsReady` (cor `#16A34A`) se `p.certificateId || p.reportId`, senão `Clock` com classe `docsPending` (cor `var(--text-muted)`). `title` e `aria-label`: `Documentos gerados` / `Documentos pendentes`. Remover `.certGenerated`/`.certPending` do CSS.
- [ ] **Step 2: Handlers.** Substituir o estado `downloadingId` por `downloadingRow: string | null` (id da matrícula `p.id`) e adicionar `openMenuFor: string | null`. Renomear `handleDownload` para `handleDownloadCertificate(rowId: string, certificateId: string)` e criar `handleDownloadReport(rowId: string, reportId: string)` chamando `clientApi.get<{ url: string }>(\`/assessment-reports/${reportId}/download-url\`)`, mesmo padrão (`window.open(url, '_blank', 'noopener,noreferrer')`, toast de erro conforme Global Constraints, `finally` limpa `downloadingRow`).
- [ ] **Step 3: `DownloadMenu`.** Botão `.actionBtn` com `Download` (ou `Loader2` girando quando `busy`), `title="Baixar documentos"`, `aria-haspopup="menu"`, `aria-expanded={open}`, desabilitado quando `busy`. Quando `open`, renderizar `<div role="menu" className={styles.menu}>` em `position: fixed` com `top/left` calculados do `getBoundingClientRect()` do botão (alinhado à direita do botão; abre para cima se não couber abaixo — ver Review Focus 1). Itens `<button role="menuitem">`: `Certificado` (se `hasCertificate`) e `Relatório` (se `hasReport`), cada um chama `onClose()` e depois `onPick(...)`. Fechar com `mousedown` fora do botão/menu, `keydown` Escape, e `scroll` (listener com `capture: true`) / `resize` na `window`; remover listeners no cleanup.
- [ ] **Step 4: Ações da linha.** No `rowActions`, renderizar `DownloadMenu` só se `p.certificateId || p.reportId`, com `open={openMenuFor === p.id}`, `onToggle` alternando `openMenuFor` entre `p.id` e `null`, `busy={downloadingRow === p.id}`. Manter o bloco de e-mail/`Enviado ✓` como está, condicionado a `p.certificateGenerated && p.certificateId`.
- [ ] **Step 5: CSS.** Adicionar `.docsReady`, `.docsPending`, `.menu` (fundo `var(--surface, #fff)`, borda `1px solid var(--border)`, `border-radius: 6px`, sombra leve, `z-index: 50`, `min-width: 9rem`, `padding: 0.25rem`) e `.menuItem` (largura total, alinhado à esquerda, `font-size: 0.8125rem`, hover `var(--teal-soft)`). Conferir em `globals.css` o nome real da variável de fundo de superfície e usá-la.
- [ ] **Step 6:** Rodar `npm run type-check` e `npm run build` em `apps/web`. Esperado: ambos sem erros.
- [ ] **Step 7: Commit**

```bash
git add apps/web/src/features/training-sessions/documents-tab.tsx apps/web/src/features/training-sessions/documents-tab.module.css
git commit -m "feat(web): coluna documentos com menu para baixar certificado ou relatorio"
```

### QA manual (após a Task 2)

Com um treinamento concluído e documentos gerados, na aba Documentos:
- Aprovado (teoria + prática): ícone verde; menu com Certificado e Relatório; cada um abre o PDF certo.
- Não Recomendado: ícone verde; menu só com Relatório; sem botão de e-mail.
- Só teoria: menu só com Certificado.
- Antes de gerar: ícone cinza, sem botão de baixar.
- Menu da última linha não é cortado; Esc, clique fora e rolar a tabela fecham o menu; abrir outro menu fecha o anterior.
- Login de consultor (somente leitura): menu funciona, sem botões de envio.

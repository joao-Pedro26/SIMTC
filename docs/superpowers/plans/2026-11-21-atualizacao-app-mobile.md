# Atualização do app mobile dentro do app — Plano de implementação (o que falta)

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: usar superpowers:subagent-driven-development (recomendado) ou superpowers:executing-plans. Os passos usam checkbox (`- [ ]`).

**Objetivo:** completar e cobrir com testes a atualização do app dentro do app, que já existe nos commits `12f34ec`, `02a1f9e` e `a6724de` (keystore, script de publicação, download + SHA-256 + instalador, aviso na Home e linha no Perfil).

**Arquitetura (já existente, não refazer):** `AppRelease` (`lib/data/models/app_release.dart`, `fromJson` lança `FormatException`) → `AppUpdateService` (`lib/data/services/app_update_service.dart`: `fetchLatest()` → `Result<AppRelease>`, `downloadApk(...)`, `install(File)`, `ApkInstaller` injetável, `dio` + `open_filex` + `crypto`) → `UpdateViewModel` (`lib/ui/update/update_viewmodel.dart`, enum `UpdateStatus`) → `lib/ui/update/update_dialog.dart` (`maybePromptUpdate`, `checkUpdateManually`, `showUpdateDialog`), ligado em `lib/app_providers.dart`, `lib/ui/sessions/sessions_screen.dart` e `lib/ui/profile/profile_screen.dart`.

**Tech Stack:** Flutter 3.41.6, `dio`, `crypto`, `open_filex`, `provider`, `connectivity_plus`, `mocktail`.

**Spec:** `brainstorm-atualizacao-app-mobile.md` (raiz do repo), seções 3 e 4.

## Global Constraints

- Todo texto de UI e comentário em português; commits em português, `tipo(escopo): uma linha`, **sem linha Co-Authored-By**.
- A checagem automática **nunca bloqueia nem quebra o app**: sem rede, timeout ou JSON inválido → ignora em silêncio.
- Atualização opcional; **obrigatória** só quando `versionCode instalado < minSupportedVersionCode` (o diálogo obrigatório que não fecha é mantido — não criar tela cheia).
- **Fila ociosa** = `!assessmentSyncService.isSending && assessmentSyncService.queue.isEmpty`. Nenhuma oferta automática (nem a obrigatória) com a fila ocupada; quando a fila ficar ociosa (o `AssessmentSyncService` notifica), a checagem pendente roda e, se achar versão nova, o aviso abre.
- **Fora do Wi-Fi:** antes de baixar, confirmar com o tamanho do APK (`sizeLabel` de `lib/ui/profile/profile_labels.dart`). Wi-Fi ou cabo (`ConnectivityResult.wifi`/`ethernet`) não pedem confirmação.
- Uma checagem automática por abertura do app (sem persistir horário).
- Debug: checagem automática desligada, a menos que `--dart-define=CHECK_UPDATES_IN_DEBUG=true` (já implementado).
- Nunca mexer em `AppConfig.apiBaseUrl`.
- Hash divergente: arquivo apagado, erro genérico, instalador **nunca** aberto (já implementado; os testes provam).
- **Árvore suja do usuário:** `lib/config/app_config.dart` e `test/config/app_config_test.dart` têm alterações temporárias NÃO commitadas (padrão `localhost`). Não editar, não commitar, não reverter esses dois arquivos. Há outros arquivos soltos na raiz do repo (`brainstorm-*.md`, `prompt-*.md`, `docs/superpowers/plans/*`): não tocar. **Proibido** `git restore`, `git checkout -- `, `git stash`, `git reset`, `git clean`, `git add -A`/`git add .`. Commitar só os arquivos da tarefa, por nome.
- Comandos Flutter a partir de `apps/mobile/simtc`. `flutter analyze` sem avisos novos.

## Review Focus

- `latest.json` com campo faltando, tipo errado, `sha256` fora de 64 hex, `apkUrl` sem https → rejeitado, app segue.
- `versionCode` do servidor igual/menor que o instalado → nenhuma oferta.
- Toque duplo em "Atualizar" → um download só.
- Fila com envio no ar **ou** itens pendentes → nenhuma oferta automática; ela aparece quando a fila esvazia.
- Download cancelado / instalador recusado → volta ao aviso ou erro claro, dá para tentar de novo.

---

### Task 1: Testes do modelo e do serviço

**Files:**
- Create: `test/data/models/app_release_test.dart`, `test/data/services/app_update_service_test.dart`
- Modify (só se um teste revelar defeito real): `lib/data/models/app_release.dart`, `lib/data/services/app_update_service.dart`

**Interfaces:**
- Consumes: as APIs existentes desses dois arquivos (ler antes).
- Produces: nada novo.

- [ ] **Step 1: `app_release_test.dart`.** Base: `{versionName: '1.1.0', versionCode: 2, minSupportedVersionCode: 1, apkUrl: 'https://x.supabase.co/storage/v1/object/public/app-releases/simtc-1.1.0-2.apk', sha256: 'A'*64, sizeBytes: 31457280, releaseNotes: ['Corrige X', '  ', 'Melhora Y']}`. Casos: válido preenche tudo, `sha256` vira minúsculo, nota em branco descartada; `fileName == 'simtc-1.1.0-2.apk'`; sem `minSupportedVersionCode` → 0; sem `sizeBytes`/`releaseNotes` → `null`/`[]`; `FormatException` para: `versionName` ausente/vazio, `versionCode` String ou 0, `apkUrl` `http://`, `sha256` com 63 chars, `sha256` com `g`, `minSupportedVersionCode` negativo; `isNewerThan(1)` true, `(2)` false, `(3)` false; `isMandatoryFor`: min 3/instalada 2 true, min 2/instalada 2 false.
- [ ] **Step 2: `app_update_service_test.dart`.** `Dio` com um `HttpClientAdapter` falso (sem rede real), `Directory.systemTemp.createTemp()` como pasta de download, `ApkInstaller` falso, `clock` fixo. Casos: (a) `fetchLatest` → `Success` com o release, e a URI pedida tem `ts=<millisecondsSinceEpoch do clock>` preservando a query original; (b) corpo não-JSON, JSON-lista, release inválido, `DioException` (timeout/conexão) → `Failure`, sem lançar; (c) timeouts padrão de conexão e de leitura ≤ 8 s quando `dio` não é injetado (se não for observável de fora, pular e dizer no relatório); (d) `downloadApk` com bytes cujo SHA-256 bate → arquivo existe e `onProgress` termina em 1.0; (e) hash diferente → `AppUpdateException(checksum)` e arquivo apagado; (f) erro de rede no download → `AppUpdateException(download)` e sem arquivo parcial; (g) arquivo já presente e íntegro → não baixa de novo (adapter não chamado) e devolve o arquivo; arquivo presente e corrompido → apaga e baixa; (h) `install`: instalador devolve true → ok; false → `AppUpdateException(install)`; lança → `AppUpdateException(install)`.
- [ ] **Step 3:** `flutter test test/data/models/app_release_test.dart test/data/services/app_update_service_test.dart`. Se algum caso falhar por defeito do código (não do teste), corrigir o código minimamente e anotar no relatório.
- [ ] **Step 4:** `flutter analyze` limpo.
- [ ] **Step 5:** Commit: `test(mobile): cobre o modelo da versao publicada e o servico de atualizacao`.

---

### Task 2: ViewModel — fila ociosa e Wi-Fi

**Files:**
- Modify: `lib/ui/update/update_viewmodel.dart`, `lib/app_providers.dart`
- Create: `test/ui/update/update_viewmodel_test.dart`

**Interfaces:**
- Consumes: `AppUpdateService` (mockar com `mocktail`), `AssessmentSyncService` (usar `FakeAssessmentSyncService` de `test/support/fake_assessment_sync_service.dart`).
- Produces (Task 3 usa):
  - Construtor: `UpdateViewModel({required AppUpdateService service, required bool Function() isOnline, required bool Function() isQueueIdle, required Listenable queueChanges, Future<bool> Function()? isOnWifi, bool enabled = true})` — `isSending` sai, `isQueueIdle` entra. Padrão de `isOnWifi`: `Connectivity().checkConnectivity()` contém `wifi` ou `ethernet`; erro → `false`.
  - `Future<bool> checkOnOpen()` — mesmo contrato de hoje; com a fila ocupada **não** consome a checagem da abertura: guarda como pendente, escuta `queueChanges` e, quando `isQueueIdle()`, roda a checagem; se achar versão nova, liga `promptPending`.
  - `bool get promptPending` e `void markPromptShown()` — o aviso diferido que a Home deve abrir; `markPromptShown` desliga.
  - `bool get confirmNotOnWifi` — calculado na checagem que achou a versão (`!await isOnWifi()`).
  - `checkNow()` com a fila ocupada: `status = failed`, `errorMessage = 'Aguarde o envio das avaliações terminar e tente de novo.'`, sem chamar o service.
  - `startUpdate()` com a fila ocupada: não começa (no-op).
  - `dispose()` remove o listener de `queueChanges`.
- Em `app_providers.dart`: `isQueueIdle: () => !assessmentSyncService.isSending && assessmentSyncService.queue.isEmpty`, `queueChanges: assessmentSyncService`.

- [ ] **Step 1: Testes** em `update_viewmodel_test.dart`: versão nova → `available`, `checkOnOpen` true; obrigatória → `mandatory` true; igual → `upToDate`, false; `Failure` → `idle`, sem `errorMessage`; `enabled: false` → nem chama o service; segunda `checkOnOpen` → false sem chamar o service; offline → false sem chamar; fila ocupada (envio no ar e, em outro teste, fila não vazia) → false, service não chamado; depois a fila esvazia + `notifyListeners` do fake → service chamado uma vez, `promptPending` true; `markPromptShown` → false; fila ocupada e a fila esvazia mas sem versão nova → `promptPending` false; `confirmNotOnWifi` true/false conforme `isOnWifi`; `checkNow` com fila ocupada → `failed` com a mensagem exata; `checkNow` com `Failure` → `failed` com mensagem; `startUpdate` com progresso → `downloading` com `progress`, depois `installing`; `AppUpdateException(checksum)` → `failed` com a mensagem de corrompido; duas `startUpdate` seguidas → `downloadApk` chamado uma vez; `cancelDownload` → volta a `available` sem erro; `dismiss` em obrigatória é ignorado; `dispose` com checagem pendente não lança e não notifica depois.
- [ ] **Step 2:** `flutter test test/ui/update/update_viewmodel_test.dart` → os casos novos falham.
- [ ] **Step 3:** Implementar no ViewModel e ajustar `app_providers.dart`.
- [ ] **Step 4:** Testes → PASS; `flutter analyze` limpo.
- [ ] **Step 5:** Commit: `feat(mobile): atualizacao so com a fila ociosa e aviso fora do wi-fi`.

---

### Task 3: Interface — aviso diferido, confirmação fora do Wi-Fi e testes de widget

**Files:**
- Modify: `lib/ui/update/update_dialog.dart`, `lib/ui/sessions/sessions_screen.dart`
- Create: `test/ui/update/update_dialog_test.dart`
- Modify se preciso: testes de Perfil (`test/ui/profile/profile_screen_test.dart`) para a linha "Atualização do app".

**Interfaces:**
- Consumes: `UpdateViewModel` da Task 2 (`promptPending`, `markPromptShown`, `confirmNotOnWifi`), `showConfirmDialog` (`lib/ui/core/widgets/confirm_dialog.dart`), `sizeLabel`.

- [ ] **Step 1:** `maybePromptUpdate` mantém o aviso imediato; a Home (`sessions_screen.dart`) passa também a escutar o `UpdateViewModel` (se presente no provider) e, quando `promptPending` vira true com a tela montada, chama `markPromptShown()` e `showUpdateDialog`. Remover o listener no `dispose`.
- [ ] **Step 2:** No diálogo, "Atualizar" (e "Tentar de novo") com `confirmNotOnWifi` → `showConfirmDialog(title: 'Baixar sem Wi-Fi?', message: 'Você não está no Wi-Fi. A atualização tem <sizeLabel>. Baixar mesmo assim?' (sem o trecho do tamanho se `sizeBytes` nulo), confirmLabel: 'Baixar', destructive: false)`; só chama `startUpdate` se confirmado.
- [ ] **Step 3: Testes de widget** (`update_dialog_test.dart`, `UpdateViewModel` real com service mockado e fila falsa): aviso mostra "Nova versão disponível", "Versão 1.1.0 · 30,0 MB" (conferir o formato real de `sizeLabel`), as notas e "Depois"/"Atualizar"; "Depois" fecha; obrigatória não tem "Depois" e o voltar do sistema não fecha; com `confirmNotOnWifi` true, "Atualizar" abre a confirmação, "Cancelar" não chama `downloadApk`, "Baixar" chama; no Wi-Fi, "Atualizar" chama direto; durante o download mostra "Baixando… 50%" e "Cancelar"; erro de checksum mostra a mensagem e "Tentar de novo"; aviso diferido: montar um widget de teste que reproduz a escuta da Home — ou a própria `SessionsScreen` se o harness existente permitir — e provar que, ao a fila esvaziar com versão nova, o diálogo abre uma vez só. Perfil: com `UpdateViewModel` no provider, a linha `profile-row-update` aparece com "Verificar" e o toque chama a checagem; sem ele, não aparece.
- [ ] **Step 4:** `flutter test` (suíte inteira) e `flutter analyze` → verdes; `flutter build apk --debug` ok.
- [ ] **Step 5:** Commit: `feat(mobile): aviso de atualizacao apos a fila esvaziar e confirmacao fora do wi-fi`.

---

## Fora deste plano

Gerar a keystore e o `key.properties` (só o usuário), criar o bucket `app-releases` no Supabase de produção, teste ponta a ponta em aparelho real (Fase 5) e README (Fase 6).

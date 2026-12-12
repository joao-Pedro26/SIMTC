# Plano — Atualização do app mobile dentro do próprio app (sem reinstalar APK na mão)

Data do plano: 20/11/2026. Escopo: Android (APK por sideload). Não implementado.

## 1. Objetivo e como funciona

O consultor abre o app, o app descobre que existe uma versão mais nova, baixa o APK, confere o hash e abre o instalador do Android. O usuário toca em **Instalar** (o Android não permite instalação 100% silenciosa para apps comuns) e o app reabre na versão nova, com sessão e fila offline preservadas.

Fica de fora: iOS, Google Play, Shorebird (patch de Dart sem reinstalar). Mudanças só de backend/web já chegam ao app sem APK novo, porque o app só consome a API.

## 2. Estado atual do código (levantado em 20/11/2026)

| Item | Situação | Onde |
|---|---|---|
| Versão do app | `1.0.0+1` | `apps/mobile/simtc/pubspec.yaml` |
| applicationId | `br.com.simtc.app` | `android/app/build.gradle.kts` |
| **Assinatura do release** | **usa a chave de debug** (`signingConfig = signingConfigs.getByName("debug")`, com TODO no arquivo) | `android/app/build.gradle.kts` |
| Pacotes já presentes | `dio`, `path_provider`, `package_info_plus`, `provider`, `go_router`, `drift`, `mocktail` (testes) | `pubspec.yaml` |
| Ausentes | pacote de instalação de APK, pacote de hash (`crypto`) | — |
| Manifest | só `INTERNET` | `android/app/src/main/AndroidManifest.xml` |
| `.gitignore` do android | já ignora `key.properties`, `*.keystore`, `*.jks` | `android/.gitignore` |
| URL da API | padrão `https://api.simtc.com.br/api`, via `AppConfig.apiBaseUrl` | `lib/config/app_config.dart` |
| Reset por troca de servidor | `DeviceDataService.resetIfServerChanged` apaga dados se a URL da API muda | `lib/ui/splash/splash_viewmodel.dart` |
| Arquitetura | MVVM com `provider`; dependências em `AppDependencies` | `lib/app_providers.dart`, `lib/app.dart` |
| Abertura | `SplashViewModel.decideInitialRoute` → Home ou Login | `lib/ui/splash/` |
| Versão exibida | tela de Perfil lê `PackageInfo` ("1.0.0 (1)") | `lib/ui/profile/profile_viewmodel.dart` |
| Fila de envio | `AssessmentSyncService` (`isSending`, `syncNow`, observa a fila) | `lib/data/services/assessment_sync_service.dart` |

### Achado crítico: o release está assinado com a chave de debug

O Android só aceita atualizar um app por cima se o APK
 novo for assinado pela **mesma chave** do instalado. A chave de debug fica em `~/.android/debug.keystore` **neste computador**: se o computador for formatado ou trocado, ou se outra pessoa gerar o APK, ninguém consegue atualizar por cima, e todos teriam de desinstalar (perdendo a fila offline).

Por isso a Fase 0 (keystore de verdade) vem antes de tudo. O custo é que quem já instalou um APK assinado com a chave de debug precisa **desinstalar uma única vez** e instalar o primeiro APK com a chave nova. Quanto antes isso for feito, menos gente é afetada.

## 3. Decisões tomadas

1. Hospedagem dos arquivos: bucket **público** `app-releases` no Supabase do **prod** (`gohdttoyatgapamigaep`), com `latest.json` + um APK por versão. Sem código novo no backend.
2. Instalação: pacote `ota_update` (baixa com progresso, aceita `sha256checksum` no Android e dispara o instalador). Fallback se não for compatível com a versão atual do Flutter/AGP: download com `dio` + abertura do APK com `open_filex`.
3. A checagem **nunca bloqueia nem quebra o app**: sem rede ou com erro, ignora em silêncio (o app é offline-first).
4. Atualização **opcional** por padrão; **obrigatória** só quando a versão instalada é menor que `minSupportedVersionCode`.

## 4. Fases

### Fase 0 — Keystore de release (bloqueante)

1. Gerar a keystore, **fora do repositório**:
   `keytool -genkey -v -keystore simtc-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias simtc`
2. Criar `apps/mobile/simtc/android/key.properties` (já ignorado pelo git) com `storePassword`, `keyPassword`, `keyAlias`, `storeFile`.
3. Em `android/app/build.gradle.kts`: criar `signingConfigs { create("release") { ... } }` lendo `key.properties` e trocar o `signingConfig` do `release` para ela.
4. **Backup da keystore e das senhas em dois lugares** (gerenciador de senhas + mídia externa). Sem ela não existe atualização por cima.
5. Gerar o primeiro APK assinado e instalá-lo. Quem tem a versão antiga: **sincronizar a fila antes** (desinstalar apaga a fila offline), desinstalar e instalar este.
6. Conferir a assinatura: `apksigner verify --print-certs app-release.apk` deve mostrar o certificado novo, e não "Android Debug".

Pronto quando: o APK release instala, abre e fala com `api.simtc.com.br`, assinado com a chave nova.

### Fase 1 — Infra de publicação (Supabase prod)

1. Criar o bucket `app-releases`, **público**. Ajustar o limite de tamanho do arquivo do bucket e conferir o limite global de upload do projeto em Storage → Settings (um APK Flutter costuma ter de 20 a 60 MB).
2. Estrutura:
   - `simtc-1.0.0+1.apk` (um por versão, nunca sobrescrever)
   - `latest.json`
3. Formato do `latest.json`:
   ```json
   {
     "versionName": "1.1.0",
     "versionCode": 2,
     "minSupportedVersionCode": 1,
     "apkUrl": "https://gohdttoyatgapamigaep.supabase.co/storage/v1/object/public/app-releases/simtc-1.1.0%2B2.apk",
     "sha256": "<hash em hexadecimal>",
     "sizeBytes": 31457280,
     "releaseNotes": ["Corrige X", "Melhora Y"],
     "publishedAt": "2026-11-25T12:00:00Z"
   }
   ```
4. **Cache do CDN:** o app deve buscar `latest.json?ts=<epoch>` (mesmo padrão de path+timestamp já usado nos uploads) ou o arquivo deve ser enviado com `Cache-Control: no-cache`. Os APKs ficam com nome versionado, então podem ser cacheados.

### Fase 2 — Script de publicação (Windows)

`apps/mobile/simtc/tool/publicar-release.ps1`:

1. Lê `version:` do `pubspec.yaml` (nome e `versionCode`).
2. Roda `flutter build apk --release`.
3. Copia o APK para `dist/simtc-<versão>+<code>.apk`.
4. Calcula o SHA-256 (`Get-FileHash`) e o tamanho.
5. Gera `dist/latest.json` (pedindo as notas de versão e o `minSupportedVersionCode`).
6. Imprime o passo final: enviar os dois arquivos para o bucket pelo painel do Supabase (arrastar e soltar). O upload fica manual de propósito: as chaves S3 do rclone da migração serão revogadas, e o painel evita guardar credenciais.

Pronto quando: um comando gera o APK versionado e o `latest.json` corretos.

### Fase 3 — Android (manifest e gradle)

Conforme o README do `ota_update` (conferir a versão atual no pub.dev ao implementar):

1. `AndroidManifest.xml`: adicionar `REQUEST_INSTALL_PACKAGES` (e `WRITE_EXTERNAL_STORAGE`, se o README da versão escolhida ainda pedir).
2. Declarar o `<provider>` `sk.fourq.otaupdate.OtaUpdateFileProvider` (authority `${applicationId}.ota_update_provider`) e criar `res/xml/filepaths.xml` com `files-path` apontando para `ota_update/`.
3. Habilitar o desugaring de Java no `build.gradle.kts`, se o plugin exigir.
4. Confirmar que o plugin compila com o Flutter 3.41.6 e o Gradle do projeto antes de seguir. Se não compilar, usar o fallback (`dio` + `open_filex`).

### Fase 4 — Código Dart (MVVM)

Novos arquivos, no padrão do projeto:

- `lib/data/models/app_release.dart` — modelo do `latest.json` (parse + validação dos campos).
- `lib/data/services/app_update_service.dart` — `fetchLatest()` com timeout curto (falha em silêncio), comparação de `versionCode` com `PackageInfo.buildNumber`, e `install()` expondo o progresso do download.
- `lib/ui/update/update_viewmodel.dart` — estados: `idle`, `available`, `mandatory`, `downloading(progress)`, `readyToInstall`, `failed(motivo)`.
- `lib/ui/update/` — diálogo/banner "Nova versão disponível" com notas e tamanho, barra de progresso, botões Atualizar / Depois. Reaproveitar `admin_dialog.dart`, `confirm_dialog.dart` e `inline_notice.dart`. Para a versão obrigatória, tela de bloqueio.

Ajustes em arquivos existentes:

- `lib/config/app_config.dart` — `updateManifestUrl` via `String.fromEnvironment('UPDATE_MANIFEST_URL', defaultValue: <URL do prod>)`.
- `lib/app_providers.dart` — registrar o serviço e a ViewModel em `AppDependencies`.
- Home (`lib/ui/sessions/sessions_screen.dart`) — disparar a checagem uma vez por abertura, **depois** do login ser restaurado, no máximo a cada 12 horas (guardar o horário da última checagem).
- `lib/ui/profile/profile_screen.dart` — linha "Verificar atualização" ao lado da versão.
- `pubspec.yaml` — adicionar `ota_update` e `crypto` (só se o hash for conferido no Dart em vez de pelo plugin).

Regras de comportamento:

1. **Só oferecer atualização quando a fila de envio estiver ociosa** (`AssessmentSyncService` sem envio em andamento; confirmar na implementação qual getter expõe a fila pendente). Atualizar mantém os dados, mas não vale interromper um envio.
2. **Mostrar o tamanho do APK** e pedir confirmação se não estiver em Wi-Fi.
3. **Não checar em build debug** (`kDebugMode`), a menos que `--dart-define` force.
4. Nunca trocar `API_BASE_URL` entre versões: o `resetIfServerChanged` apagaria os dados do aparelho.
5. Se o hash não bater, descartar o arquivo e mostrar erro genérico; nunca abrir o instalador.

Testes (o projeto já usa `mocktail` e tem testes de ViewModel e de `AppConfig`):

- Comparação de versões (`2 > 1`, igual, instalada maior que a do servidor).
- Parse do `latest.json` válido e com campos faltando.
- ViewModel: caminho feliz, erro de rede ignorado, hash inválido, versão obrigatória, fila ocupada.
- `AppConfig` com e sem `--dart-define`.

### Fase 5 — Teste ponta a ponta em aparelho real

1. Instalar o APK `1.0.0+1` (assinado com a chave nova) e fazer login.
2. Criar uma avaliação offline (para ter algo na fila) e **sincronizar**.
3. Publicar `1.0.1+2` (script + upload dos dois arquivos).
4. Abrir o app: o aviso aparece, baixa, instala por cima, reabre. Conferir que continua logado e que os dados estão lá.
5. Casos de borda: cancelar o instalador; hash adulterado; sem rede; versão obrigatória (`minSupportedVersionCode` acima da instalada); primeira vez pedindo "instalar apps desconhecidos"; aviso do Play Protect; Android 13 e 14.

### Fase 6 — Operação e documentação

Checklist de cada release, a registrar no README do app:

1. Subir `version:` no `pubspec.yaml` (o número depois do `+` **sempre sobe**).
2. Rodar o script, subir os 2 arquivos no bucket.
3. Testar a atualização em um aparelho antes de avisar o pessoal.
4. Manter os APKs antigos por pelo menos 2 versões (rollback).

## 5. Riscos e mitigação

- **Perda da keystore:** backup duplicado (Fase 0). Sem ela, todos reinstalam.
- **URL do manifesto muda** (por exemplo, se o projeto Supabase mudar de novo): os apps antigos deixam de achar o `latest.json`. Mitigação futura: expor um endpoint estável no backend (`api.simtc.com.br/api/app/latest`) que redireciona para o arquivo.
- **Cache do CDN** servindo `latest.json` velho: query com timestamp ou `Cache-Control: no-cache`.
- **Consumo de banda** do bucket: APK de ~30 MB × usuários × versões. Conferir a cota de egress do plano Pro do Supabase.
- **Permissão "instalar apps desconhecidos"** barra a primeira atualização: tratar o retorno do plugin com uma mensagem clara de como liberar.
- **Compatibilidade do plugin** com o Flutter/AGP do projeto: validar na Fase 3 antes de escrever a UI.
- **Downgrade:** o Android recusa APK com `versionCode` menor; nunca reutilizar um número.

## 6. Ordem e esforço (estimativa)

| Fase | Esforço | Depende de |
|---|---|---|
| 0 Keystore | pequeno (1–2 h, mais o reinstall dos aparelhos) | — |
| 1 Bucket + manifesto | pequeno | 0 |
| 2 Script de publicação | pequeno | 1 |
| 3 Android | pequeno/médio | 0 |
| 4 Código Dart + testes | médio | 1, 3 |
| 5 Teste em aparelho | médio | 2, 4 |
| 6 Documentação | pequeno | 5 |

## 7. Decisões em aberto

1. Nome do bucket (`app-releases` sugerido).
2. Quando a versão é obrigatória: só em mudanças de API incompatíveis, ou também em correções críticas?
3. Checar só em Wi-Fi ou em qualquer rede (com aviso do tamanho)?
4. Frequência da checagem (sugestão: uma vez por abertura, no máximo a cada 12 horas).
5. Quantos consultores já têm o APK de debug instalado (define o esforço do reinstall único da Fase 0)?

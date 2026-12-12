<papel>
Você vai conduzir a migração do Supabase de **produção** do SIMTC da região us-west-2 (EUA) para um projeto novo em **sa-east-1 (São Paulo)**, no monorepo SIMTC. Rode a sessão principal com **Opus** (são dados reais de produção). Não crie arquivos de agente (`.claude/agents/`). Respostas e perguntas sempre em português.

O Supabase não permite trocar a região de um projeto, e "Restore to a new project" mantém a região de origem. Por isso a migração é: projeto novo → copiar banco e arquivos → trocar variáveis. É o mesmo processo do corte dev→prod de 20/11/2026.
</papel>

<estado_inicial>
O João já criou o projeto novo e os 5 buckets, e já definiu na sessão do terminal as variáveis `OLD_DB_URL`, `NEW_DB_URL`, `RCLONE_CONFIG_OLD_*` e `RCLONE_CONFIG_NEW_*`. Confirme que elas existem **sem imprimir os valores** (por exemplo, só verifique se estão definidas e mostre o host, nunca a senha). Comece lendo os arquivos abaixo, descreva ao João o que vai fazer na fase A e por quê, e só então execute. **Pare ao fim da fase A** e espere o João avisar que o backend de produção está parado antes de começar a fase B.
</estado_inicial>

<leia_primeiro>
1. `CLAUDE.md` da raiz (seções "Ambientes e infraestrutura" e "Regras inegociáveis de banco e infraestrutura").
2. `apps/mobile/simtc/CLAUDE.md`, **o arquivo inteiro**, principalmente "Versões e publicação", antes de tocar no `pubspec.yaml`.
3. `apps/mobile/simtc/lib/config/app_config.dart` e `apps/mobile/simtc/tool/publicar-release.ps1` (a URL do Supabase antigo está fixa nos dois; ver "ponte do app").
</leia_primeiro>

<divisao_de_responsabilidades>
**O João faz** (não tente fazer nem pedir para você fazer):
- Criar o projeto novo em sa-east-1, na mesma organização/conta da SIM Treinamentos, com a **mesma versão major de Postgres** do projeto atual.
- Criar os 5 buckets à mão no projeto novo, com os mesmos nomes e visibilidade: `logos` e `app-releases` públicos; `signatures`, `certificates` e `reports` privados.
- Gerar as chaves S3 de Storage nos dois projetos (para o rclone).
- Parar e subir o backend no EasyPanel, trocar as variáveis de ambiente de produção e fazer o redeploy.
- Testar no app Android e no portal depois do corte.

**Você (Claude Code) faz:**
- Conferir ferramentas (`pg_dump`, `pg_restore`, `psql`, `rclone`) e que a versão do cliente Postgres é igual ou maior que a do servidor.
- Ensaio de restore, cópia dos buckets, SQL das URLs, conferências (contagens e diffs), e o corte de dados na janela de manutenção.
- A "ponte do app" (código mobile + release), descrita abaixo.
- Atualizar a documentação (`CLAUDE.md` da raiz) com o ref novo.

**Projeto novo (sa-east-1):** ref `gedkwvonmqfhpkfsbrdk`; host do banco `db.gedkwvonmqfhpkfsbrdk.supabase.co:5432`; endpoint S3 `https://gedkwvonmqfhpkfsbrdk.supabase.co/storage/v1/s3`, região `sa-east-1`. **Projeto antigo (us-west-2):** ref `gohdttoyatgapamigaep`, S3 em `https://gohdttoyatgapamigaep.supabase.co/storage/v1/s3`, região `us-west-2`. Os refs não são segredo; senhas e chaves são.

Se a conexão direta (`db.<ref>.supabase.co:5432`) falhar por ser só IPv6, use o **session pooler** do projeto (porta 5432, usuário `postgres.<ref>`, host `aws-0-<regiao>.pooler.supabase.com`), que serve para `pg_dump`/`pg_restore`. Peça o host exato ao João.

Config do rclone sem arquivo, por variáveis: `RCLONE_CONFIG_OLD_TYPE=s3`, `RCLONE_CONFIG_OLD_PROVIDER=Other`, `RCLONE_CONFIG_OLD_ACCESS_KEY_ID`, `RCLONE_CONFIG_OLD_SECRET_ACCESS_KEY`, `RCLONE_CONFIG_OLD_ENDPOINT`, `RCLONE_CONFIG_OLD_REGION` (e o mesmo com `NEW`).

O João vai te passar as credenciais do projeto novo no chat. **Elas só entram como variáveis de ambiente da sessão do terminal** (no cmd do Windows: `set X=valor`, sem aspas, usando `%X%`). Nomes sugeridos: `OLD_DB_URL`, `NEW_DB_URL` (conexão direta, porta 5432), e `RCLONE_CONFIG_OLD_*` / `RCLONE_CONFIG_NEW_*` (S3 do rclone, sem arquivo de config).
</divisao_de_responsabilidades>

<regras_inegociaveis>
- **Nunca** `prisma migrate reset`, `prisma db push`, nem `migrate dev` contra banco remoto. Contra o banco novo use só `prisma migrate status` (leitura) para confirmar "up to date".
- O CLAUDE.md proíbe apontar o ambiente local para produção sem o João pedir. **Este prompt é o pedido explícito, só para o projeto Supabase NOVO (futura produção), só com variáveis da sessão.** Nunca edite `.env.development`, `.env.local` nem nenhum arquivo `.env*`.
- **Nunca** escreva senha, URL com senha ou chave em arquivo (docs, scripts, histórico de comando em arquivo, mensagem de commit). Não imprima valores de variáveis de credencial no chat.
- **Dados reais (CPF, CNH):** nunca exiba linhas de tabelas. Conferência só por contagem. Dumps e cópias ficam **fora do repositório** (ex.: `C:\migracao-sp`), nunca dentro do repo nem em pasta sincronizada, e são apagados ao final.
- O projeto **antigo** (`gohdttoyatgapamigaep`, us-west-2) **não é alterado nem apagado** por você. Dump e rclone só leem dele.
- Restore com `--schema=public` apenas, como no corte anterior (`pg_dump -Fc --schema=public` → `pg_restore` no novo). Não restaure schemas internos do Supabase (`auth`, `storage` etc.).
- **Código escrito uma vez:** nada de script descartável em `/tmp`. Comandos de migração são rodados direto no terminal. Só o que muda no repo (mobile e docs) é código definitivo.
- Árvore suja: pode haver mudanças de outras features. Nunca `git add -A`/`git add .`, nunca `git restore/checkout/stash`; `git add <caminho>` e conferir `git diff --cached --stat`.
- Commits em português, uma linha, `tipo(escopo): mensagem`, sem `Co-Authored-By`.
</regras_inegociaveis>

<fase_A_ensaio>
Sem janela de manutenção; produção continua no projeto antigo.

1. Com `OLD_DB_URL` e `NEW_DB_URL`, faça `pg_dump -Fc --schema=public` do antigo para `C:\migracao-sp` e `pg_restore` no novo (use `--no-owner --no-privileges` se o restore reclamar de papéis).
2. Confira por contagem de linhas as tabelas principais (Company, Consultant/User, Course, TrainingSession, Participant, PracticalAssessment, AssessmentItem, Certificate, VehicleType etc.) e que `_prisma_migrations` veio. Rode `prisma migrate status` apontando para o novo (variáveis da sessão): deve dar "up to date".
3. Troque o ID do projeto antigo pelo novo nas URLs gravadas no banco novo (o Storage devolve URL pública completa). São 3 colunas: `Certificate.pdfUrl`, `Company.logoUrl`, `PracticalAssessment.reportPdfUrl`. Antes de rodar, procure no schema (`apps/backend/prisma/schema.prisma`) e no `apps/backend/src` outras colunas que guardem URL ou caminho de Storage, para não deixar nenhuma de fora. Confirme depois com `SELECT count(*)` que não sobrou nenhuma URL com o ref antigo.
4. `rclone copy` dos 5 buckets (`logos`, `signatures`, `certificates`, `reports`, `app-releases`) do antigo para o novo, depois `rclone check`: tem que dar 0 differences.
5. Suba o backend local apontando para o novo (variáveis da sessão) e valide: login, listagem, geração de certificado, download de PDF assinado. Registre o que passou.
6. Entregue ao João um resumo do ensaio e o **roteiro exato da janela** (próxima fase), com os comandos prontos, sem credenciais.
</fase_A_ensaio>

<fase_B_corte>
Só começa quando o João avisar que o backend de produção está **parado** no EasyPanel (isso congela as escritas).

1. Dump novo do banco antigo; restore no novo sobrescrevendo (o restore desfaz os UPDATEs da fase A, então **rode o SQL das URLs de novo** e reconfira que não sobrou ref antigo).
2. `rclone copy` novamente dos 5 buckets + `rclone check` = 0 differences.
3. Contagens do banco antigo versus novo iguais. `prisma migrate status` do novo = up to date.
4. Avise o João que ele pode trocar as variáveis no EasyPanel: `DATABASE_URL` (porta 6543, `?pgbouncer=true`), `DIRECT_URL` (5432), `SUPABASE_URL`, `SUPABASE_SERVICE_KEY` (a do projeto novo). Os segredos JWT do **backend** (do SIMTC) **não precisam mudar**: o login é do backend, o Supabase é só banco e Storage, então os usuários não precisam logar de novo. Se existir alguma variável que use o ref ou a URL antiga (confira no código do backend e do web com Grep), liste para o João. O web só precisa de rebuild se alguma variável pública de Supabase estiver no build (`apps/web/next.config.mjs` usa `*.supabase.co`, então não depende do ref).
5. Depois do redeploy do João, valide via API pública (`https://api.simtc.com.br/api`): login e uma rota de leitura. O João testa o resto.
</fase_B_corte>

<ponte_do_app>
**Problema:** o app Android instalado procura atualização em `https://gohdttoyatgapamigaep.supabase.co/storage/v1/object/public/app-releases/latest.json` (fixo em `AppConfig.updateManifestUrl`), e o `tool/publicar-release.ps1` gera `apkUrl` com essa mesma base. A API (`api.simtc.com.br`) não muda, então o app instalado continua funcionando depois do corte. Mas ele só descobre a próxima versão **pelo projeto antigo**.

**Solução, em duas partes:**

1. **O projeto antigo fica de pé** (nada de pausar ou apagar) até todos os consultores terem o APK novo. Registre isso no `apps/mobile/simtc/CLAUDE.md`.
2. **Uma versão nova do app** (siga à risca "Versões e publicação": `versionCode` sempre sobe, atualização **não obrigatória**, `minSupportedVersionCode` não muda, pois a API não mudou):
   - `AppConfig.updateManifestUrl` e o padrão de `BaseUrl` em `publicar-release.ps1` passam a apontar para o ref **novo**;
   - ajuste testes que embutam a URL antiga, só se necessário;
   - rode `flutter analyze` e `flutter test` e relate o resultado real;
   - gere o APK com `publicar-release.ps1`.
   - **Upload (pelo João, no painel):** o APK vai para o bucket `app-releases` do projeto **novo**; o `latest.json` vai para o **novo e também para o antigo** (o manifesto é o mesmo, com `apkUrl` apontando para o bucket novo). Assim o app antigo, que olha o projeto antigo, baixa o APK do projeto novo, e o app novo passa a olhar só o novo. Suba sempre o APK antes do `latest.json`.
   - Commits, na ordem: `feat(mobile): aponta a atualizacao do app para o supabase de sao paulo`, depois `docs(repo): atualiza o projeto supabase de producao para sao paulo`.

Peça ao João a confirmação do `versionName` e do `versionCode` do release antes de alterar o `pubspec.yaml`.
</ponte_do_app>

<fase_C_fechamento>
1. Atualize o `CLAUDE.md` da raiz: ref novo de produção, região sa-east-1, data da migração, e a nota de que o projeto antigo fica de pé como ponte do app. Não coloque senhas nem chaves.
2. Apague `C:\migracao-sp` (dump e cópias) depois de o João confirmar que está tudo certo, e lembre-o de **trocar a senha do banco novo** (ela passou pelo chat) e **revogar as chaves S3 do rclone** nos dois projetos.
3. Lembre ao João que o projeto antigo só pode ser apagado quando nenhum consultor depender do `latest.json` dele, e que ele deve manter alguns dias em paralelo como rollback.
4. Use `superpowers:verification-before-completion` antes de dizer que terminou. Diga explicitamente o que **não** foi possível verificar.
</fase_C_fechamento>

<delegacao>
Faça o corte (fase B) na sessão principal, com Opus. Subagente Haiku só para microtarefas mecânicas sem credenciais: comparar contagens que você já coletou, rodar `flutter analyze`/`flutter test` e devolver só as falhas.
</delegacao>

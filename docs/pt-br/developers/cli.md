---
layout: default
title: "A ferramenta de linha de comando `mad`"
description: "Consulte bancos de dados e inspecione, atualize e exporte relatórios `.mad` sem uma interface gráfica."
lang: pt-BR
---

# `mad` -- a Interface de Linha de Comando do MAD Designer

Esta página descreve a ferramenta de linha de comando `mad` das Etapas 2 e 3C no branch `master` atual (ainda sem versão com tag; a versão mais recente, v0.8.0, é anterior): a superfície de incorporação da engine, e a maneira mais rápida de consultar um banco de dados, criar ou editar um documento `.mad` ou exercitar um relatório sem o aplicativo. A Etapa 3C adiciona persistência moderna de documentos MADQL na revisão 5 do armazenamento, capacidade de contêiner `madql-definition`, parâmetros tipados para `refresh`/`export` de documentos e identidade estrita de parâmetros no recibo de geração; o limite de edição legado `MADQL 1;` permanece. Leia primeiro a especificação do formato se o contêiner e o armazenamento forem novidades para você.

A mesma árvore `CLI/Source` compila um binário nativo para macOS (`./Mac/build.sh --cli`), a imagem de runtime do Linux e o `mad.exe` do Windows. O caminho de dados -- abrir o documento, executar a consulta, preencher o cache, renderizar o relatório -- está quase inteiramente livre de UIKit, e é isso que torna a CLI portátil. O binário também é incluído em `MAD Designer.app/Contents/MacOS/mad`.

---

**Adições do Stage 3D.** Documentos com consultas compostas (`UNION`, `UNION ALL`, `INTERSECT`, `EXCEPT`), funções escalares, `CAST` ou `%` gravam a versão de linguagem 2 e declaram `madql-extended` (listada por `mad capabilities`); programas básicos permanecem na versão 1 com `madql-definition`. `mad credentials template DOC` deriva os mesmos identificadores de origem usados na atualização do documento (incluindo os símbolos de origem MADQL armazenados) e aceita opções explícitas `--transport`, `--server-name`, `--trust` e `--ca` como `credentials add`. Sobrescritas de transporte ou endpoint por invocação em `mad refresh` são somente de sessão e nunca publicam uma geração.

## 1. Escopo

**Etapas 2 e 3C em `master`.** Um único binário, `mad`, com uma superfície de comandos baseada em registro:

- descoberta e automação: `help`, `version`, `capabilities`, `contract`, `completion`, `doctor`, `formats list|show`, `locales list`;
- MADQL autônomo: `run` (`madql run`), `check` (`madql check`), `plan` (`madql plan`), `sources list|show|test|schema`, e o `demo` offline; gramática moderna candidato 2 com parâmetros tipados;
- relatórios existentes: `inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`, `export`, `write`; documentos MADQL de revisão 5 são executados por meio de sua definição armazenada e relatam o driver `madql` em `describe`/`query`;
- criação: `create`, `madql save|emit|apply` (persistência moderna de revisão 5 e legado `MADQL 1;`), `layout emit|init|check|apply|verify|preview|kinds`, `labels extract|check`, `sources capture|compare|check|apply`, `diff`, `compose init|check|build`;
- credenciais: `credentials status|add|list|check|remove|link|uses|rotate|enable|disable|delete|template`.

Programas modernos candidato 2 são salvos como documentos de revisão 5 com capacidade de contêiner `madql-definition` (e `query-composition`), tabelas de definição normalizadas, texto canônico/digest verificado e identidades de ponte estáveis de consulta/campo. `madql emit` imprime o texto canônico regenerado; `madql apply` grava um novo documento de revisão 5 preservando layout e identidades de campo para edições compatíveis e recusa mudanças estruturais, de vinculação de origem ou que deixam o layout órfão antes de gravar. Programas legados `MADQL 1;` continuam usando o perfil restrito de edição de documentos existentes.

Os comandos são entradas de um único registro (`MADCLICommandRegistry`), e `help`, `capabilities`, `contract` e `completion` são gerados a partir dele. Um comando que não está no registro não pode ser executado.

**Adiado, deliberadamente.** Jobs e entrega (`job check|run|status|retry`), o `shell` interativo e `mcp` pertencem à Etapa 3. Eles não estão implementados e não são anunciados por `capabilities` ou `contract`.

**Também no registro.** O `mad serve` mantém seu protocolo JSON delimitado por linhas, que é o contrato de máquina que o shell do Windows usa (veja §3.9). Ele é um comando comum do registro (efeito `session`), então `help`, `capabilities`, `contract` e `completion` o incluem; o esquema de sucesso de `contract serve` é um descritor de protocolo (`x-envelope: false`) em vez de um envelope de comando porque o protocolo é dono da saída padrão, e `serve --json` é um erro de uso antes de qualquer requisição ser lida.

---

## 2. Por que uma CLI primeiro

| | CLI | Aplicativo Mac |
|---|---|---|
| Precisa de um kit de ferramentas de interface | não | AppKit (reescrita) ou Catalyst (rejeitado) |
| Precisa que os frameworks sejam portáveis | **sim** | sim |
| Precisa que o cache de linhas seja portável | **sim** | sim |
| Precisa que `.mad` esteja definido | **sim** | sim |
| Entrega algo que você pediu | sim | sim |
| Trabalho descartado se o formato mudar | nenhum | a interface |

Tudo o que o aplicativo Mac precisa para existir -- frameworks portáveis, um
formato de arquivo definido, bibliotecas compiladas para mais de uma plataforma -- a CLI precisa
primeiro. Fazer a portabilidade da interface primeiro seria a maneira cara de descobrir os mesmos
problemas. O aplicativo Mac continua sendo uma decisão separada, tomada depois, com os
frameworks já portáveis.

---

## 3. Superfície de comandos

```
mad <command> [subcommand] [options] [operands]
```

O comando é o caminho mais longo registrado no `MADCLICommandRegistry`. As opções aceitam `--name value` e `--name=value`, antes ou depois dos operandos; `--` encerra a análise de opções; uma opção escalar repetida é um erro de uso; uma opção desconhecida é um erro de uso. `-o` e `-f` são aceitos para `--out` e `--format`. `mad <command> --help` grava a ajuda desse comando e sai com 0.

Opções globais:

| Opção | Significado |
|---|---|
| `--json` | Gravar exatamente um objeto JSON e um LF na saída padrão. |
| `--quiet` | Suprimir o stderr informativo; erros ainda são impressos. |
| `--verbose` | Adicionar detalhe ao stderr. |
| `--non-interactive` | Rejeitar prompts e entrada interativa antes de qualquer E/S. |
| `--locale TAG` | Selecionar um idioma humano: en, zh-Hans, ja, pt-BR, de, es. |
| `--color MODE` | `auto`, `always` ou `never`; `NO_COLOR` é respeitado. |
| `--no-color` | O mesmo que `--color never`. |
| `--help` | Imprimir a ajuda deste comando e sair com 0. |

O texto voltado à máquina é invariável: nomes de comando, flags, palavras-chave do MADQL, chaves JSON, códigos de erro, tags de tipo, códigos de saída e chaves CSV não mudam com `--locale`. A ajuda humana, os diagnósticos com um ID de mensagem no catálogo, os prompts e os cabeçalhos de tabela mudam.

### 3.1 Descoberta e automação

```
$ mad help run
$ mad version --json
$ mad capabilities --json
$ mad contract run --json
$ mad completion zsh
$ mad doctor
$ mad formats list
$ mad formats show csv
$ mad locales list
$ mad demo --out trial
```

- `help [TOPIC...]` imprime a ajuda geral ou o uso, as opções e os exemplos de um comando.
- `version` imprime a identidade do aplicativo, a versão e a revisão da engine, o commit e a linha do contrato de comando; `--json` imprime `protocolVersion`, `engineVersion`, `engineRevision`, `sourceCommit`, `sourceCommitShort`, `sourceDirty`, `appVersion`, `commandContractVersion`, `madqlVersions` e `capabilities` (incluindo as capacidades de contêiner `query-composition` e `madql-definition` e tokens de recurso como `madql-standalone-1`, `madql-core-1`, `inspect-json`, `result` e `generation-pin`).
- `capabilities` lista os comandos, os tokens de driver (com seus identificadores armazenados), os exportadores de documento, os formatos de linha, os limites, as versões do MADQL, os perfis de gramática, os locales e os aliases; `--json` é a forma de máquina.
- `contract [COMMAND...]` imprime um JSON Schema para a entrada, o envelope de sucesso e o envelope de falha de cada comando.
- `completion bash|zsh|fish|powershell` imprime um script de completion gerado a partir do registro.
- `doctor [DOC]` verifica a identidade da compilação, o diretório de cache, os drivers vinculados, os exportadores e o catálogo de mensagens; com um documento, ele também verifica a prontidão desse documento.
- `formats list|show` distingue os exportadores de documento dos formatos de linha.
- `locales list` relata o catálogo selecionado e todos os idiomas instalados.
- `demo [--out DIR]` grava dois bancos de dados SQLite, um arquivo de vinculações e um programa MADQL executável. Sem `--out` ele executa o programa em um diretório temporário e o remove; com `--out` o diretório não deve existir.

### 3.2 Executar um programa MADQL

`run PROGRAM` analisa o programa inteiro, verifica-o, conecta-se a cada origem que uma consulta lê e retorna as linhas da raiz. `PROGRAM` é um caminho, ou `-` para a entrada padrão. Os nomes de origem são vinculados por `--bindings FILE`; `--against DOC` os resolve a partir das consultas folha de um documento, e as duas opções são mutuamente exclusivas. Quando nenhuma delas é fornecida, `mad run` procura por `sources.json` ao lado do programa.

As credenciais são separadas das vinculações: o arquivo de vinculações contém apenas campos de driver e de endpoint. Selecione um modo de credencial (§3.4): `--store user`, `--credential-map` com `--credential-dir`, `--prompt`, `--credentials-stdin`, ou `--user` com `--password-stdin`. Uma entrada de uso único redirecionada também precisa de `--expect-endpoint`. A CLI resolve cada origem que carrega senha antes de abrir a primeira conexão.

```
$ mad demo --out trial
Created /path/to/trial
  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql
Next: cd /path/to/trial && mad run balance.madql
$ cd trial
$ mad run balance.madql
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
$ mad run balance.madql --json
{"ok":true,"command":"run","commandContractVersion":2,"columns":[{"key":"invoice_id","name":"invoice_id","type":"Integer","encoding":"number"},{"key":"total","name":"total","type":"String","encoding":"string"},{"key":"amount","name":"amount","type":"String","encoding":"string"}],"rows":[[1,"40.00","10.00"],[1,"40.00","15.00"],[2,"60.00",null]],"rowCount":3,"returned":3,"truncated":false}
$ mad run balance.madql --format csv --out balance.csv
```

`check PROGRAM` executa as verificações de gramática, símbolos, referências e saída, além das verificações de vinculação quando vinculações ou `--against` são fornecidos. `plan PROGRAM` imprime os estágios de execução e o SQL de origem gerado sem ler linhas. Ambos aceitam `--live`, que lê metadados de catálogo autorizados para verificar campos e tipos físicos; nenhum se conecta, a menos que `--live` seja fornecido.

O `check` também aceita `--for-save` e `--snapshot FILE` repetível (um snapshot de catálogo capturado para uma verificação offline); uma verificação de salvamento ou de snapshot exige um `--bindings FILE` explícito, e `--snapshot` é mutuamente exclusivo com `--live`. Programas modernos candidato 2 usam o analisador, o vinculador e o executor compartilhados: `check --for-save` valida contra o snapshot fornecido (o modo offline rejeita AUTH, `--live` e opções TLS) ou o catálogo ativo, adiciona `save-profile` a `checksPerformed` e relata `saveable` e `saveDiagnostics`; um programa sem tabela de origem física vinculada é recusado com `E_UNREPRESENTABLE` (`missing_source`), e uma verificação de perfil de salvamento com falha sai com 6. Programas legados `MADQL 1;` mantêm o comportamento do perfil de edição de documentos existentes e rejeitam `--param` e `--params` com `E_UNSUPPORTED`. Os comandos MADQL autônomos aceitam parâmetros em tempo de execução tipados por meio de `--param NAME=JSON` repetível e `--params FILE`, validados antes de qualquer conexão com fonte; `mad refresh` e `mad export` aceitam as mesmas opções para documentos MADQL modernos.

Os limites de recurso são `--timeout-ms`, `--max-rows`, `--max-bytes` e `--max-temp-bytes`; ultrapassar um deles cancela a leitura e falha sem retornar um registro de sucesso. `capabilities` relata os padrões da compilação. `--limit` e `--offset` paginam as linhas retornadas, e `--columns` seleciona e ordena as chaves de saída. Para os formatos de dados CSV, JSON e NDJSON, um offset precisa de um `ORDER BY` explícito na consulta raiz; use um para uma página estável em todos os formatos.

O executor lê cada consulta folha uma vez. A projeção, as junções, os predicados e a ordenação de uma folha simples são empurrados para sua origem; uma folha agregada lê seus campos referenciados e agrega localmente. As consultas de composição, o agrupamento e a agregação executam sobre um banco de dados SQLite temporário isolado (diretório com modo 0700, banco de dados com modo 0600), que é removido em todos os caminhos de saída. Consultas numéricas SQLite são rebaixadas para o caminho local, para que comparações de escala declarada e de Number legado correspondam à semântica local. Nada é gravado em um cache de relatório, e as origens são leituras independentes, não uma transação: o resultado não é um snapshot consistente entre as origens. Uma atualização de documento MADQL de revisão 5 executa a definição armazenada pelo mesmo executor, valida os parâmetros declarados antes de credenciais ou conexões e publica por meio do contrato de resultado escalonado do documento.

### 3.3 Trabalhar com relatórios

```
$ mad inspect report.mad
$ mad inspect report.mad --json
$ mad describe report.mad --query 2 --json
$ mad query report.mad --query 2
$ mad validate report.mad
$ mad refresh report.mad --json
$ mad refresh report.mad --source 2 --host replica.example.com --json
$ mad result report.mad --limit 20
$ mad result report.mad --summary --json
$ mad export report.mad --format csv --cached --out rows.csv
$ mad write report.mad --out copy.mad --reproducible
```

- `inspect --json` lê o contêiner e relata o grafo de composição, as origens e o status do cache; um documento MADQL de revisão 5 lista suas linhas de ponte de consulta armazenadas. Ele nunca se conecta e nunca regrava o arquivo compactado. `mad inspect DOC` grava o mesmo relatório como texto.
- `schema` imprime o esquema capturado de cada origem no documento, offline.
- `describe` lista as tabelas e os campos capturados e as chaves de saída de uma consulta; para um documento MADQL de revisão 5, relata `driver: "madql"` e as saídas públicas ordenadas do nó, omitindo as tabelas de saída sintéticas. `query` com `--query ID` ou `--root` imprime o SQL gerado de um nó, o grafo a montante de um nó de composição, ou, para um documento de revisão 5, seu texto MADQL canônico com `driver: "madql"`; sem seleção, imprime a consulta principal/raiz.
- `validate` verifica a integridade do documento; para um documento MADQL de revisão 5, valida o marcador, a versão, o digest, a estrutura, as identidades de ponte e o texto canônico e, com `--live`, vincula a definição armazenada contra o catálogo ativo.
- Um nó é selecionado com o segundo operando `NODE`, `--query ID` (o identificador decimal da consulta) ou `--root`; as formas são mutuamente exclusivas. Sem seleção, a consulta principal ou padrão do documento é usada.

`refresh` conecta-se às origens, executa a atualização e publica um novo resultado. Para um documento MADQL moderno, `--param NAME=JSON` (repetível) e `--params FILE` fornecem os parâmetros tipados declarados; os valores são validados contra nome/tipo/precisão/escala/anulabilidade/ordem da declaração antes de credenciais ou conexões, e valores ausentes, desconhecidos, duplicados, incompatíveis ou fora do intervalo falham de forma acionável. Valores de parâmetros nunca são gravados no documento, cache, recibo, telemetria ou logs. `--json` relata tanto a tentativa quanto o resultado disponível no momento:

```
{"ok":true,"command":"refresh","commandContractVersion":2,"attempt":{"status":"ok","rowCount":275,"elapsed":0.06},"available":{"generation":"G2","rowCount":275,"publishedAt":"2026-12-12T21:53:28Z"},"published":true}
```

**Substituições de endpoint.** `mad refresh` também aceita `--source ID`, `--host H`, `--port N` (1-65535) e `--database D` para uma conexão descartável. `--source` é um identificador de consulta ou o nome de uma origem folha e deve acompanhar uma opção de endpoint ou de transporte; um documento com uma origem folha pode omiti-lo, e um documento com várias origens folha deve nomear uma. A substituição é somente da sessão: ela nunca edita o documento nem reescreve uma vinculação de credencial, e um perfil salvo ou vinculação de mapa de serviços continua fixando seu endpoint armazenado, então falha fechado com `endpoint_mismatch`. Uma atualização que usa uma substituição é uma pré-visualização, não uma publicação: ela prepara suas linhas em um cache de sessão privado e sai sem substituir a geração do documento salvo (`"published": false`). Combine uma substituição com `--prompt`, `--credentials-stdin`/`--password-stdin` mais `--expect-endpoint`, ou reprovisione o mapa de serviços para o novo endpoint. Uma origem SQLite rejeita `--host`, `--port`, `--database` e as opções de transporte com `E_USAGE`. `mad export` aceita as mesmas opções para sua atualização ao vivo e renderiza a pré-visualização sem publicar; `--cached` e `--generation` as rejeitam.

Uma CA fornecida com `--ca` (ou `ca` em um arquivo de vinculações) faz parte da identidade do endpoint por conteúdo, não por caminho. `sources show`, uma vinculação e um envelope de segredo comparam todos o digest `MAD-ENDPOINT-V2`, que inclui o SHA-256 do bundle de CA; o mesmo bundle em outro caminho é o mesmo endpoint, e um bundle diferente é um endpoint diferente. As impressões digitais existentes de confiança do sistema mantêm seu valor exato `MAD-ENDPOINT-V1`, então os registros gravados antes desta mudança permanecem válidos. `--expect-endpoint` também fixa a CA e, portanto, pode ser combinado com `--ca`. Na conexão, os drivers MySQL e PostgreSQL leem o bundle novamente, recusam-no se seu conteúdo não corresponder mais à identidade que o autorizou, e entregam à sua camada TLS uma cópia privada dos bytes verificados acessível somente ao proprietário; um arquivo substituído, portanto, não pode substituir outra âncora de confiança.

Uma atualização nunca salva a definição de trabalho. Uma sessão que tem edições não salvas, ou uma atualização que usa um endpoint somente da sessão, prepara suas linhas em um cache privado e deixa a publicação do documento salvo intacta; o membro `published` do resultado diz qual dos casos ocorreu. Um documento limpo, sem substituição, publica normalmente. A sessão nativa do `serve` segue a mesma regra: uma atualização de uma definição de trabalho não salva é uma pré-visualização, e um `write` explícito é a única gravação.

**Limites de pré-visualização.** `--rows N` (N > 0) limita a atualização a N linhas. Como uma substituição de endpoint, uma atualização limitada é uma pré-visualização de sessão: informa a contagem de linhas limitada com `"published": false` e deixa a geração do documento salvo intacta. Um `result` posterior continua a ler a última publicação completa.

Um sucesso com zero linhas publica uma nova geração com zero linhas e sai com 0. Uma atualização com falha deixa a geração anterior intacta e a relata em `available`.

`result` lê o cache publicado sem se conectar. `--summary` retorna metadados e colunas, mas nenhuma linha; `--limit`, `--offset`, `--columns`, `--format`, `--out` e `--vertical` funcionam como em um run. Um documento não atualizado é `E_NO_RESULT` com saída 4. Para um documento MADQL parametrizado, `result` (e `export --cached`/`--generation`) aceita `--param NAME=JSON` e `--params FILE`, valida os parâmetros declarados e verifica a identidade de parâmetros da versão 2 do recibo antes de retornar linhas; valores omitidos, inválidos ou incompatíveis falham em vez de reutilizar um resultado publicado para outro conjunto de parâmetros.

`inspect --json`, `result --summary --json` e `serve` `node-result` (incluindo leituras completas) adicionam um objeto `verification`: `structure` é `verified`, `legacy`, `session`, `invalid`, `unavailable` ou `none`; `rows` é `read` ou `not-read`; e `content` é sempre `not-checked`. Falhas de esquema ou estrutura nunca informam `available: true` nem um `rowCount` utilizável; uma conversão de linha com falha é recusada com `E_OUTPUT`. Os campos de saída existentes e a versão do contrato de comandos permanecem inalterados; a integridade do conteúdo não é afirmada.

**Gerações.** Uma atualização é uma transação de publicação. Ela mantém um bloqueio por documento, tira um snapshot do mapa estável e do recibo anteriores, atualiza em arquivos escalonados, copia cada mapa retido, grava e valida `generation.json`, o descarrega para disco e só então relata sucesso. O recibo nomeia a geração da raiz e de cada nó não raiz, seu horário de publicação, a impressão digital da definição do documento, os mapas de colunas e arquivos de linhas retidos, e as tabelas de colunas e origens. Documentos sem parâmetros emitem e leem o recibo **versão 1**; um documento que declara parâmetros usa o recibo **versão 2**, adicionando `parameterDeclarationDigest` e `parameterValueFingerprint` sob o esquema `MAD-PARAM-VALUES-V1` (HMAC-SHA256 sobre valores tipados canônicos e declarações, com chave de um segredo do cache por publicação cujo `keyId` SHA-256 é registrado; nenhum valor de tempo de execução em texto puro é gravado em lugar algum). Alterar o valor de um parâmetro altera a impressão digital e não pode reutilizar nem publicar uma geração anterior; leituras e exportações em cache verificam o digest da declaração e a impressão digital com chave contra os valores efetivos do chamador e falham fechadas em caso de divergência. Uma prévia de sessão parametrizada não é uma publicação verificada do documento salvo até que o digest da definição, o digest da declaração, a impressão digital do valor e as identidades das origens correspondam todos à definição e aos parâmetros salvos pretendidos. Um recibo presente mas malformado, não suportado, incompleto ou inconsistente falha como `E_GENERATION`. Um cache sem nenhum recibo só é legível quando é um cache genuíno da era de lançamento: sem marcador `publication-format.json` e sem mapa de gerações retido. Uma publicação moderna grava um marcador de formato durável em seu ponto de commit. Um cache moderno cujo recibo obrigatório está ausente, uma primeira publicação interrompida e um cache cujo mapa estável mudou sem um recibo confirmado falham fechados com `E_GENERATION`; um marcador pendente que nomeia um mapa estável legado inalterado é a única transição que ainda pode recair na forma legada que mantém apenas a publicação mais recente. Após uma publicação confirmada, arquivos de linhas, mapas e telemetria de gerações não referenciados pelo recibo atual ou pelo recibo imediatamente anterior são removidos, de modo que o cache mantém no máximo duas publicações; uma leitura fixada de uma geração removida falha fechada com `E_GENERATION`.

`--generation TOKEN` lê exatamente essa publicação e falha com `E_GENERATION` em vez de substituí-la por uma mais nova; o token deve pertencer ao nó selecionado, e um documento cuja definição mudou após a publicação é `E_STALE`. A retenção de uma geração depois que ela sai do recibo atual é opcional: uma fixação cuja geração não está mais disponível falha fechada. `--cached` lê a geração compatível mais recente e não se conecta a nada. `--cached` e `--generation` são mutuamente exclusivos.

`--max-age-seconds N` compara o horário atual apenas com o horário de publicação do recibo -- não com o horário de busca das linhas nem com o horário de modificação de um arquivo -- e falha com `E_STALE` quando a publicação é mais antiga que N segundos. Um recibo ausente, ou um horário de publicação mais de cinco minutos no futuro, também falha. Um cache gravado antes de o recibo existir é legível como a geração mais recente; uma leitura fixada sobre ele falha e pede uma atualização com esta compilação.

As linhas de um nó não raiz não sobrevivem a uma reinicialização do processo. `result --query N` (e `export --query N --cached`) instala a geração do nó nomeada pelo recibo, e é por isso que um resultado de nó exige uma atualização realizada por esta compilação (legada ou da Etapa 1). Sem um recibo, somente o cache mais recente da raiz é legível.

### 3.4 Credenciais

```
$ mad credentials status
$ mad credentials list --bindings sources.json
$ mad credentials check --bindings sources.json
$ mad credentials template --bindings sources.json --out credentials.json
$ mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
$ printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

- `status` relata o caminho, a revisão e o provedor do armazenamento sem desbloqueá-lo.
- `add` cria um perfil nativo e o vincula a uma origem; ele aceita os mesmos modos de entrada de uso único que um run.
- `list` e `check` mostram o status de vinculação redigido e fazem a pré-verificação de cada vinculação necessária sem se conectar. Ambos leem um armazenamento nativo ou um mapa de serviços.
- `remove`, `link`, `uses`, `rotate`, `enable`, `disable` e `delete` gerenciam um perfil ou uma vinculação exata.
- `rotate` mantém a identidade de endpoint do perfil. Um perfil vinculado a um bundle de CA precisa desse mesmo bundle novamente com `--ca PATH`; outro bundle é um `endpoint_mismatch` e a nova senha não é armazenada.
- `template` grava um mapa de serviços desabilitado para as origens em um documento ou arquivo de vinculações; ele nunca contém um segredo.

Um modo de credencial é selecionado por comando, e apenas um. `--store user` seleciona o armazenamento de usuário do SO. `--credential-map FILE` seleciona um mapa de serviços e precisa de `--credential-dir DIR` ou de um `CREDENTIALS_DIRECTORY` do systemd. `--prompt` lê um nome de usuário e uma senha oculta do terminal controlador, `--credentials-stdin` lê um JSON `{user,password}`, e `--password-stdin` lê apenas a senha quando `--user` fornece o nome. `--non-interactive` rejeita `--prompt` antes de qualquer E/S. Senhas nunca são aceitas em argv.

| Provedor | Selecionado por | Armazenamento |
|---|---|---|
| Keychain da Apple | `--store user` no macOS | itens de senha genérica, somente no dispositivo, sem sincronização |
| Gerenciador de Credenciais do Windows | `--store user` no Windows | `CRED_TYPE_GENERIC` sob `MAD/v2/<profile>/<version>` |
| Mapa de serviços | `--credential-map` | arquivos de envelope de segredo somente leitura no diretório de credenciais |
| Secret Service (Linux) | `--store user` no Linux compilado com libsecret-1 | itens `com.everydayapps.mad.credential` com IDs aleatórios de perfil/versão, rótulo genérico `MAD credential` |
| Sem armazenamento nativo | `--store user` em uma compilação sem libsecret-1 | indisponível, relatado com o motivo estável `libsecret_absent` |

No Linux, o provedor do Secret Service é compilado quando `libsecret-1` está disponível; `-DMAD_WITH_LIBSECRET=OFF` o omite. A disponibilidade e cada operação sondam `org.freedesktop.secrets` sem iniciar automaticamente um provedor e têm um prazo. Leituras não interativas nunca desbloqueiam uma coleção. `status`, `doctor` e `capabilities` relatam o motivo de disponibilidade do provedor (`no_session_bus`, `provider_absent`, `timeout`, `access_denied`, `cancelled`, ou `libsecret_absent` para uma compilação sem o provedor); `credentials list`/`check` e operações protegidas relatam `store_locked`, `ambiguous_item`, `invalid_envelope`, `secret_too_large` e os mesmos motivos de disponibilidade. Mais de um item correspondente é `ambiguous_item`, e um teste, verificação ou busca falha fechado em vez de selecionar um.

O perfil nativo registra o endpoint normalizado, seu modo de transporte, o nome do servidor e o digest da CA confiável, e uma versão do segredo; uma vinculação registra o escopo do armazenamento, o tipo, o caminho canônico, a chave de origem e o endpoint esperado. Uma credencial só é liberada quando o endpoint efetivo ainda corresponde à vinculação e ao perfil. `sources show` imprime a impressão digital do endpoint, e `--expect-endpoint` na entrada de uso único redirecionada exige esse digest SHA-256. O digest é um auxílio à comparação; a vinculação protegida é a autoridade. Esta compilação exige verificação da cadeia de certificados e do nome do servidor para acesso de rede gerenciado; MySQL e PostgreSQL aplicam a política solicitada. O MySQL estabelece a criptografia exigida antes da autenticação: um servidor sem TLS é recusado antes de a senha ser enviada, e a verificação de cifra após a conexão permanece como verificação. O FreeTDS retorna `E_UNSUPPORTED` para verify-full/verify-ca que não consegue verificar, e não há downgrade silencioso. Origens de rede usam `verify-full` por padrão; `prefer` pede TLS e aceita um servidor que não o ofereça, enquanto `allow` e `disable` permanecem em texto claro.

Senhas nunca são aceitas em argv. `--credentials USER:PASS` foi removido com o despachante legado; use `--credentials-stdin`, `--password-stdin`, `--prompt`, `--store user` ou `--credential-map`. A compilação do Windows não tem prompt interativo; use um mapa de serviços ou entrada de uso único. O Linux usa o Secret Service da sessão quando compilado com `libsecret-1` (uma compilação sem ele relata `libsecret_absent`; uma sessão sem barramento relata `no_session_bus`); mapas de serviços e entrada de uso único funcionam sem sessão de desktop. Garantias de segurança e precisão: uma atualização é uma transação com bloqueio, instantâneo, publicação preparada e um recibo durável e validado; uma falha antes do commit restaura a publicação anterior, e um leitor nunca mistura metadados com linhas de outra publicação. Decimais exatos aceitam 38 dígitos significativos; valores não representáveis falham com `E_UNREPRESENTABLE`; `AVG` retorna seis casas decimais. Timestamps do PostgreSQL preservam frações e deslocamentos. Um perfil gerenciado pode nomear uma CA; seu SHA-256 faz parte da identidade de endpoint do perfil, então a mesma CA precisa ser apresentada quando o perfil é usado, ou a comparação de endpoint falha fechado. Uma origem portátil que nomeia uma CA não autorizada pela vinculação é `endpoint_mismatch`, não uma extensão de confiança. Mapas de serviço são abertos uma vez e recusam symlink, hard link extra, proprietário, permissões privadas, tamanho e reparse/DACL do Windows.

### 3.5 Linhas no terminal

```
$ mad result report.mad --format csv --out rows.csv
$ mad run balance.madql --format ndjson
$ mad run balance.madql --columns total,amount --limit 2
$ mad result report.mad --vertical --limit 1
```

| Formato | Grava | Linhas |
|---|---|---|
| `table` | tabela de terminal alinhada; colunas numéricas alinhadas à direita | primeiras 25 por padrão |
| `text` | o mesmo layout sem cor ANSI | primeiras 25 por padrão |
| `csv` | RFC 4180, cabeçalho das chaves de saída, NULL como vazio | toda linha da página |
| `json` | objeto de resultado tipado: columns, rows, rowCount, returned, truncated | toda linha da página |
| `ndjson` | registros schema, row e end | toda linha da página |

Os formatos table e text nunca perguntam o tamanho ao terminal: a largura padrão é 120 células e `--width` define outra. As células são medidas em células de exibição, então CJK, marcas combinantes e emoji permanecem alinhados; uma célula larga demais é truncada em um limite de grafema com reticências. NULL é o marcador `NULL`, uma string vazia é `""`, e zero e falso são `0` e `false`. Uma página table ou text exibe 25 linhas, a menos que `--limit` diga outra coisa; um `--limit 0` explícito mostra apenas as colunas. A linha final relata o total e se as linhas foram mostradas ou estão disponíveis. `--vertical` grava um bloco `key: value` por registro.

CSV, JSON e NDJSON são formatos de dados: eles carregam todas as linhas da página de resultado e seus valores são invariantes (decimais exatos e inteiros inseguros como strings, binário como base64, instantes como RFC 3339, NULL como null). Uma coluna Integer declara `encoding: "number"`, mas um valor fora do intervalo exato de inteiro JSON ainda é emitido como string. `--format json` grava o objeto de resultado puro; `--json` grava o envelope do comando. Em `run` e `result`, combinar `--json` com um `--format` não JSON é um erro de uso; `export --json` grava o envelope somente quando o artefato tem seu próprio `--out`. A saída é UTF-8, nunca colorida a menos que `--color always` seja fornecido, e idêntica quando canalizada.

### 3.6 Envelope JSON e códigos de saída

Com `--json`, um comando grava um objeto e um LF na saída padrão. Os diagnósticos permanecem no stderr. Um envelope de sucesso mescla o corpo do comando:

```
{"ok":true,"command":"validate","commandContractVersion":2,"valid":true,"diagnostics":[],"warnings":[]}
```

Uma falha mantém o mesmo envelope e adiciona um erro tipado:

```
{"ok":false,"command":"check","commandContractVersion":2,"error":{"code":"E_SOURCE","phase":"check","message":"The source 'billing' has no binding.","retryable":false,"span":{"startByte":9,"endByte":16}}}
```

`version --json` é o único comando cujo JSON não é um envelope `ok`: ele mantém seu objeto de identidade entregue e ganha os membros da Etapa 1 de forma aditiva. Os objetos de erro podem carregar `reason`, `phase`, `messageId`, `arguments`, `queryId`, `source`, `field` e um `span` UTF-8 baseado em zero e com fim exclusivo quando o comando os conhece. Nomes de comando, códigos, chaves e status de saída são estáveis; a mensagem humana pode mudar.

| Saída | Significado |
|---|---|
| 0 | Sucesso, incluindo um resultado com zero linhas |
| 1 | Erro de uso ou de invocação |
| 2 | Programa, arquivo de vinculações ou documento ilegível |
| 3 | Reservado para a semântica de métodos do `serve`; não usado por um processo de execução única |
| 4 | Origem, credencial, consulta, limite, timeout, resultado ausente, geração obsoleta ou falha de fixação de geração |
| 5 | Falha de saída, de exportação ou de gravação |
| 6 | Validação, semântica não suportada ou conflito de vinculação |
| 7 | Conflito, incluindo um destino existente com `--no-clobber` |
| 8 | Negado |
| 9 | Falha interna |
| 130 | Cancelado (incluindo SIGINT) |

Toda invocação, incluindo os sete verbos de relatório entregues, relata esses status de saída; não há um segundo vocabulário.

### 3.7 Formatos de exportação e `write`

`mad export` atualiza o documento, a menos que `--cached` ou `--generation` selecione o resultado publicado. Para um documento MADQL moderno, o caminho de atualização ao vivo aceita `--param NAME=JSON` e `--params FILE`; leituras `--cached`/`--generation` verificam a identidade de parâmetros do recibo e rejeitam uma divergência em vez de reutilizar outro conjunto de parâmetros. Antes dessa atualização, resolve o formato, verifica a disponibilidade e as opções obrigatórias, recusa um destino que seja o documento, um diretório ou um link físico para o documento, cria o diretório pai e verifica que ele aceita um arquivo. Uma falha de destino, portanto, deixa a geração anterior intacta. Ele então grava através do registro de exportadores (§5.3): cada formato é uma classe registrada no `MADReportExporterRegistry`, e o texto de uso nomeia o que a compilação tiver.

**Elegibilidade de exportação direta de resultados.** `mad export --cached`/`--generation`, `mad result` e `serve export` nunca atualizam implicitamente. Um relatório que nunca foi executado com sucesso não tem resultado exportável: essas exportações diretas recusam com `E_NO_RESULT` (`reason: not_refreshed`; o `serve` responde com código de saída 5, `reason: "not_refreshed"` e orientação acionável para atualizar) antes de produzir um payload ou substituir um destino. Uma execução bem-sucedida com zero linhas é um resultado válido e é exportada normalmente com suas colunas projetadas, cabeçalhos, representação vazia e layout aplicável. Um nó não raiz sem resultado retido recusa com `E_NO_RESULT` (`serve` com `reason` `node_not_refreshed`); um formato que não pode exportar um nó específico (`json-report`) mantém a restrição de nó (`serve` com `reason` `node_unsupported`) antes de qualquer verificação de resultado ausente. Essas exportações diretas não se conectam a fontes nem solicitam credenciais. `mad export` sem `--cached`/`--generation` continua atualizando primeiro, assim como a exportação do visualizador nativo onde o aplicativo atualiza explicitamente.

| Formato | Grava | Onde executa |
|---|---|---|
| `pdf` | o relatório renderizado (páginas, desenhadas) | Apple: Core Graphics; Linux e Windows: Cairo e FreeType; explica por que não quando o gravador está ausente |
| `html` | o relatório renderizado como um arquivo HTML, uma caixa de página por página, impresso de um navegador | todas as plataformas |
| `html-flow` | o relatório renderizado como HTML refluível, uma tabela por seção | todas as plataformas |
| `text` | as linhas como uma tabela de largura fixa | todas as plataformas |
| `csv` | as linhas como CSV RFC 4180 | todas as plataformas |
| `json` | o esquema e as linhas como JSON | todas as plataformas |
| `json-report` | `json` mais as seções do relatório renderizado | todas as plataformas |

`--out` é opcional para os formatos Foundation -- ausente, ou `-`, grava a saída padrão -- e obrigatório para `pdf`. Os formatos Foundation gravam os mesmos bytes na Apple, no Linux e no Windows para o mesmo documento (`Linux/README.md`; as exportações das plataformas do fixture London são iguais por digest).

**A ordem definida.** A ordem de agrupamento da exportação faz parte desse contrato, então é uma
ordem definida, não a da plataforma: as chaves de texto são comparadas sem diferenciar maiúsculas de minúsculas, depois por
ordem de ponto de código nos bytes UTF-8. A dobra de caixa é a dobra de caixa simples (um para um) do
Unicode 17.0.0, mantida como uma tabela versionada (`MADStringOrderingTable` em
`MADFoundation/Source/NSString+Comparison.m`, gerada a partir das entradas de status C/S do
`CaseFolding.txt` do UCD) -- ASCII e todo par Unicode que a tabela mapeia
são dobrados; qualquer outra coisa, incluindo diacríticos, é comparada como seu próprio ponto de código. Como
a dobra envia cada letra para a faixa minúscula, que segue cada byte de pontuação
ASCII, uma chave liderada por pontuação (`[1997] Black Light Syndrome`) é ordenada antes
de uma liderada por palavra (`Core`) -- o mesmo lugar onde o `NOCASE` do SQLite a coloca. O UTF-8 preserva
a ordem dos pontos de código, então a comparação de bytes é a comparação de pontos de código. Um
comparador (`-[NSString mad_orderedCompare:]` e seu núcleo C
`MADStringOrderedCompareUTF8`) conduz todos os três sítios: a ordenação `LSASC` do cache,
os descritores de ordenação em memória (`MADDataTypeSelectorForSorting`) e a comparação de limites de agrupamento
do formatador de relatórios. A ordem é determinística entre plataformas,
versões de SO e locales; ela mudou da ordem localizada em 2026-10-25, então
exportações anteriores a essa data não são iguais às exportações posteriores.

**`json-report`** é o mesmo esquema com o
relatório renderizado como um membro `report`: páginas, as seções de cada página na ordem de desenho (tipo,
nível de agrupamento, visibilidade), as linhas de cada seção, e o tipo de elemento, quadro e
texto resolvido de cada linha. É o que os testes e um renderizador leem, e é a própria
estrutura do renderizador -- a caminhada pelas páginas sem nada desenhado -- então não pode divergir do que um PDF
mostra. O quadro é onde a linha fica **na página** (o quadro do elemento deslocado por
sua seção), que é o que um renderizador ou um navegador precisa. A metade de renderização é compilada
no Linux e no Windows agora, então este formato executa em todas as três plataformas.

**`html`** é o artefato em forma de página que um navegador imprime: uma caixa de página CSS por página
percorrida, cada elemento posicionado absolutamente em seu quadro, seu texto resolvido na
fonte, tamanho, peso, inclinação, decoração e alinhamento do próprio elemento. A regra de quebra de linha
é a do renderizador (`NSLineBreakByTruncatingTail` -> `white-space: pre; overflow:
hidden; text-overflow: ellipsis`). É um arquivo UTF-8 com um bloco de estilo embutido
e nenhum script. **`html-flow`** é o mesmo relatório com as páginas descartadas: uma `<section>`
por seção do relatório, uma `<table>` por seção, um `<td>` por elemento, mobiliário de página
emitido uma vez, e uma classe gerada por estilo de elemento distinto. É uma visão de leitura;
`json` é o contrato de dados. Nenhum dos dois carrega cores (as colunas de cor do armazenamento não têm
leitor em nenhuma plataforma hoje) nem imagens no Linux e no Windows (o caminho Apple as desenha a partir de
`UIImage`; uma exportação headless coloca a caixa vazia).

A renderização para PDF passa pelo `MADPrintPageRenderer` na Apple; o wrapper de folha de compartilhamento
`MADActivityItemProviderPdf` é seu outro chamador, e `MADActivityItemProviderDelegate.h`
é o protocolo com o qual ele fala. Todos os três vivem no framework `MAD` em vez de no
aplicativo. O gravador headless é `MADReportExporterPDFCairo`, que desenha as mesmas páginas
percorridas com Cairo e FreeType a partir das faces Liberation incluídas.

**Valores exatos (`--exact`).** `mad export --format json|json-report --exact` grava o contrato aditivo `mad.report/2`: cada coluna declara uma `encoding` (`decimal-string`, `integer`, `number`, `boolean`, `base64`, `string`); decimais exatos são strings canônicas invariantes na escala declarada; inteiros fora de ±9007199254740991 (a faixa contígua de inteiros seguros: ±2^53 é exato individualmente mas está fora dela, portanto também é citado; incluindo os extremos de 64 bits com sinal) são strings canônicas enquanto inteiros seguros permanecem números JSON; binários são base64 (blob vazio `""`, SQL NULL `null`); booleanos são booleanos JSON; e texto nunca é reinterpretado como número. Formatos sem suporte exato são recusados com `E_UNSUPPORTED` antes de gravar. Sem `--exact`, os bytes legados de `mad.report/1` permanecem inalterados, mantendo os consumidores existentes funcionando. O `mad serve` negocia os mesmos valores exatos pela capacidade `exact-values`; `node-result` e `export` aceitam um `exact` booleano opcional, e um resultado de nó exato acrescenta `valueEncoding: "exact"` e `encoding` por coluna.

### 3.7.1 `mad write <doc.mad> --out <copy.mad>`

Grava o documento como um `.mad` -- uma *cópia*: o diretório de conteúdo interno no qual o documento foi lido, arquivado novamente com o cabeçalho v1.  Ele não edita o documento que leu,
e a CLI continua não projetando documentos (§1); para o que este verbo serve é o
requisito de identidade de bytes -- o mesmo documento gravado em duas plataformas deve ser o
mesmo arquivo -- e o fixture de ida e volta da §6.1, que precisa de um gravador que um script possa executar.

```
$ mad write London.portable.mad --out copy.mad --reproducible
wrote /tmp/copy.mad (16261 bytes, reproducible)
```

`--reproducible` fixa o que o relógio e o sistema de arquivos carimbariam de outra forma no
arquivo: um tempo de modificação fixo (2001-01-12T00:00:00Z, o instante ao qual a exportação PDF
fixa suas datas), proprietário e grupo 0, e uma caminhada de membros ordenada
(`MADArchiveManager.reproducible`).  Sem ele, uma gravação comum é escrita, com os
metadados reais dos membros.  O documento é aberto de forma headless em ambas as plataformas
(`MADHeadlessDocument`), então os dois lados da comparação executam o mesmo gravador, e
o mesmo documento grava os mesmos bytes ali (16.261 bytes no fixture London,
`Linux/README.md`).

### 3.8 Localização

A CLI entrega um registro de mensagens, `CLI/Resources/Messages.json`, com um ID, texto em inglês, nota do tradutor e variantes por idioma para cada string catalogada voltada ao ser humano. Detalhes de diagnóstico sem entrada no catálogo voltam ao inglês; as máquinas os identificam pelo código de erro estável e pelo `messageId`. `--locale` vence `MAD_LOCALE`, que vence a preferência da plataforma, depois `en`; uma tag exata recorre apenas a um pai suportado. Um catálogo é carregado de `MAD_CLI_MESSAGES`, do diretório `Resources` do executável, de `../share/mad/messages` ou da árvore de compilação, e o texto do registro em inglês é o último recurso. Uma tag explicitamente não suportada falha antes do trabalho. `locales list` relata o que está instalado. As flags de apresentação do relatório (`--report-locale`, `--labels`, `--time-zone`) selecionam o idioma do relatório, um catálogo de rótulos verificado e o fuso horário de apresentação; `export` as aplica à geração fixada que renderiza.

### 3.9 Um único despachante e `serve`

Todo comando, incluindo os sete verbos de relatório entregues, é analisado e validado pelo mesmo registro. Não há detecção da forma da invocação, segundo analisador, caminho de saída legado nem regra de credencial ou de transporte específica de compatibilidade. `mad refresh DOC`, `mad refresh DOC --json`, um alias e a grafia de um script chegam todos à mesma operação, à mesma validação e à mesma política de credencial e transporte; apenas a apresentação difere. As grafias legadas removidas e suas substituições estão listadas na tabela de migração do registro interno de design da Etapa 1.2 do repositório.

`version --json` mantém seu objeto de identidade entregue e ganha membros. `serve` é um comando comum do registro: ele lê uma requisição JSON por linha e grava uma resposta por linha, e é a fronteira de processo que o shell WPF do Windows usa. Ele é dono da saída padrão durante toda a execução, então `--json` é um erro de uso. Suas requisições `open` e `refresh` aceitam `transport`, `serverName`, `trust` e `ca` opcionais; quando fornecidos, a política se aplica a cada origem de rede da sessão, e um documento que não consegue aplicá-la é recusado. Sem eles, o padrão documentado do driver (prefer) se aplica e o aplicativo nativo é dono da escolha; a superfície de execução única `refresh`/`export` usa `verify-full` por padrão. Ele está documentado em [o registro de build do Windows](build/windows.html) §6d.

### 3.10 Criação, edição e composição

```
$ mad create report.mad --driver sqlite3 --file data.sqlite3
$ mad create empty.mad --empty
$ mad madql save program.madql --out report.mad --bindings sources.json
$ mad madql emit report.mad
$ mad layout init report.mad --style table --out layout.json
$ mad layout check layout.json --against report.mad --json
$ mad layout apply layout.json --against report.mad --out edited.mad --if-match SHA256
$ mad layout preview report.mad --fixture rows.json --out preview.html
$ mad sources capture --bindings sources.json --source report --out catalog.json
$ mad sources compare report.mad --source report --bindings sources.json --snapshot catalog.json --out plan.json
$ mad sources check plan.json --against report.mad --bindings sources.json --snapshot catalog.json
$ mad sources apply plan.json --against report.mad --bindings sources.json --snapshot catalog.json --out migrated.mad
$ mad labels extract report.mad --report-locale de-DE --out labels.json
$ mad labels check labels.json --against report.mad --strict
$ mad compose init --input invoices=invoices.mad --input customers=customers.mad --out composition.json
$ mad compose build composition.json --out composed.mad
$ mad diff before.mad after.mad --scope all --exit-code
```

- `create` grava um documento vazio, ou um cujo esquema é capturado de uma fonte ativa; `--empty` pula a captura.
- `madql save` grava um programa MADQL verificado em um novo documento com origens, esquema, um layout de tabela gerado e a definição armazenada. Um programa moderno candidato 2 é persistido como documento de revisão 5 (contêiner 1.1 declarando `madql-definition` e `query-composition`) com a árvore relacional normalizada, texto canônico/digest e linhas de ponte estáveis de consulta/campo; `madql emit` regenera e imprime o texto canônico a partir dessa estrutura; `madql apply` aplica um programa compatível a um documento de revisão 5 existente, casando saídas por identidade semântica de modo que aliases e reordenação de projeção preservem vinculações de campo/layout, aplicando edições de predicado/junção/ordenação e recusando mudanças de símbolo de origem, estruturais, de correspondência ambígua, de saída referenciada removida ou de tipo/escala incompatíveis antes de gravar. Elementos de fórmula mantêm suas legendas, metadados e grafia dos tokens: referências a saídas renomeadas são resolvidas a partir dos tokens originais da fórmula contra o escopo de consulta ou layout ao qual a fórmula pertence e substituídas simultaneamente, incluindo referências repetidas, qualificadas e entre colchetes, chaves e chaves com cifrão, citadas ou escapadas; literais e comentários ficam intactos. Sintaxe de fórmula ou uma referência que não pode ser vinculada com segurança é recusada antes da publicação com `E_UNSUPPORTED` e o ID do elemento de fórmula afetado, e uma renomeação que não pode ser representada na forma de token da referência é recusada com `formula_rewrite_unrepresentable`. Elementos de fórmula permanecem somente emissão e não são avaliados por esta compilação. Um programa legado `MADQL 1;` mantém o comportamento do perfil de edição de documentos existentes: substitui predicados e uma ordenação preservando identidades, recusa formas não representáveis com `E_UNREPRESENTABLE`, mudanças estruturais com `E_UNSUPPORTED` e referências desconhecidas com `E_BINDING`, antes de qualquer saída ser gravada.
- `layout emit|init` grava o modelo de layout versionado; `layout check` valida um modelo contra o documento; `layout apply` substitui o layout; `layout verify` percorre uma publicação e relata elementos fora da página ou vazios; para um documento de revisão 5 parametrizado aceita `--param NAME=JSON` e `--params FILE` e verifica a identidade de parâmetros do recibo sob o bloqueio de publicação; `layout kinds` lista os tipos de elemento e quais a criação pode editar; `layout preview` renderiza linhas sintéticas tipadas em uma prévia HTML marcada sem se conectar a uma fonte.
- `sources capture` registra o catálogo ativo em um instantâneo versionado; `sources compare` grava um plano de alteração revisável; `sources check` valida o plano offline; `sources apply` vincula novamente tabelas e campos renomeados em um novo documento.
- `labels extract` coleta texto de rótulos estáticos e de links de rótulo elegíveis, com identidades de elemento estáveis; `labels check` verifica um catálogo de tradução; `--strict` trata uma tradução ausente como erro.
- `compose init` grava um manifesto com chaves de junção candidatas para cada entrada; `compose check` valida importações, junções, tipos e saídas; `compose build` importa documentos salvos e grava um documento de composição offline.
- `diff` compara dois documentos por significado, ignorando identificadores e carimbos de data/hora; `--scope` limita a comparação a `query`, `layout` ou `sources`; `--exit-code` sai com 10 quando diferem.

**A persistência moderna é sem perdas ou recusa.** Para um programa moderno candidato 2, `madql save` persiste a definição suportada como revisão 5 e `madql apply` preserva a identidade de saída e o layout; uma forma de programa que o esquema de revisão 5 não consegue representar exatamente é recusada com um diagnóstico codificado (`E_UNREPRESENTABLE`/`E_UNSUPPORTED`) e nenhuma saída é gravada. Programas legados `MADQL 1;` usam o perfil de edição mais restrito: uma folha lê uma tabela e projeta cada campo capturado uma vez, uma consulta de composição une consultas armazenadas por igualdade, agregações/`GROUP BY`/múltiplas ordenações/folhas com várias tabelas/aliases de saída de folha são recusados, links armazenados `NATURAL`/`CROSS` são recusados, e `apply` substitui predicados e uma ordenação preservando identidades. Um comando recusado não grava arquivo parcial, e um `emit`/`apply` sem alterações não muda nada.

**O documento de entrada nunca é editado no lugar.** Todo comando de criação que altera um documento grava um novo arquivo; `--if-match` fixa o digest esperado da entrada, e um plano obsoleto ou uma entrada alterada concorrentemente falha como `E_CONFLICT` antes da saída. Os arquivos de troca são JSON versionado estrito: chaves duplicadas, dados finais, BOM e campos desconhecidos são recusados.

**Modelo de layout versão 2.** `mad layout emit` grava a versão 2, em que cada elemento carrega um objeto opcional `numericFormat` `{enabled, decimalCount (0–38), locale?}` ou `null`. `layout check` e `layout apply` aceitam as versões 1 e 2; um objeto explícito define o formato, `null` o redefine e um membro omitido em um payload legado de versão 1 preserva o formato armazenado do elemento existente. Versões ou membros desconhecidos são recusados antes de qualquer saída ser escrita. A formatação numérica muda apenas a apresentação renderizada; o resultado bruto, a exportação CSV, a ordenação e a participação em grupos permanecem inalterados.

### 3.11 Recuperação e a sessão de trabalho

O aplicativo macOS e o processo `serve` mantêm o trabalho não salvo em uma sessão de recuperação durável pertencente à sessão de edição, não ao documento salvo. Um checkpoint é gravado após cinco segundos de edições ociosas ou a cada sessenta segundos de edições contínuas; os dois checkpoints mais recentes são mantidos dentro de um orçamento de 64 MiB. O salvamento automático no arquivo original está desligado por padrão e é uma preferência separada do menu Arquivo, opcional, para documentos nomeados e graváveis; fora isso, salvar é explícito e a recuperação nunca sobrescreve o arquivo salvo: após um término inesperado, o aplicativo oferece Recuperar, Descartar ou Decidir Depois, e adotar um checkpoint marca o documento como não salvo em vez de salvá-lo.

Uma sessão carrega um lease de proprietário (processo, host, hora de atualização e um token de proprietário por handle), para que uma listagem distinga um editor ativo de uma sessão abandonada. Neste host, um processo que ainda existe é o proprietário ativo independentemente da idade do lease ou do sono da máquina; apenas um processo morto é abandonado. Um checkpoint é validado como arquivo MAD reabrível antes de ser confirmado, e sua ordem de arquivo é alocada pelo armazenamento, não tomada de um contador de edição local ao processo. Recuperar um checkpoint inicia uma sessão de trabalho distinta; a sessão de origem é mantida até que o checkpoint substituto seja durável e então removida atomicamente do conjunto requisitável. Metadados danificados são reconstruídos a partir do checkpoint válido mais recente, e um checkpoint válido anterior sobrevive a um mais recente corrompido. Requisição e descarte são serializados sob o bloqueio da sessão: um descarte grava um tombstone antes de remover o diretório, portanto um requisitante concorrente ou ganha uma sessão ativa ou é recusado, nunca ambos. O `serve` expõe o ciclo de vida por `recovery-list`, `recovery-checkpoint`, `recovery-recover`, `recovery-adopt`, `recovery-discard` e `recovery-close`, e `document-info` relata a sessão, sua revisão, sua sequência durável, sua linhagem de origem e qualquer falha. Um salvamento explícito aposenta a sessão que ele substitui e inicia uma sessão limpa que segue o novo arquivo. `MAD_RECOVERY_DIR` isola o armazenamento para testes e incorporadores; o padrão é o armazenamento de aplicativos do usuário, nunca um cache descartável.

### 3.12 Limites atuais

- A criação de documentos modernos de revisão 5 cobre as formas suportadas candidato 2 (incluindo `WITH`/consultas aninhadas, expressões, junções, agrupamento, agregações, chaves de grupo de relatório, ordenação e parâmetros tipados) e recusa formas não suportadas em vez de aproximá-las. A criação legada `MADQL 1;` permanece restrita ao perfil de edição estreito: agregações, `GROUP BY`, múltiplas ordenações, folhas com várias tabelas e aliases de saída de folha são recusados. `madql apply` não consegue adicionar, remover, reordenar ou revincular símbolos de origem, blocos de consulta, definições `WITH` ou relações derivadas; recusa remover uma saída referenciada pelo layout ou mudar seu tipo/escala, com os identificadores do elemento/grupo/fórmula dependentes, e atualiza referências de origem de fórmula a partir dos tokens originais no escopo de consulta ao qual pertencem. `layout apply` edita seções, elementos, estilos e grupos; elementos de fórmula, gráfico e link de rótulo são emitidos e verificados (sua estrutura não é editada; referências de origem de fórmula acompanham aliases de saída), e as fórmulas permanecem somente emissão, sem avaliação ou renderização. `sources apply` vincula novamente campos do esquema, junções, predicados, grupos, agregações, rótulos, códigos de barras, projeções compostas e tokens de origem de fórmula que se resolvem de forma inequívoca pela identidade tipada do campo de consulta; os links de rótulo não têm vínculo tipado de campo e são preservados sem alteração com um aviso de limitação. Planos obsoletos, expressões não suportadas, referências ambíguas ou pendentes e descartes de campos referenciados são recusados antes de qualquer saída.
- A materialização do cache SQLite é exata ou falha: valores de ponto flutuante não finitos, zero negativo em colunas de ponto flutuante tipadas (a afinidade `REAL`/`NUMERIC` do SQLite não preserva seu sinal), inteiros não integrais ou fora do intervalo, incluindo estouro de não assinado, decimais exatos malformados ou fora do intervalo, texto que não pode ser codificado como UTF-8 e blobs maiores que o limite de bytes do SQLite são recusados com `E_UNREPRESENTABLE` antes da vinculação. Texto vazio, texto com NUL embutido, blobs de zero bytes e `NULL` SQL permanecem distintos. Uma atualização que falha após algumas linhas relata `published: false` e deixa intactas a publicação anterior e seu recibo.
- Sem jobs, shell interativo ou host de agente: `job check|run|status|retry`, `shell` e `mcp` não estão implementados.
- Parâmetros em tempo de execução: `mad run|check|plan` autônomos e `mad result`/`mad refresh`/`mad export` para documentos MADQL modernos de revisão 5 vinculam parâmetros tipados declarados a partir de `--param NAME=JSON` e `--params FILE`; os valores são validados antes de credenciais, conexões, publicação ou criação de artefatos e nunca são armazenados em `.mad`, caches, recibos ou logs. Uma geração parametrizada usa o recibo versão 2 com digest da declaração e impressão digital do valor com chave; alterar valores exige uma nova atualização, e leituras/exportações em cache falham fechadas diante de divergência de identidade. Documentos legados `MADQL 1;` não têm declarações de parâmetros, e o `check --for-save` legado rejeita `--param`/`--params` com `E_UNSUPPORTED`; as opções de parâmetros aplicam-se apenas a documentos MADQL modernos de revisão 5.
- Tipos declarados SQLite: a importação legada de esquema mapeia `DATE`, `DATETIME`, `TIME`, `TIMESTAMP`, `MONEY` e `NUMERIC`/`DECIMAL` sem o marcador `MAD_DECIMAL` para `MADDataTypeNumber` (a escala declarada é preservada quando presente); literais com aparência de data em tais colunas Number são recusados em vez de avaliados como aritmética. Semânticas temporais/monetárias explicitamente tipadas exigem uma migração versionada separada.
- A compilação de desenvolvimento para o Simulador iOS (`CLI/build.sh`) usa `MADocument`, que não consegue instalar uma política de transporte nem um cache de sessão isolado; uma atualização de documento de rede ali retorna `E_UNSUPPORTED`, e o `serve` não consegue salvar um documento de aplicativo em memória com alterações não salvas. A CLI nativa do macOS e o motor headless Linux/Windows usam `MADHeadlessDocument` e aplicam a política.
- O SQL Server não consegue exigir criptografia nem verificar a cadeia de certificados ou o nome do servidor com o FreeTDS; require, verify-full e verify-ca gerenciados retornam E_UNSUPPORTED. O verify-full do MySQL também recusa nomes de loopback porque o cliente incluído ignora a verificação do nome ali; use um nome não-loopback com um certificado confiável.
- Um resultado de nó não raiz exige o recibo de geração gravado por esta compilação; sem um, somente o cache mais recente da raiz é legível.
- A apresentação do relatório (`--report-locale`, `--labels`, `--time-zone`) é aplicada na exportação; o fuso horário de apresentação aceita apenas UTC no momento, e um catálogo de rótulos deve ser o verificado contra o documento.
- Os títulos de ajuda, os resumos de comando e as descrições catalogadas de opções da CLI estão traduzidos; um diagnóstico não catalogado volta ao inglês invariante.
- Uma substituição de endpoint num refresh é recusada quando a folha compartilha uma definição de banco de dados com outra folha, pois redirecionar essa linha também redirecionaria a conexão irmã enquanto sua vinculação ainda fixa o endpoint antigo. O MySQL não tem `FULL JOIN`; essa junção é recusada em vez de emulada.
- Um salvamento explícito promove uma prévia completa quando todas as identidades são comprovadamente iguais (digest da definição, digest da declaração de parâmetros, impressão digital do valor com chave e identidades das origens; ver §9); uma prévia limitada, substituída ou editada após a atualização não é promovida, e a próxima atualização sob a definição salva a publica.

---

## 4. O que precisa existir antes que a CLI possa ser compilada

O caminho de dados já está quase livre de UIKit. Isso é medido, não estimado:

| Framework | Arquivos que importam UIKit | Necessário para a CLI |
|---|---|---|
| `MADDataStructures` | 0 / 37 | sim |
| `MADFileManager` | 0 / 31 | sim |
| `MADSqlite3` | 0 / 65 | sim |
| `MADMySQL` | 0 / 42 | sim |
| `MADTds` / `MADTdsClient` | 0 / 3, 0 / 9 | sim |
| `MADFoundation` | 4 / 66 | sim |
| `MADAPI` | 3 / 34 | parcialmente |
| `MAD` | 28 / 464 | parcialmente |

Quatro arquivos em `MADFoundation` carregam toda a dependência de UIKit do framework base:

| Arquivo | Uso de UIKit | Disposição |
|---|---|---|
| `MADApplication.{h,m}` | um wrapper de `UIApplication` | incluído; o AppDelegate retorna nil e o uso de UIKit é protegido |
| `MADURLFactory.m:32` | `UIScreen.mainScreen.scale > 1.0` | uma chamada; retornar 2.0 fora do iOS |
| `MADOperation.m:550-563` | `beginBackgroundTaskWithName:` | um recurso, protegido por `#if TARGET_OS_IPHONE` |

O autor já sinalizou o último (`MADOperation.m:21`): *"Queria não precisar
importar UIApplication aqui, mas é realmente a maneira mais limpa."* Para uma compilação headless
não é a maneira mais limpa, e é o único lugar no framework base onde isso é
verdade.

Os três arquivos UIKit do `MADAPI` são *controladores de visão* de conexão e simplesmente não fazem
parte de um alvo headless.

### 4.1 O núcleo de atualização precisa se mover

A única peça substancial de trabalho é esta. A orquestração de atualização está **no alvo do aplicativo,
não em um framework**:

| Arquivo | Linhas | Símbolos UIKit | Papel |
|---|---|---|---|
| `MADDesigner/Source/MADOperationRefresh.m` | 131 | **0** | constrói o SQL, executa-o, grava o cache |
| `MADDesigner/Source/MADOperationRefreshReload.m` | 196 | 3 | recarga do lado da interface |
| `MADDesigner/Source/MADRefreshOperationReload.m` | 132 | 1 | recarga do lado da interface |

`MADOperationRefresh.m` importa somente `MADAPI`, `MADFoundation` e `MAD`, e não toca
em UIKit. Ele já é o verbo de atualização da CLI; ele está apenas no alvo errado. Ele
se muda para o framework `MAD`, e as duas operações `Reload` permanecem no aplicativo,
que é o que seus nomes vêm dizendo o tempo todo.

### 4.2 O alvo headless

Uma configuração de compilação de `MADFoundation`, `MADAPI` e `MAD` que compila sem
UIKit, mais o próprio alvo da CLI. Mecanicamente, isto é `SUPPORTED_PLATFORMS` estendido
com `macosx`, os caminhos de busca de bibliotecas por SDK de `LIBRARIES.md` §6, e as três
exclusões de nível de arquivo acima.

**Feito no Linux, 2026-10-16** (`MAD_LINUX.md` §9 Fase D), e feito desta maneira: o
alvo headless são os doze frameworks compilados por `Linux/CMakeLists.txt` contra
GNUstep, e a CLI é um alvo ao lado deles. A peça que a §4.1 atribuiu ao framework
`MAD` -- a cadeia de atualização -- mudou-se para lá, e a peça que ela não antecipou --
`MADocument`, um `UIDocument`, sobre o qual `MADCLIDocument` foi construído -- é respondida por
`MADHeadlessDocument` atrás de `MADDocumentDataProtocol`: a mesma metade de dados, sem
ciclo de vida de documento e nada para renderizar. `inspect`, `schema`, `query` e `refresh`
são as mesmas fontes em todas as plataformas; `export` está na costura em todos os lugares. O alvo
nativo para macOS foi entregue com a Etapa 1: `./Mac/build.sh --cli` compila `Mac/build/mad-cli/mad`
a partir das mesmas fontes, vinculado aos doze frameworks `macosx`, e o bundle do aplicativo
carrega o mesmo binário em `MAD Designer.app/Contents/MacOS/mad`.

---

## 5. Design

### 5.1 Um binário, sem frameworks no caminho

`mad` vincula os frameworks headless diretamente. Ele não carrega o bundle do
aplicativo, e não deve exigir que o modelo Core Data esteja presente em uma fase de compilação --
uma restrição com a qual a suíte de testes já se deparou (veja a nota sobre
`MADTestReportFormatter` na memória do projeto).

### 5.2 O verbo de atualização reutiliza o caminho medido

`mad refresh` deve chamar o mesmo código que o aplicativo chama:
`MADOperationRefresh` → `MADDatabase executeSQL:fieldKeys:onConnection:intoResultTable:`
→ `<MADDataTableWriting>`. Ele não deve reimplementá-lo. O benchmark adicionado em
`MADDataTableFastBenchmarkTests` mede exatamente este caminho com 200.000 linhas
(1,16 s de ingestão, 2,5 MB transitórios), então uma CLI que o regrida aparecerá como um
teste com falha em vez de como uma reclamação de usuário.

### 5.3 A exportação é um protocolo, não um switch

`MAD_FORMAT.md` descreve documentos; documentos contêm elementos de relatório. A exportação deve
ser um ponto extensível, correspondendo ao objetivo declarado do projeto de que os desenvolvedores "criem novos
formatos de exportação de documentos (por exemplo, exportar para PDF e JSON)". Defina
`<MADReportExporting>` com um método e registre implementações, para que `--format json`
seja uma nova classe em vez de um novo ramo em um switch.

**Feito em 2026-10-16**, na forma que o registro de drivers da §5.1 já tem: `MADReportExporting.h` é o
protocolo (o nome de um formato, extensão, se ele precisa de `--out`, se esta compilação pode
produzi-lo, e um método de exportação), `MADReportExporterRegistry` é a busca, e cada
exportador se registra em `+load` -- então quais formatos um processo tem é o que ele vincula,
e a CLI pede um pelo nome. `text`, `csv` e `json` são os do próprio framework
(`MADReportExporterText/CSV/JSON`, Foundation puro, todas as plataformas);
`MADReportExportSource` é o único lugar onde um documento é lido como colunas e linhas, então os
formatos não podem discordar sobre o que é um documento; e `MADReportExportWriter` é o único
lugar onde os bytes chegam a um arquivo ou à saída padrão. A CLI não tem braços locais de exportação;
todo formato, `pdf` incluído, é procurado no registro.

### 5.4 Credenciais

O modelo da Etapa 1 está na §3.4: um modo selecionado, perfis e vinculações no armazenamento
da plataforma ou em um mapa de serviços, entrada de uso único para automação, e fixação de endpoint antes de um
segredo ser liberado. A CLI nunca coloca uma senha em argv. A opção legada `--credentials` foi removida
com o despachante legado; um chamador que ainda a forneça recebe um erro de uso que
nomeia a opção mas nunca ecoa seu valor. Os aplicativos para macOS e Windows mantêm sua própria interface de credenciais; o
armazenamento nativo da CLI é o Keychain ou o Gerenciador de Credenciais (ou o Secret Service da sessão no Linux quando compilado com `libsecret-1`), não o esquema de keychain do aplicativo;
uma compilação Linux sem `libsecret-1` relata `libsecret_absent`.

### 5.5 Executá-la: a imagem Linux

`Linux/build.sh --runtime` compila `mad-cli:latest`, uma camada somente de runtime com a
CLI no PATH, as bibliotecas compartilhadas que ela vincula, o banco de dados de exemplo Sqlite3 e o
catálogo de mensagens em `/usr/local/share/mad/messages/Messages.json` — sem compilador,
fontes ou binários de teste (283 MB em disco; `Linux/README.md` tem o
conteúdo). Um documento é montado, não armazenado:

	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		mad inspect /docs/London.portable.mad
	docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro mad-cli:latest \
		printf '%s' "$PASSWORD" | mad refresh /docs/MySQL.employees.mad \
			--user root --password-stdin --expect-endpoint "$ENDPOINT_SHA256" --rows 50

Os comandos da Etapa 1 e Etapa 2 executam na mesma imagem: `mad demo`, `mad run --bindings`,
`mad check`, `mad plan`, `sources list`, `result`, e o resto da §3. A imagem de runtime
carrega o provedor vinculado ao libsecret, mas nenhum daemon de chaveiro de desktop:
`--store user` relata `no_session_bus` sem barramento de sessão, enquanto uma compilação com
`-DMAD_WITH_LIBSECRET=OFF` relata `libsecret_absent`. Um chamador headless fornece
credenciais com `--credential-map`/`--credential-dir` ou entrada de uso único sem barramento.

A imagem é publicada (2026-10-26, revertendo a decisão anterior de não publicar)
como `ghcr.io/mthomason/mad`, marcada com `latest` e o SHA curto do commit (os primeiros
8 caracteres hexadecimais), após um push para `master` cuja execução de `Linux
verification` tem sucesso: `.github/workflows/linux.yml` executa seu job `publish-image`
somente depois que o job `Linux verification` passa, e esse job chama o workflow
reutilizável `.github/workflows/publish-image.yml`. A publicação é ignorada quando
`master` avançou além do commit verificado (`require_tip`), então `:latest` só avança
para uma ponta verificada; pull requests nunca publicam, e um `workflow_dispatch` manual
de `publish-image.yml` fica disponível com `require_tip` desativado por padrão. As tags
publicadas são **linux/amd64**, compiladas pela
CI em ubuntu-24.04; o `mad-cli:latest` local do Mac é arm64, e em
Apple silicon a tag publicada precisa de `--platform linux/amd64` (executar sob
emulação; sem a flag, o pull falha com `no matching manifest`).
Os mesmos verbos sobre a imagem publicada:

	docker run --rm --platform linux/amd64 -v "$PWD/CLI/Fixtures":/docs:ro \
		ghcr.io/mthomason/mad mad inspect /docs/London.portable.mad

Um documento Sqlite3 resolve seu nome de banco de dados armazenado contra o diretório
Application Support por usuário, que é
`/root/GNUstep/Library/ApplicationSupport` na imagem; `chinook.sqlite3` está
lá, então os fixtures London e Music atualizam sem configuração. O cache de linhas
vive sob o mesmo home e é por contêiner; uma exportação limpa atualiza e
publica as linhas do documento, então um cache não precisa persistir entre execuções. Os componentes LGPL
na imagem publicada obrigam ofertas de relink; a oferta escrita em
`ThirdParty/Licenses/README.md` nomeia a imagem (`THIRD_PARTY_LICENSES.md`
§9 é a entrada do registro).

`Linux/build.sh --verify` recompila a imagem e executa a verificação repetível: todos
os seis verbos nos fixtures, o digest fixado de cada formato, a verificação estrutural do `pdf`, os
bytes do gravador e os códigos de saída, mais as suítes de processos da Etapa 1 e da Etapa 2
(`CLI/Tests/run-cli-tests.sh` e `CLI/Tests/run-authoring-tests.sh`; `--live` adiciona os três bancos de dados ativos).

---

## 6. Testes

O formato e a CLI são fixados por **fixtures de ida e volta**, não por prosa:

1. **Fidelidade do contêiner.** Desempacote `Music.mad` e `London.mad`, reempacote-os e
   afirme que a lista de membros e os bytes de cada membro estão inalterados. Isso fixa
   `MAD_FORMAT.md` §2 e captura H4 (arquivos ocultos) imediatamente.  **Implementado
   em 2026-10-16** como a ida e volta de `Linux/Tests/MADArchiveManagerTests.m` -- `mad write`
   grava o contêiner em ambas as plataformas agora -- com os bytes do modo reproduzível
   fixados contra os do Mac.
2. **Legibilidade v0.** `mad inspect` em ambas as amostras distribuídas deve ter sucesso e relatar
   os valores em `MAD_FORMAT.md` §2 -- incluindo o WAL não checkpointado, que é a
   asserção que prova que o perigo do WAL está sendo relatado em vez de ignorado.
3. **Ida e volta sem cache.** Abra um documento, atualize, exporte, feche, reabra. A
   segunda abertura não deve precisar da rede. Isso fixa a §5 do documento de formato -- que
   o cache é derivado e externo.
4. **Escala.** `mad refresh --rows 200000` contra uma fonte SQLite local, afirmado
   contra os mesmos limites que o benchmark usa, para que a CLI não possa se tornar silenciosamente o
   caminho lento.
5. **Códigos de saída.** Cobertura para as classes de saída documentadas, conduzida por entradas
   deliberadamente quebradas.

Suítes em nível de processo ficam ao lado da CLI: `CLI/Tests/run-cli-tests.sh` exercita a
descoberta, o demo offline, run/check/plan, sources, os formatos de linha, a inspeção de relatório
e uma leitura em cache contra o binário compilado; `run-output-tests.sh` fixa os gravadores de
tabela e de linha; `run-localization-tests.sh` fixa a seleção de locale e o registro de mensagens;
`run-authoring-tests.sh` exercita create, MADQL save/emit/apply, layout init/check/apply/verify/preview,
labels, migração de sources, compose e diff, incluindo os caminhos de falha sem saída e conflito
com `--if-match`. `run-madql-document-tests.sh` e `run-modern-payroll-tests.py` exercitam o
ciclo de vida de documentos modernos de revisão 5: inspeção de contêiner 1.1/armazenamento
revisão 5, idas e voltas canônicas de emit/apply, edições de predicado/alias/reordenação
com preservação de layout, recusas, agrupamento de relatório, `WITH` compartilhado, parâmetros
tipados e varreduras de redação. A persistência em nível de engine é coberta por
`MAD/MADTests/MADQLDocumentPersistenceTests.m` e suas cópias para Linux/Windows.
`run-secret-service-tests.sh` exercita o provedor de credenciais do Linux em uma
sessão D-Bus privada, incluindo redação de metadados, coleções bloqueadas, ambiguidade e os
motivos de falha estáveis; `run-credential-offline-tests.sh` cobre os caminhos de SQLite, mapa de
serviços e uso único sem barramento para compilações com e sem libsecret. `CLI/serve-protocol.py` fixa o protocolo serve, incluindo o ciclo de vida de
recuperação. No macOS, as suítes de processo executam contra `Mac/build/mad-cli/mad`; na imagem
Linux, elas executam dentro de `Linux/verify-cli.sh`.

Os fixtures ficam ao lado das amostras que testam. Os testes que precisam de um servidor MySQL, SQL Server
ou PostgreSQL ativo **são ignorados** quando nenhum está acessível, seguindo a convenção existente
em `MADMySQLLiveTests.m`, `MADTdsClientLiveTests.m` e
`MADPostgresLiveTests.m`.

---

## 7. Fases

| Fase | Entregável | Depende de |
|---|---|---|
| 0 | `MAD_FORMAT.md`, `MAD_CLI.md`, `LIBRARIES.md` | -- |
| 1 | Sistema de compilação de bibliotecas, flags do sqlite fixadas | Fase 0 |
| 2 | Caminhos de busca por SDK; fatias macOS conectadas | Fase 1 |
| 3 | Subconjunto headless; `MADOperationRefresh` movido para `MAD` | Fase 2 |
| 4 | Alvo `mad`: `inspect`, `schema`, `query` | Fase 3 |
| 5 | `mad refresh` | Fase 4 |
| 6 | `mad export` (PDF primeiro) | Fase 5 |
| 7 | Fixtures de ida e volta conectados à matriz de testes | Fase 6 |

As fases 4-6 são ordenadas por dependência, não por dificuldade: `inspect` precisa apenas do
contêiner, `query` precisa do modelo do documento, e `refresh` precisa de uma conexão
com o banco de dados. A Etapa 1 (a superfície de registro, o MADQL, as credenciais, as gerações e a
compilação nativa para macOS) é sobreposta às mesmas fases e não muda o formato.

---

## 8. Questões em aberto

1. **A CLI é distribuída ou é uma ferramenta de desenvolvedor?** Respondido para macOS: a CLI é
   compilada por `Mac/build.sh --cli`, instalada por `--install-cli DIR` e incluída em
   `MAD Designer.app`; a assinatura de código e a notarização continuam sendo decisões de empacotamento.
2. **`mad` deve aceitar o cache de linhas de um arquivo externo?** Um `.mad` empacotado
   (§8.3 do documento de formato) tornaria a exportação offline portátil. A Etapa 1 lê
   o cache publicado e uma geração retida, não um arquivo de cache externo.
3. **Qual é a forma da exportação JSON? — respondido em 2026-10-16: ambas, a metade do relatório como
   seu próprio formato.** `--format json` é o contrato de dados, `--format json-report`
   adiciona o relatório renderizado como um membro extra. A forma está em
   `MADReportExporterJSON.h`, implementada por `MADReportExporterJSON` (a metade de dados,
   todas as plataformas) e `MADReportExporterJSONReport` (o membro do relatório, onde a
   metade de renderização está). Suas colunas são as da própria consulta, na ordem que a lista
   SELECT define -- o alias da coluna, ordenado (`BUGS.md`, a entrada da lista SELECT) --
   e um valor mantém seu tipo JSON: números são números, NULL é `null`, datas são
   ISO 8601 e binário é base64.

## 9. Correções da etapa 2.1

Um salvamento explícito pode promover uma prévia completa quando todas as identidades são comprovadamente iguais: a definição de trabalho não foi editada após a atualização, não houve limite de linhas nem substituição de endpoint ou transporte, “Salvar como” não move uma fonte SQLite relativa para outro diretório, e, para um documento MADQL parametrizado, o digest da definição, o digest da declaração de parâmetros, a impressão digital do valor com chave e as identidades das origens correspondem todos à definição e aos parâmetros salvos pretendidos. As linhas e o mapa de colunas são copiados para o cache compartilhado pela mesma transação de recibo, sem uma segunda leitura da fonte; o resultado do salvamento informa `"promoted": true`. Caso contrário, o salvamento tem sucesso, `"promoted"` é false, a prévia continua sendo um resultado de sessão e é necessário atualizar para publicar. Uma prévia limitada ou substituída nunca é promovida.

A política de transporte aceita ao abrir uma sessão serve é o mínimo confiável. Uma atualização posterior pode repeti-la ou reforçá-la; um modo mais fraco, outro nome de servidor ou outro conteúdo de CA é recusado com `E_DENIED` antes de qualquer conexão ou liberação de credenciais. Quando a solicitação omite a política, a política da sessão se aplica.

A escala decimal declarada de uma coluna SQLite faz parte do valor. Uma coluna `NUMERIC(12,2)` retorna `"40.00"` e `"1234.50"` independentemente de o SQLite ter armazenado o valor como inteiro ou real, e `run`, o JSON de resultado e as exportações CSV/texto mantêm essas strings exatas. Valores não finitos continuam sendo recusados com `E_UNREPRESENTABLE`.

**Correções da Etapa 3C.** Documentos modernos candidato 2 persistem como revisão 5 com contêiner 1.1 `madql-definition` (e `query-composition` quando compostos); `madql save|emit|apply` e `check --for-save` usam essa estrutura, e o legado `MADQL 1;` permanece o perfil de edição restrito. Um documento que declara parâmetros usa o recibo de geração versão 2: `parameterDeclarationDigest` é o SHA-256 em minúsculas das linhas canônicas da declaração, e `parameterValueFingerprint` é um objeto exato `{"scheme":"MAD-PARAM-VALUES-V1","algorithm":"hmac-sha256","keyId":"<64 hex>","digest":"<64 hex>"}` calculado sobre a identidade da declaração e os valores tipados canônicos com uma chave por cache de publicação; a chave fica fora dos documentos e recibos, e nenhum valor em texto puro é armazenado. Chaves ausentes/divergentes, recibos malformados ou de versão errada e divergências de valor de parâmetro falham fechados com `E_GENERATION`. Os tipos declarados SQLite `DATE`/`DATETIME`/`MONEY` e `NUMERIC`/`DECIMAL` sem marcador permanecem mapeamentos legados para `MADDataTypeNumber`; semânticas temporais/monetárias explicitamente tipadas exigem uma migração versionada separada, e predicados numéricos inseguros são recusados.

Os checkpoints de recuperação são validados como arquivos MAD reabríveis antes de serem confirmados. Um processo vivo permanece o proprietário enquanto existir, independentemente da idade da concessão ou de quanto a máquina dormiu; apenas um processo morto é abandonado. A recuperação e a adoção reivindicam uma sessão de forma exclusiva, metadados danificados são reconstruídos a partir do checkpoint válido mais recente, e um checkpoint válido anterior sobrevive a um mais recente corrompido. No app do macOS, o timer de inatividade acompanha a revisão de trabalho independentemente do estado `hasChanges` já esvaziado, então uma edição normal agora cria um checkpoint; o app também cria ao dormir e ao ser desativado. O salvamento automático no arquivo original continua desativado por padrão e é uma preferência separada do menu Arquivo, limitada a documentos nomeados e graváveis, e pausada em uma mudança externa ou falha de salvamento.


---
layout: default
title: "Sua primeira execução com a linha de comando `mad`"
description: "Compile ou instale o `mad`, execute o demo offline de duas fontes, leia e exporte um resultado, fixe uma geração de relatório e use um mapa de serviços."
lang: pt-BR
---

# Sua primeira execução com a linha de comando `mad`

Este tutorial usa a superfície da Etapa 1 do binário `mad` no branch `master` atual (a autoria
da Etapa 2 também está implementada em `master`, mas não foi lançada; a versão estável mais recente,
v0.8.0, antecede ambas) para levar de uma compilação a uma consulta
funcional, um relatório atualizado e uma exportação fixada. Ele usa a demonstração offline para a
metade da consulta e a amostra versionada `Chinook-Standard.mad` para a metade do relatório;
nenhum servidor de banco de dados é necessário. A seção do mapa de serviços descreve os comandos e
os arquivos que um operador provisiona, mas sua execução final precisa do servidor que as
vinculações nomeiam.

Todo comando abaixo é implementado por esta compilação. A superfície completa está em
[o guia da CLI](../developers/cli.html); a linguagem está em
[a especificação do MADQL](../developers/madql-spec.html).

---

## 1. Compile ou instale o `mad`

**macOS (nativo).** A CLI é compilada a partir das mesmas fontes que o aplicativo, contra os
doze frameworks `macosx`:

```sh
./Mac/build.sh --cli
Mac/build/mad-cli/mad version
```

Instale-a sob um prefixo com `--install-cli`:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

O aplicativo empacotado carrega o mesmo binário em
`MAD Designer.app/Contents/MacOS/mad`, então um Mac com o aplicativo instalado já tem a
ferramenta.

**Linux (a imagem de runtime).** `./Linux/build.sh --runtime` compila `mad-cli:latest`:

```sh
./Linux/build.sh --runtime
docker run --rm -v "$PWD":/work mad-cli:latest mad version
```

A imagem publicada é `ghcr.io/mthomason/mad`; em Apple silicon, puxe a tag amd64
explicitamente:

```sh
docker run --rm --platform linux/amd64 -v "$PWD":/work \
    ghcr.io/mthomason/mad mad version
```

**Windows.** A partir de um prompt do PowerShell elevado, a compilação da engine produz
`Windows\Engine\build\mad.exe`:

```powershell
pwsh -File .\Windows\Engine\build.ps1
$env:PATH = "$PWD\Windows\Engine\build;C:\GNUstep\x64\Release\bin;" + $env:PATH
mad version
```

Execute a verificação de instalação. Ela relata a identidade da compilação, o diretório de cache,
os drivers vinculados, os exportadores e o catálogo de mensagens:

```sh
mad doctor
```

---

## 2. Execute a demonstração offline

`mad demo` grava dois bancos de dados SQLite, um arquivo de vinculações e um programa MADQL. Ele
nunca precisa de um servidor.

```sh
mad demo --out trial
cd trial
mad run balance.madql
```

O diretório contém `billing.sqlite3`, `ledger.sqlite3`, `sources.json` e
`balance.madql`. `mad run` encontra `sources.json` ao lado do programa, então nenhuma opção é
necessária. O programa junta uma leitura folha em `billing` com uma em `ledger`, localmente, e
ordena o resultado:

```
invoice_id  total  amount
----------  -----  ------
         1  40.00  10.00
         1  40.00  15.00
         2  60.00  NULL
3 rows
```

`NULL` é o marcador de SQL NULL. O programa é o da
[especificação do MADQL](../developers/madql-spec.html) §0.1; abra `balance.madql` para
ver as duas declarações `SOURCE`, as duas consultas folha e a consulta de composição.

`check` valida o programa sem se conectar, e `plan` mostra seus estágios e o
SQL de origem que ele executará:

```sh
mad check balance.madql
mad plan balance.madql
```

A verificação avisa que a chave de junção não é provada única e que as duas leituras de origem
não são uma transação. Nenhum dos avisos é um erro; eles declaram o que o resultado garante e o
que não garante.

---

## 3. Peça JSON, CSV ou uma página mais estreita

`--json` grava um envelope de comando. As colunas, linhas e contagens do resultado são
membros desse objeto:

```sh
mad run balance.madql --json
mad run balance.madql --format csv --out balance.csv
head -2 balance.csv
```

`--format csv` grava o cabeçalho a partir das chaves de saída e toda linha da página de resultado.
`--columns` seleciona e ordena as chaves de saída, e `--limit` e `--offset` paginam as linhas:

```sh
mad run balance.madql --columns total,amount --limit 2
mad run balance.madql --format ndjson --limit 1
```

Os formatos table e text exibem 25 linhas por padrão; os formatos de dados CSV, JSON e NDJSON
carregam toda linha da página. `--format json` grava o objeto de resultado puro;
`--json` grava o envelope do comando. Em `run` e `result`, combinar `--json` com um
`--format` não JSON é um erro de uso.

---

## 4. Inspecione e atualize um relatório

Volte à raiz do repositório (`cd ..` a partir de `trial`) antes destes comandos. Os caminhos
`/tmp` abaixo são exemplos POSIX; no Windows, use um diretório gravável. O relatório de amostra
do repositório armazena uma origem Sqlite3 e uma consulta. Estes comandos são offline:

```sh
mad inspect Samples/Reports/Chinook-Standard.mad
mad describe Samples/Reports/Chinook-Standard.mad --json
mad query Samples/Reports/Chinook-Standard.mad
mad validate Samples/Reports/Chinook-Standard.mad
```

`inspect` lê o contêiner (`--json` acrescenta o grafo de consulta e o status do cache);
`describe` lista as tabelas, os campos e as chaves de saída capturados; `query` imprime o
SQL gerado; `validate` relata `valid · 0 diagnostics` para a amostra.

Copie a amostra antes de atualizar, para que o arquivo versionado permaneça intacto, e então
publique um resultado e leia-o offline:

```sh
cp Samples/Reports/Chinook-Standard.mad /tmp/chinook.mad
mad refresh /tmp/chinook.mad --json
mad result /tmp/chinook.mad --limit 5
mad result /tmp/chinook.mad --summary --json
mad export /tmp/chinook.mad --cached --format csv --out /tmp/chinook.csv
```

`refresh` conecta, executa a consulta e publica uma geração; `--json` relata tanto
a tentativa quanto o resultado disponível. `result` lê o cache publicado sem
se conectar, e `--summary` retorna apenas metadados e colunas. `export --cached`
renderiza o resultado publicado em vez de atualizar novamente.

Uma atualização grava um recibo, `generation.json`, ao lado do cache de linhas. Um token de
geração é opaco; leia um de um resultado e então peça exatamente essa publicação:

```sh
mad result /tmp/chinook.mad --json --limit 1
# copy the "generation" member, then:
mad result /tmp/chinook.mad --generation "$GENERATION" --limit 5
mad export /tmp/chinook.mad --generation "$GENERATION" --format csv --out /tmp/pinned.csv
```

`--cached` e `--generation` são mutuamente exclusivos. `--max-age-seconds` rejeita uma
publicação mais antiga que o limite; a comparação usa apenas o horário de publicação do recibo,
não o horário em que as linhas foram buscadas:

```sh
mad result /tmp/chinook.mad --max-age-seconds 3600 --summary
```

Uma atualização com falha deixa a geração anterior intacta. As linhas de um nó não raiz também
são lidas pelo recibo, e é por isso que um resultado de nó precisa de uma atualização realizada
por esta compilação. `mad write` copia o documento sem editá-lo:

```sh
mad write /tmp/chinook.mad --out /tmp/chinook-copy.mad --reproducible
```

`--reproducible` fixa o tempo, a propriedade e a ordem dos membros do arquivo, então o mesmo
documento grava os mesmos bytes em todas as plataformas.

---

## 5. Credenciais com um mapa de serviços

Um arquivo de vinculações contém apenas campos de endpoint não secretos. Salve este como
`sources.json` em um diretório de trabalho; ele não é o arquivo de vinculações do demo:

```json
{"billing":{"driver":"mysql","host":"billing.example.com","port":3306,"database":"billing"},
 "ledger":{"driver":"postgres","host":"ledger.example.com","port":5432,"database":"ledger"}}
```

As tabelas `Invoice` e `Payment` do programa de demonstração precisam existir nas origens
vinculadas; caso contrário, use seu próprio programa MADQL e nomes de tabela. Um mapa de
serviços é o armazenamento de credenciais headless baseado em arquivos. Gere um
modelo desabilitado para as origens em um arquivo de vinculações:

```sh
mad credentials template --bindings sources.json --out credentials.json
mad credentials list --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

O modelo nomeia um perfil e uma vinculação por origem que carrega senha e não contém
segredo. Um operador habilita os perfis e provisiona o envelope de segredo de cada perfil no
diretório de credenciais, sob o nome de arquivo que seu `secretRef` fornece. O
provedor é somente leitura: ele valida o diretório e cada arquivo (sem symlinks, um arquivo
regular, no máximo 64 KiB, permissões privadas, o usuário efetivo como proprietário) e nunca
procura por qualquer outra coisa.

`credentials check` faz a pré-verificação de cada vinculação necessária sem se conectar; ele
falha até que os envelopes sejam provisionados. A execução então fornece o mesmo mapa e diretório:

```sh
mad credentials check --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
mad run balance.madql --bindings sources.json --credential-map credentials.json \
    --credential-dir /run/secrets
```

Em um host systemd, `CREDENTIALS_DIRECTORY` fornece o diretório quando
`--credential-dir` é omitido. No macOS e no Windows, um armazenamento de usuário nativo também
está disponível: `--store user` seleciona o Keychain ou o Gerenciador de Credenciais, e
`mad credentials add ... --prompt` (macOS) cria um perfil e uma vinculação.

Para uma credencial de uso único, a senha chega na entrada padrão e o endpoint é
fixado por seu digest SHA-256. Leia o digest com `sources show`:

```sh
mad sources show billing --bindings sources.json --json
printf '%s' "$PASSWORD" | mad run balance.madql --bindings sources.json \
    --user report_reader --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

Senhas nunca são aceitas em argv. `--credentials USER:PASS` foi removido com o
despachante legado; use entrada de uso único, um mapa de serviços ou o armazenamento nativo. O Linux
usa o Secret Service da sessão quando compilado com `libsecret-1`; uma compilação sem ele relata
`libsecret_absent`, e uma sessão sem barramento relata `no_session_bus`. O mapa de serviços e a
entrada de uso único ainda funcionam sem sessão de desktop.

---

## 6. Coloque-o em um script

Um job de CI ou entrada de cron usa os mesmos comandos. Este script atualiza o demo, grava
CSV somente se o arquivo não existir e lê a contagem de linhas do envelope JSON:

```sh
#!/bin/sh
set -eu
cd "$(dirname "$0")"
mad run balance.madql --bindings sources.json --format csv \
    --out reviewed.csv --no-clobber
rows=$(mad run balance.madql --json | \
    python3 -c 'import json,sys; print(json.load(sys.stdin)["rowCount"])')
printf 'balance: %s rows\n' "$rows"
```

Salve-o como `report.sh` ao lado de `balance.madql`, torne-o executável e execute-o uma vez. Uma
segunda execução falha em `--no-clobber` em vez de sobrescrever o CSV revisado, que é o
comportamento pretendido para um artefato versionado.

---

## 7. Para onde ir

- [O guia da CLI](../developers/cli.html) é a superfície completa: descoberta, o envelope JSON
  e os códigos de saída, linhas e terminais, credenciais, gerações e limites.
- [A especificação do MADQL](../developers/madql-spec.html) fornece a gramática e a
  semântica local de comparação e agregação.
- [O rascunho da interface da CLI](../developers/cli-spec.html) é o contrato futuro para a
  superfície adiada da Etapa 3: jobs, o shell e MCP.

O branch `master` atual implementa a autoria das Etapas 1, 2 e 3C — `madql
save`, `emit` e `apply` (persistência moderna de documentos MADQL na revisão 5 e o limite
legado `MADQL 1;`), `check --for-save`, `layout`, migração de `sources`, `labels`,
`compose` e `diff` — mas nenhuma versão com tag as inclui: a versão estável mais recente,
v0.8.0, antecede essas etapas. Jobs, o shell interativo e MCP permanecem na Etapa 3.
Os comandos MADQL autônomos e `mad refresh`/`mad export` para documentos MADQL modernos de
revisão 5 aceitam parâmetros em tempo de execução tipados por meio de `--param NAME=JSON` e
`--params FILE`; os valores são validados antes de conexões e nunca armazenados no
documento, cache ou logs, enquanto os comandos de edição legados `MADQL 1;` ainda os rejeitam.
Fontes de rede gerenciadas usam `verify-full` por padrão, e toda atualização e exportação usa a
mesma política gerenciada. Uma atualização de trabalho não salvo, ou de trabalho
com uma substituição temporária, é uma pré-visualização de sessão: ela não salva o documento nem substitui
seu resultado publicado.

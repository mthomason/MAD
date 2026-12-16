---
layout: default
lang: pt-BR
title: "Fontes de dados, conexões e credenciais"
description: "Como um documento .mad identifica uma fonte de dados, armazena sua conexão e obtém credenciais na atualização."
---

# Fontes de dados, conexões e credenciais

Esta página é o contrato definitivo para a conexão de origem de um relatório. Ela tem duas metades. A primeira registra o que o MAD armazena e faz hoje, verificado no código-fonte no commit `2f77939d8161e55d711d6f6c1541f88221230db8` (2026-12-01) e inspecionado em 2026-12-03. A segunda é o contrato acordado para a próxima versão; é design, não implementação. Tudo marcado como **próxima versão** ainda não existe.

O contrato responde duas perguntas com precisão suficiente para implementar um resolvedor de conexões headless: o que um documento `.mad` armazena sobre sua origem e de onde cada runtime obtém o segredo que a abre. Ele não cobre a gramática da MADQL, o layout nem o modelo geral de permissões.

## 1. O contrato em uma página

Um relatório armazena sua conexão como uma pequena linha de campos portáteis e um identificador de driver separado, não como uma string de conexão; o MAD reconstrói a conexão ativa a partir desses campos, e o driver decide o que eles significam. `RptqDatabaseCredentals.key` pode conter um instantâneo de um `connectionString` anterior, mas não é a definição da conexão. Segredos de conexão nunca ficam no documento.

| Pergunta | Resposta | Onde fica |
| --- | --- | --- |
| O que seleciona o driver? | O identificador de texto `MySQL`, `TDS`, `PostgreSQL` ou `Sqlite 3`. | `RptqDatabaseCredentals.driverID`, no armazenamento |
| O que localiza a origem? | `host`, `port` e `dbname`; `server` é a instância do SQL Server (e um host duplicado para os demais drivers de servidor). | `RptqDatabaseCredentals` |
| O que nomeia a origem para uma pessoa? | `RptqQuery.name` para uma origem de composição; o nome do arquivo do documento para um relatório comum. | `RptqQuery.name` ou o nome do arquivo `.mad` |
| O que é secreto? | Nenhum segredo de conexão está no `.mad`. Nomes de usuário, senhas, chaves de API e tokens são fornecidos pelo runtime. | Keychain, Gerenciador de Credenciais ou o chamador |
| O que é estável? | Os identificadores de linha de `RptqDatabase` e `RptqQuery`. | Chaves primárias do armazenamento |

Nesta página, "segredo" significa uma credencial de conexão. Os dados, o texto e o layout do relatório podem ser sensíveis por si mesmos; este contrato não os classifica.

## 2. O que o MAD armazena hoje

### 2.1 As duas linhas por trás de uma origem

Uma origem são duas linhas do armazenamento unidas um para um: `RptqDatabase` (driver, esquema importado, consultas) e `RptqDatabaseCredentals` (os campos de conexão). `RptqDatabaseCredentals.inDatabase_identifier` aponta para o banco de dados. Uma consulta pende do banco de dados, então uma folha de composição é o par (linha de banco de dados, linha de consulta). O esquema do armazenamento é declarado em `MAD/Source/rptq/store/MADStoreSchema.m:439` e `:453`; os leitores e escritores são objetos simples sobre essas linhas.

O MAD reconstrói a conexão ativa a partir de `driverID`, `host`, `port`, `server` e `dbname`. `RptqDatabaseCredentals.key` pode conter um instantâneo de um `connectionString` anterior, mas não é a definição da conexão e nunca é necessário para abrir o relatório.

### 2.2 Matriz de armazenamento campo por campo

| Coluna do armazenamento | Tipo | Escrita por | Lida por | Significado |
| --- | --- | --- | --- | --- |
| `RptqDatabase.identifier` | INTEGER, chave primária | armazenamento | identidade do grafo | Identidade estável da origem dentro do documento |
| `RptqDatabase.databaseDriverType` | TEXT | escritor de criação/importação | exibição de exportação e `document-info` | Texto de exibição do driver; NÃO é usado para construir uma conexão |
| `RptqDatabase.databaseDriverTypeEnum` | INTEGER | ambos os escritores | `-[RptqDatabase databaseType]` | Tipo numérico do driver; NULL ou 0 em alguns fixtures |
| `RptqDatabaseCredentals.driverID` | TEXT | ambos os escritores | `-databaseType`, depois o construtor de conexão | Identificador autoritativo do driver |
| `RptqDatabaseCredentals.host` | TEXT | ambos os escritores | resolvedor de SQLite; construtores de drivers de servidor | Nome do host ou caminho do arquivo SQLite |
| `RptqDatabaseCredentals.port` | INTEGER | ambos os escritores | construtores de drivers de servidor | Porta numérica; 0 significa o padrão do driver |
| `RptqDatabaseCredentals.server` | TEXT | ambos os escritores | somente o construtor TDS | Instância do SQL Server; host duplicado nos demais casos; nunca lida para SQLite |
| `RptqDatabaseCredentals.dbname` | TEXT | ambos os escritores | todos os construtores de driver | Nome do banco de dados ou nome base do arquivo SQLite |
| `RptqDatabaseCredentals.domain` | TEXT | escritores de exemplos e ferramentas | `usernameHint` de `document-info`; preenchimento prévio no macOS | Indicação de conta não secreta |
| `RptqDatabaseCredentals.key` | TEXT | ambos os escritores | resolvedor de credenciais do macOS (legado) | Instantâneo de `connectionString`; nunca um segredo |
| `RptqDatabaseCredentals.url` | TEXT | nunca | nunca | Ranhura sem uso |
| `RptqDatabaseCredentals.inUse` | INTEGER | nunca | nunca | Ranhura sem uso |
| `RptqQuery.name` | TEXT, revisão 3 e posteriores | escritores de composição | interface, erros, `document-info` | Apelido por origem |
| `RptqQuery.identifier` | INTEGER, chave primária | armazenamento | mapa de credenciais de composição | Identidade da origem para credenciais em tempo de execução |

"Ambos os escritores" significa `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]` (`MAD/Source/rptq/RptqDocument+Extras.m:376`) e `-[MADHeadlessDocument applyDatabaseConnection:toDatabase:]` (`MAD/Source/MADHeadlessDocument.m:462`). O escritor de criação define `databaseDriverType` a partir da classe do driver; o escritor de reconexão atualiza `driverID` e a enumeração, mas deixa o campo de texto obsoleto. Por isso o campo de texto é apenas de exibição, e `driverID` é o contrato.

Essas categorias não são intercambiáveis. Um campo da interface é um controle da folha de conexão; ele só é serializado quando um escritor o copia nas linhas acima. Uma propriedade em memória é um valor em uma `MADDatabaseConnection` construída para uma execução. Um argumento de tempo de execução é uma opção ou um mapa por origem fornecido ao motor (`--host`, `--credentials-stdin`, `--password-stdin`, `sourceCredentials`). Uma entrada do armazenamento de credenciais do sistema operacional é um item do Keychain ou do Gerenciador de Credenciais, com chave pela conexão serializada, e nunca faz parte do `.mad`. A tabela registra apenas a coluna serializada; os runtimes em §2.7 registram o resto.

### 2.3 Identidade do driver

Três sinais armazenados descrevem o driver: `RptqDatabase.databaseDriverType` (texto), `RptqDatabase.databaseDriverTypeEnum` (inteiro) e `RptqDatabaseCredentals.driverID` (texto). Ao reabrir, o construtor de conexão lê `driverID` por meio de `-[RptqDatabaseCredentals databaseType]` (`MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`) e despacha para o driver registrado para esse tipo (`MADAPI/Source/MADDatabaseDriverRegistry.h`). A enumeração e o campo de texto não são consultados para construir a conexão. Um `driverID` desconhecido ou ausente é mapeado para `MADDatabaseTypeSqlite3` nesse método, o que é um perigo e não um padrão válido.

### 2.4 Mapeamento de campos por driver

| Driver | `driverID` | `host` | `port` | `server` | `dbname` | `requiresCredentials` | Porta padrão |
| --- | --- | --- | --- | --- | --- | --- | --- |
| MySQL | `MySQL` | Nome do host | Numérica | Host duplicado; ignorado pelo leitor | Nome do banco de dados | YES | 3306 |
| PostgreSQL | `PostgreSQL` | Nome do host | Numérica | Host duplicado; ignorado pelo leitor | Nome do banco de dados | YES | 5432 |
| SQL Server (TDS) | `TDS` | Nome do host | Numérica | Nome da instância ou host | Nome do banco de dados | YES | 1433 |
| SQLite | `Sqlite 3` | Caminho absoluto do arquivo | 0 ou NULL; ignorada | NULL; ignorado | Nome base do arquivo | NO | Nenhuma |

Cada driver também calcula um `connectionString`. Ele não é armazenado separadamente; `RptqDatabaseCredentals.key` pode conter um instantâneo antigo. Os formatos são as chaves do Keychain da Apple e as chaves do mapa de strings de conexão da composição:

- MySQL: `(MySQL)[host:port]database`
- PostgreSQL: `(PostgreSQL)[host:port]database`
- SQL Server: `(TDS)[host:server:port]database`
- SQLite: `(Sqlite 3)[<file URL description>]`

A porta é um número, não uma string. Um 0 armazenado significa "padrão do driver": o PostgreSQL o resolve para 5432 em seu descritor, o MySQL o passa para a biblioteca cliente e o SQL Server omite a porta de sua string de servidor. A interface grava o padrão efetivo (3306, 5432 ou 1433) quando cria uma conexão.

### 2.5 SQLite: a regra autoritativa

SQLite é um arquivo, não um servidor. O driver consome exatamente um valor: a URL de arquivo resolvida. O resolvedor é `+[MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:documentURL:]` (`MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96`). Ele aplica esta ordem:

1. `host`, quando é absoluto e nomeia um arquivo existente e não vazio.
2. `dbname`, quando é absoluto e nomeia um arquivo existente e não vazio.
3. Seja `name` o último componente de caminho de `dbname`; se estiver vazio, o de `host`.
4. O arquivo irmão do documento `.mad` chamado `name`, quando é um arquivo existente e não vazio.
5. O diretório Application Support chamado `name`: primeiro o contêiner de grupo, depois o diretório do aplicativo, quando é um arquivo existente e não vazio.
6. O recurso do pacote do aplicativo chamado `name`, quando é um arquivo existente e não vazio.
7. O retorno de erro: o primeiro caminho absoluto de `host` ou `dbname`, senão o irmão do documento, senão Application Support, senão o diretório Application Support padrão.

Um arquivo de 0 byte é removido e tratado como ausente. `server` nunca é lido para SQLite. Se `host` e `dbname` estiverem ambos preenchidos e forem diferentes, vence o primeiro caminho absoluto existente, então `host` ganha de `dbname`; se `host` nomeia um arquivo existente, um nome base diferente em `dbname` não o substitui. A regra de escrita compatível é a que os escritores distribuídos já usam: `host` é o caminho absoluto, `dbname` é o último componente de caminho, `server` é NULL e `port` é 0 ou não definida. Um escritor pode omitir `host` e gravar apenas o nome base; `CLI/Fixtures/London.portable.mad` faz exatamente isso, e o leitor ainda encontra o arquivo pelo nome base. O caminho absoluto não é portátil por si só; o nome base mais a regra do irmão permitem que um documento e seu banco de dados viajem juntos.

Uma origem SQLite externa é um `RptqDatabase` com driver `Sqlite 3`. Um cache de resultados `.maddb` não é uma origem: é um arquivo companheiro fora do `.mad`, escrito por `MADDataTableFast` para as linhas de um relatório, e as materializações de folha de uma composição são endereçadas pelo identificador de consulta, não por `RptqDatabaseCredentals`. Apontar uma origem SQLite para um `.maddb` só é possível como escolha explícita de arquivo, e o documento nunca incorpora nenhum dos dois arquivos.

### 2.6 O que os arquivos distribuídos contêm

Estes valores foram lidos dos fixtures distribuídos com `sqlite3` após extrair `StoreContent/store.sqlite`. Eles mostram as combinações de campos que os leitores precisam aceitar.

| Fixture | Revisão do armazenamento | `driverID` | `host` | `port` | `server` | `dbname` | `domain` |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `Samples/Reports/Chinook-Standard.mad` | 2 | `Sqlite 3` | Caminho absoluto | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Chinook-Composition.mad` | 4 | `Sqlite 3` (duas linhas) | Caminho absoluto | NULL | NULL | `chinook.sqlite3` | NULL |
| `Samples/Reports/Composition-MySQL-PostgreSQL-SQLServer.mad` | 4 | `MySQL`, `PostgreSQL`, `TDS` | `127.0.0.1` | 13306, 5432, 1433 | `127.0.0.1` | `employees`, `chinook`, `AdventureWorksLT2022` | `root`, `mad`, `sa` |
| `Samples/Reports/PostgreSQL-Chinook.mad` | 2 | `PostgreSQL` | `127.0.0.1` | 5432 | `127.0.0.1` | `chinook` | `mad` |
| `CLI/Fixtures/MySQL.employees.mad` | 0 | `MySQL` | `mac` | 13306 | NULL | `employees` | NULL |
| `CLI/Fixtures/Postgres.chinook.mad` | 2 | `PostgreSQL` | `mac` | 5432 | NULL | `chinook` | NULL |
| `CLI/Fixtures/TDS.AdventureWorksLT2022.mad` | 0 | `TDS` | `mac` | 1433 | `mac` | `AdventureWorksLT2022` | NULL |
| `CLI/Fixtures/London.portable.mad` | 0 | `Sqlite 3` | NULL | 0 | NULL | `chinook.sqlite3` | NULL |

O fixture de composição tem quatro consultas: `Result` (a raiz), `MySQL`, `PostgreSQL` e `SQL Server`. Cada origem folha tem sua própria linha `RptqDatabase`, sua própria linha de credenciais e seu próprio identificador de consulta. Duas origens podem usar o mesmo driver, e as duas origens SQLite da composição apontam para o mesmo arquivo; as linhas continuam distintas. O armazenamento trata `PRAGMA user_version` 0 como revisão 1 (`MADStore.openWithError:`), então os fixtures da CLI na tabela são legíveis como revisão 1.

### 2.7 Onde ficam as credenciais

O motor não tem um armazenamento de credenciais próprio. O aplicativo resolve uma credencial e a injeta na operação de atualização por meio de `MADOperationHoldsCredentialsProtocol` (`MAD/Source/MADOperationHoldsCredentialsProtocol.h`). Os armazenamentos específicos de cada runtime são:

| Runtime | Armazenamento e nome | Chave | Credencial ausente |
| --- | --- | --- | --- |
| Aplicativo macOS e iOS | Keychain da Apple, senha genérica; serviço `u:<key>` para o usuário e `p:<key>` para a senha; conta `Client Database Username` ou `Client Database Password` | `connectionString`; o macOS também tenta o `key` armazenado e o identificador do driver | O iOS pergunta; o macOS relata o erro e pergunta |
| Aplicativo Windows | Gerenciador de Credenciais do Windows, credencial genérica; destino `MAD/<driver>:<host>:<port>/<database>` | Esse destino, por exemplo `MAD/mysql:127.0.0.1:13306/employees` | O aplicativo pergunta por uma origem de composição; a janela de conexão fornece a credencial de um relatório comum |
| CLI `mad` (Etapa 1) | Nativo: Keychain da Apple no macOS, Gerenciador de Credenciais do Windows no Windows, Secret Service do Linux via `libsecret-1` quando compilado com ele. Mapa de serviços: arquivos de envelope somente leitura. | Nativo: ID do perfil e versão do índice. Mapa de serviços: o `secretRef` do perfil. | Liberada apenas quando o endpoint efetivo corresponde à vinculação e ao perfil; caso contrário, a atualização falha antes de conectar. |
| `mad serve` | Nenhum; o chamador fornece o segredo por solicitação. | Não se aplica. | A atualização falha e nomeia a origem. |
| A sessão de um documento | `MADCredential` em memória, com chave por string de conexão ou identificador de consulta | Não é persistida | Não se aplica |

A CLI da Etapa 1 não mantém um banco de senhas em texto claro. Um perfil nativo registra o endpoint normalizado e uma versão do segredo; uma vinculação registra o escopo do armazenamento, o tipo, o caminho canônico, a chave da origem e o endpoint esperado. O envelope do segredo fica no Keychain, no Gerenciador de Credenciais ou no Secret Service do Linux, nunca no índice. O Linux compila o provedor do Secret Service quando `libsecret-1` está presente (`-DMAD_WITH_LIBSECRET=OFF` o omite); uma compilação sem ele relata `libsecret_absent`, e uma sessão sem barramento relata `no_session_bus`. Mapas de serviços e entrada de uso único funcionam sem sessão de desktop. Uma credencial salva só é liberada quando o endpoint efetivo ainda corresponde à vinculação e ao perfil. `--credentials USER:PASS` foi removido com o despachante legado; uma senha nunca é aceita em argv.

Os provedores nativos da CLI usam seus próprios namespaces: o serviço Keychain `com.everydayapps.mad.cli` com conta `<profileId>/<versionId>`, e destinos do Gerenciador de Credenciais `MAD/v2/<profile>/<version>`. Os armazenamentos dos aplicativos descritos abaixo são separados.

Os nomes do Keychain do aplicativo são `MADKeyChainUsernameAccountDesc` e `MADKeyChainPasswordAccountDesc`, e o serviço dele está em `MADFoundation/Source/MADKeyChain.m:30` (prefixos `u:` e `p:`). O armazenamento do Windows do aplicativo é `WindowsCredentialStore` (`Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`), que chama `CredRead`, `CredWrite` e `CredDelete` com uma credencial genérica cujo destino tem o prefixo `MAD/`. O destino do Windows usa o token de rede do `serve` (`mysql`, `sqlserver`, `postgres`), não o `driverID` armazenado (`MySQL`, `TDS`, `PostgreSQL`). O destino atual do Windows omite a instância do SQL Server (`server`); o `connectionString` da Apple a inclui. Os dois nomes não são intercambiáveis, e nenhum faz parte do formato `.mad`.

`RptqDatabaseCredentals.domain` é a única informação de conta que o documento pode carregar. É uma indicação de nome de usuário não secreta: os documentos de exemplo guardam ali `root`, `mad` e `sa`, `document-info` a expõe como `usernameHint`, e a folha de conexão do Windows a preenche previamente. Nunca é uma senha nem uma chave de busca.

### 2.8 A ordem de resolução usada hoje

1. Leia as linhas `RptqDatabase` e `RptqDatabaseCredentals` da origem.
2. Mapeie `driverID` para um `MADDatabaseType`; um valor desconhecido ou ausente hoje recorre a SQLite.
3. Construa o descritor de conexão. O SQLite resolve um caminho de arquivo com a regra de §2.5; os drivers de servidor copiam `host`, `port`, `server` e `dbname`.
4. Se a conexão exigir credenciais, encontre uma. A atualização de composição prefere um mapa com chave por `RptqQuery.identifier`, depois um mapa com chave por `connectionString`, depois a credencial única fornecida por uma dependência (`-[MADOperationRefreshComposed credentialForQueryIdentifier:connectionString:fallbackCredential:]`, `MAD/Source/MADOperationRefresh.m:593`). A atualização comum usa a credencial da dependência; o aplicativo macOS a resolve da sessão e do Keychain (`-[MADMacDocument resolvedCredentialsForDatabaseConnection:query:allowGlobalSession:]`, `Mac/Source/MADMacDocument.m:766`), tentando o `connectionString` atual, depois `credRow.key`, depois o identificador de driver isolado (`MADMacDocument.m:790`); o aplicativo iOS lê o Keychain e pergunta (`MADDesigner/Source/MADOperationGetCredentials.m`); o aplicativo Windows lê o Gerenciador de Credenciais, e uma atualização de composição pergunta por cada origem ausente.
5. Se uma credencial for exigida e nenhuma for encontrada, a atualização falha antes de conectar com o domínio de erro `com.everydayapps.operation.refresh` e o código 3. Uma atualização de composição nomeia a origem em `MADOperationRefreshSourceNameKey`, `MADOperationRefreshSourceConnectionStringKey` e `MADOperationRefreshSourceQueryIdentifierKey`.
6. Conecte, execute e materialize. Um documento de composição executa suas folhas de baixo para cima, anexa suas materializações e as une na raiz.

Os dois caminhos de ponta a ponta:

- Relatório comum: `-[MADMacConnectionWindowController buildConnectionWithCredentials:error:]` cria a conexão, `+[MADHeadlessDocument createDocumentAtURL:withDatabaseConnection:credentials:error:]` a armazena por meio de `-[RptqDocument storeDatabaseConnectionDefination:forManagedObjectContext:]`, e `-[MADHeadlessDocument writeToURL:reproducible:error:]` grava o documento. Ao reabrir, `-[MADHeadlessDocument database]` constrói a conexão a partir da linha de credenciais e atualiza por meio de `MADOperationRefresh`.
- Relatório de composição: `-[MADMacDocument addSourceQueryNamed:withConnection:credentials:error:]` adiciona um banco de dados de origem e nomeia sua consulta, `-[MADMacDocument addRootQueryNamed:error:]` e `addChildQuery:error:` constroem o grafo, e `saveComposed:` grava a revisão 4 do armazenamento. Ao reabrir, executa `MADOperationRefreshComposed`, que resolve as credenciais de cada folha, executa a folha e une os resultados.

### 2.9 Discrepâncias na documentação existente

- O apelido da origem não é um campo independente. O único nome por origem é `RptqQuery.name`, que só existe na revisão 3 do armazenamento e posteriores e é gravado pelos fluxos de composição. O campo **Report Name** da interface de conexão nomeia o arquivo do documento (`MADDesigner/Source/MADDriverSelectorController.m:155`), não uma origem.
- O SQLite não coloca seu caminho em `server`. Os escritores distribuídos colocam o caminho absoluto em `host` e o nome base em `dbname`; `server` é NULL e nunca é lido. O fixture `London.portable` omite `host` e guarda apenas o nome base em `dbname`.
- No commit inspecionado, `docs/developers/cli.md` descrevia um fallback de Keychain para `--credentials`, listava `--no-cache` e indicava o código de saída 3 para banco de dados inalcançável ou credenciais rejeitadas. O código não fazia isso: `MADCLIRefresh.m` e `MADCLIExport.m` constroem uma credencial apenas a partir da opção, e a compilação headless exclui `MADKeyChain`; `--no-keychain` é analisado mas nunca lido; o analisador rejeita `--no-cache`; e o verbo `refresh` de execução única retorna o código 4 para qualquer falha de atualização (`CLI/Source/MADCLIRefresh.m:57`). Apenas os métodos de conexão de `mad serve` usam o código 3. O guia revisado da CLI agora declara esses fatos e distingue o código de saída do processo de execução única do código de erro do motor.
- A chave de credenciais do Windows omite `server` para SQL Server, enquanto a chave da Apple o inclui. Duas instâncias nomeadas em um host e porta podem compartilhar uma entrada do Gerenciador de Credenciais.
- O comentário do esquema do armazenamento diz que ninguém lê `RptqDatabaseCredentals.key`. O resolvedor do macOS o lê como chave legada do Keychain (`Mac/Source/MADMacDocument.m:790`), então o comentário está obsoleto.
- O registro de design multifonte descreve `username` e `password` na linha de credenciais e uma coluna de opções. O armazenamento não tem nenhum dos dois; `domain` é o único campo de conta, e não há coluna de opções.

## 3. O contrato da próxima versão

Nesta seção, **MUST** e **MUST NOT** são requisitos para a próxima versão. Eles não descrevem o estado atual. **SHOULD** marca uma recomendação cuja violação a implementação precisa documentar.

### 3.1 Definição portátil da origem

- Cada origem **MUST** armazenar o identificador do driver e os campos não secretos de que o driver precisa para localizá-la: `host`, `port` e `dbname`, com `server` reservado para a instância do SQL Server.
- Cada driver **MUST** definir o significado, o rótulo, a validação, os padrões e os campos sem uso de seu tipo de origem. A interface **MAY** apresentar `host` como **Host**, **File path** ou **Base URL**, mas o nome da coluna armazenada não muda.
- A porta **MUST** permanecer numérica. Um 0 armazenado **MUST** significar o padrão do driver; uma implementação **SHOULD** normalizar 0 para o padrão efetivo antes de comparar ou armazenar uma chave de credencial.
- O SQLite **MUST** usar a regra de leitura de §2.5. Os escritores **SHOULD** gravar `host` como caminho absoluto e `dbname` como nome base; **MAY** omitir `host`; **MUST NOT** gravar `server` nem uma porta diferente de 0 para SQLite.
- Um `driverID` desconhecido ou ausente **MUST** falhar com um erro que nomeie o documento, a origem e o identificador. **MUST NOT** se tornar silenciosamente uma conexão SQLite.
- Credenciais **MUST NOT** ser armazenadas em nenhum desses campos. `domain` **MAY** carregar uma indicação de nome de usuário não secreta.

### 3.2 Apelido e identidade

O apelido é uma referência definida pelo usuário, não um identificador. A palavra tem dois significados. Neste contrato ela significa `RptqQuery.name`, que rotula uma consulta dentro de um relatório. Um futuro catálogo de conexões do lado do servidor poderia dar a uma origem configurada seu próprio nome (por exemplo `accounting`) para que uma pessoa ou agente o descubra antes de existir um relatório; esse catálogo é um design separado e não é armazenado no `.mad`. As regras de apenas exibição e de nunca ser chave abaixo se aplicam a `RptqQuery.name`, não a um nome de catálogo. O contrato distingue os conceitos nesta tabela.

| Conceito | Campo | Escopo | Mutável | Usado para busca |
| --- | --- | --- | --- | --- |
| Identidade do driver | `RptqDatabaseCredentals.driverID` | Documento | Não; mudá-lo muda o driver | Apenas seleciona o driver |
| Identidade da origem | `RptqDatabase.identifier` | Documento | Não | Identidade do grafo |
| Identidade da consulta | `RptqQuery.identifier` | Documento | Não | Sim, para credenciais por origem |
| Apelido da consulta | `RptqQuery.name` | Documento | Sim | Nunca |
| Identidade do documento | URL ou nome do arquivo | Sistema de arquivos | Sim | Sim para a vinculação persistente; nunca sozinha |

- O apelido da consulta (`RptqQuery.name`) **MUST** ter escopo de documento, não ser único e ser apenas de exibição. **MUST NOT** ser um componente de uma vinculação nem de uma chave de credencial.
- Um relatório de composição **MUST** identificar cada origem por seu `RptqQuery.identifier` e sua referência `RptqQueryTable.upstreamQuery`. Duas origens com o mesmo driver **MUST** ser linhas distintas de banco de dados e consulta; o mesmo endpoint é permitido.
- Uma renomeação **MUST** alterar apenas `RptqQuery.name`. **MUST NOT** exigir a reinserção de uma credencial nem alterar uma chave de credencial.
- Colisões **MUST** ser permitidas. O editor **SHOULD** avisar sobre nomes duplicados não vazios, e um erro **SHOULD** incluir tanto o apelido quanto o identificador de consulta para que a origem que falhou seja inequívoca.
- Em um relatório comum o apelido **MAY** estar vazio; o nome do documento identifica o relatório. Armazenar um apelido em um relatório comum exige a coluna `RptqQuery.name` da revisão 3, que os relatórios comuns não têm hoje. Este contrato não exige essa mudança.

### 3.3 Credenciais fora do documento

- Nomes de usuário, senhas, chaves de API e tokens **MUST** ficar fora do `.mad`. A definição portátil da origem **MUST** conter apenas os campos de conexão não secretos e, se houver, uma indicação não secreta.
- Uma credencial **MUST** ser associada a um endpoint canônico: o identificador do driver, o host, a porta efetiva, o banco de dados e, quando o driver usa `server`, a instância do SQL Server. Um runtime **MAY** codificar essa tupla como o `connectionString` da Apple; o destino do Windows **MUST** ser estendido para que duas instâncias em um host e porta não colidam.
- Uma vinculação persistente **MUST** registrar o caminho absoluto canônico do relatório, o `RptqQuery.identifier` da origem e o endpoint esperado. **MUST** ser selecionada apenas quando tanto o caminho quanto o identificador de consulta coincidirem; uma consulta 2 em outro relatório **MUST NOT** selecioná-la.
- Um apelido, um caminho de documento isolado ou um identificador de driver isolado **MUST NOT** autorizar uma credencial. Apenas uma correspondência exata de endpoint pode liberar um segredo armazenado.
- A vinculação persistente da CLI de execução única **MUST** ser selecionada pelo caminho absoluto canônico do relatório e pelo identificador de consulta da origem, e **MUST** verificar o endpoint efetivo contra o endpoint esperado armazenado antes de liberar a credencial.
- Um cliente desktop **MAY** resolver uma credencial armazenada de seu próprio armazenamento do sistema operacional por um endpoint canônico verificado. **MUST NOT** usar um apelido, um caminho de relatório ou um identificador de driver isolado como correspondência.
- `mad serve` **MAY** aceitar uma credencial por requisição de seu chamador. O motor não a persiste nem verifica seu endpoint; o chamador é responsável por enviar o segredo correto ao endpoint correto.
- Quando uma origem que exige credenciais não tem nenhuma para seu mecanismo, a atualização **MUST** falhar com um erro que nomeie a origem; não há retorno anônimo para um driver que exige credenciais.
- A busca automática por um identificador de driver isolado, ou por um `RptqDatabaseCredentals.key` armazenado cujo endpoint não possa ser verificado, **MUST** ser retirada. Se não existir uma correspondência verificada, um runtime interativo **MUST** perguntar uma vez e guardar a credencial sob o endpoint canônico; um runtime autônomo **MUST** falhar antes de conectar.
- Duas origens no mesmo endpoint com contas diferentes **MUST** ter vinculações separadas por caminho de relatório e identificador de consulta; cada uma carrega o mesmo endpoint e sua própria credencial. Uma chave apenas de endpoint não consegue distingui-las.

### 3.4 Alterar um endpoint ou rotacionar um segredo

- Para a vinculação persistente da CLI de execução única, rotacionar uma senha **MUST** sobrescrever a credencial na mesma vinculação de relatório/consulta. O endpoint esperado não muda, e o relatório não é editado.
- Para a vinculação persistente, alterar o host, a porta, o banco de dados ou a instância do SQL Server **MUST** fazer o endpoint esperado armazenado diferir do endpoint efetivo. A vinculação **MUST** falhar fechada; o operador reconfigura a origem, o que captura o novo endpoint, e fornece o novo segredo. Um segredo antigo **MUST NOT** ser enviado ao novo endpoint. Qualquer auxílio de migração **MUST NOT** transmitir o segredo antigo ao novo endpoint para testá-lo.
- Para o armazenamento de um cliente desktop com chave por endpoint, rotacionar uma senha **MUST** sobrescrever a entrada sob o mesmo endpoint canônico. Alterar o endpoint **MUST** criar uma nova chave, e o segredo antigo **MUST NOT** ser usado.
- Uma substituição de endpoint em tempo de execução (`mad refresh --host`, `--port` ou `--database`) **MUST** ser aplicada antes de calcular o endpoint efetivo. A vinculação persistente **MUST** coincidir com o endpoint substituído, uma chave do armazenamento desktop **MUST** ser o endpoint substituído, e um chamador por requisição **MUST** usar como chave sua própria credencial para a substituição.
- Renomear uma origem **MUST NOT** afetar uma vinculação ou chave que usa o identificador de consulta ou o endpoint, não o nome.

### 3.5 Atualização autônoma no Linux

O motor headless não tem prompt nem armazenamento persistente de credenciais. Um relatório que carrega suas próprias definições de origem não deveria obrigar um administrador a repetir cada host, porta e banco de dados; o operador deveria fornecer apenas os segredos.

Uma vinculação não pode ter como chave apenas o identificador de consulta. Identificadores de consulta são locais a um relatório, e uma consulta mantém seu identificador quando sua origem é reconectada a outro host. A vinculação precisa, portanto, registrar o endpoint esperado e o relatório ao qual pertence.

O formato `.mad` não tem UUID de documento: `RptqDocument` tem apenas `identifier` e `papersize` (`MAD/Source/rptq/store/MADStoreSchema.m:588`), e `meta.plist` carrega apenas o gerador e a versão (`MAD/Source/MADDocumentStore.h:36`). Este contrato vincula pelo caminho absoluto canônico do relatório e pelo `RptqQuery.identifier` da origem. Uma consulta 2 em outro relatório não pode selecioná-la. Um relatório movido ou renomeado tem outro caminho e falha fechado até ser reconfigurado.

A garantia é exatamente por caminho: um caminho canônico diferente não pode selecionar a entrada. Um relatório substituto gravado no mesmo caminho com o mesmo identificador de consulta e o mesmo endpoint pode selecioná-la, porque a vinculação não carrega UUID de documento. Implantar um novo relatório sobre o antigo no mesmo caminho reutiliza a vinculação deliberadamente; se sua consulta 2 apontar para o mesmo endpoint, ela herda a credencial. Se isso não for desejado, configure o novo relatório em outro caminho ou remova a vinculação antes da implantação. Se forem necessárias vinculações estáveis a movimentos ou por identidade de conteúdo, adicionar um UUID de documento ao `.mad` é a razão exata para considerar uma mudança de formato; este contrato não a exige.

**Implementado na Etapa 1.** A CLI de execução única provisiona um mapa de serviços e um diretório de envelopes de segredo, e resolve o mapa antes de abrir uma conexão. `mad credentials template --bindings SOURCES.json --out MAP.json` grava os perfis desabilitados, as vinculações e os digests de endpoint; o operador preenche os envelopes em `--credential-dir` e habilita os perfis. O mapa nunca contém um segredo. `mad credentials list` e `mad credentials check` mostram o status da vinculação sem desbloqueá-la, e `mad credentials add` cria um perfil nativo no armazenamento do SO.

```sh
mad credentials template --bindings sources.json --out credentials.json --json
mad run balance.madql --bindings sources.json \
    --credential-map credentials.json --credential-dir /run/secrets
```

Para uma execução única assistida manualmente, `--prompt` lê o nome de usuário e a senha oculta do terminal controlador. Para automação, a entrada de uso único redirecionada também precisa de uma fixação de endpoint:

```sh
printf '%s' "$PASSWORD" | mad refresh report.mad --user report_reader \
    --password-stdin --expect-endpoint "$ENDPOINT_SHA256"
```

O digest do endpoint efetivo cobre o driver, o host, a porta, o banco de dados, a instância, o tipo de autenticação, o modo de transporte, o nome do servidor, a política de confiança e (quando uma é nomeada) o conteúdo do bundle de CA. O envelope de segredo repete o digest; um endpoint ou âncora de confiança alterado falha fechado antes de o segredo ser liberado.

Na atualização, para cada origem folha que exige credenciais:

1. Calcule o caminho absoluto canônico do relatório e o identificador de consulta da origem.
2. Procure a vinculação. Se não existir, falhe antes de conectar e nomeie a origem.
3. Aplique as substituições de tempo de execução (`--host`, `--port`, `--database`) aos campos da origem e normalize o endpoint efetivo com as regras do driver: apara o host, converte para minúsculas um nome DNS ou de instância, resolve a porta 0 para o padrão do driver, preserva a string do banco de dados, inclui a instância do SQL Server e inclui o digest do bundle de CA quando um é nomeado.
4. Compare o endpoint efetivo com o endpoint armazenado da vinculação. Se qualquer campo diferir, falhe antes de conectar, nomeie a origem e ambos os endpoints, e não libere a credencial.
5. Se coincidirem, libere a credencial para essa origem. Duas origens no mesmo endpoint podem ter contas diferentes porque cada uma tem sua própria vinculação de relatório/consulta.

Rotacionar uma senha edita a credencial em uma vinculação existente; o endpoint esperado não muda. Reconfigurar após uma mudança de endpoint ou de âncora de confiança captura o novo endpoint e o novo segredo.

`sourceCredentials` do `mad serve` continua sendo um mapa por requisição com chave pelo identificador de consulta. Ele não é persistido e não é vinculado ao endpoint pelo motor; um chamador que o use é responsável por enviar o segredo correto ao endpoint correto. O aplicativo WPF nativo lê suas próprias entradas do Gerenciador de Credenciais; o mapa de serviços é o mecanismo da CLI de execução única. Um provedor de Secret Service para Linux é opcional e não é necessário para a atualização autônoma.

### 3.6 Um driver de API web como exemplo de extensão

Um driver futuro pode mapear as mesmas colunas sem um novo campo persistido. Este mapeamento é ilustrativo, não implementado.

| Campo existente | Significado proposto para uma API web |
| --- | --- |
| `driverID` | Um novo identificador registrado pelo driver |
| `host` | A URL base, por exemplo `https://api.example.com/v1` |
| `port` | Sem uso; armazenada como 0 |
| `database` (`dbname`) | O workspace ou conjunto de dados, quando o serviço tem um |
| `server` | Sem uso; armazenado como NULL |
| Credencial | A chave de API ou o token, do armazenamento local, com chave por URL base e workspace |

O driver define os rótulos: pode mostrar `host` como **Base URL** e `database` como **Workspace** ou **Dataset**, e ocultar `port` e `server`. O relatório portátil **MUST** rejeitar uma URL base que carregue informação de usuário ou um segredo em sua string de consulta, e o segredo **MUST** viver no armazenamento de credenciais, não na URL.

O design multifonte anterior (`docs/developers/multi-source.md` §9.2, item 6) registra um possível campo único de opções extensível para um futuro driver genérico de API. O armazenamento inspecionado não implementa esse campo: `RptqDatabaseCredentals` não tem coluna de opções. Este contrato não adiciona uma. Para esta versão, um driver **SHOULD** usar um campo existente apenas quando seu significado for compatível com os leitores e ferramentas atuais. `domain` já tem um consumidor que o apresenta como indicação de nome de usuário, então um driver **MUST NOT** reutilizá-lo para outra coisa. Se um driver concreto precisar de um valor não secreto que nenhum campo existente possa carregar de forma compatível, a decisão sobre o campo de opções fica adiada para esse driver e exigiria uma revisão do armazenamento; ela não faz parte deste contrato.

### 3.7 Compatibilidade

O design escolhido não altera nenhum formato de documento, revisão do armazenamento ou capacidade. A tabela registra por quê, segundo as regras reais do repositório.

| Superfície | Alteração | Por quê |
| --- | --- | --- |
| Contêiner `.mad` | Nenhuma | A conexão está dentro do armazenamento; nenhum membro é adicionado ou removido |
| Revisão do armazenamento | Nenhuma para este contrato | Os campos já existem nas revisões 1 e 2; `RptqQuery.name` existe na revisão 3 para composições; os documentos de composição já gravam a revisão 4; documentos com definição MADQL moderna gravam a revisão 5 separadamente |
| Capacidade | Nenhuma | Os documentos de composição já declaram `query-composition` em `requirements.plist` (`MAD/Source/MADArchiveManager.m`); documentos MADQL modernos de revisão 5 também declaram `madql-definition` |
| Relatórios comuns | Nenhuma | A regra de leitura do SQLite é a do leitor distribuído, e um apelido não é exigido |

As regras de compatibilidade do armazenamento são a escada de versões em `MADStoreSchema` e a porta em `MADStore.openWithError:` (`MAD/Source/rptq/store/MADStore.m`): um leitor recusa um armazenamento mais novo que `MADStoreMaximumReadableVersion` antes de qualquer gravação e lê apenas as revisões que entende. Relatórios comuns permanecem na revisão 2; relatórios de composição permanecem na revisão 4; documentos com definição MADQL moderna gravam a revisão 5 e declaram `madql-definition` (junto com `query-composition` quando compostos). `query-composition` deixou de ser a única capacidade exigida possível. Um futuro apelido para relatórios comuns ou um valor não secreto específico de driver seria uma gravação de revisão 3 ou posterior, não parte deste contrato, e precisaria de sua própria decisão de compatibilidade. A chave de credenciais do Windows precisa incluir a instância do SQL Server, então uma entrada existente de uma instância nomeada é reinserida uma vez; isso é uma mudança do armazenamento em tempo de execução, não do formato do documento. A vinculação persistente é configuração fora do `.mad`; ela não adiciona nenhum campo ao documento. A vinculação pelo caminho do relatório depende da identidade de arquivo existente; um UUID de documento estável seria uma mudança de formato e não é necessário para este contrato.

## 4. Cenários de aceitação

| Cenário | Resultado esperado |
| --- | --- |
| Compartilhamento corporativo com usuários diferentes | O `.mad` do autor contém o driver e o endpoint, mas nenhum segredo. Cada destinatário o abre, recebe a pergunta e guarda sua própria credencial sob sua própria conta. Nenhum destinatário consegue ler a senha de outro. |
| Atualização autônoma com duas origens autenticadas independentemente | O operador provisiona cada origem uma vez com `mad credentials add`; o comando captura o endpoint do relatório. A atualização reutiliza as vinculações e libera cada credencial apenas quando o endpoint efetivo coincide. Duas origens no mesmo endpoint podem usar contas diferentes. |
| Arquivos SQLite com valores de campo legados | Um arquivo com `host` como caminho absoluto o usa enquanto ele existir; um arquivo apenas com `dbname` usa o arquivo irmão ou de Application Support com esse nome base; `server` é ignorado; `host` ganha de um `dbname` diferente quando ambos são absolutos e válidos. |
| Rotação de senha | O novo segredo substitui a credencial na mesma vinculação de relatório/consulta. O endpoint esperado não muda, e a próxima atualização tem êxito sem editar o `.mad`. |
| Endpoint alterado | O novo host, porta, banco de dados ou instância do SQL Server não coincide mais com o endpoint armazenado da vinculação. A atualização falha antes de conectar; reconfigurar captura o novo endpoint e um novo segredo. |
| Origem reconectada mantendo seu identificador de consulta | A vinculação da consulta 2 registra `accounting-prod`. O relatório é reconectado a `accounting-test`; a atualização calcula o novo endpoint, encontra a vinculação sob o caminho do relatório e a consulta 2, compara e falha antes de conectar. Reconfigurar a consulta 2 captura `accounting-test` e uma nova credencial. Renomear apenas a consulta não muda nenhum endpoint e continua tendo êxito. |
| Colisão e renomeação de apelido | Duas origens chamadas `Sales` continuam sendo atualizadas de forma independente porque as vinculações usam o caminho do relatório e os identificadores de consulta. Renomear uma muda apenas seu nome de exibição e não invalida sua vinculação. |

## 5. Decisões e pontos em aberto

1. **Busca legada de credenciais (decidida).** O resolvedor do macOS tenta o `connectionString` atual, depois `RptqDatabaseCredentals.key`, depois o identificador de driver isolado (`MADMacDocument.m:790`); §2.8 registra esse comportamento observado. Para a próxima versão, §3.3 retira os dois últimos: uma credencial só é liberada para um endpoint canônico verificado, e um usuário sem correspondência verificada recebe a pergunta uma vez e é salvo sob esse endpoint. Não resta nenhuma decisão do mantenedor.
2. **Um apelido para relatórios comuns (adiado).** A coluna `RptqQuery.name` só existe na revisão 3 do armazenamento, e os relatórios comuns são gravados na revisão 2. Se um apelido for exigido para um relatório de origem única, o escritor precisa aplicar a migração de composição ou adicionar uma nova revisão; este contrato não exige isso.
3. **Um provedor persistente para Linux (resolvido).** O provedor de Secret Service é incluído como componente opcional de compilação (`libsecret-1`, omitido com `-DMAD_WITH_LIBSECRET=OFF`) e nunca é necessário para a atualização headless. O arquivo de credenciais continua sendo o mecanismo autônomo recomendado.
4. **Vinculações estáveis a movimentos (adiado).** A vinculação por caminho falha fechada quando um relatório é movido. Um UUID de documento no `.mad` tornaria as vinculações estáveis a movimentos, mas é uma mudança de formato do documento; este contrato não a exige. A razão exata para revisar é uma implantação que não consiga manter estável o caminho do relatório.

## 6. Evidências

As observações acima foram verificadas em `2f77939d8161e55d711d6f6c1541f88221230db8` em `master`. Os principais símbolos são:

| Afirmação | Evidência |
| --- | --- |
| A identidade do driver é lida de `driverID` | `MAD/Source/rptq/RptqDatabaseCredentals+MADDatabaseConnection.m:16`; `MADAPI/Source/MADDatabaseDriverRegistry.h` |
| Os dois escritores de conexão | `MAD/Source/rptq/RptqDocument+Extras.m:376`; `MAD/Source/MADHeadlessDocument.m:462` |
| Ordem de resolução do SQLite | `MADSqlite3/Source/MADDatabaseConnectionSqlite3.m:96` |
| Precedência de credenciais de composição | `MAD/Source/MADOperationRefresh.m:593`; `CLI/Source/MADCLIServe.m:293` |
| Nomes do Keychain da Apple | `MADFoundation/Source/MADKeyChain.m:30`; `Mac/Source/MADMacDocument.m:766` |
| Nomes do Gerenciador de Credenciais do Windows | `Windows/App/Mad.Designer.Windows/Infrastructure/WindowsCredentialStore.cs:10`; `Windows/App/Mad.Designer.Windows/Models/ConnectionSpec.cs:60` |
| Revisões e compatibilidade do armazenamento | `MAD/Source/rptq/store/MADStoreSchema.m:13`; `MAD/Source/rptq/store/MADStore.m:112` |

Os fixtures de §2.6 foram extraídos com `bzip2 -dc | tar -xf -` após o cabeçalho `MADFILE` de 16 bytes e consultados com `sqlite3`; foi assim que as combinações de campos SQLite e as linhas de composição foram confirmadas. O comportamento também é fixado por `Mac/Tests/MADMacSmokeTest.m` (arquivos SQLite ausentes e de 0 byte, resolução de irmãos, reconexão), `Linux/Tests/RptqStoreContextTests.m` (ida e volta de `dbname`, origens recuperadas por nome), `Linux/Tests/MADDatabaseDriverDispatchTests.m` (despacho de driver por tipo) e `MAD/MADTests/MADReportExporterTests.m` (precedência por consulta e por conexão).

O aplicativo Windows e a pergunta do Keychain do iOS foram verificados apenas por inspeção do código-fonte; nenhum dos dois foi compilado ou executado para esta página. Nenhum servidor real foi usado. As verificações de documentação foram executadas separadamente, conforme registrado na alteração que adicionou esta página.

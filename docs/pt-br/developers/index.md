---
layout: default
title: Desenvolvedores
description: "Incorpore a engine MAD, use a CLI mad, adicione um driver ou um formato de exportação, compile a engine headless e entenda o formato .mad."
lang: pt-BR
---

# Desenvolvedores

MAD é uma engine de relatórios relacionais embarcada: um documento `.mad` portátil,
uma engine Objective-C própria e uma ferramenta de linha de comando `mad` que executa a mesma
engine de forma headless no Linux e no Windows e nativamente no macOS. Estas páginas são
organizadas pelo que você quer fazer.

**Vai contribuir?** Leia o
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
para os pré-requisitos, a linha de base verde e as frentes de primeira tarefa. **Um agente de IA?**
Comece pelo [`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md) e pelas
habilidades do repositório em [`.claude/skills/`](https://github.com/mthomason/MAD/tree/master/.claude/skills):
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) e
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md).

## Incorpore a engine

Uma aplicação que vincule o framework `MAD`, um driver de banco de dados (`MADMySQL`,
`MADPostgres`, `MADTdsClient` ou o driver SQLite em `MADSqlite3`), e
`MADSqlite3` para o cache local de linhas tem relatórios relacionais sem servidor no
meio. Abra um documento, atualize-o através da cadeia de operações compartilhada e
exporte-o através do registro de formatos:

```objc
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MADFoundation/MADOperationQueue.h>

NSError *error = nil;
id <MADDocumentDataProtocol> document =
	[MADHeadlessDocument documentWithContentsOfURL: url error: &error];
if (document == nil) { /* report error */ }

MADOperationQueue *queue = [[MADOperationQueue alloc] init];
queue.maxConcurrentOperationCount = 1;

MADOperationRefreshInitializeMainDataTable *initializeTable =
	[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
MADOperationRefreshInitialize *initialize =
	[[MADOperationRefreshInitialize alloc] initWithDocument: document];
MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];

[initialize addDependency: initializeTable];
[refresh addDependency: initializeTable];
[refresh addDependency: initialize];

[queue addOperation: initializeTable];
[queue addOperation: initialize];
[queue addOperation: refresh];

// The operations are asynchronous; turn the run loop until they finish, as the CLI does.
while (queue.operationCount > 0) {
	@autoreleasepool {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
}
if (refresh.errors.count > 0) { /* report refresh.errors.firstObject */ }

Class <MADReportExporting> exporterClass =
	[MADReportExporterRegistry exporterClassForFormat: @"html"];
id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
[exporter exportDocument: document
				   toURL: outURL
				 options: MADReportExportOptionsNone
				   error: &error];
```

Esse é o próprio caminho da CLI:
[`CLI/Source/MADCLIDocument.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/MADCLIDocument.m)
constrói exatamente esta cadeia, e
[`CLI/Source/Commands/MADCLIReportCommands.m`](https://github.com/mthomason/MAD/blob/master/CLI/Source/Commands/MADCLIReportCommands.m)
procura o exportador pelo nome em vez de nomear uma classe (`MADCLIExportCommand`). Um documento cuja fonte
precisa de credenciais adiciona uma operação que adota
`MADOperationHoldsCredentialsProtocol` como dependência da operação de atualização,
do mesmo modo que o `MADCLICredentialsOperation` da CLI. Um documento composto usa
`MADOperationRefreshComposed`; `+[MADOperationRefresh documentUsesComposedRefresh:]`
é o teste.

## Dirija a CLI

[A ferramenta de linha de comando `mad`](cli.html) é a mesma engine com verbos. O master
atual entrega a Etapa 2 e a Etapa 3C: descoberta e automação (`help`, `version`, `capabilities`,
`contract`, `completion`, `doctor`, `formats`, `locales`); MADQL (`run`/`check`/`plan`
e os aliases `madql`, persistência de documentos moderna candidato 2 na revisão 5 por meio de
`madql save`/`emit`/`apply` e `check --for-save`, parâmetros tipados em `refresh`/`export`
autônomos e de documento, e o limite restante de edição legado `MADQL 1;`); comandos de
relatório (`inspect`, `schema`, `describe`, `query`, `validate`, `refresh`, `result`,
`export`, `write`); a família `credentials`; autoria (`create`, `layout ...`,
`labels ...`, `sources ...`, `compose ...`, `diff`); `demo`; e o protocolo JSON `serve`.
A CLI compila nativamente no macOS (`./Mac/build.sh --cli`), no Linux (a imagem de runtime)
e no Windows (`mad.exe`). [O tutorial de primeira execução](../tutorials/cli-first-run.html)
percorre de `mad demo` a um join de duas fontes, uma atualização de relatório, uma exportação
fixada e um mapa de serviços.

A versão estável mais recente, `v0.8.0`, é anterior a essas adições de CLI das Etapas 1/2/3C
e ao MADQL; ela entrega a CLI original de oito comandos e o protocolo de composição do
`serve`. O registro de design, o status dos marcos, o trabalho restante da Etapa 3 (`job`,
`shell`, `mcp`) e os adaptadores de plataforma propostos estão em
[a interface de comando `mad` (registro de design)](cli-spec.html).

## Adicione um driver

Um driver de banco de dados são duas classes: uma subclasse de `MADDatabase` que retorna o
esquema e as linhas, e uma subclasse de `MADDatabaseConnection` que segue
`MADDatabaseDriver` e se registra em `MADDatabaseDriverRegistry` em `+load`, para que
a engine a construa por tipo sem um fork. O
[tutorial de criação de drivers](../tutorials/driver-authoring.html) percorre o primeiro
driver de ponta a ponta. As suítes ao vivo (`MADMySQLLiveTests`,
`MADTdsClientLiveTests`, `MADPostgresLiveTests`) são puladas quando nenhum servidor está
acessível, então as suítes dos frameworks permanecem verdes sem um.

## Adicione um formato de exportação

Um formato de exportação adota `MADReportExporting` e se registra em
`MADReportExporterRegistry` em `+load`; a CLI o pede pelo nome `--format`
e nada mais muda. O protocolo fornece o nome do formato,
a descrição, a extensão de arquivo, o requisito de caminho de saída e um portão `+isAvailable`
para maquinário que uma compilação pode não ter. [O guia da CLI](cli.html) registra a
costura de exportação (`MADReportExporterRegistry`).

## Adicione um elemento

Um elemento de documento é uma subclasse de `RptqDocumentElement` armazenada no store
portátil e produzida através de `RptqDocumentElementFactory`; a metade de renderização o desenha
como um `MADPrintPageElement`, e o designer precisa de uma view para ele. Adicionar um
toca o modelo de documento, o designer e o renderizador, então é uma tarefa
avançada, não uma primeira contribuição. Leia
[o design do objeto de dados](data-object.html) para saber onde o layout fica no
contrato, e [a arquitetura do MADDataTable](architecture/data-table.html) para saber
como as linhas chegam até ele.

## Compile e verifique

As suítes Apple rodam contra um caminho de dados derivados compartilhado (os frameworks
se referenciam através de `BUILT_PRODUCTS_DIR`); escolha um simulador por id de
dispositivo:

```sh
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=<device-udid>' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared
```

A engine headless tem suas próprias compilações:

* [Compilar a engine no Linux](build/linux.html) — `./Linux/build.sh`, a imagem Docker,
  os doze frameworks headless e suas suítes.
* [Compilar a engine no Windows](build/windows.html) — a cadeia de ferramentas fixada do Clang e do
  GNUstep e `Windows/Engine/build.ps1`.
* [Portabilidade e o aplicativo nativo para macOS](build/macos.html) — a auditoria dos
  frameworks e a arquitetura `AppKit`; `./Mac/build.sh --smoke-test`
  compila e faz o teste de fumaça do aplicativo.
* [A compilação de bibliotecas estáticas do Compressor](build/libraries.html) — as bibliotecas C
  de terceiros e como o Xcode as alcança.
* [O escritor de PDF headless](build/pdf.html) — Cairo, FreeType e exportação
  determinística.
* Os aplicativos: [MAD Designer para macOS](../macos.html) e
  [MAD Designer para Windows](../windows.html). Os READMEs do repositório trazem os
  detalhes de compilação e layout para [Linux](https://github.com/mthomason/MAD/blob/master/Linux/README.md),
  [macOS](https://github.com/mthomason/MAD/blob/master/Mac/README.md) e
  [Windows](https://github.com/mthomason/MAD/blob/master/Windows/README.md).

## Entenda o formato

* [A especificação do formato `.mad`](../README.html) — o que é um documento, o
  contêiner, o armazenamento, os riscos e o alvo normativo `v1`.
* [O objeto de dados](data-object.html) — a definição, o esquema e o
  conjunto de resultados de um relatório como um único contrato, e como a composição o concretiza.
* [Relatórios multifonte](multi-source.html) — relatórios como tabelas, drivers para
  qualquer coisa que retorne uma tabela, e a composição no mesmo documento.
* [Fontes de dados, conexões e credenciais](data-sources.html) — o que uma origem armazena,
  como cada driver a lê e de onde vêm as credenciais.
* [Colar SQL no designer de consultas](sql-entry.html) — o subconjunto suportado,
  o analisador e o caminho de aplicação.
* [MADQL](madql-spec.html) — os perfis implementados de consulta autônoma e de documentos na
  revisão 5: gramática, parâmetros tipados, persistência, emissão canônica, aplicação que
  preserva o layout e o limite restante de `MADQL 1;` legado; a versão estável `v0.8.0` é anterior
  ao MADQL.
* [A arquitetura do MADDataTable](architecture/data-table.html) — o
  cluster de classes da tabela de dados entre os frameworks.
* [A camada MADModel](architecture/model-layer.html) — o modelo de leitura do documento
  sobre as entidades `Rptq`.
* [MADArrayCaching](architecture/array-caching.html) — o array em disco
  do cache de renderização.
* [Relatórios de composição](../composition.html) e [a visão](../vision.html) —
  relatórios como fontes de dados componíveis, materializadas localmente.

## Contribua

MAD é um mantenedor e um processo de desenvolvimento aberto. As boas primeiras frentes são
uma correção de documentação, um teste que fixa um bug real, um exportador pequeno ou uma correção
delimitada em um driver existente; um novo driver ou elemento é avançado. Leia
[`CONTRIBUTING.md`](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md)
para os pré-requisitos, a regra do teste primeiro, o sign-off do DCO e o portão do Linux
quando uma fonte headless muda, procure o rótulo
[`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
e pergunte nas [Discussões](https://github.com/mthomason/MAD/discussions).
[Repositórios satélite](satellites.html) registra como o `mad-action` e a
imagem de contêiner são publicados a partir deste repositório.

## Para agentes

Um agente de IA deve começar pelo
[`AGENTS.md`](https://github.com/mthomason/MAD/blob/master/AGENTS.md), o mapa do repositório e o portão de aprovação. Suas habilidades são
[`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md),
que encaminha uma mudança para a verificação mais barata que pode passar ou falhar por causa dela;
[`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md),
que porta um arquivo-fonte para a engine headless;
[`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md),
que protege o desempenho medido;
[`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md),
que cobre o ciclo de vida de PR e evidências; e
[`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md),
que mantém a documentação, a localização e os registros. As primeiras tarefas são as mesmas
frentes humanas: uma correção de documentação, um teste que fixa um bug ou um pequeno
exportador.

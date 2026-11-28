[English](../README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | **Português (Brasil)** | [Deutsch](README_de.md) | [Español](README_es.md)

> **Uma nota do autor sobre programação agêntica e LLMs** — [Leia aqui](Note%20from%20Author%20on%20Agentic%20Programming%20and%20LLMs_pt-BR.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="Ícone do MAD Designer" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

**Um formato aberto e uma engine embarcável para relatórios relacionais — onde cada relatório é um grafo de consulta portável, uma tabela SQLite materializada e um layout paramétrico, e um relatório de composição une vários relatórios de bancos de dados diferentes em um único documento.**

O MAD é uma plataforma de relatórios relacionais construída do zero em Objective-C para consultas ad hoc, geração de relatórios e design: os aplicativos **MAD Designer** e **MAD Viewer** para iOS, macOS nativo (`AppKit`) e Windows nativo (WPF); a **CLI `mad` e a engine headless** que rodam em Linux e macOS; e a **especificação aberta `.mad`**.

Um arquivo `.mad` armazena toda a definição de um relatório — o snapshot do esquema do banco de dados, o grafo de consulta relacional (tabelas, joins, predicados, agrupamentos) e a árvore de layout em bandas — em um único arquivo com menos de 100 KB, claramente separado dos dados que ele exibe. Um relatório é um arquivo executável, não um servidor: qualquer runtime que entenda `.mad` pode inspecionar o esquema, compilar SQL determinístico para o banco de dados de destino, materializar o conjunto de resultados em uma tabela SQLite local e renderizá-lo em views nativas AppKit/UIKit, HTML paginado, PDF, CSV ou JSON.

Um **Relatório de Composição** estende esse modelo entre bancos de dados. O documento contém um grafo de relatórios completos — um **Resultado** mais suas **fontes** — e une suas tabelas materializadas no SQLite local. Cada fonte mantém sua própria conexão de banco de dados, consulta, layout e dados. Um único arquivo `.mad` portátil pode abranger MySQL, PostgreSQL, SQL Server e SQLite sem um servidor de federação no meio do caminho.

O repositório é um projeto único e autocontido: os aplicativos para iPad/iPhone, o aplicativo desktop nativo para macOS (`AppKit`) (`Mac/`), o aplicativo nativo para Windows (WPF) (`Windows/`), quatorze frameworks (doze multiplataforma para iOS, Simulador do iOS e macOS nativo; doze headless no Linux), o build e a suíte de testes headless para Linux (130 suítes, 1.313 testes), a ferramenta de linha de comando `mad` e o sistema de build (`Compressor`) que compila as bibliotecas C de terceiros a partir de códigos-fonte com versões fixadas. O código é publicado sob a licença MIT; o formato `.mad` é uma especificação aberta (consulte [`docs/`](../docs/pt-br/)), embora os nomes do projeto e a arte visual dos aplicativos não façam parte da concessão da licença (consulte [`NOTICE`](../NOTICE)).

## Estrutura do repositório

Este é o layout atual, e nada foi movido. As entradas de nível superior se agrupam por função:

* **Aplicativos** — `MADDesigner/` (o app iOS e seus alvos), `Mac/` (o app nativo `AppKit`), `Windows/` (o app nativo WPF).
* **Frameworks** — os quatorze diretórios `MAD*`: `MADFoundation`, `MADAPI`, `MAD`, `MADCocoaExtensions`, `MADDataStructures`, `MADFileManager`, `MADExplorer`, `MADMySQL`, `MADTdsClient`, `MADPostgres`, `MADSqlite3`, `MADTds`, `MADBarcodes` e `MADFeedback`.
* **Motor headless** — `Linux/`, `CLI/` e `Windows/Engine/`.
* **Build e bibliotecas incorporadas** — `Compressor/` e `ThirdParty/`.
* **Amostras, recursos e dados** — `Samples/`, `StaticResources/` e `TestDatabase/`.
* **Ferramentas e satélites** — `scripts/`, `satellites/` e `Scrimpter/`.
* **Workspaces** — `Reports.xcworkspace` e `Scrimpter.xcworkspace`.
* **Documentação** — `docs/` (a especificação, os guias e os registros internos) e `translations/` (os documentos raiz traduzidos).

> **Novidade na 0.8: Relatórios de Composição.** Combine relatórios existentes em um único documento no macOS e no Windows; cada fonte mantém seu layout e seus dados. Consulte [o guia de composição](../docs/pt-br/composition.md) e os [relatórios de exemplo](../Samples/README.md). A composição está incluída no download 0.8.0 publicado abaixo.

> **Experimente o MAD Designer no macOS (macOS 12.0+, Apple Silicon) — publicado 0.8.0:**
> * **Homebrew:** `brew install --cask mthomason/tap/mad-designer`
> * **Download Direto:** [**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) | [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip) *(para downloads diretos, execute `xattr -cr "/Applications/MAD Designer.app"` uma vez após copiar para `/Applications`)*
> * **Versão:** app 0.8.0 / motor 9.1 (r5164).

> **Experimente o MAD Designer no Windows (Windows 10 1903+, Windows 11, 64 bits) — publicado 0.8.0:**
> * **Download direto:** [**MAD-Designer-Windows-0.8.0.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip) *(não assinado: o Windows SmartScreen avisará — escolha Mais informações → Executar assim mesmo; veja o [guia do Windows](../docs/pt-br/windows.md))*
> * **Versão:** app 0.8.0 / motor 9.1 (r5164) · **Não é necessário instalar o .NET** (autocontido).

## Por que o MAD

Hoje, qualquer desenvolvedor pode pedir a um LLM para gerar um script SQL avulso e uma tabela em React em dez minutos. Seis meses depois, a organização tem quarenta miniaplicativos sob medida, quarenta definições incompatíveis de um `INNER JOIN` entre `customers` e `invoices`, credenciais de banco de dados hardcoded, cálculos de agregação alucinados e zero interoperabilidade entre dispositivos móveis, desktop, pipelines de CI e parceiros externos.

O MAD resolve o problema de relatórios no **nível do formato e da engine**:

* **Interoperabilidade através de um contrato compartilhado.** Em vez de espalhar SQL ad hoc e código de integração de interface em scripts isolados, um documento `.mad` empacota o contrato de esquema, a AST da consulta e o layout de apresentação em um único artefato inspecionável, comparável via diff e versionável. O mesmo arquivo abre nativamente no macOS, no Windows e no iPad, roda em modo headless em um contêiner Docker Linux, executa no GitHub Actions ou pode ser embarcado dentro de outro aplicativo — produzindo SQL e exportações idênticos byte a byte entre Apple, Windows e Linux.
* **SQL determinístico e cálculos locais em duas passagens.** Nem o usuário final nem um modelo de IA precisam escrever manualmente SQL específico de dialeto ou calcular totais no código da aplicação. A engine valida o grafo de consulta contra o snapshot de esquema do documento, compila SQL determinístico para o driver de protocolo, busca o conjunto de resultados uma única vez para um cache local de linhas em SQLite (`MADDataTableFast`) e calcula agrupamentos, chaves de ordenação e agregações de cabeçalho/rodapé localmente em duas passagens.
* **Composição sem um servidor de federação.** Um Relatório de Composição materializa cada fonte em seu próprio banco de dados e depois une as tabelas materializadas localmente no SQLite. Não há servidor central a implantar, nem armazém de dados compartilhado a popular, nem um segundo dialeto SQL a manter: cada fonte entende seus próprios dados, e o MAD entende as tabelas resultantes. Uma fonte é um relatório completo — consulta, layout e linhas —, não uma tabela despojada de seu design.
* **Desenvolvido do zero, não remendado.** O gerador de SQL, o parser de SQL, a engine de tabelas de dados, o store portável, o modelo de layout e o renderizador de páginas são código próprio em Objective-C distribuído em quatorze frameworks. O código de terceiros limita-se estritamente ao protocolo de comunicação — MariaDB Connector/C, FreeTDS, `libpq` e SQLite — além de `libarchive`/`bzip2` e `zint` para códigos de barras. Nenhum SDK proprietário de relatórios está sendo revendido.
* **Mobile-first significa orçamento de memória controlado.** Como o conjunto de resultados é materializado em uma tabela SQLite indexada em disco e as páginas são formatadas em um cache indexado pela geometria da página, um celular ou um pequeno contêiner consegue paginar e agregar relatórios de centenas de milhares de linhas sem manter todo o conjunto de dados na RAM.

A documentação técnica e a especificação do formato também estão disponíveis em <https://docs.everydayapps.com>.

## Relatórios de Composição

Um **Relatório de Composição** combina outros relatórios em um único documento `.mad`. Os relatórios que você traz são **fontes**; o relatório padrão do documento é o **Resultado**, que une as tabelas de resultados das fontes em um novo relatório próprio.


* **Todo membro é um relatório.** Uma fonte é importada com sua definição de consulta, seu próprio layout de relatório e seus dados. Selecioná-la no seletor **Report** da barra de ferramentas (macOS) ou no painel **Composition** e no seletor **Component** (Windows) alterna os workspaces MAD Query, MAD Designer e MAD Viewer juntos. Uma fonte sem layout continua sendo um relatório de linhas: o Viewer mostra uma grade, e o Designer oferece criar seu layout.
* **Unir entre bancos de dados.** Cada fonte executa contra seu próprio banco de dados com suas próprias credenciais. O Resultado une as tabelas materializadas localmente no SQLite — MySQL, PostgreSQL, SQL Server e SQLite em um único documento.
* **As credenciais ficam fora do documento.** A atualização pede uma senha por fonte, com os detalhes de conexão já preenchidos. As senhas ficam no Keychain, na sessão ou no armazenamento de credenciais da plataforma — nunca no `.mad`.
* **Portátil como uma unidade.** A definição, o layout de cada fonte e as referências de conexão vivem no único arquivo `.mad`. As linhas e os caches de páginas permanecem no armazenamento complementar ao lado dele.

A composição é entregue no MAD Designer para **macOS** e **Windows** 0.8. O aplicativo para iOS ainda não cria composições. Leia [o guia de composição](../docs/pt-br/composition.md) para o modelo, o fluxo de trabalho e os limites atuais.

## Veja em ação

**[MAD Designer para macOS](../docs/pt-br/macos.md)** — o aplicativo desktop nativo em `AppKit` (`Mac/`), mostrando o canvas visual de relacionamentos do **MAD Query** e o workspace de layout em bandas do **MAD Designer**:

![Workspace MAD Query no aplicativo nativo para macOS](../docs/assets/macos-native-mad-query-pt-BR.webp)

![Workspace MAD Designer no aplicativo nativo para macOS](../docs/assets/macos-native-mad-designer-pt-BR.webp)

**MAD Designer para iOS**, da escolha de uma fonte de dados até a leitura do relatório finalizado no MAD Viewer (28 segundos; [vídeo](https://docs.everydayapps.com/assets/app-preview.mp4)):

[![Prévia do aplicativo MAD Designer](../docs/assets/app-preview-poster.png)](https://docs.everydayapps.com/assets/app-preview.mp4)

**A mesma engine rodando em modo headless no Linux**: `inspect`, `schema`, `query`, `refresh` e `export` através da CLI `mad`, sem servidor de relatórios:

![A CLI mad inspecionando, consultando, atualizando e exportando um documento .mad](../docs/assets/mad-cli-demo.gif)

O [relatório exportado](https://docs.everydayapps.com/assets/london.html) da gravação é HTML puro, podendo ser aberto em qualquer navegador.

## Relatórios de exemplo

[`Samples/Reports`](../Samples/Reports) contém documentos `.mad` executáveis para os aplicativos de desktop:

* **Chinook-Standard.mad** — uma tabela, cabeçalhos de coluna, uma banda de detalhe, um relatório de várias páginas.
* **Chinook-Grouped.mad** — um agrupamento de consulta com bandas de cabeçalho e rodapé de grupo.
* **Chinook-Composition.mad** — duas fontes SQLite (uma com seu próprio layout, outra sem) unidas em um Resultado.
* **Composition-MySQL-PostgreSQL-SQLServer.mad** — uma tabela de cada um de MySQL, PostgreSQL e SQL Server, unidas por `demo_id`.
* **PostgreSQL-Chinook.mad** — uma conexão de servidor sem senha armazenada; a primeira atualização a solicita.

Os exemplos SQLite precisam apenas do `chinook.sqlite3` incluído. O exemplo entre bancos de dados precisa dos três servidores de teste ativos; um único script idempotente os levanta e popula a tabela de demonstração:

```sh
./Samples/setup-databases.sh up
```

No Windows PowerShell:

```powershell
.\Samples\setup-databases.ps1 -Action up
```

Consulte [o guia de exemplos](../Samples/README.md) para o passo a passo da primeira execução, os prompts de senha por fonte e como os exemplos são gerados e verificados.

## Localização

Os aplicativos para iOS, macOS e Windows estão totalmente localizados em **inglês, alemão, espanhol, japonês, português do Brasil e chinês simplificado**. A interface segue o idioma do sistema, e a documentação está traduzida para os mesmos idiomas. Nomes de marcas e produtos, identificadores SQL, nomes de bancos de dados e fontes, e textos de licença permanecem em inglês por design. As traduções são assistidas por máquina; correções são bem-vindas no [rastreador de problemas](https://github.com/mthomason/MAD/issues).

## Privacidade

O MAD respeita sua privacidade. Os aplicativos não contêm código de análise, telemetria ou rastreamento e não gravam nem copiam seus arquivos. As únicas conexões de rede são as conexões de banco de dados que você configura; os dados do relatório permanecem no cache SQLite local e nos arquivos complementares do documento.

No macOS, o aplicativo pode solicitar acesso a **Documentos**, **Mesa**, **Downloads** ou outra pasta. Esse pedido vem do painel de abertura padrão do macOS usado para escolher um relatório `.mad` (ou um arquivo de banco de dados SQLite): o macOS concede acesso à pasta para que o painel mostre seu conteúdo, e o aplicativo lê apenas o arquivo selecionado. Esse é o comportamento padrão dos aplicativos para macOS — o MAD não está verificando, gravando, copiando nem rastreando nada.

## Por dentro do Formato `.mad`

Um arquivo `.mad` não é uma impressão estática como um PDF, nem um dump de linhas de dados. Ele é um **programa declarativo** que transforma uma conexão de banco de dados em uma tabela tipada e uma visualização formatada.

A arquitetura divide um relatório entre **a definição portável** (dentro do arquivo `.mad`, tipicamente de 15 a 80 KB) e **os caches complementares derivados** (gerados localmente ao atualizar e descartáveis a qualquer momento):

| Camada | Arquivo / Membro | Formato | Papel |
|---|---|---|---|
| **1. Contêiner** | `<Name>.mad` | Cabeçalho v1 `MADFILE\0` de 16 bytes + arquivo tar bzip2 `pax restricted` | Arquivo externo identificável pelo conteúdo (compatível com `tar xjf` na v0; cabeçalho + tar bzip2 na v1). |
| **2. Store de Definição** | `StoreContent/analyitics` | SQLite portável (`MADStoreSchema`, versionado via `PRAGMA user_version`) | Armazena o grafo de objetos `Rptq*`: o snapshot do esquema do banco de dados importado, o grafo de consulta (tabelas, aliases, joins, predicados, agrupamentos e `sqlSourceText` opcional) e a árvore de layout em bandas de seções/elementos. Zero dependências de Core Data ou da Apple. |
| **3. Metadados e Prévia** | `meta.plist`, `AdditionalContent/` | XML Property List + `thumbnail@2x.png` opcional | Metadados do gerador, versão do formato e pré-visualização opcional do documento. |
| **4. Tabela Materializada** *(complementar)* | `<hash>.maddb` + `<hash>.mdcache` | Banco SQLite de linhas (`t<tag>`) + plist de esquema de colunas (`MADDataColumn`) | **A saída do relatório como uma tabela de banco de dados.** Mantém as linhas buscadas, índices de chaves de grupo e metadados de tipos de coluna para que agregações em duas passagens (`SUM`, `COUNT`, `AVG`, `MIN`, `MAX`), ordenação e nova renderização nunca precisem consultar novamente o banco de dados remoto. |
| **5. Cache de Páginas** *(complementar)* | `<hash>{ih,lh}{w,h}.madac` | Bancos SQLite de índice (`ih`) e layout (`lh`) indexados pela geometria da página | Quebras de página e quadros de elementos pré-calculados para um viewport alvo (por exemplo, `{612, 792}` US Letter), mantendo a rolagem e a exportação instantâneas. |

Um Relatório de Composição grava o mesmo contêiner e store com um acréscimo: o store registra a raiz do grafo de consulta (`rootQuery`), as tabelas de origem de cada consulta e as seções de layout próprias de cada consulta. Um documento composto declara a capacidade necessária `query-composition` e um cabeçalho de contêiner `1.1`; um relatório comum permanece `1.0`. A especificação completa — layout do contêiner, tabelas do store, esquemas dos arquivos complementares, peculiaridades conhecidas (incluindo por que o nome interno do arquivo de store é historicamente grafado como `analyitics` por compatibilidade retroativa) e verificação de digests multiplataforma — está documentada capítulo a capítulo em [`docs/`](../docs/pt-br/).

## Para Onde o MAD Está Indo

A composição no mesmo documento está construída. A direção agora a estende, e também o restante da arquitetura:

1. **Composição entre documentos e uma identidade estável de objeto de dados.**
   Um Relatório de Composição já endereça a tabela materializada de cada fonte dentro de seu próprio documento. O próximo passo é uma identidade estável para a saída de um relatório *entre* documentos, para que um `.mad` possa referenciar o relatório de outro `.mad` com identidade de documento, resolução de caminho, dados ao vivo versus fixados e uma política de credenciais. O [design do objeto de dados](../docs/developers/data-object.md) registra o modelo e o que é preciso para formalizá-lo.
2. **Além do paradigma do papel: visualizações nativas interativas de dados.**
   O layout de página em bandas nasceu da impressão. No MAD, a paginação em papel é uma visualização sobre o objeto de dados do documento; o mesmo layout e a mesma tabela `.maddb` local podem alimentar tabelas interativas, exploradores de dados e visualizações nativas. Projete uma vez, renderize como papel paginado ou como interface nativa interativa.
3. **Conversão de arquivos legados do Crystal Reports (`.rpt`) e relatórios corporativos para `.mad`.**
   Milhares de empresas ainda estão presas a décadas de arquivos do Crystal Reports que ninguém quer reescrever à mão. Como o MAD compartilha o DNA clássico de seções em bandas e grafo de consulta relacional do Crystal Reports — mas armazenando tudo em um formato SQLite-in-tar aberto e inspecionável —, o MAD está construindo importadores para converter definições legadas diretamente em arquivos `.mad` abertos.
4. **Documentos escritos por IA.**
   Um modelo poderia propor um documento MAD real e editável — descobrir fontes e metadados de esquema, escolher tabelas e campos, construir grafos de consulta e layouts, e submeter o resultado à engine para validação e execução — em vez de gerar uma resposta pontual. O documento permanece inspecionável, editável e independente do modelo.

Consulte [`docs/vision.md`](../docs/pt-br/vision.md), [`docs/developers/data-object.md`](../docs/developers/data-object.md) e [`docs/project/registers/TODO.md`](../docs/project/registers/TODO.md).

## Experimente

A engine headless executa a CLI `mad` em Docker. Baixe a imagem publicada e inspecione um dos documentos de exemplo incluídos no repositório:

```sh
docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro ghcr.io/mthomason/mad \
    mad inspect /docs/London.portable.mad
```

Todos os comandos funcionam da mesma maneira — `schema`, `query`, `refresh`, `export` (fac-símile HTML paginado e `html-flow` refluível, texto puro, CSV, contrato de dados JSON e `json-report`; PDF roda nativamente em plataformas Apple e é adiado no Linux por decisão de projeto):

```sh
docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro ghcr.io/mthomason/mad \
    mad refresh /docs/Music.portable.mad
docker run --rm -v "$PWD/CLI/Fixtures":/docs:ro -v "$PWD/out":/out ghcr.io/mthomason/mad \
    mad export /docs/London.portable.mad --format html --out /out/london.html
```

As tags publicadas são `latest` e o SHA curto do commit, compiladas para `linux/amd64` pelo workflow de publicação a cada push na `master`. Em Macs com Apple Silicon, adicione `--platform linux/amd64` — o Docker Desktop executa a tag sob emulação e, sem a flag, o pull falha (`no matching manifest`). Para construir uma imagem `arm64` nativa localmente (`mad-cli:latest`) e executar toda a suíte de verificação multiplataforma, basta um comando:

```sh
./Linux/build.sh --verify                 # build the toolchain and run the checks (~20 min first time)
```

Os documentos de exemplo atualizam seus dados contra o banco de dados de exemplo Sqlite3 incluído dentro da imagem; as fixtures de MySQL, SQL Server e PostgreSQL esperam os servidores de teste descritos em [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md). Um documento composto atualiza cada fonte e exporta o relatório selecionado; o `mad` resolve a credencial de cada fonte a partir do keychain, com `--credentials` como alternativa.

## Em CI

A GitHub Action [mad-action](https://github.com/mthomason/mad-action) executa um arquivo `.mad` versionado dentro de um workflow e envia sua exportação como artefato:

```yaml
- uses: mthomason/mad-action@v1
  with:
    command: export
    document: reports/sales.mad
```

Ela executa a imagem publicada, portanto a Action e a CLI são exatamente a mesma engine. A Action é gerada a partir de [`satellites/mad-action/`](../satellites/mad-action/) neste repositório; [`docs/developers/satellites.md`](../docs/developers/satellites.md) documenta como o repositório satélite é mantido atualizado.

## Drivers de banco de dados

O MAD comunica-se com bancos de dados por meio de subclasses de `MADDatabase`. Quatro drivers são distribuídos hoje:

* **MySQL / MariaDB** — `MADMySQL`, sobre MariaDB Connector/C;
* **SQL Server** — `MADTdsClient`, sobre FreeTDS;
* **PostgreSQL** — `MADPostgres`, sobre `libpq`;
* **SQLite** — `MADSqlite3`, para documentos de exemplo, bancos de dados locais e tabelas internas de materialização.

Um driver é um framework que cria uma subclasse de `MADDatabase` e se registra em `MADDatabaseDriverRegistry` — o designer de consultas e a engine nunca enxergam o protocolo de rede. Escrever um novo driver é a primeira contribuição recomendada (veja o tutorial de criação de drivers em [`docs/tutorials/driver-authoring.md`](../docs/pt-br/tutorials/driver-authoring.md)). O ponto de extensão é real: os usuários podem construir uma consulta visualmente ou colar SQL (`MADSQLParser`), a engine gera a instrução específica do dialeto e o driver só precisa executá-la e transmitir as linhas para `id<MADDataTableWriting>`.

## Embarcando a engine

Doze dos quatorze frameworks não dependem de UIKit e compilam em modo headless. A CLI `mad` mostrada acima é essa mesma engine vestindo uma interface de linha de comando: o conjunto de comandos — `inspect`, `schema`, `query`, `refresh`, `export`, `write`, e o protocolo JSON `serve` — é a superfície de incorporação, e uma aplicação que vincule `MAD`, um framework de driver e `MADSqlite3` passa a contar com relatórios relacionais completos sem nenhum servidor no meio do caminho. Drivers e formatos de exportação (`<MADReportExporting>` / `MADReportExporterRegistry`) registram-se automaticamente, de modo que adicionar uma fonte de dados ou um formato de saída exige apenas criar uma subclasse, e não manter um fork.

Um documento composto é mais um caso da mesma superfície: `MADOperationRefreshComposed` percorre o grafo, cada nó materializa sua própria tabela, e o resultado do relatório selecionado é o que a CLI, os aplicativos e os exportadores leem.

## Aplicativo nativo para macOS

O aplicativo desktop nativo para macOS ([`docs/macos.md`](../docs/pt-br/macos.md), [`Mac/`](../Mac/)) é construído diretamente com `AppKit` (SDK `macosx`, `MACOSX_DEPLOYMENT_TARGET = 12.0`) sobre os doze frameworks MAD multiplataforma e as dez bibliotecas C estáticas universais (`arm64` + `x86_64`) compiladas pelo `Compressor`:

* **Arquitetura `NSDocument` nativa (`MADMacDocument` / `MADMacDocumentController`):** Abre e salva arquivos `.mad` nativamente a partir do Finder ou do painel padrão de abertura (com um botão integrado **New Document**), migra automaticamente arquivos `.mad` legados do Core Data via `MADStoreConverter` e integra `MADDesignerLayout` diretamente com `NSDocument.undoManager` (`Cmd+Z` / `Cmd+Shift+Z`).
* **Assistente de Conexão de Banco de Dados e Importação de Esquema (`MADMacConnectionWindowController`):** Conecta-se a **SQLite**, **MySQL / MariaDB**, **Microsoft SQL Server** ou **PostgreSQL**, verifica a conectividade, armazena credenciais nas Chaves do macOS (`MADKeyChain`) e importa esquemas de tabelas e colunas para um novo documento `.mad`.
* **Relatórios de Composição:** Um seletor **Report** na barra de ferramentas alterna cada workspace entre o Resultado e suas fontes; o Designer edita as bandas e a lista de campos do relatório selecionado; o Viewer renderiza suas próprias páginas ou, para uma fonte sem layout, suas linhas em cache como uma grade. **File ▸ New Composition…**, **Import Report…** e **Convert to Composition…** criam o grafo, e a atualização solicita uma vez por fonte que exige credencial. Consulte [o guia de composição](../docs/pt-br/composition.md).
* **Três workspaces integrados** (`Cmd+1`, `Cmd+2`, `Cmd+3`):
  1. **MAD Query (`MADMacQueryViewController`):** Alterna entre o **Query Designer** interativo (cartões de tabelas arrastáveis, conectores de join em curvas de Bézier com badges clicáveis de tipo de join, popovers de filtro `WHERE` e `GROUP BY`) e o editor **SQL Query** (`MADSQLParser` + `MADSQLQueryCompiler`).
  2. **MAD Designer (`MADMacDesignerViewController`):** Visualização dividida em três painéis com **Page & Section Minimap** interativo, outline **Report Bands**, origem de arrasto pesquisável de campos de consulta, canvas de design com zoom e réguas (`MADMacDesignerCanvasView`) com arrastar e soltar entre seções e guias inteligentes de alinhamento, além de um **Page & Element Inspector** de cartão duplo.
  3. **MAD Viewer (`MADMacViewerViewController`):** Atualização de dados ao vivo (`Cmd+R`), repaginação instantânea por **Page Size** (`US Letter`, `Legal`, `Tabloid`, `A3`, `A4`, `A5`, `B4`, `B5`, `JIS B4`, `JIS B5`), pré-visualização emoldurada em `PDFView`, impressão nativa com `NSPrintOperation` (`Cmd+P`) e exportação (`Cmd+E`) para **PDF**, **HTML**, **HTML Flow**, **CSV**, **JSON**, **JSON Full Report** e **Plain Text**.

Consulte [`docs/macos.md`](../docs/pt-br/macos.md) para o guia completo e [`docs/developers/build/macos.md`](../docs/developers/build/macos.md) para a auditoria de portabilidade multiplataforma.

## Aplicativo nativo para Windows

O aplicativo nativo para Windows ([`docs/windows.md`](../docs/pt-br/windows.md), [`Windows/`](../Windows/)) é um aplicativo WPF sobre .NET 10 rodando sobre a mesma engine Objective-C própria (`mad.exe`), de modo que seus documentos são compatíveis com macOS, iOS, a CLI e o `mad-action`:

* **Três workspaces:** o canvas visual de consultas e o editor SQL, o Designer em bandas com minimapa, outline, lista de campos e inspetor, e o Viewer com paginação exata e exportação para PDF, HTML, HTML Flow, CSV, JSON, JSON Full Report e Texto simples.
* **Relatórios de Composição:** Um painel **Composition** acoplado mostra o Resultado e suas fontes como um grafo; seus cartões e o seletor **Component** da barra de ferramentas compartilham uma seleção entre todos os três workspaces. Cada fonte mantém sua própria consulta, layout e linhas, e uma fonte sem layout é renderizada como uma grade de linhas. **File ▸ New Composition…**, **Import…** e **Convert to Composition** criam o grafo.
* **Empacotamento:** `Windows/package.ps1` compila o zip de versão não assinado e autocontido e o ativo do motor para CI; o próprio motor é compilado por `Windows/Engine/build.ps1` na cadeia de ferramentas fixada.

Consulte [`docs/windows.md`](../docs/pt-br/windows.md) para o guia de instalação e [`docs/developers/build/windows.md`](../docs/developers/build/windows.md) para o registro de compilação.

## Compilação e testes

O workspace (`Reports.xcworkspace`) compila os quatorze frameworks, os aplicativos iOS e o aplicativo nativo para macOS (`MAD Designer Mac`).

### macOS nativo

Compile, execute a suíte ponta a ponta de smoke tests e empacote os artefatos de release `.zip` e `.dmg` a partir da raiz do repositório:

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

Você também pode compilar e depurar interativamente no Xcode usando o esquema compartilhado **`MAD Designer Mac`**, ou executar a suíte de testes unitários de qualquer framework nativamente no macOS:

```sh
xcodebuild test -workspace Reports.xcworkspace -scheme MAD \
	-destination 'platform=macOS,arch=arm64' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-cozeiyczmvgrbeapplwfuygymqci
```

### Simulador do iOS

Execute a suíte de testes de um framework no Simulador do iOS:

```sh
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
	-destination 'platform=iOS Simulator,id=94952340-7629-4EBB-BBD3-6FEE068793B8' \
	-derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-cozeiyczmvgrbeapplwfuygymqci
```

(`MADMySQL`, `MADTdsClient` e `MADPostgres` também possuem suítes de testes live que se comunicam com um servidor de banco de dados real e são puladas quando o servidor não está acessível — consulte [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md).)

### Linux (Engine Headless e CLI)

A engine headless é verificada da mesma forma no Linux. A partir da raiz do repositório, com o Docker instalado:

```sh
./Linux/build.sh       # build the toolchain image, compile the twelve frameworks, run the suites
```

Isso executa 130 suítes e 1.313 testes dentro do contêiner, e `--verify` adiciona as verificações ponta a ponta da CLI contra as fixtures versionadas e seus digests fixados. Consulte [`Linux/README.md`](../Linux/README_pt-BR.md) para detalhes sobre a imagem, as versões fixadas e as divergências do GNUstep encontradas durante o porte.

### Windows (Aplicativo WPF e Engine)

A engine nativa é compilada em uma estação de trabalho Windows elevada — Clang 20.1.8, MSVC do Visual Studio, NASM, Strawberry Perl, Meson, Python e GNUstep compilado a partir do código-fonte em `C:\GNUstep` — e o aplicativo WPF com o SDK do .NET fixado em `Windows/global.json`:

```powershell
pwsh -File .\Windows\Engine\build.ps1 -SkipToolchain   # rebuild after the toolchain exists
dotnet test Windows\App\Mad.Designer.Windows.slnx      # both .NET suites, against the built engine
pwsh -File .\Windows\package.ps1                      # the unsigned release zip and the CI engine asset
```

A CI não recompila a engine (ela precisa da cadeia de ferramentas daquela estação de trabalho): [`windows.yml`](../.github/workflows/windows.yml) baixa um ativo de motor pré-compilado e executa as duas suítes. Consulte [`docs/windows.md`](../docs/pt-br/windows.md) para o guia de instalação e [`docs/developers/build/windows.md`](../docs/developers/build/windows.md) para o registro de compilação.

### Bancos de dados de exemplo

A composição entre bancos de dados dos exemplos usa os três servidores de teste fixados. Inicie-os e popule a tabela de demonstração com um único script:

```sh
./Samples/setup-databases.sh up       # macOS, Linux, Git Bash
.\Samples\setup-databases.ps1 -Action up   # Windows PowerShell
```

Os contêineres e suas credenciais públicas de teste estão documentados em [`TestDatabase/README.md`](../TestDatabase/README.md) e [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md).

## Apoie o projeto

O MAD é software livre e continuará sendo livre. Um único mantenedor cuida do projeto: os documentos de arquitetura, a matriz de testes multiplataforma e o desenvolvimento assistido por agentes consomem tempo real e tokens de API. Se o MAD economiza tempo da sua equipe, veja como retribuir — e muito obrigado de qualquer forma:

* **[Patrocine o mantenedor](https://github.com/sponsors/mthomason)** — contribuição única ou mensal via GitHub Sponsors.
* **Envie créditos de API.** O projeto é desenvolvido com agentes de IA; créditos da OpenAI, Anthropic ou de tokens de agentes são revertidos diretamente para o trabalho no projeto. Entre em contato pela página de patrocínio ou por uma issue.
* **[Contribua](CONTRIBUTING_pt-BR.md).** Um driver de banco de dados, um elemento de documento, um formato de exportação, um importador legado ou uma correção — os pontos de extensão foram feitos para isso.

## Licença

MIT — consulte [`LICENSE`](../LICENSE). A licença cobre o software; os nomes "MAD", "MAD Designer" e "MAD Viewer", os ícones dos aplicativos e demais artes visuais dos produtos, bem como a mídia de pré-visualização do aplicativo pertencem ao autor e estão excluídos da licença (consulte [`NOTICE`](../NOTICE)). Cada componente de terceiros, sua respectiva licença e as obrigações associadas à sua distribuição estão registrados em [`docs/project/THIRD_PARTY_LICENSES.md`](../docs/project/THIRD_PARTY_LICENSES.md).

## Conformidade de exportação

Os drivers MySQL, FreeTDS e PostgreSQL utilizam OpenSSL/TLS; nenhuma criptografia proprietária ou customizada é implementada. Pelas diretrizes de conformidade de exportação da Apple, trata-se de criptografia isenta, e o aplicativo define `ITSAppUsesNonExemptEncryption = NO`.

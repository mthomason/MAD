[English](README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | **Português (Brasil)** | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="Ícone do MAD Designer" width="44" height="44" align="absmiddle" /></a> Mac — o aplicativo nativo para macOS (`AppKit`)

`Mac/` contém o frontend nativo para macOS (`AppKit`, SDK `macosx`, `MACOSX_DEPLOYMENT_TARGET = 12.0`) do **MAD Designer**, construído sobre os doze frameworks MAD multiplataforma (`MADFoundation`, `MADDataStructures`, `MADCocoaExtensions`, `MADFileManager`, `MADAPI`, `MADSqlite3`, `MADTds`, `MADTdsClient`, `MADMySQL`, `MADPostgres`, `MADBarcodes` e `MAD`) e as dez bibliotecas C estáticas universais (`arm64` + `x86_64`) compiladas pelo `Compressor`.

Para a visão geral dos workspaces voltada ao usuário e capturas de tela, consulte [`docs/macos.md`](../docs/pt-br/macos.md). Para a auditoria de portabilidade framework por framework e o registro arquitetural, consulte [`docs/developers/build/macos.md`](../docs/developers/build/macos.md).

## Instalando uma Versão Pré-Compilada

```sh
brew install --cask mthomason/tap/mad-designer
```

Ou baixe diretamente [**MAD-Designer-macOS.dmg**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [**MAD-Designer-macOS.zip**](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip) na [release `v0.8.0`](https://github.com/mthomason/MAD/releases/tag/v0.8.0). Esta versão: **app 0.8.0 / motor 9.1 (r5164)**.

## Compilando e Executando a partir do Código-Fonte

```sh
./Mac/build.sh                     # build 12 macOS frameworks + Mac/build/MAD Designer.app
./Mac/build.sh --no-frameworks     # rebuild only MAD Designer.app (fast iteration)
./Mac/build.sh --smoke-test        # build and run the end-to-end macOS smoke suite
./Mac/build.sh --package           # create Mac/build/MAD-Designer-macOS.zip and .dmg
```

Você também pode compilar, executar e depurar o aplicativo diretamente no Xcode abrindo o `Reports.xcworkspace`, selecionando o esquema compartilhado **`MAD Designer Mac`** e escolhendo o destino **My Mac**.

## A Ferramenta de Linha de Comando

`./Mac/build.sh --cli` compila o `mad` nativo a partir da mesma árvore `CLI/Source` que as compilações para Linux e Windows compilam, vinculado aos doze frameworks `macosx` e usando `MADHeadlessDocument`. A compilação padrão também compila os frameworks primeiro; adicione `--no-frameworks` para reutilizar os que já estão nos produtos de dados derivados.

A saída é `Mac/build/mad-cli/`:

* `mad` — o executável, com `-rpath @executable_path/Frameworks`;
* `Frameworks/` — os doze bundles de framework que o binário vincula;
* `MADBuildInfo.plist` — a identidade gerada que o `mad version` relata;
* `Resources/Messages.json` — o registro de mensagens em inglês e as cinco traduções.

Instale-o sob um prefixo com `--install-cli DIR`:

```sh
./Mac/build.sh --cli --install-cli "$HOME/.local"
"$HOME/.local/bin/mad" version
```

A instalação grava `DIR/bin/mad` e `DIR/bin/MADBuildInfo.plist`, `DIR/lib/mad/Frameworks` e `DIR/share/mad/messages/Messages.json`; `DIR/bin/Frameworks` é um symlink relativo para o diretório de bibliotecas, então o binário executa a partir do prefixo sem uma variável de ambiente.

O bundle do aplicativo criado por `--smoke-test` ou `--package` também carrega a ferramenta de linha de comando em `MAD Designer.app/Contents/MacOS/mad`, com o catálogo de mensagens em `Contents/Resources/Messages.json` e sua identidade em `Contents/MacOS/MADBuildInfo.plist`. O aplicativo e a instalação no terminal são as mesmas fontes da CLI e os mesmos frameworks incluídos.

Três scripts de teste cobrem a CLI. Eles não precisam de simulador nem de servidor de banco de dados:

```sh
CLI/Tests/run-cli-tests.sh            # Stage 1 process checks against Mac/build/mad-cli/mad
CLI/Tests/run-output-tests.sh         # table and row-writer tests
CLI/Tests/run-localization-tests.sh   # locale selection and the message registry
```

O `run-cli-tests.sh` recebe um caminho opcional para o `mad`, ou `MAD_BIN`; ele define `MAD_CLI_MESSAGES` como `CLI/Resources/Messages.json`, a menos que a variável já esteja definida, e `MAD_TEST_DOC` seleciona o documento que ele copia e atualiza (o `Samples/Reports/Chinook-Standard.mad` versionado por padrão).

## Estrutura de Diretórios

* `Mac/Source/` — aplicativo `AppKit`, arquitetura `NSDocument` e os três workspaces:
  * `MADMacAppDelegate.{h,m}` — ciclo de vida da aplicação, registro de drivers/conversores e barra de menus principal (`MAD Designer`, `File`, `Edit`, `View`, `Report`, `Window`, `Help`).
  * `MADMacAboutWindowController.{h,m}` — janela nativa **About MAD Designer** que exibe a versão do motor (`MADMeta.plist`) e a versão do aplicativo macOS (`CFBundleShortVersionString`) como valores distintos, com `Overview`, `License & Notice` e `Acknowledgements` (barra lateral de componentes e textos de licenças de terceiros embutidos).
  * `MADMacDocumentController.{h,m}` — subclasse de `NSDocumentController` que configura o painel padrão de abertura com filtros `UTType` para `.mad` (`com.everydayapps.productivity.mad` e `com.thomason.report.mad`) e um botão principal **New Document**.
  * `MADMacDocument.{h,m}` — wrapper `NSDocument` sobre `MADHeadlessDocument`, `MADDesignerLayout` (`NSUndoManager`), `MADSectionsLayout`, atualização assíncrona (`MADOperationQueue`) e exportação.
  * `MADMacWindowController.{h,m}` — janela principal do documento com o controle segmentado **Workspace** centralizado (`MAD Query`, `MAD Designer`, `MAD Viewer`).
  * `MADMacConnectionWindowController.{h,m}` — assistente de conexão de banco de dados e importação de esquema com suporte a SQLite, MySQL, Microsoft SQL Server e PostgreSQL, além de armazenamento de credenciais via `MADKeyChain`.
  * `MADMacQueryViewController.{h,m}` — workspace **MAD Query** com canvas visual de tabelas/joins (`MADMacQueryCanvasView`, `MADMacQueryTableCardView`, `MADMacQueryLinksOverlayView`), popovers de filtros/agrupamentos e editor SQL Query em largura total (`MADSQLParser` / `MADSQLQueryCompiler`).
  * `MADMacDesignerViewController.{h,m}` & `MADMacDesignerCanvasView.{h,m}` — workspace **MAD Designer** com paleta de elementos, Page & Section Minimap interativo (`MADMacDesignerMinimapView`), outline Report Bands, origem de arrasto Query Fields, canvas de design com zoom e réguas, e inspetor direito de cartão duplo.
  * `MADMacViewerViewController.{h,m}` — workspace **MAD Viewer** com seleção de tamanho de papel (`MTPaper`), atualização, zoom e navegação de páginas, renderização emoldurada em `PDFView`, barra de status, impressão via `NSPrintOperation` e exportação em 7 formatos (`PDF`, `HTML`, `HTML Flow`, `CSV`, `JSON`, `JSON Report`, `Plain Text`).
* `Mac/Resources/Info.plist` — metadados do bundle e declarações de tipos de documento / UTI para `.mad`.
* `Mac/Tests/MADMacSmokeTest.m` — executável de verificação ponta a ponta que exercita a estrutura do bundle, importação de esquema, design visual de consulta, entrada de SQL, alterações no canvas/minimapa/inspetor do designer, undo/redo, atualização de dados e todos os sete formatos de exportação.

---
title: Documentação
description: >-
  Um formato aberto e uma engine embarcável para relatórios relacionais — MAD Designer e MAD Viewer para macOS nativo (AppKit), Windows e iOS, a CLI headless mad para Linux e Windows, e a especificação aberta .mad.
image: /assets/og-card.png
lang: pt-BR
---

<div class="home-hero">
<h1>Um formato aberto e uma engine embarcável para relatórios relacionais</h1>
<p>Cada relatório é um grafo de consulta portável, uma tabela SQLite materializada e um layout paramétrico.</p>
</div>

O MAD é uma plataforma embarcada de relatórios relacionais para consultas ad hoc, geração de relatórios e design: os aplicativos **MAD Designer** e **MAD Viewer** para macOS nativo (`AppKit`), Windows e iOS, a engine headless e a CLI `mad` para Linux e Windows, e o formato aberto de documento `.mad`. Um arquivo `.mad` armazena toda a definição de um relatório — o snapshot do esquema do banco de dados, o grafo de consulta (tabelas, joins, predicados, agrupamentos) e o layout em bandas de seus elementos — em menos de 100 KB, claramente separado da tabela SQLite materializada (`.maddb` + `.mdcache`) que ele produz ao atualizar os dados. Um **Relatório de Composição** combina vários relatórios — cada um mantendo sua própria consulta, layout e dados — em um único documento, unindo MySQL, PostgreSQL, SQL Server e SQLite sem um servidor de federação.

O código está em
[github.com/mthomason/MAD](https://github.com/mthomason/MAD), sob licença MIT;
os nomes e a arte visual dos aplicativos não são cobertos por essa licença (consulte o
[NOTICE](https://github.com/mthomason/MAD/blob/master/NOTICE)).

**Plataformas.** Os aplicativos rodam em macOS, Windows e iOS (o iOS está entre versões e retorna no início de 2027). A engine headless e a CLI `mad` têm suporte em Linux e Windows. No macOS, `./Mac/build.sh --cli` compila um `mad` nativo (macOS 12+, arm64) em `Mac/build/mad-cli`, e o aplicativo empacotado carrega o mesmo binário em `MAD Designer.app/Contents/MacOS/mad`; a compilação de desenvolvedor mais antiga para o Simulador do iOS (`CLI/build.sh`) permanece para testar dependências.

## Experimente em um minuto

* **macOS** (12.0+, Apple Silicon) — `brew install --cask mthomason/tap/mad-designer`, ou baixe o [DMG]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.dmg) / [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-macOS.zip). Para download direto, execute `xattr -cr "/Applications/MAD Designer.app"` uma vez após copiar para `/Applications`. Veja [o guia do macOS](macos.html).
* **Windows** (10 1903+, 11, 64 bits) — baixe o [ZIP]({{ site.data.versions.release_base_url }}/MAD-Designer-Windows-{{ site.data.versions.release_tag | remove_first: "v" }}.zip). Ele não é assinado, então o SmartScreen perguntará: escolha Mais informações → Executar assim mesmo. Autocontido; sem instalação do .NET. Veja [o guia do Windows](windows.html).
* **CLI do Linux** (amd64, Docker) — baixe [mad-linux-amd64.tar.gz]({{ site.data.versions.release_base_url }}/mad-linux-amd64.tar.gz), depois carregue e execute a imagem:

  ```sh
  docker load -i mad-linux-amd64.tar.gz
  docker run --rm -v "$PWD:/docs:ro" mad-cli:{{ site.data.versions.release_tag | remove_first: "v" }} mad inspect /docs/Samples/Reports/Chinook-Standard.mad
  ```

* **Relatórios de exemplo** — abra [`Samples/Reports/Chinook-Standard.mad`](https://github.com/mthomason/MAD/tree/master/Samples/Reports) no MAD Designer e pressione **Refresh**. O exemplo SQLite não precisa de servidor de banco de dados nem de credenciais.

A versão publicada é app {{ site.data.versions.release_tag | remove_first: "v" }} / engine {{ site.data.versions.engine_version }} ({{ site.data.versions.engine_revision }}).

**Idiomas.** A interface do aplicativo está disponível em inglês, chinês simplificado, japonês, português do Brasil, alemão e espanhol latino-americano. As traduções são assistidas por máquina e podem conter erros; reporte-os em <https://github.com/mthomason/MAD/issues>.

## Ajude o MAD a crescer

<div class="cta">
<p><strong>O MAD funciona hoje.</strong> Se ele conquistar um lugar no seu conjunto de ferramentas, uma estrela no GitHub ajuda outros desenvolvedores a encontrá-lo e justifica o esforço da próxima versão. Experimente com um banco de dados que você já conhece; se algo ficar no caminho, conte para nós. Esse feedback decide o que vem a seguir.</p>
<p class="cta-actions"><a class="cta-primary" href="https://github.com/mthomason/MAD"><span aria-hidden="true">⭐️</span> Dar uma estrela ao repositório</a><a class="cta-secondary" href="https://mad.everydayapps.com/">Experimentar o MAD Designer</a><a class="cta-link" href="https://github.com/mthomason/MAD/issues">Relatar um problema</a></p>
</div>

## Veja em ação

MAD Designer para macOS: o designer de consultas e o designer de relatórios. Clique em uma miniatura para ver a imagem em tamanho real.

<div class="shot-grid shot-grid--two">
<figure class="shot-card">
<a href="../assets/macos-native-mad-query-pt-BR.webp"><img src="../assets/macos-native-mad-query-pt-BR.webp" width="250" height="150" alt="Designer de consultas MAD Query no aplicativo nativo para macOS"></a>
<figcaption>macOS — Designer de consultas</figcaption>
</figure>
<figure class="shot-card">
<a href="../assets/macos-native-mad-designer-pt-BR.webp"><img src="../assets/macos-native-mad-designer-pt-BR.webp" width="250" height="150" alt="Designer de relatórios MAD Designer no aplicativo nativo para macOS"></a>
<figcaption>macOS — Designer de relatórios</figcaption>
</figure>
</div>

Leia [o guia de composição](composition.html) para o modelo, o fluxo de trabalho e os limites atuais.

**MAD Designer para iOS**, da escolha de uma fonte de dados até a leitura do relatório finalizado no
MAD Viewer:

<video controls playsinline preload="metadata" width="220"
  poster="../assets/app-preview-poster.png">
  <source src="../assets/app-preview.mp4" type="video/mp4">
  Seu navegador não suporta o elemento de vídeo; a
  <a href="../assets/app-preview.mp4">prévia do aplicativo</a> é um arquivo MP4 comum.
</video>

**A mesma engine rodando em modo headless no Linux**, mostrada aqui com `inspect`, `schema`, `query`, `refresh` e
`export` através da CLI `mad`, sem servidor de banco de dados e sem credenciais:

<img src="../assets/mad-cli-demo.gif" width="640" alt="A CLI mad inspecionando, consultando, atualizando e exportando um documento .mad">

O [relatório exportado](../assets/london.html) da gravação é HTML puro, podendo ser aberto em
qualquer navegador.

## Construa com ele

A engine é uma superfície de incorporação: uma aplicação que vincule o framework `MAD`, um driver de banco de dados (`MADMySQL`, `MADPostgres`, `MADTdsClient` ou o driver SQLite embutido) e `MADSqlite3` para o cache local de linhas tem relatórios relacionais sem servidor no meio. A CLI `mad` é essa engine vestindo uma linha de comando — `inspect`, `schema`, `query`, `refresh`, `export`, `write` e o protocolo JSON `serve`. A versão estável v0.8.0 tem os oito comandos originais (`inspect`, `schema`, `query`, `refresh`, `export`, `write`, `serve`, `version`); o branch `master` atual, não lançado, também adiciona descoberta, MADQL independente com persistência moderna de documentos na revisão 5 e parâmetros tipados (`run`/`check`/`plan`, `madql save|emit|apply`, `check --for-save`, `refresh`/`export --param/--params`), além do limite restante de edição `MADQL 1;` legado, e autoria da Etapa 2 (`create`, `layout`, `labels`, `sources`, `compose`, `diff`). Drivers e formatos de exportação registram-se automaticamente (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), de modo que adicionar uma fonte de dados ou um formato de saída é uma subclasse, não um fork; um documento composto é atualizado através de `MADOperationRefreshComposed`, o mesmo caminho que os aplicativos usam. Doze dos treze frameworks não dependem de UIKit e executam suas suítes no Linux em Docker.

Comece no [hub de desenvolvedores](developers/) para a superfície de incorporação e os comandos de [compilação e verificação](developers/), depois leia o [guia da CLI](developers/cli.html), o [tutorial de criação de drivers](tutorials/driver-authoring.html) e o [design do objeto de dados](developers/data-object.html). O [README](https://github.com/mthomason/MAD/blob/master/translations/README_pt-BR.md) do repositório traz o início rápido de um minuto, e o [`mad-action`](https://github.com/mthomason/mad-action) executa um `.mad` versionado no GitHub Actions.

## Participe

O MAD é um mantenedor e um processo de desenvolvimento aberto; contribuições de qualquer tamanho são bem-vindas. Boas primeiras frentes:

* **Documentação** — uma correção, um exemplo mais claro ou uma correção de tradução.
* **Testes** — um teste que fixa um bug real, com a falha compreendida antes da correção.
* **Um exportador** — um novo formato de saída através de `MADReportExporterRegistry`.
* **Uma correção de driver** — uma melhoria no driver existente de MySQL, SQL Server, PostgreSQL ou SQLite. Um driver totalmente novo é uma tarefa maior; o [tutorial](tutorials/driver-authoring.html) mostra o caminho.

Procure o rótulo [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), pergunte nas [Discussões](https://github.com/mthomason/MAD/discussions) e leia o [CONTRIBUTING.md](https://github.com/mthomason/MAD/blob/master/CONTRIBUTING.md) antes do seu primeiro pull request.

## Para agentes

Um agente de IA deve começar pelo [AGENTS.md](https://github.com/mthomason/MAD/blob/master/AGENTS.md) e pelas habilidades do repositório: [`mad-verify`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-verify/SKILL.md) encaminha uma mudança para a verificação mais barata que pode passar ou falhar por causa dela; [`mad-headless-port`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-headless-port/SKILL.md) porta um arquivo-fonte para a engine headless; [`mad-performance`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-performance/SKILL.md) protege o desempenho medido; [`mad-pr-workflow`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-pr-workflow/SKILL.md) cobre o ciclo de vida de PR e evidências; e [`mad-docs`](https://github.com/mthomason/MAD/blob/master/.claude/skills/mad-docs/SKILL.md) mantém a documentação, a localização e os registros. As boas primeiras tarefas são as frentes humanas acima: uma correção de documentação, um teste que fixa um bug ou um exportador pequeno.

## Por que o MAD

* **Interoperável por contrato.** Um arquivo `.mad` empacota o contrato do esquema, a AST da consulta e o layout de apresentação em um único artefato inspecionável e comparável via diff que produz SQL e exportações idênticos byte a byte entre Apple, Windows e Linux.
* **Desenvolvido do zero, não remendado.** A geração de SQL, o parser de SQL, a engine de tabelas de dados, o armazenamento, o modelo de layout e o renderizador são Objective-C próprio em treze frameworks. O código de terceiros limita-se ao protocolo de comunicação — MariaDB Connector/C, FreeTDS, `libpq`, SQLite — além de `libarchive`/`bzip2` e `zint` para códigos de barras.
* **Mobile-first, embarcável e portável.** Uma atualização lê o conjunto de resultados uma única vez para um cache de linhas em SQLite (`MADDataTableFast`) e calcula agrupamentos e agregações a partir dali, mantendo a renderização paginada rápida em um celular; doze dos treze frameworks não dependem de UIKit e executam suas suítes no Linux em Docker.

## O formato `.mad`

Leia primeiro a [introdução à especificação](README.html), ou vá diretamente a um capítulo:

[O que é um documento](01-document.html) ·
[O contêiner](02-container.html) ·
[O armazenamento (store)](03-store.html) ·
[Leitura e escrita](04-reading-writing.html) ·
[Arquivos complementares](05-companion-files.html) ·
[Riscos e armadilhas](06-hazards.html) ·
[`v1` normativa](07-normative.html) ·
[Questões em aberto](08-open-questions.html) ·
[Verificação](09-verification.html)

## A direção

[Visão](vision.html) — de relatórios a objetos de dados componíveis, consultas
multifonte materializadas localmente, uma engine embarcada e headless,
apresentação além do paradigma do papel e documentos escritos por IA e editáveis.

---

O aplicativo **MAD Designer** — o designer de relatórios construído sobre esta engine — possui
seu próprio site em [mad.everydayapps.com](https://mad.everydayapps.com/).

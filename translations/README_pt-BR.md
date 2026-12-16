[English](../README.md) | [简体中文](README_zh.md) | [日本語](README_ja.md) | **Português (Brasil)** | [Deutsch](README_de.md) | [Español](README_es.md)

# <a href="../StaticResources/Images/icons/document/Designer%20Icon@3x.png"><img src="../docs/assets/mad-designer-macos-icon-256.png" alt="Ícone do MAD Designer" width="44" height="44" align="absmiddle" /></a> MAD (Mobile Analytics Document)

[![Linux verification](https://github.com/mthomason/MAD/actions/workflows/linux.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/linux.yml) [![Windows verification](https://github.com/mthomason/MAD/actions/workflows/windows.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/windows.yml) [![macOS verification](https://github.com/mthomason/MAD/actions/workflows/macos.yml/badge.svg)](https://github.com/mthomason/MAD/actions/workflows/macos.yml)

[![Licença MIT](https://img.shields.io/github/license/mthomason/MAD?label=Licen%C3%A7a)](../LICENSE) [![Última versão](https://img.shields.io/github/v/release/mthomason/MAD?label=%C3%9Altima%20vers%C3%A3o)](https://github.com/mthomason/MAD/releases/latest)

**Um formato aberto e uma engine embarcável para relatórios relacionais — onde cada relatório é um grafo de consulta portável, uma tabela SQLite materializada e um layout paramétrico, e um relatório de composição une vários relatórios de bancos de dados diferentes em um único documento.**

## O que é o MAD

Um arquivo `.mad` armazena toda a definição de um relatório — o snapshot do esquema do banco de dados, o grafo de consulta relacional (tabelas, joins, predicados, agrupamentos) e a árvore de layout em bandas — em um único contêiner portável, claramente separado dos dados que ele exibe. Não é uma impressão estática nem um despejo de linhas: é um documento declarativo que qualquer runtime que fale `.mad` pode abrir, inspecionar, compilar em SQL, atualizar e renderizar. O contêiner é um armazenamento (store) SQLite versionado dentro de um arquivo tar bzip2, normalmente bem abaixo de 100 KB, e abri-lo não exige nenhum framework da Apple nem servidor de relatórios.

Ao atualizar, a engine valida o grafo de consulta contra o snapshot de esquema do documento, compila SQL determinístico para o banco de dados de destino e lê o conjunto de resultados uma única vez para uma tabela SQLite local (`MADDataTableFast`). Agrupamentos, chaves de ordenação e agregações de cabeçalho/rodapé (`SUM`, `COUNT`, `AVG`, `MIN`, `MAX`) são calculados a partir dessa tabela em duas passagens, de modo que a nova renderização e a repaginação nunca consultam novamente o banco de dados remoto — um celular ou um pequeno contêiner consegue paginar um relatório de cem mil linhas sem manter o conjunto de dados na memória.

Um **Relatório de Composição** combina outros relatórios em um único documento. Cada fonte é um relatório completo — consulta, layout e linhas — executado contra seu próprio banco de dados com suas próprias credenciais; o Resultado une as tabelas materializadas localmente no SQLite. Um único arquivo `.mad` portátil pode abranger MySQL, PostgreSQL, SQL Server e SQLite sem servidor de federação, sem armazém compartilhado e sem um segundo dialeto SQL a manter. A composição está no MAD Designer para macOS e Windows; o aplicativo para iOS ainda não cria composições.

## Experimente em um minuto

* **macOS** (12.0+, Apple Silicon) — app 0.8.0: `brew install --cask mthomason/tap/mad-designer`, ou baixe o [DMG](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.dmg) / [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-macOS.zip). Para download direto, execute `xattr -cr "/Applications/MAD Designer.app"` uma vez após copiar para `/Applications`. Veja [o guia do macOS](../docs/pt-br/macos.md).
* **Windows** (10 1903+, 11, 64 bits) — app 0.8.0: baixe o [ZIP](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Designer-Windows-0.8.0.zip). Ele não é assinado, então o SmartScreen perguntará — escolha Mais informações → Executar assim mesmo. Autocontido; sem instalação do .NET. Veja [o guia do Windows](../docs/pt-br/windows.md).
* **Relatórios de exemplo** — [MAD-Samples-0.8.0.zip](https://github.com/mthomason/MAD/releases/download/v0.8.0/MAD-Samples-0.8.0.zip), ou o [`Samples/Reports/`](../Samples/README.md) versionado no repositório.
* **CLI do Linux** (amd64, Docker) — baixe [mad-linux-amd64.tar.gz](https://github.com/mthomason/MAD/releases/download/v0.8.0/mad-linux-amd64.tar.gz), depois carregue e execute a imagem:

	```sh
	docker load -i mad-linux-amd64.tar.gz
	docker run --rm -v "$PWD:/docs:ro" mad-cli:0.8.0 mad inspect /docs/Samples/Reports/Chinook-Standard.mad
	```

Abra `Samples/Reports/Chinook-Standard.mad` no MAD Designer e pressione **Refresh**. O exemplo SQLite não precisa de servidor de banco de dados nem de credenciais. O download publicado é app 0.8.0 / engine 9.1 (r5164).

**Plataformas.** Os aplicativos rodam em macOS, Windows e iOS (o iOS está entre versões e retorna no início de 2027). A engine headless e a CLI `mad` têm suporte em Linux e Windows. No macOS, `./Mac/build.sh --cli` compila um `mad` nativo (macOS 12+, arm64) em `Mac/build/mad-cli`, e o aplicativo empacotado carrega o mesmo binário em `MAD Designer.app/Contents/MacOS/mad`; a compilação de desenvolvedor mais antiga para o Simulador do iOS (`CLI/build.sh`) permanece para testar dependências.

## Veja em ação

MAD Designer para macOS: o designer de consultas e o designer de relatórios. Clique em uma miniatura para ver a imagem em tamanho real.

<table>
<tr>
<td><a href="../docs/assets/macos-native-mad-query-pt-BR.webp"><img src="../docs/assets/macos-native-mad-query-pt-BR.webp" width="250" alt="Designer de consultas MAD Query no aplicativo nativo para macOS"></a></td>
<td><a href="../docs/assets/macos-native-mad-designer-pt-BR.webp"><img src="../docs/assets/macos-native-mad-designer-pt-BR.webp" width="250" alt="Designer de relatórios MAD Designer no aplicativo nativo para macOS"></a></td>
</tr>
</table>

**MAD Designer para iOS** — da escolha de uma fonte de dados até a leitura do relatório finalizado no MAD Viewer (28 segundos):

<a href="https://docs.everydayapps.com/assets/app-preview.mp4"><img src="../docs/assets/app-preview-poster.png" width="180" alt="Vídeo de prévia do aplicativo MAD Designer para iOS"></a>

**A mesma engine rodando em modo headless no Linux** — `inspect`, `schema`, `query`, `refresh` e `export` através da CLI `mad`, sem servidor de relatórios:

<img src="../docs/assets/mad-cli-demo.gif" width="640" alt="A CLI mad inspecionando, consultando, atualizando e exportando um documento .mad">

Leia [o guia de composição](../docs/pt-br/composition.md) para o modelo, o fluxo de trabalho e os limites atuais.

## Construa com ele

A engine é uma superfície de incorporação: uma aplicação que vincule `MAD`, um driver de banco de dados e `MADSqlite3` tem relatórios relacionais sem servidor no meio. A CLI `mad` é essa engine vestindo uma linha de comando — `inspect`, `schema`, `query`, `refresh`, `export`, `write` e o protocolo JSON `serve`. Drivers e formatos de exportação registram-se automaticamente (`MADDatabaseDriverRegistry`, `MADReportExporterRegistry`), de modo que adicionar uma fonte de dados ou um formato de saída é uma subclasse, não um fork; um documento composto é atualizado através de `MADOperationRefreshComposed`, o mesmo caminho que os aplicativos usam. Doze dos treze frameworks não dependem de UIKit e compilam em modo headless, e a suíte do Linux executa 132 suítes e 1.414 testes.

Comece no [hub de desenvolvedores](../docs/pt-br/developers/), depois leia o [guia da CLI](../docs/pt-br/developers/cli.md), o [tutorial de criação de drivers](../docs/pt-br/tutorials/driver-authoring.md) e o [design do objeto de dados](../docs/pt-br/developers/data-object.md).

## Participe

O MAD é um mantenedor e um processo de desenvolvimento aberto; contribuições de qualquer tamanho são bem-vindas. Boas primeiras frentes:

* **Documentação** — uma correção, um exemplo mais claro ou uma correção de tradução.
* **Testes** — um teste que fixa um bug real, com a falha compreendida antes da correção.
* **Um exportador** — um novo formato de saída através de `MADReportExporterRegistry`.
* **Uma correção de driver** — uma melhoria no driver existente de MySQL, SQL Server, PostgreSQL ou SQLite. Um driver totalmente novo é uma tarefa maior; o [tutorial](../docs/pt-br/tutorials/driver-authoring.md) mostra o caminho.

Procure o rótulo [`good first issue`](https://github.com/mthomason/MAD/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22), pergunte nas [Discussões](https://github.com/mthomason/MAD/discussions) e leia o [CONTRIBUTING.md](CONTRIBUTING_pt-BR.md) antes do seu primeiro pull request. Agentes começam pelo [AGENTS.md](../AGENTS.md) e pelas habilidades do repositório: [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) encaminha uma mudança para a verificação mais barata que pode passar ou falhar por causa dela, e [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md) porta um arquivo-fonte para a engine headless. Outras habilidades do repositório: [`mad-performance`](../.claude/skills/mad-performance/SKILL.md), [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md) e [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

## Suporte e licença

O MAD é software livre e continua livre, mantido por um único mantenedor. Se ele economiza tempo da sua equipe, [patrocine o trabalho](https://github.com/sponsors/mthomason) — e obrigado de qualquer forma.

MIT — consulte [LICENSE](../LICENSE). A licença cobre o software; os nomes "MAD", "MAD Designer" e "MAD Viewer", os ícones dos aplicativos e demais artes visuais dos produtos, e a mídia de prévia do aplicativo pertencem ao autor e estão excluídos dela (consulte [NOTICE](../NOTICE)).

O site da documentação é <https://docs.everydayapps.com>. Para a profundidade omitida nesta página, leia a [especificação `.mad`](../docs/pt-br/README.md), os [registros de arquitetura](../docs/pt-br/developers/), os guias de compilação para [Linux](../docs/pt-br/developers/build/linux.md) e [Windows](../docs/pt-br/developers/build/windows.md), a [privacidade](https://mad.everydayapps.com/privacy.html) e a [visão](../docs/pt-br/vision.md); os guias dos aplicativos para [macOS](../docs/pt-br/macos.md) e [Windows](../docs/pt-br/windows.md) estão linkados acima.

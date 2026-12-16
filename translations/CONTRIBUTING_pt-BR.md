[English](../CONTRIBUTING.md) | [简体中文](CONTRIBUTING_zh.md) | [日本語](CONTRIBUTING_ja.md) | **Português (Brasil)** | [Deutsch](CONTRIBUTING_de.md) | [Español](CONTRIBUTING_es.md)

# Contribuindo para o MAD

Obrigado por estar aqui. O MAD (Mobile Analytics Document) é um formato aberto e uma engine embarcável para relatórios relacionais: o documento `.mad`, a engine que o atualiza e renderiza, os aplicativos MAD Designer e MAD Viewer, e a CLI `mad`. Os aplicativos rodam em macOS, Windows e iOS (o iOS está entre versões e retorna no início de 2027); a engine headless e a CLI rodam em Linux e Windows, e no macOS `./Mac/build.sh --cli` compila um `mad` nativo (a compilação de desenvolvedor mais antiga para o Simulador do iOS, `CLI/build.sh`, permanece para testar dependências). Treze frameworks compõem o repositório — doze compilam para macOS e também para iOS, e doze compilam em modo headless no Linux e no Windows.

É um mantenedor e um processo de desenvolvimento aberto; contribuições de qualquer tamanho são bem-vindas, a revisão é exata e a melhor primeira mudança é pequena. Esta página é o ponto de entrada, e o [`AGENTS.md`](../AGENTS.md) é o mapa para agentes de IA.

## Antes da sua primeira mudança

Faça um fork do repositório, clone seu fork, e compile e teste antes de mudar qualquer coisa, para saber como é o verde. O caminho compartilhado de DerivedData não é opcional: os frameworks referenciam uns aos outros através de `BUILT_PRODUCTS_DIR`.

| Necessidade | Para que serve | Notas |
| --- | --- | --- |
| macOS com Xcode | os aplicativos macOS e iOS, e os frameworks da Apple | iOS 15+ e macOS nativo 12.0+; Objective-C |
| Docker | a compilação headless do Linux | a primeira execução compila do código-fonte a cadeia de ferramentas libobjc2/GNUstep |
| Opcional: MySQL, SQL Server, PostgreSQL | as suítes de driver ao vivo | as suítes são puladas quando nenhum servidor está acessível; [`DEVELOPER.md`](../docs/project/build/DEVELOPER.md) tem contêineres |

```sh
# iOS — any framework's suite; pick a simulator by id from the list
xcrun simctl list devices available
xcodebuild test -workspace Reports.xcworkspace -scheme MADFoundation \
    -destination 'platform=iOS Simulator,id=<device-udid>' \
    -derivedDataPath ~/Library/Developer/Xcode/DerivedData/Reports-shared

# macOS — the app and its end-to-end smoke suite
./Mac/build.sh --smoke-test

# Linux — the headless engine: 132 suites, 1,414 tests
./Linux/build.sh
```

[`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) tem a matriz completa de comandos, a compilação das bibliotecas e a configuração dos bancos de dados de teste.

## Escolha uma primeira tarefa

Tudo aqui começa de uma linha de base verde e uma mudança delimitada. Estas frentes são dimensionadas para um primeiro pull request:

* **Uma correção de documentação.** Um comando errado, um fato desatualizado, um link quebrado ou um exemplo mais claro. Uma correção não adiciona uma página pública: a documentação tem seis idiomas e 45 documentos públicos — 35 páginas do site, 10 documentos na raiz e em pastas (4 na raiz do repositório) — e uma nova página precisa ser traduzida para os outros cinco idiomas ao mesmo tempo.
* **Um teste que fixa um bug conhecido.** Uma issue aberta que nomeia um defeito é uma testemunha esperando ser escrita: torne a falha reproduzível e depois corrija-a.
* **Um exportador pequeno.** Um novo formato de saída através de `MADReportExporterRegistry`; o registro aceita uma subclasse, não um fork.
* **Uma correção delimitada em um driver existente.** Uma correção ou pequena melhoria no driver de MySQL, SQL Server, PostgreSQL ou SQLite.

Um driver de banco de dados totalmente novo é uma contribuição avançada, não a primeira pretendida: cada driver é um framework próprio, com sua própria biblioteca cliente C, servidor de teste ao vivo e inventário de código-fonte headless. O [tutorial de criação de drivers](../docs/pt-br/tutorials/driver-authoring.md) mostra o caminho quando você estiver pronto.

Procure o rótulo [`good first issue`](https://github.com/mthomason/MAD/labels/good%20first%20issue) e pergunte nas [Discussões](https://github.com/mthomason/MAD/discussions) se o escopo não estiver claro. Para assumir uma issue, comente dizendo que você a está assumindo; esse comentário é a assunção, e não há uma etapa separada de atribuição.

## A regra do teste primeiro

**Escreva primeiro o teste que falha.** Esta é a cultura do projeto, não uma sugestão: o teste fixa o comportamento antes de o código existir, e a correção é a mudança que o torna verde. Para trabalho de formato ou dados, faça um snapshot do fixture anterior à mudança em vez de gerar o valor esperado com código novo — o fixture é a testemunha de que o comportamento era real.

O ciclo, em ordem:

1. Adicione um teste que falha e declara o comportamento pretendido.
2. Execute-o; veja-o falhar pelo motivo certo.
3. Implemente e torne-o verde.
4. Execute a suíte inteira para o que você tocou — os alvos iOS e macOS do framework afetado, a suíte de fumaça do macOS para mudanças nos aplicativos e `./Linux/build.sh` quando a compilação headless compila o arquivo (`Linux/cmake/*Sources.cmake`, `Windows/Engine/cmake/*Sources.cmake`). Toda commit deve deixar toda suíte verde.

As suítes do Linux registram divergências de plataforma conhecidas como linhas `NEED` em vez de pulá-las silenciosamente — uma nova `NEED` deve trazer um motivo, e uma divergência que não é corrigida nem registrada é uma mudança que falha.

## Estilo e DCO

* Tabs, não espaços. Comentários onde eles merecem estar, não em toda parte.
* Arquivos novos trazem o cabeçalho de uma linha, `Copyright © 2012-2026 Michael Thomason.
  SPDX-License-Identifier: MIT` (`//` para código-fonte, `#` para scripts).
* Código deliberadamente não usado é marcado com o atributo `unused` do clang na declaração — um aviso de não usado sem marca significa que o código está morto.

As contribuições estão sob a licença MIT (consulte [`LICENSE`](../LICENSE)) e exigem um sign-off do DCO em vez de um CLA. Toda commit deve terminar com:

    Signed-off-by: Name <email>

`git commit -s` adiciona isso. Ao adicionar a linha, você certifica, sob a [developercertificate.org](https://developercertificate.org), que escreveu a mudança ou tem o direito de contribuí-la. A verificação do DCO roda em todo pull request.

## Pull requests

Trabalhe em um branch criado a partir de `master` e abra o pull request contra `master`.

* Uma preocupação por PR. Mantenha as commits revisáveis; o histórico do projeto é um registro, não um rascunho.
* Preencha o [modelo de PR](../.github/PULL_REQUEST_TEMPLATE.md) — a lista de verificação de teste primeiro está lá para o revisor, e respostas "não aplicável" são aceitáveis quando verdadeiras.
* Mostre a evidência de teste: nomeie o teste que falha, diga o que ele demonstrou e relate a suíte inteira verde. Um PR que toca a compilação headless deve mostrar `./Linux/build.sh` verde no próprio branch.
* A revisão é exata, e o mantenedor revisa todo PR. Diffs pequenos e focados entram mais rápido; espere perguntas sobre o teste que falha e o escopo.

**O merge publica.** Depois que um PR é mesclado em `master`, uma execução bem-sucedida de `Linux verification` publica automaticamente a imagem de runtime de forma pública em `ghcr.io/mthomason/mad` como `latest` e os primeiros 8 caracteres do SHA do commit, compilada para `linux/amd64`; a publicação é ignorada se `Linux verification` falhar ou se `master` avançar além desse commit, e pull requests nunca publicam. O repositório é público, então a decisão de merge cobre essa publicação. Veja [`docs/developers/cli.md`](../docs/developers/cli.md) §5.5 e [`.github/workflows/linux.yml`](../.github/workflows/linux.yml).

## Se você é um agente

Comece pelo [`AGENTS.md`](../AGENTS.md). Antes de declarar uma mudança concluída, use a habilidade [`mad-verify`](../.claude/skills/mad-verify/SKILL.md) para encaminhá-la à verificação mais barata que pode realmente falhar; ao adicionar, mover ou excluir um arquivo-fonte em um dos doze frameworks headless, use [`mad-headless-port`](../.claude/skills/mad-headless-port/SKILL.md). Para trabalho sensível a desempenho, use [`mad-performance`](../.claude/skills/mad-performance/SKILL.md); para commits e PRs, [`mad-pr-workflow`](../.claude/skills/mad-pr-workflow/SKILL.md); e para documentação e registros, [`mad-docs`](../.claude/skills/mad-docs/SKILL.md).

O portão de aprovação se aplica: mudanças de design ou arquitetura, a API pública, os formatos de documento ou de armazenamento, recursos e dependências adicionados ou removidos, e reescritas, renomeações e exclusões são descritos ao mantenedor e aprovados no chat antes de o branch ser enviado. O repositório é público; um branch enviado é visível para todos.

## Ajuda

As [Discussões](https://github.com/mthomason/MAD/discussions) são o lugar para perguntas, ideias e "isto está no escopo?" antes de você investir tempo. Bugs e propostas de drivers pertencem às issues, com os modelos em [`.github/ISSUE_TEMPLATE/`](../.github/ISSUE_TEMPLATE/). Relatos de segurança passam pelo caminho privado em [`SECURITY.md`](SECURITY_pt-BR.md), nunca por uma issue pública.

**Nota do mantenedor.** A identidade de release ([`Versions.yml`](../Versions.yml); atualmente app 0.8.0 / engine 9.1 (r5164)), os registros de bugs e corrigidos em `docs/project/registers/`, e a lista `good first issue` são mantidos pelo mantenedor; contribuidores abrem issues e enviam pull requests.

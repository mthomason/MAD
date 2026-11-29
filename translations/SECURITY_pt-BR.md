[English](../SECURITY.md) | [简体中文](SECURITY_zh.md) | [日本語](SECURITY_ja.md) | **Português (Brasil)** | [Deutsch](SECURITY_de.md) | [Español](SECURITY_es.md)

# Política de Segurança

## Versões suportadas

Apenas a versão mais recente recebe correções de segurança. A versão mais recente é a **0.8.0**; qualquer versão anterior não é suportada, e espera-se que os usuários atualizem.

| Versão | Suportada |
|---|---|
| 0.8.0 (versão mais recente) | :white_check_mark: |
| todas as anteriores | :x: |

## O que está no escopo

* A engine e seus frameworks: o leitor e o gravador `.mad`, o compilador de consultas e a composição, os renderizadores, os quatro drivers de banco de dados (MySQL, SQL Server, PostgreSQL e SQLite) e a CLI `mad`.
* Os aplicativos, MAD Designer e MAD Viewer, no macOS, Windows e iOS, para as partes alcançáveis a partir de um documento ou de uma conexão: análise de documentos, armazenamento de credenciais, composição e qualquer coisa que receba uma resposta de servidor ou um arquivo como entrada.
* A engine headless e a CLI no Linux e no Windows.

Lembre-se do modelo de confiança: um documento `.mad` contém uma consulta, e abri-lo é escolher executar um relatório — o formato é uma definição, não código em sandbox, e nenhum código dentro de um documento é executado.

## Relatar uma vulnerabilidade

**Não abra uma issue pública.** Relate em particular pelo fluxo **Report a vulnerability** do GitHub (**Security → Advisories → Report a vulnerability**). Ele mantém o relato confidencial e permite publicar um aviso com seu crédito quando a correção entrar.

Inclua, se puder: o componente e a versão afetados, um reprodutor mínimo ou o documento/consulta que o dispara, e o impacto esperado. Você receberá uma confirmação em até uma semana e uma correção ou uma avaliação por escrito assim que houver uma.

## Expectativas

Não há recompensa por bugs. O projeto é o esforço de um único mantenedor; o que você recebe é uma correção rápida e creditada e um aviso por escrito. A divulgação responsável (o relato permanece privado até a correção ser publicada) é pressuposta, e o aviso nomeia os relatores que quiserem ser nomeados.

## Trade-offs conhecidos e aceitos

Estas são decisões de design, não bugs relatáveis — estão documentadas na especificação e no registro de bugs, e mudá-las é uma decisão de produto:

* O contêiner publicado carrega o magic de 8 bytes `MADFILE\0`, então um leitor pode validá-lo pelo conteúdo, mas documentos escritos antes do magic (v0) não têm cabeçalho e o leitor recorre a eles. O risco "sem bytes mágicos" (H1 em [`docs/06-hazards.md`](../docs/pt-br/06-hazards.md)) descreve esse histórico v0; a nota de status do formato em [`docs/README.md`](../docs/pt-br/README.md) registra o histórico e o alvo normativo v1, e a reescrita completa da especificação continua sendo uma tarefa separada.
* O cache de renderização é indexado por nome de arquivo e tamanho de página, não por conteúdo ([`docs/05-companion-files.md`](../docs/pt-br/05-companion-files.md) §5.3), então editar um documento com o mesmo nome pode servir páginas antigas até que os arquivos de cache sejam removidos.
* As credenciais de banco de dados das suítes de teste em [`docs/project/build/DEVELOPER.md`](../docs/project/build/DEVELOPER.md) são credenciais descartáveis de Docker local, não segredos de produção.

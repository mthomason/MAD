---
layout: default
lang: pt-BR
---

## 9. Verificação

As afirmações das §§2–5 são reproduzíveis (execute os comandos abaixo a partir da raiz do repositório):

```sh
tar tjf MADDesigner/Resources/Assets/Samples.xcassets/Reports/Music.dataset/Music.mad
mkdir -p /tmp/mad && tar xjf … -C /tmp/mad
plutil -p /tmp/mad/meta.plist
file /tmp/mad/StoreContent/analyitics
```

As afirmações da §5 são reproduzíveis a partir do contêiner de um dispositivo ou simulador:

```sh
ls -la ~/Library/Developer/CoreSimulator/Devices/<UDID>/data/Library/Caches/<dataTableIdHash>/
```

Qualquer alteração no formato deve estender as fixtures de round-trip descritas em
`docs/developers/cli.md` §6, para que a definição neste arquivo seja garantida por um teste automatizado e não
apenas por este texto. A fixture do contêiner existe desde 2026-10-16
(`../Linux/Tests/MADArchiveManagerTests.m`: descompactar, recompactar, descompactar novamente, verificando que a lista de membros e
os bytes permanecem inalterados), e o bit de checkpoint da §7.2 é testado pelo próprio gravador que o define (`mad
write`). O *modo reproduzível* do gravador — timestamp fixo dos membros, uid/gid 0 e percorrimento
ordenado — é o que torna idênticos os documentos gerados em duas plataformas distintas; ele é opt-in, de modo que um
arquivo comum continua registrando os metadados reais do sistema de arquivos, e não altera a versão do formato (o
arquivo continua sendo v1 em ambos os casos).

As fixtures de revisão 5 e do contêiner 1.1 são fixadas por `MAD/MADTests/MADQLDocumentPersistenceTests.m`
e suas cópias idênticas para Linux e Windows. Elas cobrem a preservação na abertura e no salvamento das
revisões 2/3/4 (nenhuma tabela de extensão, `user_version` inalterado, nenhuma regravação do arquivo);
migração/gravação transacional de revisão 5 e reversão (incluindo recusa em modo somente leitura);
recusas por marcador ausente/duplicado, tabela de extensão ausente, versão de formato/linguagem desconhecida,
digest/raiz malformados e versões contraditórias; uma revisão acima do máximo legível
recusada como não suportada; capacidades de `requirements.plist` no contêiner 1.1
(`query-composition` e `madql-definition`), arquivos 1.0 comuns sem membro de requisitos,
e recusa de capacidade desconhecida; ida e volta canônica, autoridade da estrutura e
verificação de digest; decimais exatos, reutilização `WITH`/nó compartilhado, joins e parâmetros;
preservação de alias/reordenação/predicado/layout na autoria; e falhas de publicação
de atualização/validação de parâmetros. As fixtures de ciclo de vida em nível de processo
`CLI/Tests/run-madql-document-tests.sh` e `CLI/Tests/run-modern-payroll-tests.py` acrescentam
inspeção de contêiner/store, estabilidade de emissão/aplicação canônica e verificações de parâmetro/redação.
A §5 é a parte que ainda não possui uma fixture desse tipo hoje — os arquivos complementares são
descritos aqui com base em medições reais, e nenhum teste falha automaticamente caso essas medições deixem de ser
verdadeiras.

O Stage 3D adiciona verificações compartilhadas de MADQL para junções diretas entre origens, consultas compostas (`UNION ALL`, `UNION`, `INTERSECT`, `EXCEPT`), funções escalares, `CAST` e resto; testes de persistência para linhas de extensão da versão de linguagem 2 na revisão 5 e recusa de capacidade por leitores antigos; aceitação de processo `CLI/Tests/run-madql-stage3d-tests.py` sobre fixtures SQLite portáteis; e evidência de aceitação ao vivo com SQL Server 2022, PostgreSQL 17 e MySQL 8.4 para os cenários A, B e C1, com bancos e papéis descartáveis de teste removidos depois.

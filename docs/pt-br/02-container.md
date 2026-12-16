---
layout: default
lang: pt-BR
---

## 2. O contêiner

```
$ file Music.mad
Music.mad: bzip2 compressed data, block size = 900k
```

O gravador (writer) está em `MADArchiveManager.m:86-100`:

| Propriedade | Valor | Onde |
|---|---|---|
| Formato do arquivo | `pax restricted` | `MADArchiveManager.m:88` |
| Filtro de compressão | bzip2 | `MADArchiveManager.m:95` |
| Arquivos ocultos | **ignorados** | `MADArchiveManager.m:111` |
| Caminhos dos membros | relativos à raiz do arquivo | `MADArchiveManager.m:124-130` |

`pax restricted` significa POSIX pax utilizando apenas as extensões que o formato ustar já cobre, de modo que o
arquivo pode ser lido por qualquer implementação de tar. O bzip2 está presente em todos os gerenciadores de pacotes de
todas as plataformas. **Nada no contêiner é específico da Apple.** Um arquivo `.mad`
pode ser descompactado com `tar xjf` tanto no macOS quanto no Linux e no Windows.

### Membros

Ambos os exemplos distribuídos contêm exatamente estas seis entradas, nesta ordem:

```
AdditionalContent/
StoreContent/
StoreContent/analyitics-wal
StoreContent/analyitics-shm
StoreContent/analyitics
meta.plist
```

`AdditionalContent/` está presente, mas vazio em ambos os exemplos. É o diretório que o
documento utiliza para a miniatura (thumbnail): `MADocument.m:571-583` lê
`thumbnail@2x.png` dali para `extraInformation`, e
`MADURLFactory.m:58-68` constrói esse caminho. Ele é gravado por
`-writeAdditionalContent:toURL:…` (`MADocument.m:617-648`) como parte do
protocolo de conteúdo adicional do `UIManagedDocument`.

`StoreContent/` é o armazenamento persistente do Core Data, nomeado por
`+persistentStoreName` (`MADocument.m:650`), que retorna `@"analyitics"`.

> O nome está com erro de grafia, e está gravado **assim em disco, nos documentos distribuídos**.
> Não se trata de um erro de digitação em um comentário que possa ser corrigido: renomeá-lo altera o
> nome de arquivo do store e quebra todos os arquivos `.mad` existentes. Ele permanece assim, e esta nota existe para que
> o próximo desenvolvedor não tente "consertá-lo".

`meta.plist` contém os metadados próprios do documento, gravados em `MADocument.m:636-644`:

```xml
{
  "generator" => "MAD Designer"
  "version"   => 1
}
```

A versão (`version`) é gravada como `double` (`MADocument.m:611`) e lida de volta como inteiro nos
exemplos. Os consumidores do formato devem aceitar ambos.

### O cabeçalho de capacidades `1.1`

Um documento composto, um documento que contém uma definição MADQL moderna (revisão 5), ou um
documento que exige ambos, grava a versão de formato **1.1** em vez de 1.0 e adiciona um
membro `requirements.plist` ao lado de `meta.plist`. O registro é um pequeno plist XML:

```xml
{
  "format" => 1,
  "requiredCapabilities" => ["query-composition", "madql-definition"]
}
```

Um documento lista apenas as capacidades que exige: `query-composition` para um grafo de composição,
`madql-definition` para uma definição MADQL estruturada de revisão 5, ou ambas quando exige
ambas; uma composição sem definição MADQL lista apenas `query-composition`.
Um leitor verifica cada capacidade exigida contra a compilação antes de abrir o store e
antes de instalar o documento extraído: uma capacidade desconhecida, um registro ausente em um
arquivo 1.1, ou um registro malformado (`format` incorreto, uma lista de capacidades vazia ou
com itens não string, ou XML inválido) produz um erro acionável de "atualize o MAD Designer" em vez de
ler incorretamente o documento. Um leitor que conhece apenas 1.0 recusa um arquivo 1.1, e uma
versão menor de cabeçalho mais nova do que a compilação suporta é recusada antes da extração. Um relatório comum
que não exige nenhuma capacidade permanece **1.0** sem membro de requisitos — o registro
é um acréscimo, então o restante do contêiner fica inalterado. As constantes de versão são
`MADFileFormatMajorVersion`, `MADFileFormatMinorVersion` e
`MADFileFormatCompositionMinorVersion` (usada para ambas as capacidades 1.1), e os
nomes das capacidades são `MADDocumentCapabilityQueryComposition` e
`MADDocumentCapabilityMADQL` em `MAD/Source/MADConstants.m`; o arquivo grava e
verifica o registro em `MADArchiveManager.m`.

**Capacidade do Stage 3D.** Documentos de revisão 5 na versão de linguagem 2 (consultas compostas, funções escalares, `CAST`, resto) também listam `madql-extended` (`MADDocumentCapabilityMADQLExtended` em `MADConstants.m`). Esses documentos listam `madql-definition`, `madql-extended` e, quando compostos, `query-composition`; documentos MADQL básicos mantêm apenas `madql-definition` e versão de linguagem 1. Leitores antigos recusam `madql-extended` antes da extração ou de qualquer gravação.

# Prompt para Claude Code — App macOS de conversão ISO → PBP

> Cole o bloco abaixo inteiro no Claude Code, dentro de uma pasta vazia.

---

## Contexto

Quero construir um app **macOS nativo** que converte imagens de disco de PlayStation 1 (`.cue`, `.bin`, `.iso`, `.img`, e arquivos comprimidos) para o formato **EBOOT.PBP**, usado pelo emulador POPS do PSP/PS3 e por emuladores como DuckStation e Beetle PSX.

**Decisão de arquitetura já tomada — não questione, mas me avise se encontrar um bloqueio real:**
não vamos reimplementar o empacotador PBP. O app é um **shell SwiftUI que encapsula o CLI do PSXPackager** (https://github.com/RupertAvery/PSXPackager), publicado como binário self-contained e embutido no bundle do `.app`. O usuário final nunca instala .NET.

Existe CLI oficial para macOS, mas **não existe GUI para macOS** — é exatamente esse o buraco que o app preenche.

## Stack e restrições

- Swift 6, SwiftUI, macOS 14+ como deployment target
- Apple Silicon primeiro (`osx-arm64`); Intel só se sair de graça
- **Sem App Sandbox** — distribuição via GitHub Releases, fora da App Store
- Concorrência estruturada (`async/await`, actors). Nada de `DispatchQueue` manual
- Sem dependências externas de terceiros no lado Swift
- Localização em **inglês e português do Brasil** desde o início (String Catalog `.xcstrings`)

## Escopo do v1 — implemente exatamente isto e nada além

1. Drag & drop de arquivos e pastas na janela principal
2. Fila de conversão com status e progresso **por item**
3. Nível de compressão 0–9 (padrão 5)
4. Pasta de saída configurável (padrão: mesma pasta do arquivo de entrada)
5. Cancelar item individual e cancelar tudo
6. "Revelar no Finder" ao concluir
7. Log por item, acessível mas escondido por padrão

**Fora do escopo do v1** (não implemente, mas deixe a arquitetura acomodar depois): arte customizada ICON0/PIC0/PIC1/SND0, multi-disco via `.m3u`, extração de PBP de volta para BIN+CUE, templates de nome de arquivo com GameID, cópia direta para PSP montado.

## Regras de negócio que não são óbvias

**Preferência por CUE sobre BIN.** Rips de PS1 costumam ser BIN/CUE com setores de 2352 bytes. Um `.iso` de 2048 bytes/setor perde as trilhas CD-DA — jogos com trilha em áudio saem mudos. Portanto:

- Se o usuário soltar um `.bin` e existir um `.cue` irmão (mesmo nome base, mesma pasta), **use o `.cue`** e registre isso no log do item.
- Se o usuário soltar um `.iso`, aceite, mas marque o item com um aviso discreto na UI de que trilhas de áudio podem ser perdidas.
- Se o usuário soltar uma pasta, varra recursivamente e aplique as mesmas regras, deduplicando (um `.cue` e seu `.bin` viram **um** job, não dois).

**Deduplicação de fila.** O mesmo arquivo de entrada não pode entrar duas vezes na fila enquanto estiver pendente ou em execução.

## Arquitetura pedida

```
Sources/
  App/            — entrypoint, janela, comandos de menu
  Models/         — ConversionJob, JobStatus, ConversionSettings
  Engine/         — PSXPackagerRunner, ProcessRunner, ProgressParser
  Queue/          — ConversionQueue (actor)
  UI/             — DropZoneView, JobListView, JobRowView, SettingsView
  Resources/bin/  — binário psxpackager embutido
Tests/
  ProgressParserTests/
```

Pontos que quero explicitamente bem feitos:

- **`ProcessRunner`**: wrapper genérico e testável sobre `Process`. Streaming de stdout/stderr linha a linha via `AsyncStream`, não acumulando tudo em memória. Encerramento limpo no cancelamento (`terminate()`, e `interrupt()` como fallback com timeout curto).
- **`ProgressParser`**: um `protocol` com implementação concreta que traduz linhas de stdout do `psxpackager -v 4` em eventos tipados (`.progress(Double)`, `.info(String)`, `.warning(String)`, `.error(String)`, `.finished`). Isso precisa ser **puro e unitariamente testável**, sem tocar em `Process`.
- **`ConversionQueue`**: `actor` com concorrência máxima configurável (padrão 1 — a conversão é I/O e CPU pesada, paralelizar demais só piora). Publica estado para a UI via `@Observable`.
- **`PSXPackagerRunner`**: monta os argumentos (`-i`, `-o`, `-l`, `-x`, `-v 4`), localiza o binário embutido em `Bundle.main`, e garante permissão de execução.

## Passo zero, antes de escrever a UI

**Não invente o formato de saída do CLI.** Faça nesta ordem:

1. Clone e publique o CLI:
   ```bash
   dotnet publish PSXPackager/PSXPackager.csproj \
     -c Release -r osx-arm64 --self-contained true \
     -p:PublishSingleFile=true
   ```
2. Rode o binário com `--help` e com uma conversão real de teste em `-v 4`, capture o stdout bruto num arquivo em `Tests/Fixtures/`.
3. **Só então** escreva o `ProgressParser`, com os testes rodando contra esse fixture real.

Se o parsing de progresso se mostrar frágil ou ausente, me avise antes de seguir — prefiro uma barra indeterminada honesta a um progresso inventado por interpolação de tempo. Nunca simule progresso.

## Empacotamento e assinatura

Crie um script `scripts/bundle.sh` que:

1. Publica o CLI self-contained
2. Copia o binário para `Contents/Resources/bin/psxpackager` e aplica `chmod +x`
3. Assina o binário interno **antes** de assinar o app (não use `--deep`, que está deprecado)
4. Assina o `.app` com hardened runtime

Documente no `README.md` que o runtime .NET provavelmente exige as entitlements `com.apple.security.cs.allow-jit` e `com.apple.security.cs.allow-unsigned-executable-memory`. **Valide isso empiricamente** rodando o app assinado e reportando o resultado — não assuma nem uma coisa nem outra.

Pine a versão do PSXPackager usada, em um arquivo `PSXPACKAGER_VERSION`, e registre-a no log de cada conversão.

## Licenciamento

Antes de qualquer coisa relacionada a distribuição, leia o `LICENSE` do repositório do PSXPackager e me diga em uma frase o que ele permite quanto a redistribuir o binário dentro de outro app. Não prossiga com o script de bundle se houver ambiguidade — me pergunte.

## Como quero trabalhar

- Comece propondo a estrutura de arquivos e os tipos principais (assinaturas, sem corpo). Espere meu OK antes de implementar.
- Commits pequenos e atômicos, mensagens em inglês.
- Testes para `ProgressParser` e para a lógica de resolução CUE/BIN/pasta. UI não precisa de teste.
- Quando tiver dúvida entre duas abordagens, **pergunte** em vez de escolher silenciosamente.

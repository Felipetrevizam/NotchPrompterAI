

<img width="128" height="128" alt="logo" src="https://github.com/user-attachments/assets/e8429fed-37be-427c-b7ab-ae0ad7537983" />


# NotchPrompter for macOS

## O que muda em relação ao NotchPrompter original

Este é um fork do [NotchPrompter](https://github.com/jpomykala/NotchPrompter), de Jakub Pomykała, voltado para reuniões e apresentações ao vivo. O botão da App Store logo abaixo baixa o app original. Para usar o que está descrito aqui, [compile este fork](#como-compilar).

O que foi acrescentado:

- Importação de apresentações (PPTX, PDF, TXT e MD) como roteiro, com um `[Slide N]` por slide.
- "Seguir minha fala": o roteiro acompanha o que você lê em voz alta e espera quando você improvisa.
- Sincronização com o slide aberto no PowerPoint ou no Keynote.
- Gravação da pergunta, pelo áudio do computador ou pelo microfone, com a resposta do Claude no lugar do roteiro.
- Respostas curtas para ler em voz alta, baseadas nos seus documentos, pela assinatura do Claude Code ou pela API.
- Uma aba de perguntas previstas, para cadastrar as respostas que você já preparou.
- Painel lateral e barra de ferramentas flutuante para controlar o prompter.
- Um servidor MCP para preparar a reunião a partir de um chat do Claude.
- Texto posicionado abaixo da câmera nos MacBooks com notch.
- Compilação sem abrir o Xcode, com `./scripts/build-app.sh`.

Também há correções na rolagem, nos atalhos globais, na opacidade e no ícone da barra de menus.

A licença continua a mesma do original: uso não comercial (veja [LICENSE](LICENSE)).

Super simple-to-use, always-on-top floating text prompter for macOS.
Perfect for quick videos or keeping important text visible while you work.

<a href="https://apps.apple.com/pl/app/notchprompter/id6760967658?mt=12">
  <img src="download.svg" alt="Download on the Mac App Store" width="250">
</a>

## Features
- Always on top
- **Not visible on screen recording apps**
- Voice activation
- Minimalist design
- Quick options
- Customizable speed, size, font style
- Multi-monitor support
- [Multi-language support](https://simplelocalize.io/suggestions/?id=f1f11f9305dc44a2872b6a154dea6edc)
- Custom position

## Detalhes do fork

O app usa os frameworks da Apple. A transcrição é feita no próprio Mac quando o idioma permite; caso contrário, passa pelo servidor da Apple. As respostas vêm do Claude, pelo Claude Code ou pela API.

### Como funciona

- **Importar apresentação** (aba *Script*): PPTX (usa as notas do orador de cada slide; sem notas, o texto do slide), PDF (texto por página) e TXT/MD. O roteiro ganha um cabeçalho `[Slide N]` por slide.
- **Seguir minha fala** (aba *Voice* ou menu da barra): o microfone é transcrito pelo reconhecimento de fala da Apple (no próprio Mac quando o idioma permite) e o prompter acompanha o trecho que você está lendo. As palavras já lidas ficam esmaecidas; se você improvisar, o prompter espera; para pular um trecho grande, continue lendo de onde quer ir e ele confirma o salto depois de umas dez palavras.
- **Ouvir a reunião** (aba *Reunião*): captura o áudio do sistema (os outros participantes) com ScreenCaptureKit, sem o áudio do próprio app, e transcreve. Depois de ~1,2 s de silêncio a frase é fechada; se parecer uma pergunta (termina com "?" ou tem "como", "qual", "quanto", "por que", "vocês podem", "what", "how"...), o Claude responde sozinho (dá para desligar). Também há o botão **Responder a última fala** e um campo para digitar a pergunta.
- **Respostas do Claude**, pela sua assinatura do Claude Code ou pela API, com base numa pasta de documentos sua (.txt, .md, .csv, .pdf, .docx, .pptx): um texto curto em primeira pessoa, para ler em voz alta, no jeito de falar do seu roteiro, com a fonte entre colchetes no fim, ou "Fora da base" quando a base não tem a resposta. O roteiro também entra na base, antes dos documentos. A resposta aparece no prompter, no lugar do roteiro (R ou ⌃⌥R volta ao mesmo ponto), e na lista da aba *Reunião*. O prompter pode ser ocultado de gravações e compartilhamentos de tela.
- **Gravar a pergunta** (botão do microfone no painel lateral ou ⌃⌥Q): grava o áudio do computador ou o microfone, para depois de alguns segundos de silêncio (ou num segundo clique) e envia ao Claude.

### Como compilar

Precisa do macOS 14 ou mais novo e do Xcode ou das Command Line Tools (`xcode-select --install`).

```bash
./scripts/build-app.sh
```

O script tenta `swift build`; se o SwiftPM não funcionar na máquina, compila direto com `swiftc` (baixando o pacote [HotKey](https://github.com/soffes/HotKey) para `.build/deps`). O app é montado e assinado (assinatura ad hoc) em `~/Applications/NotchPrompter.app`, fora de pastas sincronizadas com o iCloud, que atrapalham a assinatura. Para outro lugar: `APP_DIR=/caminho ./scripts/build-app.sh`.

Abrir: `open ~/Applications/NotchPrompter.app` (o ícone aparece na barra de menus).

Testes do núcleo (alinhador da fala, detector de perguntas, leitura de PPTX/DOCX, protocolo da API):

```bash
./scripts/run-core-tests.sh
```

Com um toolchain completo, `swift test` roda os mesmos casos.

### Permissões que o macOS vai pedir

- **Microfone**: para *Seguir minha fala* e a ativação por voz.
- **Reconhecimento de fala**: para transcrever a sua fala e a da reunião.
- **Gravação de Tela e Áudio do Sistema**: para *Ouvir a reunião* (só o áudio é usado). Depois de permitir em Ajustes do Sistema → Privacidade e Segurança, feche e abra o app de novo.

**O Ditado do macOS precisa estar ligado** (Ajustes do Sistema → Teclado → Ditado). O reconhecimento de fala da Apple usado por *Seguir minha fala* e *Ouvir a reunião* depende dele; com o Ditado desligado, o app mostra o aviso com um botão para abrir os Ajustes. Não precisa da chave da API.

A aba *Voice* mostra o estado das permissões, as últimas palavras ouvidas e em que palavra do roteiro você está. O campo **Testar sem microfone** move o prompter até o trecho digitado, para conferir o alinhamento sem falar.

O app é assinado com um requisito fixo pelo bundle id, então o macOS reconhece as recompilações como o mesmo app e não pede as permissões de novo.

### De onde vêm as respostas

Na aba *Reunião* há dois provedores. Tudo funciona pela assinatura; a API é só uma alternativa.

- **Assinatura do Claude (padrão)**: usa o `claude` (Claude Code) já instalado e logado neste Mac, com a sua assinatura. Não precisa de chave nem gasta créditos de API. O app procura o `claude` pelo shell de login e em `~/.local/bin`, `/opt/homebrew/bin` e `/usr/local/bin`; se não achar ou se não estiver logado, mostra o erro (rode `claude` no Terminal e entre na sua conta). Ele roda sem ferramentas (só responde texto, não lê nem edita arquivos), numa pasta vazia em `~/Library/Caches/NotchPrompter`, e sem `ANTHROPIC_API_KEY` no ambiente. Um processo fica aberto entre as perguntas: medido aqui, a primeira palavra chega em ~0,7 s com o Sonnet (cerca de 1,2 s quando o processo precisa abrir). Modelos: Sonnet (padrão), Haiku ou Opus.
- **API com chave (opcional)**: chamada direta à API de Mensagens, gastando créditos da conta da API. Cole a chave e clique em **Salvar no Keychain**; ela fica só no Keychain deste Mac. Também vale a variável `ANTHROPIC_API_KEY`, rodando o binário direto (o `open` não repassa variáveis): `ANTHROPIC_API_KEY=... ~/Applications/NotchPrompter.app/Contents/MacOS/NotchPrompter`. Modelos: Claude Opus 5.5 (padrão), Sonnet 5.5, Haiku 5.5 e Fable 5.2, com esforço baixo para responder rápido e a base em cache de prompt.

Nunca coloque chaves em arquivos do repositório; `.env` e afins estão no `.gitignore`.

### Base de conhecimento

Escolha na aba *Reunião* uma pasta com seus documentos (PDF, DOCX, PPTX, MD, TXT, CSV, inclusive em subpastas). O app lê o texto deles e manda junto com cada pergunta, para o Claude responder com base neles e citar o arquivo; se a resposta não estiver lá, ele diz "Fora da base". A aba mostra quantos arquivos e quantas palavras foram carregados, e o botão **Recarregar** lê a pasta de novo depois de você mudar os arquivos. Cada pergunta leva também as últimas perguntas e respostas e o último minuto de transcrição.

### Conversa de contexto e texto colado

- **Perguntas previstas** (aba própria nos Ajustes): cadastre as perguntas que espera receber e as suas respostas. Quando a pergunta da reunião tem o mesmo sentido de uma delas, mesmo com outras palavras, a resposta cadastrada aparece quase ao pé da letra, com a marca `[prevista]`. Dá para buscar, ordenar, duplicar e importar ou exportar um arquivo Markdown com um bloco por pergunta; importar nunca apaga as que já existem e guarda antes uma cópia em `~/Library/Application Support/NotchPrompter/backups`. A lista fica só neste Mac e é a mesma do MCP.

  ```
  ## Pergunta aqui?
  Resposta aqui, em quantos parágrafos quiser.
  Fonte: relatório, cap. 5
  Palavras-chave: prazo, entrega
  ```

- **Conversa de contexto**: um seletor lista as conversas recentes do Claude Code (app ou terminal), lidas de `~/.claude/projects` (data, pasta e título). Ao escolher uma, o app extrai só o texto dela (pedidos e respostas, sem ferramentas; nas muito longas, o primeiro pedido e a parte mais recente, até ~120 mil caracteres) e manda junto com a base. A conversa original não é alterada e não recebe as perguntas da reunião.
  Também testei retomar a conversa com `claude --resume <id> --fork-session`: a primeira palavra saiu no mesmo tempo, mas cada abertura carrega a conversa inteira com ferramentas (150 mil tokens numa conversa de 5 MB, contra 23 mil extraindo o texto). Por isso o app extrai o texto e mantém o processo aberto.
- **Colar contexto**: conversas do claude.ai (site ou app) não ficam neste Mac e não há forma oficial de lê-las. Copie o trecho importante e cole no campo, ou importe arquivos .md/.txt. O texto fica salvo só em `~/Library/Application Support/NotchPrompter/contexto-colado.txt`.

As respostas citam `[conversa]` e `[contexto]` quando vêm dessas fontes.

Diagnóstico sem interface: `~/Applications/NotchPrompter.app/Contents/MacOS/NotchPrompter --knowledge <pasta> [--context-session <id>] --ask "pergunta"` responde e grava o tempo e o texto em `~/Library/Caches/NotchPrompter/diagnostic.log`. `--install-mcp` faz o mesmo que o botão **Instalar no Claude** e grava o relatório no mesmo arquivo.

### Barra de ferramentas

Uma barra compacta aparece logo abaixo do prompter (também oculta em gravações e compartilhamentos de tela). Arraste pela alça à esquerda; duplo clique na alça a devolve para baixo do prompter. Botões: mostrar/esconder o prompter, voltar ao início, slide anterior/próximo (pula para os cabeçalhos `[Slide N]`), rolar/pausar, **Seguir minha fala** (com indicador de nível do microfone), **Ouvir a reunião**, **Responder a última fala**, campo de pergunta rápida, fonte A−/A+, importar apresentação, Ajustes e ocultar a barra. A bolinha de status fica verde ouvindo, azul enquanto o Claude responde e laranja com erro (passe o mouse para ver o motivo). O menu da barra de menus tem os mesmos itens principais e a opção **Barra de ferramentas** para mostrá-la de novo.

### Sincronizar com o slide (PowerPoint e Keynote)

Com **Sincronizar com o slide** ligado (botão de slides na barra de ferramentas, ou no menu da barra de menus), o app lê uma vez por segundo, por AppleScript, o slide aberto no PowerPoint ou no Keynote. Vale tanto para a apresentação em andamento quanto para a janela de edição, e a apresentação em andamento tem prioridade. O app nunca abre esses programas: só lê quando já estão abertos.

- Quando o slide muda, o prompter salta para o `[Slide N]` correspondente. Com **Seguir minha fala** ligado, a fala continua acompanhando dentro do slide; só a troca de slide reposiciona.
- A barra mostra a fonte e o slide, por exemplo "PowerPoint · slide 4/12".
- Se o número de slides da apresentação não for igual ao número de `[Slide N]` do roteiro, o app avisa em vez de saltar para o lugar errado. Importe a mesma apresentação para o roteiro bater.
- Na primeira vez, o macOS pede permissão para o NotchPrompter controlar o PowerPoint ou o Keynote. Se você negar, a barra fica laranja; clique no botão para abrir Ajustes do Sistema → Privacidade e Segurança → Automação.
- PDF: o Preview e o Acrobat não informam a página atual de forma confiável sem ler a tela, então não há sincronização para PDF. Para sincronizar, abra o PDF no Keynote ou no PowerPoint.
- O `get_status` do MCP mostra o slide lido, e `prompter_control` aceita `slide_sync_on` e `slide_sync_off`.

### Preparar a reunião por um chat do Claude (MCP)

O app traz um servidor MCP (`NotchPrompter.app/Contents/MacOS/notchprompter-mcp`). Na aba *Reunião*, **Instalar no Claude** registra esse servidor:

- no app Claude (Desktop), acrescentando `notchprompter` em `mcpServers` de `~/Library/Application Support/Claude/claude_desktop_config.json`, sem mexer nas outras entradas e com um backup `claude_desktop_config.backup-<data>.json` na mesma pasta. Depois, feche o app Claude (⌘Q) e abra de novo;
- no Claude Code, com `claude mcp add --scope user notchprompter -- <executável>` (vale para todas as pastas).

Se as ferramentas não aparecerem num chat do app Claude, o app ainda não foi reiniciado: ele só lê `claude_desktop_config.json` ao abrir. Feche com ⌘Q (fechar a janela não basta) e abra de novo. O log `~/Library/Logs/Claude/main.log` deve mostrar `Connected to notchprompter`. O app aparece como **NotchPrompter AI**, para não ser confundido com o NotchPrompter original.

Em qualquer chat, peça, por exemplo: *"prepare o teleprompter para a reunião de amanhã com este roteiro e o contexto desta conversa"*. O chat usa as ferramentas:

| Ferramenta | O que faz |
|---|---|
| `get_status` | roteiro atual (resumo, slides, posição), contexto, base, notas, perguntas previstas e modos ligados |
| `set_script(text, title?)` | define o roteiro (use `[Slide N]` e `[notas]`) |
| `import_presentation(path)` | importa PPTX, PDF, TXT ou MD do Mac |
| `set_meeting_context(text, title?, replace?)` | acrescenta (ou substitui) o contexto da reunião; é assim que o chat manda o conteúdo da conversa |
| `set_knowledge_folder(path)` | escolhe a pasta de documentos |
| `add_knowledge_note(title, text)` | nota extra na base |
| `add_expected_qa(question, answer)` | pergunta prevista com resposta preparada; o Claude da reunião usa primeiro |
| `clear_meeting_prep(include_context?)` | apaga notas e perguntas previstas (e o contexto, se pedido) |
| `prompter_control(action)` | play, pause, reset, show, hide, next_slide, previous_slide, toggle_toolbar, slide_sync_on, slide_sync_off |

Funciona no app Claude (Desktop) e no Claude Code. O claude.ai no navegador não acessa servidores locais. As entradas são validadas e limitadas (por exemplo, 300 mil caracteres por roteiro ou contexto).

O servidor conversa com o app por um socket Unix em `~/Library/Application Support/NotchPrompter/control.sock` (pasta 700, socket 600, só aceita processos do mesmo usuário; nada escuta na rede). Se o app estiver fechado, o servidor o abre.

**Conversas do chat do Claude:** o app Claude guarda as conversas na nuvem; no Mac fica só o cache interno do Electron (IndexedDB), sem formato estável e legível. Por isso elas não aparecem no seletor *Conversa de contexto* (que lista só as do Claude Code). Para usá-las, peça no chat: *"envie o contexto desta conversa para o teleprompter"*, e ele usa `set_meeting_context`.

Teste manual por JSON-RPC: `printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}' '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_status"}}' | ~/Applications/NotchPrompter.app/Contents/MacOS/notchprompter-mcp`

### Atribuição e licença

Baseado no [NotchPrompter](https://github.com/jpomykala/NotchPrompter), de Jakub Pomykała. A licença original (arquivo `LICENSE`) continua valendo para este fork: uso pessoal e **não comercial**, sem venda nem redistribuição sob outra licença, mantendo o aviso de copyright.

## Screenshot

<img width="1465" height="780" alt="screen-frame-no-text" src="https://github.com/user-attachments/assets/8fcca82b-2628-4fcf-8b64-28e19474703b" />

## Translations
Translations are made via DeepL, so they might be incorrect in some places, but feel free to [suggest better translations!](https://simplelocalize.io/suggestions/?id=f1f11f9305dc44a2872b6a154dea6edc).


## Star History

[![Star History Chart](https://star-history.dera.page/svg?repos=jpomykala/NotchPrompter&type=date&legend=top-left)](https://star-history.dera.page/#jpomykala/NotchPrompter&type=date&legend=top-left)

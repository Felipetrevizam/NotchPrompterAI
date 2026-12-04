

<img width="128" height="128" alt="logo" src="https://github.com/user-attachments/assets/e8429fed-37be-427c-b7ab-ae0ad7537983" />


# NotchPrompter for macOS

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

## Teleprompter para reuniões

Este fork acrescenta ao NotchPrompter funções para usar o prompter em reuniões e apresentações ao vivo.
Tudo roda no Mac com frameworks da Apple; a única chamada externa é à API do Claude, para as respostas.

### O que foi adicionado

- **Importar apresentação** (aba *Script*): PPTX (usa as notas do orador de cada slide; sem notas, o texto do slide), PDF (texto por página) e TXT/MD. O roteiro ganha um cabeçalho `[Slide N]` por slide.
- **Seguir minha fala** (aba *Voice* ou menu da barra): o microfone é transcrito pelo reconhecimento de fala da Apple (no próprio Mac quando o idioma permite) e o prompter acompanha o trecho que você está lendo. As palavras já lidas ficam esmaecidas; se você improvisar, o prompter espera; para pular um trecho grande, continue lendo de onde quer ir e ele confirma o salto depois de duas detecções.
- **Ouvir a reunião** (aba *Reunião*): captura o áudio do sistema (os outros participantes) com ScreenCaptureKit, sem o áudio do próprio app, e transcreve. Depois de ~1,2 s de silêncio a frase é fechada; se parecer uma pergunta (termina com "?" ou tem "como", "qual", "quanto", "por que", "vocês podem", "what", "how"...), o Claude responde sozinho (dá para desligar). Também há o botão **Responder a última fala** e um campo para digitar a pergunta.
- **Respostas do Claude**, pela sua assinatura do Claude Code ou pela API, com base numa pasta de documentos sua (.txt, .md, .csv, .pdf, .docx, .pptx): de 2 a 4 tópicos curtos, com a fonte entre colchetes, ou "Fora da base" quando a pasta não tem a resposta. A resposta aparece numa faixa embaixo do prompter (oculta em gravações e compartilhamentos de tela, como o resto do prompter) e na lista da aba *Reunião*.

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

- **Conversa de contexto**: um seletor lista as conversas recentes do Claude Code (app ou terminal), lidas de `~/.claude/projects` (data, pasta e título). Ao escolher uma, o app extrai só o texto dela (pedidos e respostas, sem ferramentas; nas muito longas, o primeiro pedido e a parte mais recente, até ~120 mil caracteres) e manda junto com a base. A conversa original não é alterada e não recebe as perguntas da reunião.
  Também testei retomar a conversa com `claude --resume <id> --fork-session`: a primeira palavra saiu no mesmo tempo, mas cada abertura carrega a conversa inteira com ferramentas (150 mil tokens numa conversa de 5 MB, contra 23 mil extraindo o texto). Por isso o app extrai o texto e mantém o processo aberto.
- **Colar contexto**: conversas do claude.ai (site ou app) não ficam neste Mac e não há forma oficial de lê-las. Copie o trecho importante e cole no campo, ou importe arquivos .md/.txt. O texto fica salvo só em `~/Library/Application Support/NotchPrompter/contexto-colado.txt`.

As respostas citam `[conversa]` e `[contexto]` quando vêm dessas fontes.

Diagnóstico sem interface: `~/Applications/NotchPrompter.app/Contents/MacOS/NotchPrompter --knowledge <pasta> [--context-session <id>] --ask "pergunta"` responde e grava o tempo e o texto em `~/Library/Caches/NotchPrompter/diagnostic.log`.

### Atribuição e licença

Baseado no [NotchPrompter](https://github.com/jpomykala/NotchPrompter), de Jakub Pomykała. A licença original (arquivo `LICENSE`) continua valendo para este fork: uso pessoal e **não comercial**, sem venda nem redistribuição sob outra licença, mantendo o aviso de copyright.

## Screenshot

<img width="1465" height="780" alt="screen-frame-no-text" src="https://github.com/user-attachments/assets/8fcca82b-2628-4fcf-8b64-28e19474703b" />

## Translations
Translations are made via DeepL, so they might be incorrect in some places, but feel free to [suggest better translations!](https://simplelocalize.io/suggestions/?id=f1f11f9305dc44a2872b6a154dea6edc).


## Star History

[![Star History Chart](https://star-history.dera.page/svg?repos=jpomykala/NotchPrompter&type=date&legend=top-left)](https://star-history.dera.page/#jpomykala/NotchPrompter&type=date&legend=top-left)

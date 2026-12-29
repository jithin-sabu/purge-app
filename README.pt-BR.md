<div align="center">

  <img src="Assets/purge-iOS-Default-1024x1024@1x.png" width="128" alt="Ícone do app Purge" />

  <h1>Purge</h1>

  <p><b>Libere espaço no seu Mac. Com segurança.</b></p>

  <p><a href="README.md">English</a> | <a href="README.zh-CN.md">简体中文</a> | <a href="README.ru.md">Русский</a> | <a href="README.uk.md">Українська</a> | <a href="README.ar.md">العربية</a> | <a href="README.tr.md">Türkçe</a> | Português (Brasil)</p>

  <p>
    Um app nativo para Mac, gratuito e de código aberto, que limpa o cache e a tralha que o seu Mac acumula sozinho.<br/>
    Por padrão, os arquivos vão para o Lixo, então você pode recuperá-los.
  </p>

<p>
  <a href="https://purgemac.com"><img src="https://img.shields.io/badge/website-purgemac.com-blueviolet?logo=data:image/svg%2bxml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAyNCAyNCIgZmlsbD0ibm9uZSIgc3Ryb2tlPSJ3aGl0ZSIgc3Ryb2tlLXdpZHRoPSIyIiBzdHJva2UtbGluZWNhcD0icm91bmQiIHN0cm9rZS1saW5lam9pbj0icm91bmQiPjxjaXJjbGUgY3g9IjEyIiBjeT0iMTIiIHI9IjEwIi8+PHBhdGggZD0iTTIgMTJoMjAiLz48cGF0aCBkPSJNMTIgMmExNS4zIDE1LjMgMCAwIDEgNCAxMCAxNS4zIDE1LjMgMCAwIDEtNCAxMCAxNS4zIDE1LjMgMCAwIDEtNC0xMCAxNS4zIDE1LjMgMCAwIDEgNC0xMHoiLz48L3N2Zz4K" alt="Site" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/jithin-sabu/purge-app/build.yml?branch=main&label=build" alt="Status do build" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/blob/main/LICENSE"><img src="https://img.shields.io/github/license/jithin-sabu/purge-app?color=blue" alt="Licença: MIT" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><img src="https://img.shields.io/github/v/release/jithin-sabu/purge-app?label=latest&color=red" alt="Versão mais recente" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/releases"><img src="https://img.shields.io/github/downloads/jithin-sabu/purge-app/total?label=downloads&color=orange" alt="Total de downloads" /></a>
  <a href="https://github.com/jithin-sabu/purge-app/stargazers"><img src="https://img.shields.io/github/stars/jithin-sabu/purge-app?color=yellow" alt="Estrelas no GitHub" /></a>
</p>

<p>
  <a href="https://trendshift.io/repositories/64435" target="_blank"><picture><source media="(prefers-color-scheme: dark)" srcset="https://trendshift.io/api/badge/repositories/64435?theme=dark"><img src="https://trendshift.io/api/badge/repositories/64435?theme=light" alt="jithin-sabu/purge-app | Trendshift" width="250" height="55"/></picture></a>
</p>

  <p>
    <a href="https://github.com/jithin-sabu/purge-app/releases/latest"><b>Baixar</b></a>
    &nbsp;·&nbsp;
    <a href="#instalação">Guia de instalação</a>
    &nbsp;·&nbsp;
    <a href="#compilar-a-partir-do-código-fonte">Compilar a partir do código-fonte</a>
    &nbsp;·&nbsp;
    <a href="#segurança">Segurança</a>
  </p>

  <img src="Assets/github-hero.png" width="720" alt="Purge analisando um Mac em busca de cache que pode ser limpo" />

</div>

---

O seu Mac se enche de arquivos que você nunca pediu: caches de apps, logs, instaladores antigos, pastas de build, simuladores, downloads esquecidos e os restos de apps que você apagou há muito tempo. O Purge encontra esses arquivos e explica em linguagem simples o que cada um é e se é seguro removê-lo. Depois limpa os seguros com um clique.

Os arquivos vão para o Lixo, e o Purge nunca o esvazia, então você pode recuperá-los. Algumas coisas são apagadas para sempre, e a seção [O que vai para o Lixo](#o-que-vai-para-o-lixo) lista quais são.

## Instalação

O Purge precisa do macOS 13 ou posterior.

**Com o Homebrew**

```bash
brew install --cask purge
```

**Ou baixe o app**

1. Baixe o `.dmg` da [versão mais recente](https://github.com/jithin-sabu/purge-app/releases/latest).
2. Abra o arquivo e arraste o Purge para Aplicativos.
3. Abra o Purge. Ele é notarizado pela Apple, então abre sem passos extras.

<details>
<summary>Verifique o seu download (opcional)</summary>

Toda versão desde a v1.4.0 tem um arquivo `.dmg.sha256`. Baixe-o na mesma pasta do `.dmg` e rode a verificação nessa pasta. Este exemplo usa Downloads:

```bash
cd ~/Downloads
shasum -a 256 -c Purgev*.dmg.sha256
```

Um resultado que termina em `OK` significa que o arquivo é exatamente o que foi publicado.

</details>

**O Acesso Total ao Disco é opcional.** Sem ele, o Purge analisa Caches de Apps e Ferramentas Dev. Com ele, o Purge também encontra caches de apps da App Store, arquivos grandes, apps instalados e restos de apps apagados. O Purge pergunta no fim da primeira execução. Para dar o acesso depois, clique em **Olhar mais a fundo**, depois em **Deixe o Purge entrar**, e ative a chave do Purge nos Ajustes do Sistema. Você pode desativá-la de novo quando quiser.

## Recursos

### Visão Geral

- Uma barra para o disco inteiro. Usado, livre e total vêm direto do volume, então batem com os Ajustes do Sistema.
- Uma linha para cada categoria, com o tamanho e a fatia do disco: Caches de Apps, Ferramentas Dev, Arquivos Grandes, apps instalados e restos de apps apagados. Clique em uma linha para abrir a aba dela.
- **Todo o resto** abre um mapa somente leitura do resto do disco: os seus próprios arquivos, o espaço que você libera em outro app (Fotos, Mail, o Lixo) e o que o macOS gerencia.
- **Limpar Itens Seguros** move todos os itens marcados como Seguro para Limpar para o Lixo depois de uma única confirmação.
- **Oculto em Dados do Sistema** mostra os snapshots locais do Time Machine e, no macOS 27, os modelos da Apple Intelligence, que o macOS não oferece nenhuma opção para remover.

### Caches de Apps

- Pastas de cache de cada app em `~/Library/Caches` e nos contêineres de apps em sandbox, cada uma com o nome do app, o ícone e uma explicação curta.
- Tralha do sistema: logs de apps, relatórios de falhas, instaladores antigos do macOS e restos de arquivos de atualização do macOS.
- Editores de vídeo: o cache de mídia que o Premiere Pro e o After Effects compartilham, o cache de renderização do DaVinci Resolve e os projetos do VN. Cada projeto tem sua própria linha Verifique Antes, com os clipes que o VN copiou para ele. O Purge só move um projeto com o VN fechado.
- Quando um app guarda caches em vários lugares, eles aparecem em uma só linha.

### Ferramentas Dev

- Caches do Xcode (Derived Data, Archives, Device Support), Homebrew, npm, pnpm, Yarn, CocoaPods, Gradle, Flutter, Docker Desktop, VS Code, Cursor, JetBrains, Cargo, Terraform e outros.
- Pastas de build do Xcode que o `xcodebuild -derivedDataPath` colocou fora do Derived Data. Cada uma é Verifique Antes e mostra o nome do projeto de onde veio.
- Worktrees do Git: worktrees vinculadas sem nada fora de commit, cujos commits já estão no branch padrão ou ficam no branch delas. Cada uma é Verifique Antes, junto com as pastas de build do Xcode geradas a partir dela, agrupadas por estarem mescladas ou não. Ative Mostrar pull requests do GitHub nos Ajustes (desligado por padrão) para ver, pelo GitHub CLI, quais pull requests foram fechados ou ainda estão abertos. A worktree e a entrada do Git para ela vão juntas para o Lixo, e o branch fica. Arquivos ignorados nela, como .env, vão junto. Worktrees com mudanças sem commit, um stash, uma trava ou em uso por um programa não aparecem. Nem as que o Purge não consegue verificar com segurança: as que ficam no iCloud ou em outras pastas sincronizadas, ou num repositório com submódulos ou com filtros ou drivers de merge do git próprios.
- Simuladores de iOS, runtimes de simulador e o Metal Toolchain opcional do Xcode.
- Pastas de build em projetos em que você não trabalha mais: `node_modules`, ambientes virtuais do Python, `target` do Rust, saída de build do Flutter, `Pods` e outras, agrupadas por projeto. Você escolhe a idade mínima do projeto, de 1 mês a 2 anos. A idade conta a partir da última mudança em qualquer lugar do projeto, incluindo atividade do git, e um projeto com um terminal ou servidor de desenvolvimento rodando nele nunca aparece. Um projeto em que você ainda trabalha mostra só as pastas de build com mais de 100 MB, como `target` do Rust, `.turbo` e `.next`, como Verifique Antes.
- A pasta de build que o Cargo compartilha entre projetos Rust, quando você define uma com `CARGO_TARGET_DIR`, `CARGO_BUILD_TARGET_DIR` (lida quando `CARGO_TARGET_DIR` não está definida) ou `build.target-dir`. Ela é Verifique Antes, porque cada projeto que a usa é compilado do zero. O Purge lê essa configuração do próprio ambiente, do launchd e do arquivo de configuração do próprio Cargo em `$CARGO_HOME` (`~/.cargo` por padrão), não de um perfil do shell nem do `.cargo/config.toml` de um projeto. As duas variáveis precisam de um caminho absoluto: um relativo, como `../cargo-target`, não mostra nenhuma linha.
- Worktrees do Git que ferramentas de programação com IA deixaram para trás, quando o repositório delas não as lista mais.
- Sessões do Claude Code: conversas passadas de projetos cuja pasta não existe mais, ou que você não usa há tanto tempo quanto diz "Projetos contam como inativos após". Cada projeto tem sua própria linha Verifique Antes. Só as sessões vão para o Lixo. As notas de memória do projeto ficam.

<p align="center">
  <img src="Assets/readme/dev-tools.png" width="600" alt="Ferramentas Dev listando caches com os rótulos Seguro para Limpar e Verifique Antes" />
</p>

### Arquivos Grandes

- Arquivos grandes em Documentos, Mesa, Downloads, Filmes, Música e Imagens, e em qualquer pasta ou disco que você adicionar.
- Filtre por tamanho e pela última vez que você usou um arquivo, ou por tipo: vídeos, imagens, arquivos compactados, documentos, máquinas virtuais e outros.
- Máquinas virtuais do Parallels, UTM, VMware Fusion, VirtualBox e Tart, uma linha por VM. Uma VM em uso fica fora da lista.
- **Instaladores** lista as imagens de disco e os pacotes que ficaram em Downloads e na Mesa, de qualquer tamanho.
- **Duplicados** encontra cópias idênticas byte a byte e sugere qual manter.
- **Modelos de IA** lista os modelos locais, uma linha por modelo, do Ollama, LM Studio, cache do Hugging Face, Whisper, GPT4All, Jan, Draw Things e outros. No Ollama, o tamanho conta só o que apagar o modelo liberaria.
- **Manter Só no iCloud** libera o espaço que um arquivo do iCloud ocupa neste Mac e o mantém no iCloud, igual ao Remover Download do Finder.
- Visualização Rápida e Mostrar no Finder em todas as linhas.
- Fotos, Música e as bibliotecas de outros apps ficam intocadas.

<p align="center">
  <img src="Assets/readme/large-files.png" width="600" alt="Arquivos Grandes listando modelos de IA, downloads grandes e uma cópia duplicada" />
</p>

### Desinstalador

- Remove um app junto com os caches, preferências, contêineres, estado salvo, logs e auxiliares de início dele. Se você mesmo arrastar um app para o Lixo, tudo isso fica para trás.
- Uma tela de revisão lista cada item com o caminho e o tamanho antes de qualquer coisa ser movida. A correspondência é rígida, e tudo o que outro app instalado ainda usa é mantido e marcado.
- O Purge pede para um app aberto encerrar e nunca força o encerramento. Se o app não encerrar, ele continua instalado.
- **Restos** encontra arquivos de apps que você já apagou. **Ferramentas de Linha de Comando** remove ferramentas instaladas por um script pelo Homebrew, npm, pnpm, pipx, uv ou Cargo, ou com `go install`.
- Opcional: revise os restos de um app assim que você apagá-lo, ou clique com o botão direito em um app no Finder e escolha **Desinstalar com o Purge**.

<p align="center">
  <img src="Assets/readme/uninstaller.png" width="600" alt="Tela de revisão do Desinstalador listando o VLC e os restos dele" />
</p>

### Limpeza agendada

- Ative **Limpar automaticamente** em **Ajustes → Limpeza** e escolha semanal, mensal, a cada 3 meses ou o seu próprio intervalo.
- As limpezas agendadas pegam só itens marcados como Seguro para Limpar e os movem para o Lixo. Na primeira vez, o Purge lista tudo o que moveria e espera por você.
- O Purge avisa quando uma limpeza está pendente e a executa na próxima vez que você abrir o Purge. Ele nunca limpa em segundo plano.
- O **Histórico de limpeza** em **Ajustes → Atualizações e Histórico** mostra cada limpeza, o que ela moveu e quanto espaço liberou.

### Em todo lugar

- **Barra de menus**: um ícone opcional que mostra quanto espaço você pode liberar e faz uma limpeza segura.
- **Atalhos e Spotlight**: Procurar Tralha, Limpar Tralha Segura e Desinstalar um App.
- **Idiomas**: inglês, chinês simplificado, russo, turco, árabe, português do Brasil e japonês. O Purge segue o idioma do seu sistema.

Cada recurso e ajuste está descrito em [Purge em detalhes](docs/features.md) (em inglês).

## Rótulos de segurança

Todo item que o Purge mostra tem um rótulo e uma explicação em linguagem simples.

| Rótulo | Significado |
| --- | --- |
| **Seguro para Limpar** | Só dados que o app recria sozinho, como um cache ou uma pasta de build. |
| **Verifique Antes** | Provavelmente pode ser removido, mas pode custar algo a você: uma recriação lenta, um download ou um ajuste. Leia a explicação antes. |

Limpar Itens Seguros e as limpezas agendadas pegam só itens marcados como Seguro para Limpar. Pastas que o Purge não reconhece nem aparecem.

## O que vai para o Lixo

Arquivos e pastas vão para o Lixo, e o Purge nunca o esvazia. Algumas coisas não podem ir para o Lixo, então o Purge as apaga para sempre. Ele avisa isso em todo lugar onde você as escolhe e nunca as marca como Seguro para Limpar:

- Simuladores de iOS e runtimes de simulador, pelo `simctl` do Xcode
- O Metal Toolchain do Xcode, que o Xcode baixa de novo quando um projeto precisa dele
- Snapshots locais do Time Machine. O Purge mantém o mais recente, todos os mantidos de um backup e qualquer um em uso ou protegido pelo macOS
- Os modelos da Apple Intelligence no macOS 27, que o Purge pode baixar de novo
- Ferramentas de linha de comando e apps do Homebrew, quando você escolhe removê-los com o gerenciador de pacotes deles

Se você ativar **Oferecer para apagar itens limpos permanentemente** nos Ajustes, a tela final de uma limpeza que você inicia oferece **Apagar Agora…** abaixo do botão OK. Fica desativado até você ativar. Quando você confirma, ele apaga só o que aquela limpeza moveu para o Lixo e não mexe em mais nada lá. Uma pasta é apagada com tudo o que estiver dentro dela naquele momento. Precisa do Acesso Total ao Disco.

A pasta do Docker Desktop vai para o Lixo. O Purge não roda `docker system prune`.

## Segurança

O Purge apaga arquivos, então a segurança vem em primeiro lugar.

- **Lixo por padrão**: Fora a lista curta acima, tudo o que o Purge remove vai para o Lixo.
- **Só a lista de permissões**: O Purge limpa só lugares que estão na lista de permissões de segurança dele e nunca toca no que não reconhece. A [página de segurança](https://purgemac.com/safety/) lista todos eles.
- **Verificado de novo na hora de apagar**: Logo antes de qualquer coisa ser movida, o Purge confere cada caminho de novo com as regras de segurança dele, e faz verificações de git e de arquivos de lock nas pastas de projeto.
- **Auxiliar root desativado por padrão**: Um pequeno auxiliar que roda como root, para apps que um administrador instalou, fica desativado até você ativá-lo. O código-fonte dele está em `PurgeHelper/`.
- **Código aberto e assinado**: Toda a lógica que apaga arquivos está neste repositório. O app é notarizado pela Apple, e o Purge recusa qualquer atualização que não esteja assinada pela chave do desenvolvedor.

Encontrou um caminho que o Purge poderia apagar quando não deveria? Informe de forma privada pelo [SECURITY.md](SECURITY.md).

## Privacidade

- O Purge roda inteiramente no seu Mac. Nada do que você analisa ou limpa é enviado.
- O Purge não usa IA.
- O Purge só fica online para buscar atualizações. Ele verifica uma vez por dia e baixa uma atualização quando você a instala, ou em segundo plano se você ativou as instalações automáticas. A verificação envia a versão do Purge e nada sobre você ou o seu Mac, e você pode desativá-la em **Ajustes → Atualizações e Histórico**.

[Mais sobre privacidade](docs/features.md#privacy) (em inglês).

## Atalhos de teclado

| Atalho | Ação |
| --- | --- |
| ⌘R | Analisar a aba atual |
| ⇧⌘R | Analisar Tudo |
| ⌘1 a ⌘5 | Ir para Visão Geral, Caches de Apps, Ferramentas Dev, Arquivos Grandes ou Desinstalador |
| ⌥⌘1 a ⌥⌘3 | Mostrar tudo, Seguro para Limpar ou Verifique Antes |
| ⌘F | Buscar em Arquivos Grandes e no Desinstalador |
| ⌘, | Abrir os Ajustes |

## Perguntas frequentes

**Posso desfazer uma limpeza?**
Sim, para tudo o que foi para o Lixo. Use Pôr de Volta no Finder até esvaziar o Lixo. **Ajustes → Atualizações e Histórico → Histórico de limpeza** mostra o que foi para onde. Itens apagados para sempre não podem ser recuperados, embora o Xcode e o Purge possam baixar alguns deles de novo.

**Limpar vai estragar os meus apps?**
Itens marcados como Seguro para Limpar são dados que o app recria sozinho. Um app pode ficar um pouco mais lento na primeira vez que abrir depois disso, enquanto recria o cache. Os itens Verifique Antes dizem o que você pode perder.

**Por que o Purge não limpa tudo o que encontra?**
O Purge limpa só o que sabe que é seguro. Uma pasta que ele não reconhece pode guardar ajustes, chaves ou o seu próprio trabalho, então o Purge não mexe nela.

**O Purge precisa de Acesso Total ao Disco?**
Não. Sem ele você tem Caches de Apps e Ferramentas Dev. Com ele você também tem Arquivos Grandes, o Desinstalador e os restos.

**Como atualizo o Purge?**
O Purge verifica uma vez por dia e mostra as notas da versão antes de instalar qualquer coisa. Você pode deixá-lo instalar atualizações sozinho, ou desativar as verificações, em **Ajustes → Atualizações e Histórico**. Com o Homebrew, rode `brew upgrade --cask purge`. Os seus ajustes, agenda e histórico são mantidos nos dois casos. [Mais sobre atualizações](docs/features.md#updating) (em inglês).

**Como desinstalo o Purge?**
Escolha **Desinstalar o Purge…** no menu Purge. O Purge desativa tudo o que roda em segundo plano e depois se move para o Lixo. Os seus ajustes e histórico ficam, a não ser que você marque a caixa para mandá-los para o Lixo também. [Mais sobre a desinstalação](docs/features.md#uninstalling) (em inglês).

## Requisitos

- macOS 13 ou posterior, em Apple silicon ou Intel
- Acesso Total ao Disco, opcional, para Arquivos Grandes, o Desinstalador e os restos
- Xcode, opcional, para simuladores de iOS e runtimes de simulador. Se você apagou o Xcode, o Purge ainda encontra os simuladores que ele deixou para trás

## Compilar a partir do código-fonte

Você precisa do Xcode 26 ou posterior, que precisa do macOS 15.6 ou posterior. O app que você compila roda no macOS 13 ou posterior.

```bash
git clone https://github.com/jithin-sabu/purge-app.git
cd purge-app
open purge.xcodeproj
```

Selecione o esquema **purge** e pressione **⌘R**. Em **Signing & Capabilities**, escolha a sua própria equipe ou **Sign to Run Locally**. O [CONTRIBUTING.md](CONTRIBUTING.md#building-and-testing) (em inglês) explica builds e testes pela linha de comando.

## Como contribuir

Relatos de bugs, achados de segurança e pull requests são bem-vindos. Comece pelo [CONTRIBUTING.md](CONTRIBUTING.md). Mudanças no que o Purge pode apagar passam por uma revisão extra, e isso é proposital.

## Licença

MIT. Veja [LICENSE](LICENSE).

## Apoio

O Purge é gratuito. Se ele liberou algum espaço para você, você pode contribuir pela tela **Sobre** no app ou pelo [Buy Me a Coffee](https://buymeacoffee.com/jithinsabu).

<div align="center">

<a href="https://buymeacoffee.com/jithinsabu"><img src="https://img.shields.io/badge/support-Buy_me_a_coffee-FFDD00?style=flat&logo=buymeacoffee&logoColor=white" alt="Buy me a coffee" /></a>

</div>

---

<div align="center">

**Jithin Sabu**

<a href="https://jithinsabu.com"><img src="https://img.shields.io/badge/jithinsabu.com-black?style=flat&logo=safari&logoColor=white" alt="Site" /></a>
<a href="https://linkedin.com/in/jithinsabu"><img src="https://img.shields.io/badge/LinkedIn-0A66C2?style=flat&logo=linkedin&logoColor=white" alt="LinkedIn" /></a>
<a href="https://x.com/sabu_jithin"><img src="https://img.shields.io/badge/X-000000?style=flat&logo=x&logoColor=white" alt="X" /></a>
<a href="mailto:jithin@purgemac.com"><img src="https://img.shields.io/badge/Email-EA4335?style=flat&logo=gmail&logoColor=white" alt="E-mail" /></a>

</div>

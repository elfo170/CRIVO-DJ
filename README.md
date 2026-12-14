<p align="center">
  <img src="Assets/CRIVO-DJ.png" width="144" alt="Ícone do CRIVO DJ">
</p>

<h1 align="center">CRIVO DJ</h1>

<p align="center"><strong>Da pesquisa ao Rekordbox, com auditoria e ferramentas USB.</strong></p>

<p align="center">
  <img alt="Versão" src="https://img.shields.io/badge/versão-0.11.0--beta.2-111111">
  <img alt="Windows" src="https://img.shields.io/badge/Windows-PowerShell%205.1-111111">
  <img alt="Instalação" src="https://img.shields.io/badge/instalação-MSI-111111">
  <img alt="macOS" src="https://img.shields.io/badge/macOS-em%20desenvolvimento-6f6b63">
  <img alt="Validação" src="https://github.com/manelz0rd2/CRIVO-DJ/actions/workflows/validate.yml/badge.svg">
</p>

<p align="center"><strong>CRIVO DJ por MANELZ0RD</strong></p>

O CRIVO DJ concentra o fluxo de pesquisa musical em um aplicativo para Windows. Ele baixa tracks ou playlists, organiza arquivos do computador ou a própria biblioteca do Rekordbox, ajuda a completar dados ausentes e acompanha o estado conhecido de cada track. A Auditoria e o Kit de Ferramentas USB funcionam como áreas independentes para conferir bibliotecas, preparar sets e cuidar de pendrives de DJ.

> A versão para macOS está em desenvolvimento. A versão completa disponível nesta página é a de Windows.

## Download para Windows

[**Baixar CRIVO DJ v0.11.0-beta.2 para Windows**](https://github.com/manelz0rd2/CRIVO-DJ/releases/download/v0.11.0-beta.2/CRIVO-DJ-v0.11.0-beta.2-Windows-x64.msi)

Abra o arquivo MSI e conclua a instalação. O instalador inclui os componentes necessários para executar o CRIVO DJ no Windows x64.

O repositório guarda o código-fonte, testes e documentação. O instalador pronto para uso fica anexado à [Release v0.11.0-beta.2](https://github.com/manelz0rd2/CRIVO-DJ/releases/tag/v0.11.0-beta.2).

## Da pesquisa e download da música ao Rekordbox

### Integração com o [CuePoint](https://github.com/elfo170/cuepoint) (Pesquisa Musical e Curadoria por [Maci](https://github.com/elfo170))

O CRIVO DJ pode partir das suas pesquisas musicais feitas no CuePoint. Em vez de copiar links à mão, você importa o backup do CuePoint e leva as faixas aprovadas direto para o download e para a playlist.

A integração é opcional. Sem backup do CuePoint, todo o restante do CRIVO DJ funciona normalmente.

### Como funciona

1. **Importar o backup.** Na aba PESQUISAS, importe o arquivo de backup do CuePoint (formato `cuepoint-backup`, versão 1). A importação é somente leitura: o CRIVO guarda uma cópia própria dos dados e nunca altera o backup original nem a biblioteca da extensão.
2. **Revisar as pesquisas.** Cada pesquisa aparece com suas categorias e a decisão tomada em cada faixa. As faixas mostram o status de aquisição: **não adquirida**, **adquirida**, **ausente** (o arquivo sumiu, por exemplo com o HD desconectado) ou **revisar** (o vínculo tem pouca confiança).
3. **Vincular a arquivos locais.** O CRIVO relaciona cada faixa aos arquivos que você já tem. Se um arquivo for movido ou renomeado, ele tenta reencontrá-lo. Nada é apagado sozinho.
4. **Baixar as aprovadas.** O botão **BAIXAR APROVADAS** envia à fila de BAIXAR somente as faixas aprovadas que ainda não foram adquiridas, não estão na fila e possuem link. Ao concluir cada download, o vínculo com o arquivo é registrado automaticamente.
5. **Gerar playlists.** A partir de uma pesquisa ou categoria, o CRIVO gera uma playlist **M3U8** ou a envia ao **Rekordbox**, incluindo apenas faixas adquiridas com arquivo. Faixas faltantes ou a revisar não entram, e a prévia mostra o resultado antes da gravação.

### Privacidade e segurança

- Os dados do CuePoint ficam apenas no seu computador, na pasta de dados do CRIVO DJ.
- Os registros do programa guardam somente contagens e identificadores, nunca títulos, links ou caminhos de arquivos.
- O CuePoint é um projeto separado. O CRIVO DJ só lê o backup dele e não depende da extensão para funcionar.

## Download
Cole ou arraste o link de uma track ou playlist do YouTube, SoundCloud ou Spotify. Playlists são separadas em tracks na lista, com capa, título, artista, duração, progresso e resultado individual. Nada é baixado antes da confirmação.

As configurações permitem escolher a qualidade pretendida, incluir ou remover a capa e controlar a gravação dos dados da track. A fila é preservada ao fechar o programa; itens interrompidos retornam como prontos para uma nova confirmação, nunca como concluídos.

![Lista de downloads do CRIVO DJ](docs/screenshots/01-baixar-tracks.png)

No Spotify, o CRIVO usa os dados da música para procurar uma fonte externa compatível; ele não extrai o áudio do streaming. A disponibilidade e a qualidade dependem da fonte encontrada. Baixe somente conteúdos que você tenha autorização para usar.

## Organizar músicas e a biblioteca do Rekordbox

O Organizar possui dois fluxos. Em **Arquivos do computador / Downloads atuais**, você escolhe as músicas baixadas pelo CRIVO ou qualquer pasta que já contenha sua pesquisa musical. Em **Biblioteca do Rekordbox**, o CRIVO usa os dados que já existem no `master.db` para criar playlists sem mover os arquivos.

Na etapa de organização, você escolhe:

1. o diretório de origem;
2. como as músicas serão agrupadas;
3. como ficará o nome e a estrutura das pastas;
4. o destino da organização;
5. se deseja criar a playlist diretamente no Rekordbox.

![Opções de organização do CRIVO DJ](docs/screenshots/02-organizar-opcoes.png)

A lista mostra o nome final, artista, gênero, dados faltantes e destino de cada track antes de qualquer mudança. O modo seguro copia os arquivos e preserva os originais.

![Organização e envio ao Rekordbox](docs/screenshots/02-organizar-rekordbox.png)

### Organizar a biblioteca do Rekordbox

Esse modo permite usar toda a coleção ou uma playlist existente e combinar data, gênero e BPM já analisado pelo Rekordbox. O resultado são novas playlists; a análise de waveform, beatgrid, BPM e tonalidade continua sendo responsabilidade do Rekordbox.

![Organização direta da biblioteca do Rekordbox](docs/screenshots/02b-organizar-rekordbox.png)

### Revisar dados da track

Quando uma música possui título, artista, álbum, gênero, ano ou outro dado ausente, você pode revisar e corrigir as informações manualmente. A busca automática apresenta sugestões quando encontra resultados, mas a decisão final continua com o usuário.

![Janela para revisar dados da track](docs/screenshots/02-revisar-dados-track.png)

Se a gravação no Rekordbox estiver marcada, o CRIVO exige que o Rekordbox esteja fechado, cria um backup do banco, grava somente a playlist solicitada e verifica o resultado. O Rekordbox continua responsável pela análise de waveform, beatgrid, BPM e tonalidade.

## Auditoria da biblioteca

A Auditoria lê a biblioteca do Rekordbox ou um pendrive exportado em modo somente leitura. Ela separa problemas confirmados, pontos para revisar e preferências, incluindo arquivo ausente, qualidade para revisar, dados ou análise faltantes e duplicatas possíveis.

As colunas mostram prioridade, confiança, impacto, problema, diagnóstico, playlists, formato e qualidade. Os resultados podem ser pesquisados, filtrados, comparados com a auditoria anterior e exportados. O escaneamento não corrige nada automaticamente.

O fluxo **Preparar set** confere uma playlist e separa bloqueios confirmados, pontos para revisar e informações que não impedem o uso. Ele auxilia a preparação, mas não substitui a escuta nem o teste no equipamento.

![Auditoria do Rekordbox ou pendrive](docs/screenshots/03-auditoria-rekordbox.png)

## Kit de Ferramentas USB

O Kit USB reúne quatro etapas complementares. Cada uma informa claramente o que será apenas lido e o que pode gerar novos arquivos.

### Diagnóstico

Verifica se o dispositivo foi reconhecido, o sistema de arquivos, o espaço livre, a estrutura da biblioteca, dados de análise, leitura dos áudios, qualidade, dados faltantes e duplicatas. O diagnóstico não altera o pendrive.

Quando necessário, o teste de leitura completa percorre todos os arquivos em modo somente leitura. O histórico USB registra diagnósticos, leituras, compatibilidade, cópias seguras e recuperações realizadas.

![Diagnóstico do pendrive](docs/screenshots/04-kit-usb-diagnostico.png)

### Cópia segura

Cria uma cópia dos arquivos e da estrutura encontrada em outro local antes de qualquer tentativa de recuperação. A origem permanece intacta.

![Cópia segura do pendrive](docs/screenshots/05-kit-usb-copia-segura.png)

### Recuperação

Monta uma cópia recuperada em outro diretório a partir do que ainda pode ser lido. Cada playlist confirmada recebe uma pasta própria com seus áudios e um arquivo `.m3u8` que preserva a ordem. Tracks presentes em várias playlists são copiadas para cada pasta, por isso o CRIVO confere o espaço livre antes de começar. O plano é exibido para revisão e deixa claro que arquivos danificados ou ausentes podem não ser recuperados.

![Recuperação de um pendrive com falhas](docs/screenshots/06-kit-usb-recuperacao.png)

![Revisão preenchida antes de criar a cópia recuperada](docs/screenshots/06a-revisar-recuperacao.png)

### Compatibilidade

Compara a estrutura e o formato do pendrive com o equipamento escolhido. O resultado é uma orientação baseada nos requisitos conhecidos; a confirmação final continua sendo o teste no equipamento real.

![Comparação de compatibilidade com equipamentos](docs/screenshots/07-kit-usb-compatibilidade.png)

## Segurança e limites

- simulações e diagnósticos não alteram arquivos;
- copiar é o comportamento padrão da organização;
- gravações no Rekordbox usam backup, transação e verificação;
- recuperação de pendrive sempre cria o resultado em outro local;
- possíveis duplicatas exigem revisão humana;
- serviços externos podem mudar, bloquear links ou deixar uma música indisponível;
- mantenha backup da biblioteca e teste pendrives no equipamento antes de uma apresentação.

## Projeto e colaboração

Consulte o [histórico de versões](CHANGELOG.md), as [orientações para contribuir](CONTRIBUTING.md), a [política de segurança](SECURITY.md) e as [dependências de terceiros](THIRD-PARTY.md).

Para gerar o instalador `.msi` (instalação por usuário, sem administrador), veja [como rodar a build](Installer/README.md).

Este repositório ainda não possui uma licença pública de reutilização. Todos os direitos permanecem reservados a MANELZ0RD até a definição da licença do projeto. As dependências mantêm suas próprias licenças.

## Recursos

- baixa tracks individuais ou playlists do YouTube, SoundCloud e Spotify;
- separa playlists em tracks e acompanha cada item individualmente;
- permite configurar qualidade, capa e gravação dos dados da track;
- restaura a fila de downloads sem confundir interrupção com conclusão;
- organiza músicas baixadas ou pastas que o usuário já possui;
- organiza diretamente a biblioteca do Rekordbox por data, gênero e BPM já analisado;
- oferece perfis reutilizáveis de organização;
- permite nomes livres e estruturas de pasta por data, gênero, BPM e outros dados;
- identifica dados faltantes e permite revisão manual ou busca de sugestões;
- copia as músicas organizadas e pode criar a playlist diretamente no Rekordbox;
- audita bibliotecas do Rekordbox e pendrives exportados;
- mostra prioridade, confiança, impacto, problema, diagnóstico, playlists, formato e qualidade;
- compara auditorias e ajuda a preparar uma playlist antes do set;
- detecta arquivos ausentes, análises faltantes e duplicatas exatas ou possíveis;
- diagnostica pendrives, cria cópia segura e prepara uma recuperação em outro local;
- compara o pendrive com equipamentos compatíveis selecionados;
- identifica tracks já baixadas, organizadas ou exportadas pelo CRIVO;
- exporta relatórios e mantém histórico das operações compatíveis;
- possui instalador MSI para Windows x64.

## Recursos técnicos

- interface WPF executada no Windows PowerShell 5.1, com launcher próprio em C#;
- leitura e gravação de tags por TagLibSharp nos formatos compatíveis;
- fila de download baseada em yt-dlp, FFmpeg e spotDL, com expansão de playlists e resolução assíncrona de dados;
- persistência local da sessão de download e registro transversal do estado das tracks;
- enriquecimento por MusicBrainz e identificação opcional por fingerprint AcoustID;
- organização com plano prévio, modelos de destino, tratamento de conflitos e histórico reversível;
- detecção de duplicatas por nome, tamanho, metadados semelhantes e SHA-256;
- inspeção de codec, bitrate, sample rate e bit depth;
- integração com o `master.db` do Rekordbox por Pyrekordbox e SQLCipher, protegida por backup, transação e validação;
- leitura de playlists, pastas de playlists e arquivos de análise do Rekordbox;
- análise somente leitura de dispositivos, reconstrução em diretório separado e comparação de compatibilidade;
- relatórios CSV e JSON, logs sanitizados e modo de diagnóstico;
- testes automatizados de regressão, interface, stress, auditoria em runtime e escrita em banco sandbox.
- empacotamento MSI com validação do aplicativo instalado fora do diretório de desenvolvimento.

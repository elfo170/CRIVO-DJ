# Instalador (.msi) do CRIVO DJ

A **build** do CRIVO DJ é o script `Installer\Build-Installer.ps1`. Toda build termina com um instalador `.msi`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File Installer\Build-Installer.ps1
```

Ao final, o script mostra o caminho do instalador e o SHA-256 dele:

```
INSTALADOR PRONTO: %LOCALAPPDATA%\CRIVO-DJ-Build\dist\CRIVO-DJ-<versão>.msi
```

Para instalar, dê dois cliques no `.msi` nesse caminho, ou rode no PowerShell:

```powershell
msiexec /i "$env:LOCALAPPDATA\CRIVO-DJ-Build\dist\CRIVO-DJ-<versão>.msi"
```

A pasta `AppData` é oculta no Explorer. Para chegar ao `.msi`, cole `%LOCALAPPDATA%\CRIVO-DJ-Build\dist` na barra de endereço do Explorer e tecle Enter.

### Por que o `.msi` não sai dentro do repositório

O Windows Installer recusa abrir um `.msi` por uma **junção** criada sem administrador, por exemplo uma pasta-atalho feita com `mklink /J` que aponta para dentro da pasta sincronizada. É uma proteção do Windows contra "ponto de montagem não confiável".

O duplo clique termina com o erro 1620: "Este pacote de instalação não pôde ser aberto. Entre em contato com o fornecedor do aplicativo para verificar se este é um pacote válido do Windows Installer". O arquivo está correto: o bloqueio é do caminho.

Por isso, a build grava o `.msi` em `%LOCALAPPDATA%\CRIVO-DJ-Build\dist`, fora do repositório e de pastas sincronizadas na nuvem. Com `-OutputFolder`, dá para escolher outra pasta. Se ela passar por uma junção ou link, o script grava no caminho real e avisa.

## O que a build faz

1. Lê a versão do app em `ODT.ps1` (`$script:AppVersion`). O `.msi` usa a mesma versão.
2. Baixa uma vez o pacote para Windows da release v0.9.9 e confere o SHA-256 dele. Desse pacote saem os programas que não ficam no git:
   - yt-dlp, spotDL e FFmpeg;
   - TagLibSharp e fpcalc (`lib\`);
   - `ODT-RekordboxDirect` e a recuperação USB, com os `base_library.zip`/`.pyd` delas.
3. Monta a pasta do pacote com esses binários e, por cima, os arquivos do app no commit escolhido (`git archive`):
   - Entram: `ODT.ps1`, os lançadores (`CRIVO DJ.exe`, `ODT.exe`, `.vbs`, `.cmd`), `Modules`, `UI`, `Config`, `Assets`, `docs`, `Tools` e os `.md` de uso.
   - Não entram: `Config\settings.local.json`, `__pycache__`, `Tests`, `Installer` e `macos`.
4. Baixa uma vez o WiX Toolset 5.0.2 (pacote NuGet `wix`, licença MS-RL, sem taxa de manutenção) e confere o SHA-512 dele.
5. Gera o `.wxs`, compila o `.msi`, roda a validação ICE do Windows Installer e confere o resultado.

Só entra no pacote o que está commitado. O padrão é `HEAD`; para empacotar outro commit, use `-Ref <commit>`.

O cache da build fica em `%LOCALAPPDATA%\CRIVO-DJ-Build`, fora do git e de pastas sincronizadas na nuvem. Ele guarda a release, o WiX, a pasta do pacote e o `.msi` (`dist\`). Apagar essa pasta só faz a próxima build baixar tudo de novo.

O `.msi` e a pasta `dist\` são ignorados pelo git, caso uma build antiga ou um `-OutputFolder` deixe o `.msi` no repositório. Os binários nunca são commitados.

**Requisitos:** Windows, git, runtime do .NET 6.0 ou mais novo (não precisa do SDK) e internet na primeira build. Não precisa de administrador.

## Como o instalador se comporta

- **Por usuário, sem administrador:** instala em `%LOCALAPPDATA%\Programs\CRIVO DJ` e cria o atalho **CRIVO DJ** no Menu Iniciar do usuário.
- **Atualização por cima:** o UpgradeCode é fixo. Uma versão nova substitui a anterior, e o instalador recusa trocar por uma versão mais antiga.
- **Dados do usuário:** `%LOCALAPPDATA%\CRIVO DJ` (configuração, curadoria, vínculos, histórico e logs) e `Config\settings.local.json` nunca fazem parte do pacote. Por isso, instalar, atualizar e desinstalar não os apagam nem os sobrescrevem.
- **Desinstalação:** remove só os arquivos que o instalador colocou. As pastas do CRIVO só são removidas se ficarem vazias.

## Testar a atualização

Para testar a atualização, gere uma segunda build com outra versão (só para teste) e instale-a por cima da primeira:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File Installer\Build-Installer.ps1 -Version 0.9.10
```

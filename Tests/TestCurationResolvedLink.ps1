#requires -Version 5.1
[CmdletBinding()]
param()

# Faixa do celular sem link (só URN): link efetivo, resolução sob demanda pelo yt-dlp e cache.
# Sem rede real: o "yt-dlp" aqui é um script falso que imprime a resposta de cada cenário.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-ResolvedLink-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function New-FakeEngine {
    # Script .cmd no lugar do yt-dlp: grava os argumentos recebidos e responde como o cenário pede.
    param([string]$Name, [string[]]$Lines)
    $path = Join-Path $engines "$Name.cmd"
    $body = @('@echo off', 'echo %*>"%~dpn0.args.txt"') + $Lines
    [IO.File]::WriteAllText($path, (($body -join "`r`n") + "`r`n"), [Text.Encoding]::ASCII)
    return $path
}
function Wait-Resolution {
    param($Job, [int]$Seconds = 30)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt $Seconds) {
        $result = Complete-CurationLinkResolution -Job $Job
        if ($null -ne $result) { return $result }
        Start-Sleep -Milliseconds 100
    }
    throw 'FALHOU: a resolução não terminou no tempo do teste'
}
function Get-TestDescendants {
    # Filhos, netos etc. de um processo, como o processo Python que o yt-dlp.exe abre.
    param([int]$RootId)
    $all = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ParentProcessId)
    $found = [Collections.Generic.List[int]]::new(); $queue = [Collections.Generic.Queue[int]]::new(); $queue.Enqueue($RootId)
    while ($queue.Count) {
        $current = $queue.Dequeue()
        foreach ($item in $all) { $id = [int]$item.ProcessId; if ([int]$item.ParentProcessId -eq $current -and $id -ne $current -and -not $found.Contains($id)) { $found.Add($id); $queue.Enqueue($id) } }
    }
    return ,$found.ToArray()
}
function Wait-TestDescendants {
    # Espera o motor falso abrir cmd → ping (dois níveis), como o yt-dlp real abre o processo da consulta.
    param([int]$RootId, [int]$Count = 2)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.Elapsed.TotalSeconds -lt 10) {
        $ids = Get-TestDescendants -RootId $RootId
        if ($ids.Count -ge $Count) { return ,$ids }
        Start-Sleep -Milliseconds 100
    }
    throw 'FALHOU: o motor falso não abriu os processos filhos'
}
function Test-AnyAlive { param([int[]]$Ids) return [bool]@($Ids | Where-Object { $null -ne (Get-Process -Id $_ -ErrorAction SilentlyContinue) }).Count }
function Import-TestBackup {
    # Mesmo caminho da importação (converter e gravar curadoria.json), a partir do backup em memória.
    param($Backup)
    $converted = ConvertTo-CrivoCuration -Backup $Backup
    [void](Save-CrivoCuration -Curation $converted.Curation)
    return Get-CrivoCuration
}
function Get-Track { param($Curation, [string]$Id) return @($Curation.faixas | Where-Object { [string]$_.id -eq $Id })[0] }
function Get-Row {
    # Get-CurationAllTracks devolve a lista como um objeto só; atribuir antes desfaz o embrulho.
    param($Curation, [string]$Id)
    $rows = Get-CurationAllTracks -Curation $Curation -IncludeArchived
    return @($rows | Where-Object { [string]$_.FaixaId -eq $Id })
}

$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T2 = 'cb4ad22f-fa85-5660-871c-263a8b3c2872'
$P5 = '10000000-0000-4000-8000-0000000000a5'
$U2 = 'soundcloud:tracks:1002'
$resolvedUrl = 'https://soundcloud.com/artista-sintetico/faixa-dois-resolvida'

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    $engines = Join-Path $testRoot 'Motores'
    [IO.Directory]::CreateDirectory($engines) | Out-Null
    foreach ($module in @('Common', 'History', 'Curation', 'CuePointImport', 'CurationLinkResolver')) { Import-Module (Join-Path $app "Modules\$module.psm1") -Force }
    $cachePath = Get-CurationResolvedLinksPath
    Assert-True ($cachePath.StartsWith($env:ODT_DATA_ROOT)) 'o cache fica na pasta de dados do CRIVO (aqui, a de teste)'

    # Ponto único: conversões puras.
    Assert-True ((ConvertTo-SoundCloudApiTrackUrl -Urn $U2) -eq 'https://api.soundcloud.com/tracks/1002') 'o URN vira o endereço da API que o yt-dlp entende'
    Assert-True ($null -eq (ConvertTo-SoundCloudApiTrackUrl -Urn 'soundcloud:playlists:1')) 'URN que não é de faixa não vira endereço'
    Assert-True ($null -eq (ConvertTo-SoundCloudApiTrackUrl -Urn '')) 'URN vazio não vira endereço'

    # URN estrito: nada de "\n" no fim nem dígitos Unicode (aqui, árabe-índicos ١٢), em todos os pontos de entrada.
    $arabicDigits = 'soundcloud:tracks:' + [string][char]0x0661 + [string][char]0x0662
    $badUrns = [ordered]@{ 'LF no fim' = "soundcloud:tracks:1002`n"; 'CRLF no fim' = "soundcloud:tracks:1002`r`n"; 'dígitos árabe-índicos' = $arabicDigits; 'maiúscula' = 'SoundCloud:tracks:1002'; 'espaço antes' = ' soundcloud:tracks:1002' }
    foreach ($case in $badUrns.Keys) {
        $badUrn = $badUrns[$case]
        Assert-True ($null -eq (ConvertTo-SoundCloudApiTrackUrl -Urn $badUrn)) "URN com $case não vira endereço"
        Assert-True ($null -eq (Get-CurationTrackUrn -Track ([pscustomobject]@{ fontes = @([pscustomobject]@{ urn = $badUrn }) }))) "URN com $case não é lido da faixa"
        Assert-True ($null -eq (Get-CurationEffectiveLink -Track ([pscustomobject]@{ Url = $null; Urn = $badUrn })).Origem) "linha com URN com $case não tem link efetivo"
        $failed = $null
        try { [void](Save-CurationResolvedLink -Urn $badUrn -Url $resolvedUrl) } catch { $failed = $_.Exception }
        Assert-True ($null -ne $failed -and -not (Test-Path -LiteralPath $cachePath)) "o cache recusa URN com $case"
        $failed = $null
        try { [void](Start-CurationLinkResolution -Urn $badUrn -EnginePath (Join-Path $engines 'nao-existe.cmd')) } catch { $failed = $_.Exception }
        Assert-True ($null -ne $failed -and $failed -isnot [IO.FileNotFoundException]) "a consulta recusa URN com $case antes de procurar o yt-dlp"
    }
    Assert-True ((Get-CurationTrackUrn -Track ([pscustomobject]@{ fontes = @([pscustomobject]@{ urn = $U2 }) })) -eq $U2) 'URN correto continua aceito'
    $readTimeout = 'ERROR: [soundcloud] 1002: Unable to download JSON metadata: HTTPSConnectionPool(host=''api-v2.soundcloud.com'', port=443): Read timed out. (read timeout=15)'
    Assert-True ((Get-CurationLinkResolutionStatus -ExitCode 1 -Output '' -ErrorText $readTimeout).Status -eq 'tempo_esgotado') 'tempo de rede do yt-dlp estourado conta como tempo esgotado, não sem internet'

    # 1. Com URL do CuePoint: o link efetivo é ela, e nada é consultado.
    $backup = Read-CuePointBackup -Path $fixture
    $curation = Import-TestBackup -Backup $backup
    $link = Get-CurationEffectiveLink -Track (Get-Track $curation $T1)
    Assert-True ($link.Origem -eq 'cuepoint' -and $link.Url -eq 'https://soundcloud.com/artista-sintetico/faixa-um' -and $link.DownloadUrl -eq $link.Url -and $link.Urn -eq 'soundcloud:tracks:1001') 'faixa com URL usa a URL do CuePoint'
    $row1 = @(Get-Row $curation $T1)
    Assert-True ($row1.Count -eq 1 -and $row1[0].Urn -eq 'soundcloud:tracks:1001' -and (Get-CurationEffectiveLink -Track $row1[0]).Url -eq $link.Url) 'a linha da tabela traz URL e URN e dá o mesmo link efetivo'

    # 2. Só URN (como as faixas do celular): sem URL, o download usa o endereço derivado do URN.
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($track in $backup['data']['entities']['track']) {
        if ($track['id'] -eq $T2) { $track['soundcloud_url'] = $null }
        if ($track['id'] -eq $P5) { $track['soundcloud_url'] = $null }
    }
    $curation = Import-TestBackup -Backup $backup
    $track2 = Get-Track $curation $T2
    $link = Get-CurationEffectiveLink -Track $track2
    Assert-True ($link.Origem -eq 'urn' -and $null -eq $link.Url -and $link.DownloadUrl -eq 'https://api.soundcloud.com/tracks/1002' -and $link.Urn -eq $U2) 'só URN: sem link para o navegador, com endereço de download pelo URN'
    $row2 = @(Get-Row $curation $T2)
    Assert-True ($row2.Count -eq 1 -and [string]::IsNullOrEmpty([string]$row2[0].Url) -and $row2[0].Urn -eq $U2) 'a linha da faixa só com URN fica sem URL e com URN (botão ativo)'
    Assert-True ((Get-CurationEffectiveLink -Track $row2[0]).Origem -eq 'urn') 'a linha dá o mesmo link efetivo que a faixa'

    # 7. Provisória sem URL e sem URN continua sem link (e sem botão).
    $provisional = Get-Track $curation $P5
    Assert-True ([bool]$provisional.provisoria) 'a faixa sem URN continua provisória'
    $link = Get-CurationEffectiveLink -Track $provisional
    Assert-True ($null -eq $link.Origem -and $null -eq $link.Url -and $null -eq $link.DownloadUrl -and $null -eq $link.Urn) 'sem URL e sem URN não há link efetivo'
    $row5 = @(Get-Row $curation $P5)
    Assert-True ($row5.Count -eq 1 -and [string]::IsNullOrEmpty([string]$row5[0].Url) -and [string]::IsNullOrEmpty([string]$row5[0].Urn) -and $null -eq (Get-CurationEffectiveLink -Track $row5[0]).Origem) 'a linha da provisória sem URL e sem URN não ativa o botão'

    # 3a. yt-dlp ausente: mensagem clara, sem caminho, sem criar nada.
    $missing = Join-Path $engines 'nao-existe\yt-dlp.exe'
    $failed = $null
    try { [void](Start-CurationLinkResolution -Urn $U2 -EnginePath $missing) } catch { $failed = $_.Exception }
    Assert-True ($null -ne $failed -and $failed -is [IO.FileNotFoundException] -and $failed.Message.Contains('yt-dlp') -and -not $failed.Message.Contains($engines)) 'yt-dlp ausente gera mensagem clara sem o caminho'
    $invalid = $null
    try { [void](Start-CurationLinkResolution -Urn 'soundcloud:users:1' -EnginePath $missing) } catch { $invalid = $_.Exception }
    Assert-True ($null -ne $invalid) 'URN inválido é recusado antes de qualquer consulta'

    # 3b. Faixa apagada ou privada (HTTP 404): não grava cache.
    $engine = New-FakeEngine -Name 'apagada' -Lines @('echo ERROR: [soundcloud] 1002: Unable to download JSON metadata: HTTP Error 404: Not Found 1>&2', 'exit /b 1')
    $result = Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)
    Assert-True ($result.Status -eq 'nao_encontrada' -and $result.Message -match 'apagada' -and $result.Message -match 'privada' -and $null -eq $result.Url) 'faixa apagada ou privada tem mensagem própria'
    Assert-True (-not (Test-Path -LiteralPath $cachePath)) 'falha não entra no cache'
    $engine = New-FakeEngine -Name 'privada' -Lines @('echo ERROR: [soundcloud] 1002: Unable to download JSON metadata: HTTP Error 401: Unauthorized 1>&2', 'exit /b 1')
    Assert-True ((Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)).Status -eq 'nao_encontrada') 'HTTP 401 também é faixa privada ou indisponível'

    # 3c. Sem internet.
    $engine = New-FakeEngine -Name 'offline' -Lines @('echo ERROR: [soundcloud] 1002: Unable to download JSON metadata: Failed to establish a new connection: [Errno 11001] getaddrinfo failed 1>&2', 'exit /b 1')
    $result = Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)
    Assert-True ($result.Status -eq 'sem_internet' -and $result.Message -match 'internet') 'sem internet tem mensagem própria'
    $engine = New-FakeEngine -Name 'recusada' -Lines @('echo ERROR: [soundcloud] 1002: [WinError 10061] No connection could be made 1>&2', 'exit /b 1')
    Assert-True ((Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)).Status -eq 'sem_internet') 'conexão recusada conta como sem internet'

    # 3d. Erro desconhecido e resposta que não é link de faixa.
    $engine = New-FakeEngine -Name 'estranha' -Lines @('echo ERROR: algo inesperado 1>&2', 'exit /b 1')
    $result = Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)
    Assert-True ($result.Status -eq 'falhou' -and -not [string]::IsNullOrWhiteSpace($result.Message)) 'erro desconhecido tem mensagem genérica'
    $engine = New-FakeEngine -Name 'set' -Lines @('echo https://soundcloud.com/artista-sintetico/sets/lista', 'exit /b 0')
    $result = Wait-Resolution -Job (Start-CurationLinkResolution -Urn $U2 -EnginePath $engine)
    Assert-True ($result.Status -eq 'falhou' -and -not (Test-Path -LiteralPath $cachePath)) 'resposta que não é link de faixa é recusada e não entra no cache'

    # 3e. Tempo esgotado: a árvore inteira da consulta é encerrada, a pasta temporária some e a falha é informada.
    # O motor falso abre cmd → ping, como o yt-dlp.exe (PyInstaller) abre o processo Python que faz a consulta.
    $engine = New-FakeEngine -Name 'lenta' -Lines @('cmd /d /c ping -n 8 127.0.0.1 >nul', "echo $resolvedUrl", 'exit /b 0')
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $job = Start-CurationLinkResolution -Urn $U2 -EnginePath $engine -TimeoutSeconds 1
    Assert-True ($null -eq (Complete-CurationLinkResolution -Job $job)) 'enquanto roda, a consulta devolve nada (a interface segue livre)'
    $descendants = Wait-TestDescendants -RootId $job.Process.Id
    Assert-True (Test-Path -LiteralPath $job.Folder) 'a pasta temporária existe enquanto a consulta roda'
    $result = Wait-Resolution -Job $job
    $clock.Stop()
    Assert-True ($result.Status -eq 'tempo_esgotado' -and $result.Message -match 'demorou' -and $clock.Elapsed.TotalSeconds -lt 7) 'tempo esgotado encerra a consulta antes de o motor terminar'
    Assert-True ($job.Process.HasExited) 'o processo da consulta não fica rodando'
    Assert-True (-not (Test-AnyAlive -Ids $descendants)) "nenhum processo filho ou neto da consulta fica rodando ($($descendants.Count) conferidos)"
    Assert-True (-not (Test-Path -LiteralPath $job.Folder)) 'a pasta temporária é apagada no tempo esgotado'
    Assert-True (-not (Test-Path -LiteralPath $cachePath)) 'tempo esgotado não entra no cache'

    # 3f. Janela fechando no meio da consulta (Stop-CurationLinkResolution): mesma limpeza, sem esperar o tempo.
    $job = Start-CurationLinkResolution -Urn $U2 -EnginePath $engine -TimeoutSeconds 60
    $descendants = Wait-TestDescendants -RootId $job.Process.Id
    Assert-True (Stop-CurationLinkResolution -Job $job) 'interromper a consulta informa que tudo foi limpo'
    Assert-True ($job.Process.HasExited -and -not (Test-AnyAlive -Ids $descendants) -and -not (Test-Path -LiteralPath $job.Folder)) 'interromper encerra a árvore inteira e apaga a pasta'
    Assert-True (Stop-CurationLinkResolution -Job $job) 'interromper de novo uma consulta já encerrada não falha'
    Start-Sleep -Milliseconds 500
    Assert-True (-not (Test-Path -LiteralPath $cachePath)) 'consulta interrompida não entra no cache'

    # 3g. Ao abrir o app: só pastas crivo-link-<guid> antigas no %TEMP% são apagadas.
    $temp = [IO.Path]::GetTempPath()
    $leftovers = [ordered]@{}
    foreach ($kind in @('antiga', 'recente', 'nome-diferente', 'com-subpasta')) {
        $name = 'crivo-link-' + [guid]::NewGuid().ToString('N')
        if ($kind -eq 'nome-diferente') { $name += '-outra' }
        $folder = Join-Path $temp $name
        [IO.Directory]::CreateDirectory($folder) | Out-Null
        [IO.File]::WriteAllText((Join-Path $folder 'out.txt'), 'x')
        if ($kind -eq 'com-subpasta') { [IO.Directory]::CreateDirectory((Join-Path $folder 'sub')) | Out-Null }
        if ($kind -ne 'recente') { [IO.Directory]::SetLastWriteTime($folder, (Get-Date).AddHours(-2)) }
        $leftovers[$kind] = $folder
    }
    try {
        Assert-True ((Clear-CurationLinkResolverLeftovers) -ge 1) 'a limpeza informa as pastas apagadas'
        Assert-True (-not (Test-Path -LiteralPath $leftovers['antiga'])) 'pasta de consulta antiga é apagada'
        Assert-True (Test-Path -LiteralPath $leftovers['recente']) 'pasta recente (consulta de outra janela) é mantida'
        Assert-True (Test-Path -LiteralPath $leftovers['nome-diferente']) 'pasta com outro nome é mantida'
        Assert-True (Test-Path -LiteralPath (Join-Path $leftovers['com-subpasta'] 'sub')) 'pasta com conteúdo que o CRIVO não cria é mantida'
    } finally {
        foreach ($folder in $leftovers.Values) { if (Test-Path -LiteralPath $folder) { Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue } }
    }

    # 4. Sucesso: só consulta (nada baixado), resposta normalizada e guardada no cache.
    $engine = New-FakeEngine -Name 'ok' -Lines @('echo https://www.soundcloud.com/artista-sintetico/faixa-dois-resolvida?in=x', 'exit /b 0')
    $job = Start-CurationLinkResolution -Urn $U2 -EnginePath $engine
    $result = Wait-Resolution -Job $job
    Assert-True ($result.Status -eq 'ok' -and $result.Url -eq $resolvedUrl -and $result.Message -eq '') 'a resposta do SoundCloud vira o link normalizado da faixa'
    Assert-True (-not (Test-Path -LiteralPath $job.Folder)) 'a pasta temporária da consulta é apagada'
    $arguments = [IO.File]::ReadAllText((Join-Path $engines 'ok.args.txt'))
    foreach ($expected in @('--ignore-config', '--simulate', '--skip-download', '--no-playlist', '--socket-timeout', '--print webpage_url', 'https://api.soundcloud.com/tracks/1002')) { Assert-True ($arguments.Contains($expected)) "a consulta usa $expected" }
    foreach ($forbidden in @('-x ', '--audio-format', '-o ', '-P ', '--cookies')) { Assert-True (-not $arguments.Contains($forbidden)) "a consulta não pode usar $forbidden" }
    $cache = Get-CurationResolvedLinks
    Assert-True ($cache.Count -eq 1 -and $cache[$U2] -eq $resolvedUrl) 'o link resolvido fica no cache pelo URN'
    $raw = [IO.File]::ReadAllText($cachePath) | ConvertFrom-Json
    Assert-True ($raw.versao -eq 1 -and $raw.links.$U2.url -eq $resolvedUrl -and -not [string]::IsNullOrWhiteSpace([string]$raw.links.$U2.resolvidoEm)) 'o cache registra versão, URL e data'
    $stored = Get-Content -LiteralPath (Get-CrivoCurationPath) -Raw -Encoding UTF8
    Assert-True (-not $stored.Contains('faixa-dois-resolvida')) 'o dado do CuePoint (curadoria.json) não é alterado pela resolução'

    # Cache: com a resposta guardada, o link efetivo sai do cache, sem nova consulta.
    $link = Get-CurationEffectiveLink -Track (Get-Track $curation $T2) -ResolvedLinks $cache
    Assert-True ($link.Origem -eq 'resolvida' -and $link.Url -eq $resolvedUrl -and $link.DownloadUrl -eq $resolvedUrl) 'o cache dá o link sem consultar de novo'
    $link = Get-CurationEffectiveLink -Track $row2[0] -ResolvedLinks $cache
    Assert-True ($link.Origem -eq 'resolvida' -and $link.Url -eq $resolvedUrl) 'a linha da tabela também usa o cache'
    Assert-True ((Get-CurationEffectiveLink -Track (Get-Track $curation $T1) -ResolvedLinks $cache).Origem -eq 'cuepoint') 'o cache de outra faixa não muda a faixa com URL'
    $tampered = @{ $U2 = 'https://example.com/artista/faixa' }
    Assert-True ((Get-CurationEffectiveLink -Track (Get-Track $curation $T2) -ResolvedLinks $tampered).Origem -eq 'urn') 'cache com link que não é do SoundCloud é ignorado'
    $failed = $null
    try { [void](Save-CurationResolvedLink -Urn $U2 -Url 'https://example.com/a/b') } catch { $failed = $_ }
    Assert-True ($null -ne $failed -and (Get-CurationResolvedLinks)[$U2] -eq $resolvedUrl) 'o cache só aceita link de faixa do SoundCloud'

    # 5. Reimportar o backup ainda sem link mantém o resolvido.
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($track in $backup['data']['entities']['track']) { if ($track['id'] -eq $T2) { $track['soundcloud_url'] = $null } }
    $curation = Import-TestBackup -Backup $backup
    $cache = Get-CurationResolvedLinks
    $link = Get-CurationEffectiveLink -Track (Get-Track $curation $T2) -ResolvedLinks $cache
    Assert-True ($link.Origem -eq 'resolvida' -and $link.Url -eq $resolvedUrl) 'reimportar sem link mantém o link resolvido'

    # 6. Reimportar com link do CuePoint: ele vence, sem conflito e sem apagar nada.
    $backup = Read-CuePointBackup -Path $fixture
    $curation = Import-TestBackup -Backup $backup
    $link = Get-CurationEffectiveLink -Track (Get-Track $curation $T2) -ResolvedLinks (Get-CurationResolvedLinks)
    Assert-True ($link.Origem -eq 'cuepoint' -and $link.Url -eq 'https://soundcloud.com/artista-sintetico/faixa-dois') 'o link do CuePoint substitui o resolvido'
    $row = @(Get-Row $curation $T2)[0]
    Assert-True ($row.Url -eq 'https://soundcloud.com/artista-sintetico/faixa-dois' -and (Get-CurationEffectiveLink -Track $row -ResolvedLinks (Get-CurationResolvedLinks)).Origem -eq 'cuepoint') 'a linha também passa a usar o link do CuePoint'

    # Cache ilegível vale como vazio e é regravado na próxima resolução.
    [IO.File]::WriteAllText($cachePath, '{ quebrado', [Text.UTF8Encoding]::new($false))
    Assert-True ((Get-CurationResolvedLinks).Count -eq 0) 'cache ilegível vale como vazio'
    [void](Save-CurationResolvedLink -Urn $U2 -Url $resolvedUrl)
    Assert-True ((Get-CurationResolvedLinks)[$U2] -eq $resolvedUrl) 'o cache é regravado depois de ilegível'

    Write-Output 'CURADORIA LINK RESOLVIDO OK: com URL, só URN, sem link, yt-dlp ausente, apagada/privada, sem internet, tempo esgotado e janela fechando (árvore de processos e pasta), limpeza ao abrir, URN estrito, cache, reimportação sem link e com link'
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

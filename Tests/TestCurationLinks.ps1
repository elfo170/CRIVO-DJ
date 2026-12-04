#requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-CurationLinks-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function Get-Sha { param([string]$Path) (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash }
function New-FakeAudio { param([string]$Path, [byte]$Seed) [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null; [IO.File]::WriteAllBytes($Path, [byte[]]($Seed, 2, 3, 4, 5, 6, 7, 8)); return $Path }
function New-PlanTrack {
    param([string]$Path, [string]$Artist)
    $item = Get-Item -LiteralPath $Path
    [pscustomobject]@{
        Selected = $true; Name = $item.Name; OutputName = $item.Name; FullName = $item.FullName; Directory = $item.DirectoryName; Extension = $item.Extension; Size = $item.Length
        Created = (Get-Date '2026-02-03'); Modified = (Get-Date '2026-02-03'); Title = "Faixa $Artist"; Artist = $Artist; Album = 'Álbum'; Genre = 'House'; Year = '2026'
        Bpm = 128; Key = '8A'; Bitrate = 320; SampleRate = 44100; BitDepth = 16; Codec = 'MP3'; Duration = '00:01'; ISRC = ''; MetadataError = ''; BitrateMin = 320; BitrateMax = 320
        BitrateAverage = 320; BitrateMode = 'CBR'; BitrateMap = ''; MissingTitle = $false; MissingGenre = $false; IsCorrupt = $false; QualityStatus = 'OK'; Hash = ''; Status = 'Analisado'; Destination = ''; Rule = ''; Error = ''
    }
}
function Invoke-TestOrganization {
    param([string[]]$Paths, [string]$Source, [string]$Destination, [ValidateSet('Copy', 'Move')][string]$Action)
    $tracks = @($Paths | ForEach-Object { New-PlanTrack -Path $_ -Artist ([IO.Path]::GetFileNameWithoutExtension($_)) })
    $plan = New-OrganizationPlan -Tracks $tracks -Source $Source -Destination $Destination -Template '{ARTISTA}' -TreeMode FlattenSource -Action $Action -Conflict Rename -CreateRestore -Settings $settings
    return Invoke-OrganizationPlan -Plan $plan
}

$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T3 = 'c95dfd8d-0a0e-5064-a7fb-aa0e4ddeb3bf'; $T4 = 'decd95da-2306-5c0e-9865-e732617d5f73'
$R1 = '20000000-0000-4000-8000-000000000001'

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    foreach ($module in @('Common', 'History', 'Organizer', 'Curation', 'CuePointImport', 'CurationLinks')) { Import-Module (Join-Path $app "Modules\$module.psm1") -Force }
    $settings = Get-Content -LiteralPath (Join-Path $app 'Config\settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $music = Join-Path $testRoot 'Musicas'
    $linksPath = Get-CurationLinksPath

    # Sem vínculos: nada é gravado só por consultar ou por organizar.
    Assert-True ((Get-CurationLinks).Count -eq 0) 'sem arquivo de vínculos, a lista deve ser vazia'
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T1) -eq 'nao_adquirida') 'faixa sem vínculo não foi adquirida'
    Assert-True ((Update-CurationLinksFromOperation -Operation ([pscustomobject]@{ Id = 'x'; Items = @() })) -eq 0) 'sem vínculos, organizar não muda nada'
    Assert-True (-not (Test-Path -LiteralPath $linksPath)) 'consultar não pode criar vinculos.json'

    # Criar, ler e remover. O arquivo de áudio só é lido.
    $fileA = New-FakeAudio (Join-Path $music 'Origem\alfa.mp3') 11
    $hashA = Get-Sha $fileA
    $logFolder = Join-Path $env:ODT_DATA_ROOT 'Logs'
    $link = Set-CurationLink -TrackId $T1 -Path $fileA -Method manual -Confidence alta -SourceUrl 'https://soundcloud.com/artista-sintetico/sets/lista'
    Assert-True ((Get-Sha $fileA) -eq $hashA) 'vincular não pode alterar o arquivo de áudio'
    $read = Get-CurationLink -TrackId $T1
    Assert-True ($read['caminho'] -eq [IO.Path]::GetFullPath($fileA) -and $read['sha256'] -eq $hashA -and [long]$read['tamanho'] -eq 8 -and $read['metodo'] -eq 'manual' -and $read['confianca'] -eq 'alta') 'o vínculo guarda caminho, SHA-256, tamanho, método e confiança'
    Assert-True ($null -eq $read['urlOrigem']) 'uma URL que não é de faixa normalizada nunca é guardada'
    Assert-True (@($read['historico']).Count -eq 1 -and @($read['historico'])[0]['evento'] -eq 'vinculado') 'o vínculo começa com uma entrada no histórico'
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T1) -eq 'adquirida') 'faixa vinculada a um arquivo existente foi adquirida'
    [void](Set-CurationLink -TrackId $T3 -Path $fileA -Method download -Confidence baixa -AudioSource 'soundcloud' -SourceUrl 'https://soundcloud.com/artista-sintetico/faixa-tres')
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T3) -eq 'revisar' -and (Get-CurationLink -TrackId $T3)['urlOrigem'] -eq 'https://soundcloud.com/artista-sintetico/faixa-tres') 'confiança baixa fica para revisar; URL de faixa normalizada é guardada'
    Assert-True ((Remove-CurationLink -TrackId $T3) -and -not (Remove-CurationLink -TrackId $T3)) 'remover devolve verdadeiro só quando havia vínculo'
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T3) -eq 'nao_adquirida' -and (Test-Path -LiteralPath $fileA) -and (Get-Sha $fileA) -eq $hashA) 'desvincular não toca no arquivo de áudio'
    $first = Set-CurationLink -TrackId $T1 -Path $fileA
    Assert-True (@($first['historico']).Count -eq 2 -and $first['criadoEm'] -eq $link['criadoEm']) 'vincular de novo preserva a criação e acrescenta ao histórico'
    # Nada do que é do usuário (caminhos, nomes) vai para o log.
    if (Test-Path -LiteralPath $logFolder) { $logText = (Get-ChildItem -LiteralPath $logFolder -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"; Assert-True (-not $logText.Contains($testRoot) -and -not $logText.Contains('alfa')) 'o registro de vínculos não pode levar caminhos para o log' }

    # Gravação atômica: um .tmp que sobrou de uma gravação interrompida não corrompe a leitura.
    $before = [IO.File]::ReadAllText($linksPath)
    [IO.File]::WriteAllText("$linksPath.$([guid]::NewGuid().ToString('N')).tmp", '{"versao":1,"vinculos":{"quebrado"', [Text.UTF8Encoding]::new($false))
    Assert-True ((Get-CurationLinks).Count -eq 1 -and (Get-CurationAcquisitionStatus -TrackId $T1) -eq 'adquirida') 'temporário residual não afeta a leitura'
    [void](Set-CurationLink -TrackId $T1 -Path $fileA)
    Assert-True ((Get-CurationLinks).Count -eq 1) 'a gravação continua funcionando com um temporário residual'
    Assert-True (@(Get-ChildItem -LiteralPath (Split-Path -Parent $linksPath) -Filter 'vinculos.json.*.tmp').Count -eq 1) 'a gravação não deixa temporários próprios'
    # Arquivo de vínculos corrompido: erro claro e nada é sobrescrito.
    $good = [IO.File]::ReadAllBytes($linksPath)
    [IO.File]::WriteAllText($linksPath, '{"versao":1,"vinculos":{', [Text.UTF8Encoding]::new($false))
    $failed = $false; try { [void](Set-CurationLink -TrackId $T4 -Path $fileA) } catch { $failed = $_.Exception.Message -like '*ilegíveis ou corrompidos*' }
    Assert-True ($failed -and [IO.File]::ReadAllText($linksPath) -eq '{"versao":1,"vinculos":{') 'vínculos corrompidos não podem ser sobrescritos'
    [IO.File]::WriteAllBytes($linksPath, $good)

    # Organizar copiando: o vínculo passa para a cópia organizada; desfazer devolve à origem.
    $copySource = Join-Path $music 'Origem'; $copyDestination = Join-Path $music 'Organizada'
    $result = Invoke-TestOrganization -Paths @($fileA) -Source $copySource -Destination $copyDestination -Action Copy
    $copied = @($result.Operation.Items)[0]
    Assert-True ($copied.Result -eq 'Copied') 'a organização de teste deve copiar o arquivo'
    Assert-True ((Update-CurationLinksFromOperation -Operation $result.Operation) -eq 1) 'um vínculo segue a cópia'
    Assert-True ((Get-CurationLink -TrackId $T1)['caminho'] -eq [IO.Path]::GetFullPath($copied.Destination) -and (Test-Path -LiteralPath $fileA)) 'no modo copiar, o vínculo aponta para a cópia organizada'
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T1) -eq 'adquirida') 'a cópia organizada continua adquirida'
    # Como na janela: a operação a desfazer é relida do histórico gravado em disco.
    $savedOperation = @(Get-OperationHistory | Where-Object { [string]$_.Id -eq [string]$result.Operation.Id })
    Assert-True ($savedOperation.Count -eq 1) 'a organização de teste deve ficar no histórico'
    [void](Undo-Operation -Operation $savedOperation[0])
    Assert-True ((Update-CurationLinksFromUndo -Operation $savedOperation[0]) -eq 1 -and (Get-CurationLink -TrackId $T1)['caminho'] -eq [IO.Path]::GetFullPath($fileA)) 'desfazer a cópia devolve o vínculo à origem'
    Assert-True (-not (Test-Path -LiteralPath $copied.Destination) -and (Get-CurationAcquisitionStatus -TrackId $T1) -eq 'adquirida') 'depois de desfazer, a faixa continua adquirida na origem'

    # Organizar movendo (com renomeação pelo CRIVO): o vínculo segue o arquivo e volta ao desfazer.
    $fileB = New-FakeAudio (Join-Path $music 'Mover\beta.mp3') 22; $hashB = Get-Sha $fileB
    [void](Set-CurationLink -TrackId $T4 -Path $fileB)
    $tracks = @(New-PlanTrack -Path $fileB -Artist 'Beta Renomeada')
    $plan = New-OrganizationPlan -Tracks $tracks -Source (Join-Path $music 'Mover') -Destination (Join-Path $music 'Movida') -Template '{ARTISTA}' -TreeMode FlattenSource -Action Move -Conflict Rename -RenameFiles -CreateRestore -Settings $settings
    $moved = Invoke-OrganizationPlan -Plan $plan
    $movedItem = @($moved.Operation.Items)[0]
    Assert-True ($movedItem.Result -eq 'Moved' -and -not (Test-Path -LiteralPath $fileB) -and [IO.Path]::GetFileName($movedItem.Destination) -ne 'beta.mp3') 'a organização de teste deve mover e renomear o arquivo'
    Assert-True ((Update-CurationLinksFromOperation -Operation $moved.Operation) -eq 1 -and (Get-CurationLink -TrackId $T4)['caminho'] -eq [IO.Path]::GetFullPath($movedItem.Destination)) 'no modo mover, o vínculo segue o arquivo renomeado'
    Assert-True ((Get-Sha $movedItem.Destination) -eq $hashB) 'organizar não altera o conteúdo do áudio'
    [void](Undo-Operation -Operation $moved.Operation)
    Assert-True ((Update-CurationLinksFromUndo -Operation $moved.Operation) -eq 1 -and (Get-CurationLink -TrackId $T4)['caminho'] -eq [IO.Path]::GetFullPath($fileB) -and (Test-Path -LiteralPath $fileB)) 'desfazer o movimento devolve o vínculo à origem'

    # Arquivo movido fora do fluxo do vínculo: o histórico do CRIVO repara o caminho pelo SHA-256.
    $movedAgain = Invoke-TestOrganization -Paths @($fileB) -Source (Join-Path $music 'Mover') -Destination (Join-Path $music 'Reparo') -Action Move
    $repairItem = @($movedAgain.Operation.Items)[0]
    $test = Test-CurationLink -TrackId $T4
    Assert-True ($test.Status -eq 'adquirida' -and $test.Repaired -and (Get-CurationLink -TrackId $T4)['caminho'] -eq [IO.Path]::GetFullPath($repairItem.Destination)) 'o vínculo é reparado pelo histórico quando o arquivo foi organizado pelo CRIVO'
    Assert-True (@((Get-CurationLink -TrackId $T4)['historico'] | Where-Object { $_['evento'] -eq 'reparado' }).Count -eq 1) 'o reparo fica no histórico do vínculo'

    # Arquivo apagado: status ausente, e o vínculo nunca é apagado sozinho.
    $fileC = New-FakeAudio (Join-Path $music 'Solta\gama.mp3') 33
    [void](Set-CurationLink -TrackId $T3 -Path $fileC)
    Remove-Item -LiteralPath $fileC -Force
    Assert-True ((Get-CurationAcquisitionStatus -TrackId $T3) -eq 'ausente') 'arquivo apagado vira ausente'
    $map = Get-CurationAcquisitionMap
    Assert-True ($map[$T3] -eq 'ausente' -and $map[$T1] -eq 'adquirida' -and $map[$T4] -eq 'adquirida' -and $null -ne (Get-CurationLink -TrackId $T3)) 'o mapa de aquisição mostra o ausente e mantém o vínculo'

    # Outro arquivo no mesmo caminho (tamanho diferente do gravado): REVISAR, sem recalcular SHA-256.
    $fileS = New-FakeAudio (Join-Path $music 'Tamanho\sigma.mp3') 77
    [void](Set-CurationLink -TrackId 'tamanho-1' -Path $fileS)
    Assert-True ((Get-CurationAcquisitionMap)['tamanho-1'] -eq 'adquirida') 'com o tamanho gravado, a faixa está adquirida'
    [IO.File]::WriteAllBytes($fileS, [byte[]](1..20))
    Assert-True ((Get-CurationAcquisitionMap)['tamanho-1'] -eq 'revisar' -and (Get-CurationAcquisitionStatus -TrackId 'tamanho-1') -eq 'revisar') 'tamanho diferente do gravado vira REVISAR'
    Assert-True ([long](Get-CurationLink -TrackId 'tamanho-1')['tamanho'] -eq 8) 'conferir o status não regrava o vínculo'
    [IO.File]::WriteAllBytes($fileS, [byte[]](77, 2, 3, 4, 5, 6, 7, 8))
    Assert-True ((Get-CurationAcquisitionStatus -TrackId 'tamanho-1') -eq 'adquirida') 'com o tamanho original de volta, a faixa volta a ADQUIRIDA'
    [void](Remove-CurationLink -TrackId 'tamanho-1')

    # Coluna AQUISIÇÃO e filtro "só não adquiridas" na aba Pesquisas.
    Import-CuePointBackup -Path $fixture | Out-Null
    $curation = Get-CrivoCuration
    $rows = Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas -Acquisition $map
    $labels = @{}; foreach ($row in $rows) { $labels[$row.FaixaId] = $row.Aquisicao }
    Assert-True ($labels[$T1] -eq 'ADQUIRIDA' -and $labels[$T3] -eq 'AUSENTE' -and $labels[$T4] -eq 'ADQUIRIDA') 'a coluna AQUISIÇÃO mostra o status de cada faixa'
    $missing = Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas -Acquisition $map -OnlyNotAcquired
    Assert-True ((@($missing | ForEach-Object { $_.FaixaId }) -join ',') -eq $T3) '"só não adquiridas" mostra as não adquiridas e as ausentes'
    $allMissing = Get-CurationAllTracks -Curation $curation -Acquisition $map -OnlyNotAcquired
    Assert-True (@($allMissing | Where-Object { $_.FaixaId -in @($T1, $T4) }).Count -eq 0 -and @($allMissing | Where-Object { $_.Aquisicao -eq 'NÃO ADQUIRIDA' }).Count -ge 1) 'em todas as músicas, o filtro esconde as adquiridas'
    Assert-True (@(Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas | Where-Object { $_.Aquisicao -ne '' }).Count -eq 0) 'sem o mapa, a coluna fica vazia'
    # Regras decididas pelo usuário: o filtro mostra só NÃO ADQUIRIDA e AUSENTE (REVISAR e ADQUIRIDA ficam de fora);
    # vínculo manual, sem informar método nem confiança, é manual de confiança alta e conta como ADQUIRIDA.
    $ruleMap = @{ $T1 = 'revisar'; $T3 = 'ausente'; $T4 = 'adquirida' }
    $ruleRows = @(Get-CurationResearchTracks -Curation $curation -ResearchId $R1 -Tab Aprovadas -Acquisition $ruleMap -OnlyNotAcquired)
    Assert-True ((@($ruleRows | ForEach-Object { $_.FaixaId }) -join ',') -eq $T3 -and $ruleRows[0].Aquisicao -eq 'AUSENTE') '"só não adquiridas" esconde REVISAR e ADQUIRIDA'
    $T4Link = Get-CurationLink -TrackId $T4
    Assert-True ($T4Link['metodo'] -eq 'manual' -and $T4Link['confianca'] -eq 'alta' -and $labels[$T4] -eq 'ADQUIRIDA') 'vínculo manual tem confiança alta e aparece como ADQUIRIDA'

    # Migração de provisória: o vínculo passa para a faixa definitiva depois da importação.
    $fileD = New-FakeAudio (Join-Path $music 'Solta\delta.mp3') 44
    [void](Set-CurationLink -TrackId 'provisoria-1' -Path $fileD)
    $merged = [ordered]@{ versao = 1; faixas = @([ordered]@{ id = 'definitiva-1'; mescladas = @('provisoria-1') }, [ordered]@{ id = $T1; mescladas = @('provisoria-2') }) }
    [void](Set-CurationLink -TrackId 'provisoria-2' -Path $fileD)
    $sync = Sync-CurationLinksWithCuration -Curation $merged
    Assert-True ($sync.Migrados -eq 1 -and $sync.Conflitos -eq 1) 'uma migração e um conflito (a definitiva já tinha vínculo)'
    Assert-True ($null -eq (Get-CurationLink -TrackId 'provisoria-1') -and (Get-CurationLink -TrackId 'definitiva-1')['caminho'] -eq [IO.Path]::GetFullPath($fileD)) 'o vínculo da provisória passa para a definitiva'
    $keptLink = Get-CurationLink -TrackId $T1
    $conflictEntry = @($keptLink['historico'] | Where-Object { $_['evento'] -eq 'conflito_migracao' })
    Assert-True ($keptLink['caminho'] -eq [IO.Path]::GetFullPath($fileA)) 'no conflito, o vínculo da definitiva é mantido'
    Assert-True ($null -eq (Get-CurationLink -TrackId 'provisoria-2') -and -not (Get-CurationLinks).ContainsKey('provisoria-2')) 'no conflito, o vínculo da provisória não fica órfão em vinculos.json'
    Assert-True ($conflictEntry.Count -eq 1 -and $conflictEntry[0]['detalhe'] -eq 'provisoria-2' -and $conflictEntry[0]['caminho'] -eq [IO.Path]::GetFullPath($fileD) -and $conflictEntry[0]['vinculoAnterior']['sha256'] -eq (Get-Sha $fileD)) 'o vínculo da provisória fica guardado, completo, no histórico da definitiva'
    Assert-True (Test-Path -LiteralPath $fileD) 'o conflito de migração não toca no arquivo de áudio'
    $again = Sync-CurationLinksWithCuration -Curation $merged
    Assert-True ($again.Migrados -eq 0 -and $again.Conflitos -eq 0 -and @((Get-CurationLink -TrackId $T1)['historico'] | Where-Object { $_['evento'] -eq 'conflito_migracao' }).Count -eq 1) 'importar de novo não repete o conflito'
    Assert-True ((Sync-CurationLinksWithCuration -Curation $curation).Migrados -eq 0) 'a curadoria importada sem mescladas vinculadas não muda nada'

    # Desfazer um DuplicateSkipped: só volta o vínculo que a organização levou; o vínculo que já apontava
    # para o arquivo existente no destino fica onde está.
    $dupSource = New-FakeAudio (Join-Path $music 'Duplicada\eps.mp3') 55
    $first = Invoke-TestOrganization -Paths @($dupSource) -Source (Join-Path $music 'Duplicada') -Destination (Join-Path $music 'DestinoDup') -Action Copy
    $existing = [IO.Path]::GetFullPath(@($first.Operation.Items)[0].Destination)
    [void](Set-CurationLink -TrackId 'dup-destino' -Path $existing)
    [void](Set-CurationLink -TrackId 'dup-origem' -Path $dupSource)
    $dupPlan = New-OrganizationPlan -Tracks @(New-PlanTrack -Path $dupSource -Artist 'eps') -Source (Join-Path $music 'Duplicada') -Destination (Join-Path $music 'DestinoDup') -Template '{ARTISTA}' -TreeMode FlattenSource -Action Copy -Conflict CompareHash -CreateRestore -Settings $settings
    $dup = Invoke-OrganizationPlan -Plan $dupPlan
    Assert-True (@($dup.Operation.Items)[0].Result -eq 'DuplicateSkipped' -and [IO.Path]::GetFullPath(@($dup.Operation.Items)[0].Destination) -eq $existing) 'a organização de teste deve pular a duplicata'
    Assert-True ((Update-CurationLinksFromOperation -Operation $dup.Operation) -eq 1 -and (Get-CurationLink -TrackId 'dup-origem')['caminho'] -eq $existing) 'a duplicata pulada leva o vínculo da origem ao arquivo existente'
    $savedDup = @(Get-OperationHistory | Where-Object { [string]$_.Id -eq [string]$dup.Operation.Id })[0]
    [void](Undo-Operation -Operation $savedDup)
    Assert-True ((Update-CurationLinksFromUndo -Operation $savedDup) -eq 1) 'desfazer a duplicata devolve só um vínculo'
    Assert-True ((Get-CurationLink -TrackId 'dup-origem')['caminho'] -eq [IO.Path]::GetFullPath($dupSource)) 'o vínculo levado pela organização volta à origem'
    Assert-True ((Get-CurationLink -TrackId 'dup-destino')['caminho'] -eq $existing -and @((Get-CurationLink -TrackId 'dup-destino')['historico'] | Where-Object { $_['evento'] -eq 'desfeito' }).Count -eq 0) 'o vínculo que já apontava para o destino não é movido'

    # Cache das buscas no histórico: um AUSENTE já procurado é reaproveitado, mas uma organização nova
    # (pasta History mudou) refaz a busca e repara o caminho.
    $cachedOld = New-FakeAudio (Join-Path $music 'Cache\zeta.mp3') 66; $cachedHash = Get-Sha $cachedOld
    [void](Set-CurationLink -TrackId 'cache-1' -Path $cachedOld)
    $cachedNew = Join-Path $music 'Cache\Movida\zeta.mp3'; [IO.Directory]::CreateDirectory((Split-Path -Parent $cachedNew)) | Out-Null; [IO.File]::Move($cachedOld, $cachedNew)
    Assert-True ((Get-CurationAcquisitionMap)['cache-1'] -eq 'ausente' -and (Get-CurationAcquisitionMap)['cache-1'] -eq 'ausente') 'arquivo movido fora do CRIVO fica ausente, também na segunda consulta'
    [void](Save-OperationHistory -Operation ([pscustomobject]@{ Id = 'cache-op'; Date = '2026-02-03'; Action = 'Move'; Source = (Join-Path $music 'Cache'); Destination = (Join-Path $music 'Cache\Movida'); Items = @([pscustomobject]@{ Index = 0; Source = [IO.Path]::GetFullPath($cachedOld); Destination = [IO.Path]::GetFullPath($cachedNew); Result = 'Moved'; DestinationHash = $cachedHash }) }))
    Assert-True ((Get-CurationAcquisitionMap)['cache-1'] -eq 'adquirida' -and (Get-CurationLink -TrackId 'cache-1')['caminho'] -eq [IO.Path]::GetFullPath($cachedNew)) 'com o histórico novo, a busca é refeita e o vínculo é reparado'

    # Destino da cadeia temporariamente indisponível (HD externo desligado): ausente enquanto falta e
    # adquirida assim que o arquivo volta, na mesma sessão e sem o histórico mudar.
    $hdOrigin = New-FakeAudio (Join-Path $music 'HD\Origem\teta.mp3') 88
    [void](Set-CurationLink -TrackId 'hd-1' -Path $hdOrigin)
    $hdMoved = Invoke-TestOrganization -Paths @($hdOrigin) -Source (Join-Path $music 'HD\Origem') -Destination (Join-Path $music 'HD\Externo') -Action Move
    $hdDestination = [IO.Path]::GetFullPath(@($hdMoved.Operation.Items)[0].Destination)
    $hdOffline = Join-Path $music 'HD\Desligado.mp3'; [IO.File]::Move($hdDestination, $hdOffline)
    Assert-True ((Get-CurationAcquisitionMap)['hd-1'] -eq 'ausente' -and (Get-CurationAcquisitionMap)['hd-1'] -eq 'ausente') 'com o destino indisponível, a faixa fica ausente'
    [IO.File]::Move($hdOffline, $hdDestination)
    Assert-True ((Get-CurationAcquisitionMap)['hd-1'] -eq 'adquirida' -and (Get-CurationLink -TrackId 'hd-1')['caminho'] -eq $hdDestination) 'quando o arquivo volta, a mesma sessão repara o vínculo sem reiniciar'

    # Vínculo reparado pelo histórico (a atualização pós-organização não rodou) volta no desfazer.
    $raOrigin = New-FakeAudio (Join-Path $music 'Reparo2\Origem\ra.mp3') 99
    [void](Set-CurationLink -TrackId 'ra-1' -Path $raOrigin)
    $raMoved = Invoke-TestOrganization -Paths @($raOrigin) -Source (Join-Path $music 'Reparo2\Origem') -Destination (Join-Path $music 'Reparo2\Destino') -Action Move
    $raDestination = [IO.Path]::GetFullPath(@($raMoved.Operation.Items)[0].Destination)
    Assert-True ((Get-CurationAcquisitionMap)['ra-1'] -eq 'adquirida' -and (Get-CurationLink -TrackId 'ra-1')['caminho'] -eq $raDestination) 'o reparo leva o vínculo ao destino da organização'
    $raSaved = @(Get-OperationHistory | Where-Object { [string]$_.Id -eq [string]$raMoved.Operation.Id })[0]
    [void](Undo-Operation -Operation $raSaved)
    Assert-True ((Update-CurationLinksFromUndo -Operation $raSaved) -eq 1 -and (Get-CurationLink -TrackId 'ra-1')['caminho'] -eq [IO.Path]::GetFullPath($raOrigin)) 'desfazer devolve à origem o vínculo reparado'
    Assert-True ((Get-CurationAcquisitionMap)['ra-1'] -eq 'adquirida') 'depois de desfazer, o vínculo reparado continua adquirido'

    Write-Output 'CURADORIA VÍNCULOS OK: criar, ler, remover, temporário residual, copiar, mover, desfazer, reparo, ausente, tamanho, aquisição, migração, conflito, duplicata e cache do histórico'
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

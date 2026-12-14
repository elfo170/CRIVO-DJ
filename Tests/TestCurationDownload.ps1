#requires -Version 5.1
[CmdletBinding()]
param()

# BAIXAR APROVADAS (FEAT 4): pedidos da fila a partir das aprovadas de uma pesquisa e vínculo automático
# quando o download termina. Sem rede real: nada é baixado; o download concluído é simulado com um
# arquivo local, no mesmo formato do objeto que o Downloader.psm1 devolve.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-CurationDownload-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function Import-TestBackup {
    # Mesmo caminho da importação (converter e gravar curadoria.json), a partir do backup em memória.
    param($Backup)
    $converted = ConvertTo-CrivoCuration -Backup $Backup
    [void](Save-CrivoCuration -Curation $converted.Curation)
    return Get-CrivoCuration
}
function New-Requests {
    param($Curation, [string]$ResearchId = $R1, [string[]]$CategoryIds = @(), [string[]]$TrackIds = @(), [object[]]$Queue = @(), $Acquisition = $null, $ResolvedLinks = $null, [bool]$Subfolder = $true)
    $settings = Get-CurationSettings -Settings ([pscustomobject]@{ Curadoria = [pscustomobject]@{ SubpastaPorPesquisa = $Subfolder } })
    return New-CurationDownloadRequests -Curation $Curation -ResearchId $ResearchId -CategoryIds $CategoryIds -TrackIds $TrackIds -DownloadRoot $downloadRoot -Queue $Queue -Acquisition $Acquisition -ResolvedLinks $ResolvedLinks -CurationSettings $settings
}
function Get-Ids { param($Result) return ,@($Result.Requests | ForEach-Object { [string]$_.CurationTrackId }) }
function Get-Reason {
    param($Result, [string]$TrackId)
    $found = @($Result.Excluidas | Where-Object { $_.TrackId -eq $TrackId })
    if ($found.Count -ne 1) { return $null }
    return [string]$found[0].Motivo
}
function New-FakeDownload {
    # Mesmo formato do objeto Kind=Download do Downloader.psm1, já concluído, com a identidade copiada do pedido.
    param($Request, [string]$FinalPath, [bool]$Fallback = $false)
    $download = [pscustomobject]@{
        Kind = 'Download'; IsSelected = $true; Title = $Request.Title; Artist = $Request.Artist; Url = $(if ($Request.Url) { $Request.Url } else { $Request.DownloadUrl })
        Status = 'Concluido'; Progress = '100%'; ProgressValue = 100; FinalPath = $FinalPath; FallbackAttempted = $Fallback; OutputFolder = $Request.OutputFolder
    }
    Copy-CurationIdentity -From $Request -To $download
    return $download
}
function New-FakeAudio {
    param([string]$Path, [byte]$Seed)
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    $bytes = [byte[]]::new(20480); for ($i = 0; $i -lt $bytes.Length; $i++) { $bytes[$i] = [byte](($i + $Seed) % 251) }
    [IO.File]::WriteAllBytes($Path, $bytes)
    return $Path
}

$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T2 = 'cb4ad22f-fa85-5660-871c-263a8b3c2872'; $T3 = 'c95dfd8d-0a0e-5064-a7fb-aa0e4ddeb3bf'
$T4 = 'decd95da-2306-5c0e-9865-e732617d5f73'; $P5 = '10000000-0000-4000-8000-0000000000a5'
$R1 = '20000000-0000-4000-8000-000000000001'; $R2 = '20000000-0000-4000-8000-000000000002'
$C1 = '30000000-0000-4000-8000-000000000001'; $C2 = '30000000-0000-4000-8000-000000000002'
$U1 = 'soundcloud:tracks:1001'
$url1 = 'https://soundcloud.com/artista-sintetico/faixa-um'; $url3 = 'https://soundcloud.com/artista-sintetico/faixa-tres'

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    $downloadRoot = Join-Path $testRoot 'Downloads'
    foreach ($module in @('Common', 'History', 'Curation', 'CuePointImport', 'CurationLinks')) { Import-Module (Join-Path $app "Modules\$module.psm1") -Force }

    # 1. Pesquisa A da fixture: Faixa Um (Pico + Aquecimento) e Faixa Três (Pico, via provisória mesclada)
    #    aprovadas; Faixa Quatro aprovada com decisão em conflito; Faixa Dois rejeitada.
    $curation = Import-TestBackup -Backup (Read-CuePointBackup -Path $fixture)
    $result = New-Requests $curation
    $ids = Get-Ids $result
    Assert-True ($ids.Count -eq 2 -and $ids -contains $T1 -and $ids -contains $T3) "as aprovadas sem impedimento viram pedidos (veio: $($ids -join ', '))"
    Assert-True ((Get-Reason $result $T4) -eq 'em_conflito') 'decisão em conflito nesta pesquisa fica fora, com o motivo'
    Assert-True ($ids -notcontains $T2 -and $null -eq (Get-Reason $result $T2)) 'rejeitada nem entra nem aparece como excluída'
    Assert-True (@($result.Excluidas).Count -eq 1) 'só a faixa em conflito foi excluída'

    # 2. Formato do pedido: o mesmo TrackRequest do Downloader, com a identidade da faixa junto.
    $request = @($result.Requests | Where-Object { $_.CurationTrackId -eq $T1 })[0]
    $subfolder = 'Pesquisa Sintética A'
    $expected = [ordered]@{
        Kind = 'TrackRequest'; IsSelected = $true; Title = 'Faixa Um'; Artist = 'Artista Sintético'; Source = 'soundcloud.com'; Duration = ''; Thumbnail = ''
        Url = $url1; DownloadUrl = $url1; Quality = 'MP3 320 kbps'; QualityCode = '320'; Status = 'Pronto'; Progress = ''; ProgressValue = 0
        Detail = 'Da pesquisa Pesquisa Sintética A'; OutputFolder = (Join-Path $downloadRoot $subfolder)
        CurationTrackId = $T1; CurationResearchId = $R1; SoundCloudUrn = $U1; CurationSubfolder = $subfolder
    }
    foreach ($name in $expected.Keys) { Assert-True ($null -ne $request.PSObject.Properties[$name] -and $request.$name -eq $expected[$name]) "o pedido traz $name certo (veio: $($request.$name))" }
    Assert-True ($null -ne $request.PSObject.Properties['Process'] -and $null -eq $request.Process) 'o pedido nasce sem processo'
    $request3 = @($result.Requests | Where-Object { $_.CurationTrackId -eq $T3 })[0]
    Assert-True ($request3.Url -eq $url3 -and $request3.DownloadUrl -eq $url3) 'a faixa da provisória mesclada usa o link da definitiva'
    foreach ($text in @($result.Excluidas | ForEach-Object { Get-CurationDownloadExclusionLabel -Reason $_.Motivo })) { Assert-True ($text -eq 'decisão em conflito') 'o motivo tem texto curto para a prévia' }

    # 3. Subpasta por pesquisa desligada: tudo na raiz de downloads.
    $flat = New-Requests $curation -Subfolder $false
    Assert-True (@($flat.Requests | Where-Object { $_.OutputFolder -ne $downloadRoot -or $_.CurationSubfolder -ne '' }).Count -eq 0 -and @($flat.Requests).Count -eq 2) 'sem subpasta, os pedidos vão para a raiz de downloads'

    # 4. Filtro de categorias: precisa ter todas as marcadas na pesquisa.
    $both = Get-Ids (New-Requests $curation -CategoryIds @($C1, $C2))
    Assert-True ($both.Count -eq 1 -and $both[0] -eq $T1) 'Pico + Aquecimento: só a Faixa Um'
    $pico = Get-Ids (New-Requests $curation -CategoryIds @($C1))
    Assert-True ($pico.Count -eq 2) 'Pico: Faixa Um e Faixa Três'

    # 5. Linhas destacadas: só elas; a que não é aprovada aqui aparece como não aprovada.
    $picked = New-Requests $curation -TrackIds @($T3, $T2)
    Assert-True ((Get-Ids $picked).Count -eq 1 -and (Get-Ids $picked)[0] -eq $T3) 'só a linha destacada aprovada vira pedido'
    Assert-True ((Get-Reason $picked $T2) -eq 'nao_aprovada') 'linha destacada rejeitada fica fora como não aprovada'

    # 6. Já na fila: pelo id da curadoria ou pela URL (também colada em outro formato).
    $byId = New-Requests $curation -Queue @([pscustomobject]@{ Kind = 'Download'; Status = 'Falhou'; Url = 'https://example.invalid/x'; CurationTrackId = $T1 })
    Assert-True ((Get-Reason $byId $T1) -eq 'ja_na_fila' -and (Get-Ids $byId) -notcontains $T1) 'mesmo id na fila (até com falha): fica fora'
    $byUrl = New-Requests $curation -Queue @([pscustomobject]@{ Kind = 'TrackRequest'; Status = 'Pronto'; Url = 'https://www.soundcloud.com/artista-sintetico/faixa-tres?in=x'; DownloadUrl = '' })
    Assert-True ((Get-Reason $byUrl $T3) -eq 'ja_na_fila') 'mesma URL na fila (colada com www. e query): fica fora'
    $again = New-Requests $curation -Queue @($result.Requests)
    Assert-True (@($again.Requests).Count -eq 0 -and @($again.Excluidas | Where-Object { $_.Motivo -eq 'ja_na_fila' }).Count -eq 2) 'pedir de novo não duplica a fila'

    # 7. Já adquirida (ou a revisar) fica fora; ausente pode ser baixada de novo.
    $acquisition = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $acquisition[$T1] = 'adquirida'; $acquisition[$T3] = 'revisar'
    $owned = New-Requests $curation -Acquisition $acquisition
    Assert-True (@($owned.Requests).Count -eq 0 -and (Get-Reason $owned $T1) -eq 'ja_adquirida' -and (Get-Reason $owned $T3) -eq 'ja_adquirida') 'adquirida e revisar ficam fora'
    $acquisition[$T1] = 'ausente'; $acquisition.Remove($T3) | Out-Null
    Assert-True ((Get-Ids (New-Requests $curation -Acquisition $acquisition)).Count -eq 2) 'ausente volta para a fila'

    # 8. Só URN (sem URL do CuePoint) entra com o endereço de download do URN; com link resolvido, usa ele.
    #    Conflito só de campo (título) não impede: o que vale é a decisão em conflito nesta pesquisa.
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($track in $backup['data']['entities']['track']) { if ($track['id'] -eq $T1) { $track['soundcloud_url'] = $null } }
    foreach ($decision in $backup['data']['entities']['decision']) { if ($decision['track_id'] -eq $T4) { [void]$decision.Remove('_c') } }
    $curation = Import-TestBackup -Backup $backup
    $result = New-Requests $curation
    $urnOnly = @($result.Requests | Where-Object { $_.CurationTrackId -eq $T1 })
    Assert-True ($urnOnly.Count -eq 1 -and $urnOnly[0].Url -eq '' -and $urnOnly[0].DownloadUrl -eq 'https://api.soundcloud.com/tracks/1001' -and $urnOnly[0].SoundCloudUrn -eq $U1) 'faixa só com URN não é excluída e baixa pelo endereço do URN'
    Assert-True ((Get-Ids $result) -contains $T4 -and $null -eq (Get-Reason $result $T4)) 'conflito só de campo da faixa não impede o download'
    $resolved = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $resolved[$U1] = 'https://soundcloud.com/artista-sintetico/faixa-um-resolvida'
    $withResolved = @((New-Requests $curation -ResolvedLinks $resolved).Requests | Where-Object { $_.CurationTrackId -eq $T1 })
    Assert-True ($withResolved.Count -eq 1 -and $withResolved[0].Url -eq $resolved[$U1] -and $withResolved[0].DownloadUrl -eq $resolved[$U1]) 'com link resolvido pelo CRIVO, o pedido usa ele'
    $queuedApi = New-Requests $curation -Queue @([pscustomobject]@{ Kind = 'Download'; Url = ''; DownloadUrl = 'https://api.soundcloud.com/tracks/1001' })
    Assert-True ((Get-Reason $queuedApi $T1) -eq 'ja_na_fila') 'o mesmo endereço do URN na fila também conta como já na fila'

    # 9. Provisória sem URL e sem URN fica fora com o motivo próprio (pesquisa B, arquivada, Faixa Cinco).
    $withUrl = New-Requests $curation -ResearchId $R2
    $withUrlP5 = @($withUrl.Requests | Where-Object { $_.CurationTrackId -eq $P5 })
    Assert-True ($withUrlP5.Count -eq 1 -and $withUrlP5[0].Url -eq 'https://soundcloud.com/artista-sintetico/faixa-cinco') 'provisória com URL entra (aprovada sem categoria também conta)'
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($track in $backup['data']['entities']['track']) { if ($track['id'] -eq $P5) { $track['soundcloud_url'] = $null } }
    $curation = Import-TestBackup -Backup $backup
    $noLink = New-Requests $curation -ResearchId $R2
    Assert-True (@($noLink.Requests).Count -eq 0 -and (Get-Reason $noLink $P5) -eq 'provisoria_sem_link') "provisória sem URL e sem URN fica fora"
    Assert-True ((Get-CurationDownloadExclusionLabel -Reason 'provisoria_sem_link') -eq 'provisória sem URL e sem URN') 'o motivo tem texto para a prévia'
    $none = New-CurationDownloadRequests -Curation $null -ResearchId $R1
    Assert-True (@($none.Requests).Count -eq 0 -and @($none.Excluidas).Count -eq 0) 'sem curadoria, nenhum pedido'

    # 10. Identidade e pasta de saída.
    $target = [pscustomobject]@{ Kind = 'Download' }
    Copy-CurationIdentity -From $request -To $target
    Assert-True ($target.CurationTrackId -eq $T1 -and $target.CurationResearchId -eq $R1 -and $target.SoundCloudUrn -eq $U1 -and $target.CurationSubfolder -eq $subfolder) 'a identidade passa do pedido para o download'
    $plain = [pscustomobject]@{ Kind = 'Download' }
    Copy-CurationIdentity -From ([pscustomobject]@{ Kind = 'TrackRequest' }) -To $plain
    Assert-True ($null -eq $plain.PSObject.Properties['CurationTrackId']) 'item sem identidade não ganha campos'
    Assert-True ((Get-CurationOutputFolder -Root 'C:\Raiz' -Item $request) -eq 'C:\Raiz\Pesquisa Sintética A') 'com subpasta, a saída fica dentro da raiz atual'
    Assert-True ((Get-CurationOutputFolder -Root 'C:\Raiz' -Item $plain) -eq 'C:\Raiz' -and (Get-CurationOutputFolder -Root 'C:\Raiz' -Item $null) -eq 'C:\Raiz') 'sem subpasta, a saída é a raiz'

    # 11. Conclusão simulada: o download concluído vincula a faixa uma única vez.
    $curation = Import-TestBackup -Backup (Read-CuePointBackup -Path $fixture)
    $result = New-Requests $curation
    $request = @($result.Requests | Where-Object { $_.CurationTrackId -eq $T1 })[0]
    $request3 = @($result.Requests | Where-Object { $_.CurationTrackId -eq $T3 })[0]
    $file1 = New-FakeAudio -Path (Join-Path $request.OutputFolder 'Artista Sintético - Faixa Um.mp3') -Seed 1
    $running = New-FakeDownload -Request $request -FinalPath $file1
    $running.Status = 'Baixando'
    Assert-True (-not (Register-CurationDownload -Item $running)) 'download em andamento não vincula'
    $running.Status = 'Concluido'
    Assert-True (Register-CurationDownload -Item $running) 'download concluído vincula'
    $link = Get-CurationLink -TrackId $T1
    Assert-True ($null -ne $link -and $link['caminho'] -eq $file1 -and $link['metodo'] -eq 'download' -and $link['confianca'] -eq 'alta' -and $link['fonteAudio'] -eq 'soundcloud' -and $link['urlOrigem'] -eq $url1) 'vínculo com método download, confiança alta e a URL da faixa'
    $sha = $link['sha256']
    Assert-True (-not (Register-CurationDownload -Item $running) -and [bool]$running.CurationLinked) 'o mesmo item não é vinculado de novo'
    Assert-True ((Get-CurationLink -TrackId $T1)['sha256'] -eq $sha -and @((Get-CurationLink -TrackId $T1)['historico']).Count -eq 1) 'o vínculo não foi regravado'

    # Busca alternativa: vínculo com confiança baixa (aparece como REVISAR).
    $file3 = New-FakeAudio -Path (Join-Path $request3.OutputFolder 'Artista Sintético - Faixa Três.mp3') -Seed 3
    $fallback = New-FakeDownload -Request $request3 -FinalPath $file3 -Fallback $true
    Assert-True (Register-CurationDownload -Item $fallback) 'download pela busca alternativa também vincula'
    $link3 = Get-CurationLink -TrackId $T3
    Assert-True ($link3['confianca'] -eq 'baixa' -and $link3['fonteAudio'] -eq 'busca alternativa') 'busca alternativa: confiança baixa'
    $map = Get-CurationAcquisitionMap
    Assert-True ($map[$T1] -eq 'adquirida' -and $map[$T3] -eq 'revisar') 'a coluna AQUISIÇÃO mostra ADQUIRIDA e REVISAR'
    $after = New-Requests $curation -Acquisition $map
    Assert-True (@($after.Requests).Count -eq 0 -and (Get-Reason $after $T1) -eq 'ja_adquirida' -and (Get-Reason $after $T3) -eq 'ja_adquirida') 'depois do download, BAIXAR APROVADAS não pede de novo'

    # Arquivo final sumiu: erro para quem chama (que registra no log), marcado como falha e sem repetir.
    $ghost = New-FakeDownload -Request $request -FinalPath (Join-Path $downloadRoot 'nao-existe.mp3')
    $ghost.CurationTrackId = $T4
    $failed = $null
    try { [void](Register-CurationDownload -Item $ghost) } catch { $failed = $_.Exception }
    Assert-True ($null -ne $failed -and [bool]$ghost.CurationLinkFailed) 'arquivo inexistente: erro e item marcado como falha'
    Assert-True (-not (Register-CurationDownload -Item $ghost) -and $null -eq (Get-CurationLink -TrackId $T4)) 'o item com falha não é tentado de novo e nada é vinculado'

    # Item sem identidade da curadoria (link colado) nunca vincula.
    $pasted = [pscustomobject]@{ Kind = 'Download'; Status = 'Concluido'; FinalPath = $file1; Url = $url1 }
    Assert-True (-not (Register-CurationDownload -Item $pasted)) 'download de link colado não mexe nos vínculos'

    # Arquivo que já é de outra faixa: vincula com confiança baixa (REVISAR) e não mexe no vínculo da outra.
    $shared = New-FakeDownload -Request $request -FinalPath $file1
    $shared.CurationTrackId = $T2
    Assert-True (Register-CurationDownload -Item $shared) 'arquivo de outra faixa também vincula'
    Assert-True ((Get-CurationLink -TrackId $T2)['confianca'] -eq 'baixa' -and (Get-CurationLink -TrackId $T1)['confianca'] -eq 'alta') 'caminho já vinculado a outra faixa: a nova fica baixa e a outra continua alta'
    $map = Get-CurationAcquisitionMap
    Assert-True ($map[$T2] -eq 'revisar' -and $map[$T1] -eq 'adquirida') 'o mesmo arquivo não deixa as duas faixas como ADQUIRIDA'

    # 12. Downloader -> vínculo, com subpasta e nome acentuados (sem rede: saída do yt-dlp simulada).
    Import-Module (Join-Path $app 'Modules\Downloader.psm1') -Force
    function New-FinishedDownload {
        # Download Kind=Download com o processo já encerrado e a saída do yt-dlp no arquivo -StdOut.
        param([string]$Folder, [string]$Title, [string]$StdOut, [string]$TrackId)
        $process = [pscustomobject]@{ HasExited = $true; ExitCode = 0 }; $process | Add-Member ScriptMethod Refresh {} -Force
        $stdErr = Join-Path $testRoot ('err-' + [guid]::NewGuid().ToString('N') + '.log'); [IO.File]::WriteAllText($stdErr, '')
        $item = [pscustomobject]@{ Kind = 'Download'; Title = $Title; Duration = ''; Thumbnail = ''; LockMetadata = $true; Url = 'https://soundcloud.com/artista-sintetico/faixa-acentuada'; DownloadUrl = 'https://soundcloud.com/artista-sintetico/faixa-acentuada'
            StdOutPath = $StdOut; StdErrPath = $stdErr; ProgressValue = 0; Progress = '0%'; Detail = ''; Process = $process; FinishedAt = $null; OutputFolder = $Folder; FinalPath = ''; Status = 'Baixando'; FallbackAttempted = $false; CurationTrackId = $TrackId }
        return Get-ODTDownloadProgress -Download $item
    }
    $accentFolder = Join-Path $downloadRoot 'Pesquisa Sintética Ação'
    $accentFile = New-FakeAudio -Path (Join-Path $accentFolder 'Artista Sintético - Faixa Única Çedilha.mp3') -Seed 9
    $utf8Out = Join-Path $testRoot 'utf8.out.log'
    [IO.File]::WriteAllText($utf8Out, "[download] 100%`nODT_FILE|$accentFile`n", [Text.UTF8Encoding]::new($false))
    $done = New-FinishedDownload -Folder $accentFolder -Title 'Faixa Única Çedilha' -StdOut $utf8Out -TrackId $T3
    Assert-True ($done.Status -eq 'Concluido' -and $done.FinalPath -eq $accentFile -and -not [bool]$done.FileMatchedByName) 'saída em UTF-8: o caminho acentuado do ODT_FILE é confirmado como está'
    Remove-CurationLink -TrackId $T3 | Out-Null
    Assert-True (Register-CurationDownload -Item $done) 'download com caminho acentuado vincula'
    Assert-True ((Get-CurationLink -TrackId $T3)['caminho'] -eq $accentFile -and (Get-CurationLink -TrackId $T3)['confianca'] -eq 'alta') 'caminho confirmado pelo yt-dlp: vínculo no arquivo certo, confiança alta'

    # Saída em cp1252 (yt-dlp sem --encoding): o caminho lido não existe e o arquivo é achado pelo título.
    # O achado pelo título nunca vira confiança alta (caso do QA: título "Intro" casou com outra faixa).
    $introFolder = Join-Path $downloadRoot 'Pesquisa Sintética Intro'
    $wrong = New-FakeAudio -Path (Join-Path $introFolder 'Forss - Intro (Extended).mp3') -Seed 11
    $ansiOut = Join-Path $testRoot 'ansi.out.log'
    [IO.File]::WriteAllText($ansiOut, "ODT_FILE|$(Join-Path $introFolder 'Artista Sintético - Intro.mp3')`n", [Text.Encoding]::GetEncoding(1252))
    $guess = New-FinishedDownload -Folder $introFolder -Title 'Intro' -StdOut $ansiOut -TrackId $P5
    Assert-True ($guess.Status -eq 'Concluido' -and $guess.FinalPath -eq $wrong -and [bool]$guess.FileMatchedByName) 'sem o caminho confirmado, o arquivo vem da busca pelo título e fica marcado'
    Assert-True (Register-CurationDownload -Item $guess) 'o arquivo achado pelo título também vincula'
    Assert-True ((Get-CurationLink -TrackId $P5)['confianca'] -eq 'baixa' -and (Get-CurationAcquisitionMap)[$P5] -eq 'revisar') 'achado pelo título: confiança baixa (REVISAR), nunca alta'

    # 13. Nome da subpasta: sem caracteres de controle e sem ponto no fim depois do corte em 80.
    #     (o Downloader reimporta o Common dentro dele; aqui ele volta para o escopo do teste)
    Import-Module (Join-Path $app 'Modules\Common.psm1') -Force
    Assert-True ((ConvertTo-SafePathPart -Value ("Pesquisa" + [char]7 + " A" + [char]0 + "ção" + [char]0x7F)) -eq 'Pesquisa Ação') 'caracteres de controle saem do nome'
    Assert-True ((ConvertTo-SafePathPart -Value ([string][char]1 + [char]2)) -eq 'Dado faltante') 'só caracteres de controle: usa o nome padrão'
    $cut = ConvertTo-SafePathPart -Value (('a' * 78) + '. .b')
    Assert-True ($cut -eq ('a' * 78) -and -not $cut.EndsWith('.')) 'cortado em 80, o nome não termina em ponto nem espaço'
    # O comportamento antigo continua igual para os outros usos (Organizer, exportações).
    $same = [ordered]@{ '  Ação: "Mix" / Teste?  ' = 'Ação- -Mix- - Teste-'; 'CON' = '_CON'; ' ... ' = 'Dado faltante'; "Tab`tLinha`r`nFim" = 'Tab Linha Fim'; ('b' * 90) = ('b' * 80); 'Faixa Única.' = 'Faixa Única' }
    foreach ($key in $same.Keys) { Assert-True ((ConvertTo-SafePathPart -Value $key) -ceq $same[$key]) "nome seguro sem mudança para '$key' (veio: $(ConvertTo-SafePathPart -Value $key))" }
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($research in $backup['data']['entities']['research']) { if ($research['id'] -eq $R1) { $research['name'] = 'Pesquisa' + [char]9 + [char]27 + ' Sintética ' + ('x' * 60) + '.fim' } }
    $curation = Import-TestBackup -Backup $backup
    $folder = [string](@((New-Requests $curation).Requests)[0].CurationSubfolder)
    Assert-True ($folder.Length -le 80 -and $folder -notmatch '\p{Cc}' -and -not $folder.EndsWith('.') -and $folder.StartsWith('Pesquisa Sintética x')) "subpasta da pesquisa sem controle e sem ponto final (veio: $folder)"

    # 14. Contrato com o Downloader: os campos lidos na conclusão continuam no objeto do download,
    #     e o yt-dlp continua recebendo --encoding utf-8.
    $downloader = [IO.File]::ReadAllText((Join-Path $app 'Modules\Downloader.psm1'))
    foreach ($field in @("Kind='Download'", 'FinalPath', 'FallbackAttempted', "Status='Concluido'", 'FileMatchedByName', "'--encoding','utf-8'")) { Assert-True ($downloader.Replace(' ', '').Contains($field)) "o Downloader ainda usa $field" }

    Write-Output 'CURADORIA BAIXAR APROVADAS OK: pedidos, formato, subpasta, categorias, linhas destacadas, fila, adquiridas, só URN, link resolvido, provisória sem link, identidade, conclusão (alta, baixa, uma vez, falha, arquivo de outra faixa), caminho acentuado, achado pelo título, nome seguro e contrato do downloader'
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

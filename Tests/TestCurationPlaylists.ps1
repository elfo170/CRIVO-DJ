#requires -Version 5.1
[CmdletBinding()]
param()

# GERAR PLAYLIST (FEAT 5): faixas de cada origem na ordem do CuePoint, arquivos vinculados com os dados
# lidos do arquivo, faltantes com o motivo e o M3U8 gerado. Sem Rekordbox: a gravação direta é testada
# só no TestRekordboxSandbox, numa cópia do banco.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$fixture = Join-Path $PSScriptRoot 'Fixtures\CuePoint\backup-valido.json'
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-CurationPlaylists-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }
function Import-TestBackup {
    # Mesmo caminho da importação (converter e gravar curadoria.json), a partir do backup em memória.
    param($Backup)
    $converted = ConvertTo-CrivoCuration -Backup $Backup
    [void](Save-CrivoCuration -Curation $converted.Curation)
    return Get-CrivoCuration
}
function Get-Ids {
    param($Curation, [string]$Source, [string]$ResearchId = '', [string]$CategoryId = '', [string]$PlaylistId = '')
    $ids = Get-CurationPlaylistTrackIds -Curation $Curation -Source $Source -ResearchId $ResearchId -CategoryId $CategoryId -PlaylistId $PlaylistId
    Assert-True ($ids -is [string[]]) 'a seleção é uma lista de ids (string[])'
    return ,$ids
}
function Test-SameList { param([string[]]$Actual, [string[]]$Expected) return (($Actual -join '|') -ceq ($Expected -join '|')) }
function Set-Entity {
    # Altera um campo de um registro do backup em memória.
    param($Backup, [string]$Table, [string]$Id, [string]$Field, $Value)
    $found = $false
    foreach ($record in $Backup['data']['entities'][$Table]) { if ($record['id'] -eq $Id) { $record[$Field] = $Value; $found = $true } }
    Assert-True $found "registro $Id existe em $Table"
}
function Add-Entity {
    # Copia um registro do backup com outros campos (mesmo formato, inclusive _v).
    param($Backup, [string]$Table, [string]$FromId, [hashtable]$Changes)
    $records = $Backup['data']['entities'][$Table]
    $source = @($records | Where-Object { $_['id'] -eq $FromId })[0]
    $copy = New-Object 'Collections.Generic.Dictionary[string,object]'
    foreach ($key in $source.Keys) { $copy[$key] = $source[$key] }
    foreach ($key in $Changes.Keys) { $copy[$key] = $Changes[$key] }
    $Backup['data']['entities'][$Table] = [object[]]($records + @($copy))
}
function New-SilentWav {
    param([string]$Path, [int]$Seconds = 1)
    [IO.Directory]::CreateDirectory((Split-Path -Parent $Path)) | Out-Null
    $sampleRate = 8000; $dataLength = $sampleRate * 2 * $Seconds
    $stream = [IO.File]::Create($Path); $writer = New-Object IO.BinaryWriter($stream)
    try {
        $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $writer.Write([int](36 + $dataLength)); $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVE'))
        $writer.Write([Text.Encoding]::ASCII.GetBytes('fmt ')); $writer.Write([int]16); $writer.Write([int16]1); $writer.Write([int16]1); $writer.Write([int]$sampleRate)
        $writer.Write([int]($sampleRate * 2)); $writer.Write([int16]2); $writer.Write([int16]16)
        $writer.Write([Text.Encoding]::ASCII.GetBytes('data')); $writer.Write([int]$dataLength); $writer.Write((New-Object byte[] $dataLength))
    } finally { $writer.Dispose(); $stream.Dispose() }
    return $Path
}

$T1 = 'fd8695b4-1578-50e8-906e-e319474d89be'; $T2 = 'cb4ad22f-fa85-5660-871c-263a8b3c2872'; $T3 = 'c95dfd8d-0a0e-5064-a7fb-aa0e4ddeb3bf'
$T4 = 'decd95da-2306-5c0e-9865-e732617d5f73'; $P5 = '10000000-0000-4000-8000-0000000000a5'
$R1 = '20000000-0000-4000-8000-000000000001'; $R2 = '20000000-0000-4000-8000-000000000002'
$C1 = '30000000-0000-4000-8000-000000000001'; $C2 = '30000000-0000-4000-8000-000000000002'; $C4 = '30000000-0000-4000-8000-000000000004'
$PL1 = '40000000-0000-4000-8000-000000000001'; $PL2 = '40000000-0000-4000-8000-000000000002'
# Itens da Playlist Sintética na fixture (faixa: id do item, posição).
$I1 = 'f97fed2c-3028-50b4-bb3d-2fe178e19943'   # Faixa Um,    'a'
$I2 = '9c6fa3e9-1526-5c14-9e33-a2e984ca901c'   # Faixa Dois,  'B'
$I3 = '870078a1-7eeb-5237-bee2-ebaa557f9a74'   # Faixa Três,  'Z'
$I4 = 'c4c2c8be-88dc-557d-8f23-24f94f0a9825'   # Faixa Quatro,'b'

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    foreach ($module in @('Common', 'History', 'Curation', 'CuePointImport', 'CurationLinks', 'Metadata', 'Rekordbox')) { Import-Module (Join-Path $app "Modules\$module.psm1") -Force }
    $backup = Read-CuePointBackup -Path $fixture
    $items = @{}; foreach ($item in $backup['data']['entities']['playlist_track']) { $items[[string]$item['track_id']] = [string]$item['id'] }
    Assert-True ($items[$T1] -eq $I1 -and $items[$T2] -eq $I2 -and $items[$T3] -eq $I3 -and $items[$T4] -eq $I4) 'os ids dos itens da playlist da fixture são os esperados'

    # 1. As quatro origens sobre a fixture. Pesquisa A: Faixa Um (:12), Faixa Três pela provisória mesclada
    #    (:14) e Faixa Quatro (:15, aprovada com conflito, entra como no CuePoint); Faixa Dois é rejeitada.
    $curation = Import-TestBackup -Backup $backup
    Assert-True (Test-SameList (Get-Ids $curation Research $R1) @($T1, $T3, $T4)) "pesquisa: aprovadas pela data da decisão (veio: $((Get-Ids $curation Research $R1) -join ', '))"
    Assert-True (Test-SameList (Get-Ids $curation Research $R2) @($P5)) 'pesquisa arquivada: só a aprovada viva (a decisão apagada e a rejeitada ficam fora)'
    Assert-True (Test-SameList (Get-Ids $curation ResearchCategory $R1 $C1) @($T1, $T3)) 'pesquisa + Pico: aprovadas da pesquisa classificadas em Pico'
    Assert-True (Test-SameList (Get-Ids $curation ResearchCategory $R1 $C2) @($T1)) 'pesquisa + Aquecimento: só a Faixa Um'
    Assert-True ((Get-Ids $curation ResearchCategory $R2 $C1).Count -eq 0) 'pesquisa sem faixa na categoria: lista vazia'
    Assert-True (Test-SameList (Get-Ids $curation Category '' $C1) @($T1, $T3)) 'Pico em todas as pesquisas, pela data da classificação'
    Assert-True (Test-SameList (Get-Ids $curation Category '' $C2) @($T1)) 'Aquecimento em todas as pesquisas (a classificação apagada fica fora)'
    Assert-True ((Get-Ids $curation Category '' $C4).Count -eq 0) 'categoria apagada: nenhuma faixa'
    # Ordem ordinal das posições: 'B' (0x42) < 'Z' (0x5A) < 'a' (0x61) < 'b' (0x62). A ordem pela cultura seria a, b, B, Z.
    Assert-True (Test-SameList (Get-Ids $curation Playlist '' '' $PL1) @($T2, $T3, $T1, $T4)) "playlist: por posição, ordinal (veio: $((Get-Ids $curation Playlist '' '' $PL1) -join ', '))"
    Assert-True ((Get-Ids $curation Playlist '' '' $PL2).Count -eq 0) 'playlist de outro usuário não foi importada: nenhuma faixa'
    $required = @(
        @{ Source = 'Research'; ResearchId = '' }, @{ Source = 'ResearchCategory'; ResearchId = $R1; CategoryId = '' },
        @{ Source = 'Category'; CategoryId = '' }, @{ Source = 'Playlist'; PlaylistId = '' }
    )
    foreach ($case in $required) {
        $failed = $false; try { [void](Get-CurationPlaylistTrackIds -Curation $curation @case) } catch { $failed = $true }
        Assert-True $failed "origem $($case.Source) sem o id obrigatório é recusada"
    }

    # 2. Ordem igual à do CuePoint (compareItems e sourceTrackIds em data/playlists.ts): o "<" do JavaScript
    #    compara unidades UTF-16, então uma posição que é prefixo de outra vem antes, maiúsculas antes de
    #    minúsculas e o tamanho não importa; empate na posição é decidido pelo id do item.
    #    Ordem calculada à mão com essas regras: B (Faixa Cinco), Z, Zz, a, a0.
    $backup = Read-CuePointBackup -Path $fixture
    Set-Entity $backup 'playlist_track' $I1 'position' 'a0'; Set-Entity $backup 'playlist_track' $I2 'position' 'a'
    Set-Entity $backup 'playlist_track' $I3 'position' 'Zz'; Set-Entity $backup 'playlist_track' $I4 'position' 'Z'
    Add-Entity $backup 'playlist_track' $I1 @{ id = '50000000-0000-4000-8000-0000000000b5'; track_id = $P5; position = 'B' }
    $curation = Import-TestBackup -Backup $backup
    Assert-True (Test-SameList (Get-Ids $curation Playlist '' '' $PL1) @($P5, $T4, $T3, $T2, $T1)) "posições de tamanhos diferentes em ordem ordinal (veio: $((Get-Ids $curation Playlist '' '' $PL1) -join ', '))"
    # Empate de posição ('m', depois do 'b' da Faixa Quatro): o item 870078a1 (Faixa Três) vem antes do
    # 9c6fa3e9 (Faixa Dois), que vem antes do f97fed2c (Faixa Um).
    $backup = Read-CuePointBackup -Path $fixture
    foreach ($id in @($I1, $I2, $I3)) { Set-Entity $backup 'playlist_track' $id 'position' 'm' }
    $curation = Import-TestBackup -Backup $backup
    Assert-True (Test-SameList (Get-Ids $curation Playlist '' '' $PL1) @($T4, $T3, $T2, $T1)) "empate na posição: pelo id do item (veio: $((Get-Ids $curation Playlist '' '' $PL1) -join ', '))"
    # Empate na data da decisão: pelo id da decisão (ordinal), estável.
    $backup = Read-CuePointBackup -Path $fixture
    $decisionIds = @{}
    foreach ($decision in $backup['data']['entities']['decision']) {
        if ($decision['research_id'] -eq $R1) { $decision['created_at'] = '2026-01-01T00:00:20.000Z'; $decisionIds[[string]$decision['track_id']] = [string]$decision['id'] }
    }
    $curation = Import-TestBackup -Backup $backup
    $approved = @(@($curation.decisoes) | Where-Object { $_.pesquisaId -eq $R1 -and $_.aprovada })
    $keys = [string[]]@($approved | ForEach-Object { [string]$_.id }); $values = [string[]]@($approved | ForEach-Object { [string]$_.faixaId })
    [Array]::Sort($keys, $values, [StringComparer]::Ordinal)
    Assert-True (Test-SameList (Get-Ids $curation Research $R1) $values) 'empate na data da decisão: pelo id da decisão'
    # Datas em ordem diferente da ordem de criação no arquivo: vale a data.
    $backup = Read-CuePointBackup -Path $fixture
    Set-Entity $backup 'decision' $decisionIds[$T1] 'created_at' '2026-01-01T00:00:19.500Z'
    $curation = Import-TestBackup -Backup $backup
    Assert-True (Test-SameList (Get-Ids $curation Research $R1) @($T3, $T4, $T1)) 'decisão mais nova vai para o fim'

    # 3. Nome provisório (D7) a partir do modelo e do sufixo, padrão e configurado.
    $curation = Import-TestBackup -Backup (Read-CuePointBackup -Path $fixture)
    $defaults = Get-CurationSettings -Settings ([pscustomobject]@{})
    $names = @(
        @{ Args = @{ Source = 'Research'; ResearchId = $R1 }; Expected = 'CuePoint — Pesquisa Sintética A' },
        @{ Args = @{ Source = 'ResearchCategory'; ResearchId = $R1; CategoryId = $C1 }; Expected = 'CuePoint — Pesquisa Sintética A — Pico' },
        @{ Args = @{ Source = 'Category'; CategoryId = $C2 }; Expected = 'CuePoint — Todas as pesquisas — Aquecimento' },
        @{ Args = @{ Source = 'Playlist'; PlaylistId = $PL1 }; Expected = 'CuePoint — Playlist Sintética' }
    )
    foreach ($case in $names) {
        $args1 = $case.Args
        $name = Get-CurationPlaylistName -Curation $curation -CurationSettings $defaults @args1
        Assert-True ($name -ceq $case.Expected) "nome padrão da origem $($args1.Source) (veio: $name)"
    }
    $custom = Get-CurationSettings -Settings ([pscustomobject]@{ Curadoria = [pscustomobject]@{ ModeloNomePlaylist = 'Set {PESQUISA}'; SufixoCategoria = ' [{CATEGORIA}]' } })
    Assert-True ((Get-CurationPlaylistName -Curation $curation -Source ResearchCategory -ResearchId $R1 -CategoryId $C1 -CurationSettings $custom) -ceq 'Set Pesquisa Sintética A [Pico]') 'modelo e sufixo configurados'
    $inline = Get-CurationSettings -Settings ([pscustomobject]@{ Curadoria = [pscustomobject]@{ ModeloNomePlaylist = '{CATEGORIA} de {PESQUISA}' } })
    Assert-True ((Get-CurationPlaylistName -Curation $curation -Source ResearchCategory -ResearchId $R1 -CategoryId $C1 -CurationSettings $inline) -ceq 'Pico de Pesquisa Sintética A') 'modelo com {CATEGORIA} não repete o sufixo'
    Assert-True ((Get-CurationPlaylistName -Curation $curation -Source Research -ResearchId $R1 -CurationSettings $inline) -ceq 'de Pesquisa Sintética A') 'sem categoria, {CATEGORIA} fica vazio'
    $empty = Get-CurationSettings -Settings ([pscustomobject]@{ Curadoria = [pscustomobject]@{ ModeloNomePlaylist = '{PESQUISA}' } })
    Assert-True ((Get-CurationPlaylistName -Curation $curation -Source Playlist -PlaylistId 'nao-existe' -CurationSettings $empty) -ceq 'CuePoint') 'nome vazio usa CuePoint'

    # 4. Arquivos e faltantes. Faixa Um sem URL (só URN) conta normalmente; arquivo com tags tem os
    #    dados lidos dele; Faixa Três vinculada a um arquivo que sumiu; Faixa Quatro não adquirida.
    $backup = Read-CuePointBackup -Path $fixture
    Set-Entity $backup 'track' $T1 'soundcloud_url' $null
    $curation = Import-TestBackup -Backup $backup
    $music = Join-Path $testRoot 'Músicas Ação'
    $file1 = New-SilentWav (Join-Path $music 'faixa um.wav')
    $tagLib = [bool]('TagLib.File' -as [type])
    if ($tagLib) {
        $tagged = [TagLib.File]::Create($file1)
        try { $tagged.Tag.Title = 'Título do Arquivo'; $tagged.Tag.Performers = @('Artista do Arquivo'); $tagged.Tag.Genres = @('House'); $tagged.Tag.BeatsPerMinute = 124; $tagged.Save() } finally { $tagged.Dispose() }
    }
    $file3 = New-SilentWav (Join-Path $music 'faixa três.wav')
    [void](Set-CurationLink -TrackId $T1 -Path $file1 -Method manual -Confidence alta)
    [void](Set-CurationLink -TrackId $T3 -Path $file3 -Method download -Confidence alta)
    [IO.File]::Delete($file3)
    $ids = Get-Ids $curation Research $R1
    Assert-True (Test-SameList $ids @($T1, $T3, $T4)) 'a faixa só com URN continua na seleção'
    $resolved = Resolve-CurationPlaylistFiles -TrackIds $ids -Curation $curation
    $tracks = @($resolved.Tracks); $missing = @($resolved.Faltantes)
    Assert-True ($tracks.Count -eq 1 -and $tracks[0].FullName -eq $file1 -and $tracks[0].CurationTrackId -eq $T1) 'só o arquivo existente entra'
    foreach ($field in @('FullName', 'Title', 'Artist', 'Album', 'Genre', 'Year', 'Bpm', 'Key', 'Bitrate', 'SampleRate')) { Assert-True ($null -ne $tracks[0].PSObject.Properties[$field]) "a faixa traz $field (formato do M3U8 e do Rekordbox)" }
    Assert-True ([int]$tracks[0].SampleRate -eq 8000) "dados técnicos lidos do arquivo (veio: $($tracks[0].SampleRate))"
    if ($tagLib) { Assert-True ($tracks[0].Title -ceq 'Título do Arquivo' -and $tracks[0].Artist -ceq 'Artista do Arquivo' -and $tracks[0].Genre -ceq 'House' -and [int]$tracks[0].Bpm -eq 124) "título, artista, gênero e BPM lidos do arquivo (veio: $($tracks[0].Title) / $($tracks[0].Artist))" }
    Assert-True ($missing.Count -eq 2 -and $missing[0].TrackId -eq $T3 -and $missing[0].Motivo -eq 'arquivo_ausente' -and $missing[1].TrackId -eq $T4 -and $missing[1].Motivo -eq 'nao_adquirida') 'faltantes na ordem da lista, com o motivo'
    Assert-True ($missing[0].Titulo -ceq 'Faixa Três' -and $missing[1].Titulo -ceq 'Faixa Quatro') 'faltante traz o título da curadoria'
    Assert-True ((Get-CurationPlaylistMissingLabel 'nao_adquirida') -ceq 'não adquirida' -and (Get-CurationPlaylistMissingLabel 'arquivo_ausente') -ceq 'arquivo ausente') 'motivos com texto curto'
    Assert-True ((Get-CurationPlaylistMissingLabel 'vinculo_revisar') -ceq 'vínculo a revisar') 'motivo próprio para vínculo a revisar'
    $measure = Measure-CurationPlaylistFiles -TrackIds $ids
    Assert-True ($measure.Total -eq 3 -and $measure.ComArquivo -eq 1 -and $measure.Faltantes -eq 2) "prévia conta igual ao resultado (veio: $($measure.ComArquivo) com arquivo, $($measure.Faltantes) faltantes)"
    # Sem tags no arquivo: vale o título e o artista da curadoria.
    $file4 = New-SilentWav (Join-Path $music 'sem tags.wav')
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence alta)
    $resolved = Resolve-CurationPlaylistFiles -TrackIds $ids -Curation $curation
    $track4 = @($resolved.Tracks | Where-Object { $_.CurationTrackId -eq $T4 })
    Assert-True ($track4.Count -eq 1 -and $track4[0].Title -ceq 'Faixa Quatro' -and $track4[0].Artist -ceq 'Artista Sintético') "arquivo sem tags usa título e artista da curadoria (veio: $(@($track4 | ForEach-Object { $_.Title }) -join ', '))"
    Assert-True ($track4[0].Aquisicao -eq 'adquirida') 'faixa que entra é ADQUIRIDA'

    # 4b. Vínculo a revisar (confiança baixa) nunca entra: vai para os faltantes com motivo próprio e não
    #     reserva o arquivo; na disputa pelo mesmo arquivo a dona é a ADQUIRIDA, seja qual for a ordem.
    #     A prévia (Measure-CurationPlaylistFiles) conta igual ao resultado em todos os casos.
    function Assert-Case {
        param([string]$Label, [string[]]$ExpectedTracks, [string[]]$ExpectedMissing)
        $r = Resolve-CurationPlaylistFiles -TrackIds $ids -Curation $curation
        $gotTracks = [string[]]@($r.Tracks | ForEach-Object { [string]$_.CurationTrackId })
        $gotMissing = [string[]]@($r.Faltantes | ForEach-Object { "$($_.TrackId):$($_.Motivo)" })
        Assert-True (Test-SameList $gotTracks $ExpectedTracks) "$Label - entram (veio: $($gotTracks -join ', '))"
        Assert-True (Test-SameList $gotMissing $ExpectedMissing) "$Label - faltantes (veio: $($gotMissing -join ', '))"
        $m = Measure-CurationPlaylistFiles -TrackIds $ids
        Assert-True ($m.Total -eq $ids.Count -and $m.ComArquivo -eq $gotTracks.Count -and $m.Faltantes -eq $gotMissing.Count) "$Label - prévia igual ao resultado (prévia $($m.ComArquivo)/$($m.Faltantes), resultado $($gotTracks.Count)/$($gotMissing.Count))"
    }
    # Lista: T1, T3, T4. REVISAR sozinha (T4 com confiança baixa, arquivo só dela).
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence baixa)
    Assert-Case 'REVISAR sozinha' @($T1) @("${T3}:arquivo_ausente", "${T4}:vinculo_revisar")
    # REVISAR antes da ADQUIRIDA no mesmo arquivo: T3 (revisar) e T4 (adquirida) no file4.
    [void](Set-CurationLink -TrackId $T3 -Path $file4 -Method manual -Confidence baixa)
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence alta)
    Assert-Case 'REVISAR antes da ADQUIRIDA' @($T1, $T4) @("${T3}:vinculo_revisar")
    # REVISAR depois da ADQUIRIDA no mesmo arquivo: T3 (adquirida) e T4 (revisar) no file4.
    [void](Set-CurationLink -TrackId $T3 -Path $file4 -Method manual -Confidence alta)
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence baixa)
    Assert-Case 'REVISAR depois da ADQUIRIDA' @($T1, $T3) @("${T4}:vinculo_revisar")
    # REVISAR no arquivo de uma ADQUIRIDA que vem antes (T1): a ADQUIRIDA entra, a REVISAR fica de fora.
    [void](Set-CurationLink -TrackId $T3 -Path $file1 -Method manual -Confidence baixa)
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence alta)
    Assert-Case 'REVISAR no arquivo da primeira' @($T1, $T4) @("${T3}:vinculo_revisar")
    # Duas ADQUIRIDAS no mesmo arquivo: a primeira entra, a segunda é arquivo repetido.
    [void](Set-CurationLink -TrackId $T3 -Path $file1 -Method manual -Confidence alta)
    Assert-Case 'duas ADQUIRIDAS no mesmo arquivo' @($T1, $T4) @("${T3}:arquivo_repetido")
    # Nenhuma com arquivo pronto: prévia e resultado com zero, e todas listadas como faltantes.
    [void](Set-CurationLink -TrackId $T1 -Path $file1 -Method manual -Confidence baixa)
    [void](Set-CurationLink -TrackId $T3 -Path $file1 -Method manual -Confidence baixa)
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence baixa)
    Assert-Case 'nenhuma ADQUIRIDA' @() @("${T1}:vinculo_revisar", "${T3}:vinculo_revisar", "${T4}:vinculo_revisar")
    [void](Set-CurationLink -TrackId $T1 -Path $file1 -Method manual -Confidence alta)
    [void](Set-CurationLink -TrackId $T4 -Path $file4 -Method manual -Confidence alta)
    Assert-True ((Resolve-CurationPlaylistFiles -TrackIds @() -Curation $curation).Tracks.Count -eq 0) 'lista vazia: nada a resolver'
    Assert-True ((Measure-CurationPlaylistFiles -TrackIds @()).Total -eq 0) 'prévia de lista vazia'

    # 5. M3U8 gerado com o Export-TracksM3U8: ordem da lista, UTF-8 sem BOM, uma linha por campo (CRLF).
    $resolved = Resolve-CurationPlaylistFiles -TrackIds @($T4, $T1) -Curation $curation
    $m3u8 = Join-Path $testRoot 'Exports\CuePoint — Pesquisa Sintética A.m3u8'
    [IO.Directory]::CreateDirectory((Split-Path -Parent $m3u8)) | Out-Null
    [void](Export-TracksM3U8 -Tracks @($resolved.Tracks) -Path $m3u8)
    $firstTitle = $(if ($tagLib) { 'Artista do Arquivo - Título do Arquivo' } else { 'Artista Sintético - Faixa Um' })
    $expectedText = "#EXTM3U`r`n#EXTINF:-1,Artista Sintético - Faixa Quatro`r`n$file4`r`n#EXTINF:-1,$firstTitle`r`n$file1`r`n"
    $bytes = [IO.File]::ReadAllBytes($m3u8)
    Assert-True (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) 'M3U8 sem BOM'
    $actualText = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    Assert-True ($actualText -ceq $expectedText) "M3U8 igual ao texto esperado (veio: $($actualText.Replace("`r`n", ' | ')))"

    # 6. Nome do arquivo M3U8: nome que já é válido fica igual; nome alterado para virar arquivo ganha um
    #    sufixo fixo do nome original, então nomes diferentes nunca caem no mesmo arquivo.
    $exports = Join-Path $testRoot 'Exports Nomes'
    [IO.Directory]::CreateDirectory($exports) | Out-Null
    Assert-True ((Get-CurationPlaylistFileName -Name 'CuePoint — Pesquisa Sintética A' -Folder $exports) -ceq 'CuePoint — Pesquisa Sintética A.m3u8') 'nome válido não muda'
    $slash = Get-CurationPlaylistFileName -Name 'Set A/B' -Folder $exports
    $colon = Get-CurationPlaylistFileName -Name 'Set A:B' -Folder $exports
    Assert-True ($slash -cne $colon -and $slash -match '^Set A-B \[[0-9a-f]{8}\]\.m3u8$' -and $colon -match '^Set A-B \[[0-9a-f]{8}\]\.m3u8$') "barra e dois-pontos geram arquivos diferentes (veio: $slash / $colon)"
    Assert-True ((Get-CurationPlaylistFileName -Name 'Set A/B' -Folder $exports) -ceq $slash) 'o mesmo nome dá sempre o mesmo arquivo'
    $plain = Get-CurationPlaylistFileName -Name 'Set A-B' -Folder $exports
    Assert-True ($plain -ceq 'Set A-B.m3u8' -and $plain -cne $slash) 'nome que já tem hífen não colide com o alterado'
    $long1 = ('x' * 80) + ' Pico'; $long2 = ('x' * 80) + ' Aquecimento'
    $fileLong1 = Get-CurationPlaylistFileName -Name $long1 -Folder $exports; $fileLong2 = Get-CurationPlaylistFileName -Name $long2 -Folder $exports
    Assert-True ($fileLong1 -cne $fileLong2 -and $fileLong1.Length -le 96 -and $fileLong2.Length -le 96) "nomes longos cortados em 80 geram arquivos diferentes (veio: $($fileLong1.Length) / $($fileLong2.Length))"
    Assert-True ((Get-CurationPlaylistFileName -Name $long1 -Folder $exports) -ceq $fileLong1) 'nome longo também é estável'
    # Maiúsculas: no Windows "Pico" e "pico" seriam o mesmo arquivo. O nome que já está na pasta continua o
    # mesmo; o outro ganha o sufixo.
    [IO.File]::WriteAllText((Join-Path $exports 'Set Pico.m3u8'), '#EXTM3U')
    Assert-True ((Get-CurationPlaylistFileName -Name 'Set Pico' -Folder $exports) -ceq 'Set Pico.m3u8') 'gerar de novo a mesma playlist reescreve o mesmo arquivo'
    $lower = Get-CurationPlaylistFileName -Name 'set pico' -Folder $exports
    Assert-True ($lower -match '^set pico \[[0-9a-f]{8}\]\.m3u8$') "nome igual só nas maiúsculas não sobrescreve o outro (veio: $lower)"
    $written = @{}
    foreach ($candidate in @('Set A/B', 'Set A:B', 'Set A-B', $long1, $long2, 'Set Pico', 'set pico')) {
        $fileName = Get-CurationPlaylistFileName -Name $candidate -Folder $exports
        Assert-True (-not $written.ContainsKey($fileName.ToUpperInvariant())) "nomes diferentes, arquivos diferentes ($($written.Count + 1))"
        $written[$fileName.ToUpperInvariant()] = $candidate
    }

    Write-Output 'CURADORIA GERAR PLAYLIST OK: quatro origens, ordem ordinal do CuePoint (posição, tamanhos, empates), nome provisório, arquivos lidos, só URN, faltantes com motivo, vínculo a revisar fora da playlist (antes, depois, sozinho), prévia igual ao resultado, arquivo repetido, M3U8 esperado e nome de arquivo sem colisão'
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

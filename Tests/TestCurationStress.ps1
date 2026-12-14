#requires -Version 5.1
[CmdletBinding()]
param([int]$TrackCount = 3000, [int]$MissingLinks = 60, [int]$HistoryOperations = 40, [int]$HistoryItems = 300)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
$testRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-Curation-Stress-' + [guid]::NewGuid().ToString('N'))

function Assert-True { param([bool]$Condition, [string]$Message) if (-not $Condition) { throw "FALHOU: $Message" } }

try {
    $env:ODT_DATA_ROOT = Join-Path $testRoot 'Dados'
    Import-Module (Join-Path $app 'Modules\Curation.psm1') -Force

    # Curadoria sintética: 5 pesquisas (uma arquivada), 8 categorias e decisões espalhadas.
    $random = New-Object Random 42
    $researches = @(foreach ($r in 1..5) { [ordered]@{ id = "r$r"; nome = "Pesquisa $r"; arquivada = ($r -eq 5) } })
    $categories = @(foreach ($c in 1..8) { [ordered]@{ id = "c$c"; nome = "Categoria $c" } })
    $tracks = New-Object Collections.Generic.List[object]; $decisions = New-Object Collections.Generic.List[object]; $links = New-Object Collections.Generic.List[object]
    for ($i = 0; $i -lt $TrackCount; $i++) {
        $tracks.Add([ordered]@{ id = "t$i"; titulo = "Faixa número $i"; artista = "Artista Sintético $($i % 97)"; capa = "https://i1.sndcdn.com/artworks-$i-t500x500.jpg"; fontes = @([ordered]@{ plataforma = 'soundcloud'; url = "https://soundcloud.com/artista-$($i % 97)/faixa-$i"; urlRecusada = $null }); provisoria = ($i % 50 -eq 0); conflitos = @() })
        foreach ($r in 1..5) {
            if ($random.NextDouble() -gt 0.45) { continue }
            $approved = $random.NextDouble() -lt 0.7
            $decisions.Add([ordered]@{ id = "d$i-$r"; faixaId = "t$i"; pesquisaId = "r$r"; aprovada = $approved; emConflito = $false; atualizadoEm = ('2026-{0:D2}-{1:D2}T{2:D2}:{3:D2}:00.000Z' -f (1 + $random.Next(12)), (1 + $random.Next(28)), $random.Next(24), $random.Next(60)) })
            if ($approved) { foreach ($c in 1..8) { if ($random.NextDouble() -lt 0.2) { $links.Add([ordered]@{ id = "l$i-$r-$c"; faixaId = "t$i"; pesquisaId = "r$r"; categoriaId = "c$c" }) } } }
        }
    }
    [void](Save-CrivoCuration -Curation ([ordered]@{ versao = 1; pesquisas = $researches; categorias = $categories; faixas = $tracks.ToArray(); decisoes = $decisions.ToArray(); classificacoes = $links.ToArray() }))

    # Mesmo caminho da aba: curadoria.json relido por Get-CrivoCuration.
    $curation = Get-CrivoCuration
    $prepare = [Diagnostics.Stopwatch]::StartNew()
    $summary = Get-CurationResearchSummary -Curation $curation -IncludeArchived
    $approvedRows = Get-CurationResearchTracks -Curation $curation -ResearchId 'r1' -Tab Aprovadas
    $allRows = Get-CurationAllTracks -Curation $curation
    $prepare.Stop()
    $r1 = @($summary | Where-Object { $_.Id -eq 'r1' })[0]
    Assert-True ($approvedRows.Count -eq $r1.Aprovadas -and $approvedRows.Count -gt 0) 'a lista de aprovadas deve bater com o resumo da pesquisa'
    Assert-True ((Get-CurationResearchTracks -Curation $curation -ResearchId 'r1' -Tab Pendentes).Count -eq $r1.Pendentes) 'a lista de pendentes deve bater com o resumo da pesquisa'
    Assert-True ($allRows.Count -gt 0 -and $allRows.Count -le $TrackCount) 'todas as músicas deve listar as faixas com decisão visível'
    Assert-True ($prepare.Elapsed.TotalSeconds -lt 10) "montar os índices e as primeiras listas levou $($prepare.Elapsed.TotalSeconds) s"

    # Digitação: cada tecla refaz o filtro sobre as listas prontas. Nenhuma pode travar a janela.
    $slowest = 0.0; $typed = ''
    foreach ($char in 'faixa número 12'.ToCharArray()) {
        $typed += $char
        $key = [Diagnostics.Stopwatch]::StartNew()
        $found = Get-CurationResearchTracks -Curation $curation -ResearchId 'r1' -Tab Aprovadas -Search $typed
        $everywhere = Get-CurationAllTracks -Curation $curation -Search $typed -CategoryIds @('c1')
        $key.Stop()
        if ($key.Elapsed.TotalSeconds -gt $slowest) { $slowest = $key.Elapsed.TotalSeconds }
    }
    Assert-True (@($found | Where-Object { -not $_.Titulo.StartsWith('Faixa número 12') }).Count -eq 0) 'a busca deve trazer só as faixas digitadas'
    Assert-True ($slowest -lt 0.5) "uma tecla na busca levou $slowest s"

    # Vínculos AUSENTES com histórico grande: o status é recalculado na thread da janela (foco, troca de
    # aba, vincular, desvincular). O histórico é indexado uma vez e a busca sem resultado fica guardada
    # até a pasta History mudar.
    foreach ($module in @('Common', 'History', 'CurationLinks')) { Import-Module (Join-Path $app "Modules\$module.psm1") -Force }
    for ($o = 0; $o -lt $HistoryOperations; $o++) {
        $items = New-Object Collections.Generic.List[object]
        for ($i = 0; $i -lt $HistoryItems; $i++) { $items.Add([pscustomobject]@{ Index = $i; Source = "C:\CRIVO-Stress-Origem\op$o\faixa$i.mp3"; Destination = "C:\CRIVO-Stress-Destino\op$o\faixa$i.mp3"; Result = 'Copied'; DestinationHash = ('{0:X64}' -f ($o * 100000 + $i)) }) }
        [void](Save-OperationHistory -Operation ([pscustomobject]@{ Id = "stress-$o"; Date = '2026-02-03'; Action = 'Copy'; Source = 'C:\CRIVO-Stress-Origem'; Destination = 'C:\CRIVO-Stress-Destino'; Items = $items.ToArray() }))
    }
    $audioFolder = Join-Path $testRoot 'Audio'; [IO.Directory]::CreateDirectory($audioFolder) | Out-Null
    for ($m = 0; $m -lt $MissingLinks; $m++) {
        $file = Join-Path $audioFolder "ausente$m.mp3"; [IO.File]::WriteAllBytes($file, [byte[]](1, 2, 3, [byte]($m % 250)))
        [void](Set-CurationLink -TrackId "t$m" -Path $file); [IO.File]::Delete($file)
    }
    $firstMap = [Diagnostics.Stopwatch]::StartNew(); $map = Get-CurationAcquisitionMap; $firstMap.Stop()
    $refocus = [Diagnostics.Stopwatch]::StartNew(); $mapAgain = Get-CurationAcquisitionMap; $refocus.Stop()
    Assert-True (@($map.Values | Where-Object { $_ -eq 'ausente' }).Count -eq $MissingLinks -and @($mapAgain.Values | Where-Object { $_ -eq 'ausente' }).Count -eq $MissingLinks) 'todos os vínculos sem arquivo devem aparecer como ausentes'
    Assert-True ($firstMap.Elapsed.TotalSeconds -lt 10) "a primeira conferência de $MissingLinks ausentes com histórico ${HistoryOperations}x$HistoryItems levou $($firstMap.Elapsed.TotalSeconds) s"
    Assert-True ($refocus.Elapsed.TotalSeconds -lt 1) "conferir de novo sem mudança no histórico levou $($refocus.Elapsed.TotalSeconds) s"

    Write-Output ("CURADORIA STRESS OK: {0} faixas, {1:N2}s para preparar, {2:N0} ms na tecla mais lenta; {3} ausentes com histórico {4}x{5}: {6:N2}s na 1a conferência, {7:N0} ms nas seguintes" -f $TrackCount, $prepare.Elapsed.TotalSeconds, ($slowest * 1000), $MissingLinks, $HistoryOperations, $HistoryItems, $firstMap.Elapsed.TotalSeconds, ($refocus.Elapsed.TotalMilliseconds))
} finally {
    Remove-Item Env:ODT_DATA_ROOT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $testRoot) { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

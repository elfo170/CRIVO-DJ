#requires -Version 5.1
<#
Medição manual (fora da suíte) da leitura e da importação de um backup real do CuePoint.
Mostra só tempo, memória e contagens. Com -PorPesquisa, lista também as contagens de cada
pesquisa pelo nome, para conferir com a extensão: não cole essa parte em PRs ou relatos.
A origem só é lida, e a importação vai para uma pasta de dados temporária.
#>
[CmdletBinding()]
param(
    [string]$Path,
    [int]$Repeticoes = 3,
    [switch]$PorPesquisa
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$app = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $app 'Modules\Curation.psm1') -Force
Import-Module (Join-Path $app 'Modules\CuePointImport.psm1') -Force
Add-Type -AssemblyName System.Web.Extensions

if ([string]::IsNullOrWhiteSpace($Path)) {
    $found = Find-CuePointBackup
    if ($null -eq $found) { throw 'Nenhum backup do CuePoint foi encontrado nas pastas padrão. Informe -Path.' }
    $Path = $found.FullName
}
if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw 'Backup não encontrado.' }

function Measure-Step {
    param([scriptblock]$Action)
    $times = New-Object Collections.Generic.List[long]
    $memory = New-Object Collections.Generic.List[long]
    for ($i = 0; $i -lt $Repeticoes; $i++) {
        [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect()
        $before = [GC]::GetTotalMemory($true)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $result = & $Action
        $clock.Stop()
        $after = [GC]::GetTotalMemory($true)
        $times.Add($clock.ElapsedMilliseconds)
        $memory.Add([Math]::Max(0, $after - $before))
        $result = $null
    }
    $sorted = @($times | Sort-Object)
    return [pscustomobject]@{ MedianaMs = $sorted[[int][Math]::Floor($sorted.Count / 2)]; MinimoMs = $sorted[0]; MemoriaRetidaMB = [Math]::Round(($memory | Measure-Object -Maximum).Maximum / 1MB, 1) }
}

$hashBefore = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
$file = Get-Item -LiteralPath $Path
$serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
$serializer.MaxJsonLength = [int]::MaxValue
$parsed = $serializer.DeserializeObject([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8))
$counts = $parsed['counts']
$parsed = $null

$convertFromJson = Measure-Step { Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json }
$javaScriptSerializer = Measure-Step { $serializer.DeserializeObject([IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)) }

$dataRoot = Join-Path ([IO.Path]::GetTempPath()) ('CRIVO-Measure-' + [guid]::NewGuid().ToString('N'))
$previousDataRoot = $env:ODT_DATA_ROOT
try {
    $env:ODT_DATA_ROOT = $dataRoot
    $summary = $null
    $import = Measure-Step { $script:summary = Import-CuePointBackup -Path $Path }
    $process = [Diagnostics.Process]::GetCurrentProcess()
    $process.Refresh()

    Write-Output ('Arquivo: {0:N0} KB' -f ($file.Length / 1KB))
    Write-Output ('Contagens declaradas: ' + (($counts.Keys | ForEach-Object { "$_=$($counts[$_])" }) -join ', '))
    Write-Output ('ConvertFrom-Json:        mediana {0} ms, mínimo {1} ms, memória retida {2} MB' -f $convertFromJson.MedianaMs, $convertFromJson.MinimoMs, $convertFromJson.MemoriaRetidaMB)
    Write-Output ('JavaScriptSerializer:    mediana {0} ms, mínimo {1} ms, memória retida {2} MB' -f $javaScriptSerializer.MedianaMs, $javaScriptSerializer.MinimoMs, $javaScriptSerializer.MemoriaRetidaMB)
    Write-Output ('Import-CuePointBackup:   mediana {0} ms, mínimo {1} ms' -f $import.MedianaMs, $import.MinimoMs)
    Write-Output ('Pico de memória do processo: {0:N0} MB' -f ($process.PeakWorkingSet64 / 1MB))
    Write-Output ('Importadas: {0} pesquisa(s) ({1} arquivada(s)), {2} faixa(s) ({3} provisória(s)), {4} decisão(ões): {5} aprovada(s), {6} rejeitada(s), {7} em conflito; {8} categoria(s), {9} classificação(ões), {10} playlist(s), {11} item(ns) de playlist' -f `
        $script:summary.Pesquisas, $script:summary.PesquisasArquivadas, $script:summary.Faixas, $script:summary.Provisorias, $script:summary.Decisoes, $script:summary.Aprovadas, $script:summary.Rejeitadas, $script:summary.DecisoesEmConflito, $script:summary.Categorias, $script:summary.Classificacoes, $script:summary.Playlists, $script:summary.ItensPlaylist)
    $discarded = $script:summary.Descartados
    Write-Output ('Descartados: {0} excluído(s), {1} de outro usuário, {2} provisória(s) mesclada(s), {3} ciclo(s), {4} referência(s), {5} decisão(ões) duplicada(s); {6} URL(s) recusada(s) na normalização' -f $discarded.Excluidos, $discarded.OutroUsuario, $discarded.Mescladas, $discarded.CiclosMesclagem, $discarded.ReferenciasDescartadas, $discarded.DecisoesDuplicadas, $discarded.UrlsRecusadas)

    if ($PorPesquisa) {
        $curation = Get-CrivoCuration
        foreach ($research in @($curation.pesquisas)) {
            $decisions = @($curation.decisoes | Where-Object { $_.pesquisaId -eq $research.id })
            $approved = @($decisions | Where-Object { $_.aprovada })
            $classified = @{}
            foreach ($link in @($curation.classificacoes | Where-Object { $_.pesquisaId -eq $research.id })) { $classified[$link.faixaId] = $true }
            $pending = @($approved | Where-Object { -not $classified.ContainsKey($_.faixaId) })
            Write-Output ('[{0}]{1} aprovadas={2} rejeitadas={3} pendentes de classificação={4}' -f $research.nome, $(if ($research.arquivada) { ' (arquivada)' } else { '' }), $approved.Count, ($decisions.Count - $approved.Count), $pending.Count)
        }
    }
} finally {
    $env:ODT_DATA_ROOT = $previousDataRoot
    if (Test-Path -LiteralPath $dataRoot) { Remove-Item -LiteralPath $dataRoot -Recurse -Force -ErrorAction SilentlyContinue }
}

$hashAfter = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
if ($hashAfter -ne $hashBefore) { throw 'O backup de origem mudou durante a medição.' }
Write-Output 'Origem inalterada (SHA-256 igual antes e depois).'

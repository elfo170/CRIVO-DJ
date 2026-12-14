#requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'

$app=Split-Path $PSScriptRoot -Parent
$xamlPath=Join-Path $app 'UI\MainWindow.xaml'
$scriptPath=Join-Path $app 'ODT.ps1'
$source=Get-Content -LiteralPath $scriptPath -Raw -Encoding UTF8
$xamlSource=Get-Content -LiteralPath $xamlPath -Raw -Encoding UTF8
$downloaderSource=Get-Content -LiteralPath (Join-Path $app 'Modules\Downloader.psm1') -Raw -Encoding UTF8

$requiredControls=@(
    'MainTabs','DownloadQueueGrid','DownloadUrlText','StartDownloadButton',
    'SourceText','PreviewGrid','OrganizerListFilterCombo','EditTrackMetadataButton','ApplyButton',
    'RekordboxAuditGrid','AuditFilterCombo','EditAuditMetadataButton','ReviewAuditButton',
    'ToolkitSubTabs','ToolkitUsbPathText','ToolkitScanUsbButton','ToolkitChecksGrid',
    'ToolkitBackupDestinationText','ToolkitCreateBackupButton','ToolkitFirstAidButton',
    'EquipmentProfileCombo','ToolkitCompatibilityButton','CompatibilityChecksGrid',
    'CurationImportButton','CurationForgetButton','CurationSourceText','CurationResearchGrid','CurationShowArchivedCheck',
    'CurationTabCombo','CurationCategoryList','CurationSearchText','CurationTracksGrid','CurationOpenButton','CurationSummaryText',
    'CurationOnlyNotAcquiredCheck','CurationLinkButton','CurationUnlinkButton','CurationDownloadButton','CurationPlaylistButton'
)
# The regex is deliberately limited to XAML attributes and also catches names in templates.
$names=@([regex]::Matches($xamlSource,'x:Name="([^"]+)"') | ForEach-Object {$_.Groups[1].Value})
foreach($name in $requiredControls){if($names -notcontains $name){throw "Controle obrigatório não encontrado: $name"}}

foreach($label in @('BAIXAR','ORGANIZAR','AUDITORIA','KIT DE FERRAMENTAS USB','DIAGN','PIA SEGURA','RECUPERA','COMPATIBILIDADE','PESQUISAS')){
    if($source -notmatch [regex]::Escape($label) -and $xamlSource -notmatch [regex]::Escape($label)){throw "Área da interface não encontrada: $label"}
}

if($source -match '\[Windows\.MessageBox\]::Show|\[System\.Windows\.MessageBox\]::Show|\[Windows\.Forms\.MessageBox\]::Show'){
    throw 'Foi encontrada uma caixa de mensagem clássica fora da estética do CRIVO DJ.'
}
foreach($contract in @(
    'function Show-CrivoDialog','WindowStyle=''None''','function Show-AuditMetadataEditor',
    'ADICIONAR OU CORRIGIR METADADOS','SALVAR METADADOS','CRIAR C',
    'pode ficar incompleta','O dispositivo original n'
)){
    if(-not$source.Contains($contract)){throw "Contrato visual ou de comunicação ausente: $contract"}
}

foreach($downloadContract in @(
    'function Sync-PendingDownloadDestination',
    '$request.OutputFolder=$currentRoot',
    'function Confirm-ODTDownloadedFile',
    'O downloader terminou, mas o arquivo final',
    'Salva e pronta para organizar em'
)){
    if(-not$source.Contains($downloadContract) -and -not$downloaderSource.Contains($downloadContract)){throw "Contrato de confirmação do download ausente: $downloadContract"}
}
if(-not$source.Contains('terminou, mas nem tudo foi conclu')){throw 'A organizacao precisa diferenciar sucesso completo de resultado com erros.'}

# A aba PESQUISAS vem primeiro; o app abre na BAIXAR e o codigo acha cada aba pelo x:Name, nunca pela posicao.
$mainHeaders=@([regex]::Matches($xamlSource,'<TabItem\b[^>]*\bHeader="([^"]+)"') | ForEach-Object {$_.Groups[1].Value} | Where-Object {$_ -in @('BAIXAR','ORGANIZAR','AUDITORIA','KIT DE FERRAMENTAS USB','PESQUISAS')})
if(($mainHeaders -join '|') -cne 'PESQUISAS|BAIXAR|ORGANIZAR|AUDITORIA|KIT DE FERRAMENTAS USB'){throw "Ordem das abas principais invalida: $($mainHeaders -join '|')"}
foreach($tabContract in @('<TabItem x:Name="CurationTab" Header="PESQUISAS">','<TabItem x:Name="DownloadTab" Header="BAIXAR" IsSelected="True">','<TabItem x:Name="OrganizeTab" Header="ORGANIZAR">','<TabItem x:Name="AuditTab" Header="AUDITORIA">','<TabItem x:Name="ToolkitTab" Header="KIT DE FERRAMENTAS USB">')){
    if(-not$xamlSource.Contains($tabContract)){throw "Aba principal sem nome ou aba inicial errada: $tabContract"}
}
if(@([regex]::Matches($xamlSource,'<TabItem\b[^>]*\bIsSelected=')).Count -ne 1 -or $xamlSource -match '<TabControl x:Name="MainTabs"[^>]*SelectedIndex'){throw 'Somente a aba BAIXAR pode vir selecionada ao abrir o app.'}
if(-not$source.Contains("'MainTabs','CurationTab','DownloadTab','OrganizeTab','AuditTab','ToolkitTab'")){throw 'As abas principais precisam ser carregadas pelo nome.'}
if($source.Contains('MainTabs.SelectedIndex')){throw 'Use a referencia da aba ($MainTabs.SelectedItem / Test-MainTabSelected), nunca o indice fixo de $MainTabs.SelectedIndex.'}
foreach($curationContract in @('Show-CrivoConfirm -Message "Esquecer a curadoria importada?','function Show-CurationLoadWarning','ConvertTo-NormalizedSoundCloudUrl -Url $url',"-SecondaryText 'ESCOLHER OUTRO' -TertiaryText 'CANCELAR' -ReturnChoice",'$script:CurationSearchTimer.Interval=[TimeSpan]::FromMilliseconds(300)','$window.Add_Closing({Stop-CurationLinkJob})','Clear-CurationLinkResolverLeftovers')){
    if(-not$source.Contains($curationContract)){throw "Contrato da aba Pesquisas ausente: $curationContract"}
}
# Vínculos com arquivos locais: seguem a organização e o desfazer, migram na importação e nunca abrem MessageBox.
foreach($linkContract in @('Update-CurationLinksFromOperation -Operation $result.Operation','Update-CurationLinksFromUndo -Operation $operation','Sync-CurationLinksWithCuration -Curation $script:Curation','$dialog.Filter=Get-CurationAudioDialogFilter','-ConfirmText ''DESVINCULAR''','VINCULAR ARQUIVO','-OnlyNotAcquired:$onlyNotAcquired')){
    if(-not$source.Contains($linkContract) -and -not$xamlSource.Contains($linkContract)){throw "Contrato dos vínculos de arquivos ausente: $linkContract"}
}
# BAIXAR APROVADAS: prévia antes de entrar na fila, identidade levada ao download, subpasta da pesquisa e vínculo ao concluir.
foreach($downloadCurationContract in @('$CurationDownloadButton.Add_Click({[void](Invoke-CurationDownloadApproved)})',("-ConfirmText 'ADICIONAR {0} FILA'" -f [char]0xC0),'Copy-CurationIdentity -From $request -To $started','Copy-CurationIdentity -From $item -To $resolvedSource','$outputRoot=Get-CurationOutputFolder -Root $currentRoot -Item $request','-OutputRoot $outputRoot -EnginePath $engine','-OutputRoot $outputRoot -SpotifyEnginePath $spotifyEngine','Get-CurationOutputFolder -Root $Path -Item $queued','[void](Complete-CurationDownloads)','Register-CurationDownload -Item $item')){
    if(-not$source.Contains($downloadCurationContract)){throw "Contrato de BAIXAR APROVADAS ausente: $downloadCurationContract"}
}
# GERAR PLAYLIST: dialogo proprio, faixas na ordem do CuePoint, M3U8 em Exports e o mesmo caminho de gravacao direta
# do Rekordbox (backup e restauracao), sem abrir o Rekordbox sozinho.
foreach($playlistContract in @('$CurationPlaylistButton.Add_Click({[void](Invoke-CurationPlaylist)})','function Show-CurationPlaylistDialog','Get-CurationPlaylistTrackIds -Curation $script:Curation -Source $Source','Resolve-CurationPlaylistFiles -TrackIds $ids -Curation $script:Curation','Export-TracksM3U8 -Tracks $tracks -Path $path','Write-RekordboxPlaylistDirect -Tracks $tracks -PlaylistName $Name','Get-CurationPlaylistMissingLabel -Reason','return (Measure-CurationPlaylistFiles -TrackIds $ids)','Get-CurationPlaylistFileName -Name $Name -Folder $exportRoot',"'VER FALTANTES'")){
    if(-not$source.Contains($playlistContract)){throw "Contrato de GERAR PLAYLIST ausente: $playlistContract"}
}
$playlistStart=$source.IndexOf('function Invoke-CurationPlaylist');$playlistEnd=$source.IndexOf("`nfunction ",$playlistStart+10)
if($playlistStart -lt 0 -or $playlistEnd -lt 0){throw 'Invoke-CurationPlaylist nao encontrada.'}
$playlistBody=$source.Substring($playlistStart,$playlistEnd-$playlistStart)
if($playlistBody.Contains('Open-RekordboxApplication')){throw 'GERAR PLAYLIST nao pode abrir o Rekordbox sozinho.'}
if($playlistBody -match 'Write-AppLog[^\r\n]*(\$Name|\$path|M3U8Path|Titulo|Artista|FullName)'){throw 'O log do GERAR PLAYLIST so pode ter ids e contagens.'}
# Get-CurationCategoryList devolve ,@(...): dentro de @() a lista vira um item so e o dialogo perde o id da categoria.
# Previa e resultado contam com a mesma regra (so ADQUIRIDA com arquivo entra; REVISAR nunca) e o M3U8 nao usa o nome cru.
if($source.Contains("@('adquirida','revisar')")){throw 'A previa do GERAR PLAYLIST tem de contar com Measure-CurationPlaylistFiles, como o resultado.'}
if($playlistBody.Contains('ConvertTo-SafePathPart')){throw 'O M3U8 do GERAR PLAYLIST tem de usar Get-CurationPlaylistFileName (nomes diferentes nao podem cair no mesmo arquivo).'}
if($source -match '@\(\s*Get-CurationCategoryList'){throw 'Atribua Get-CurationCategoryList a uma variavel antes de usar @(); dentro de @() a lista vira um item so.'}
if($xamlSource -notmatch 'x:Name="CurationTracksGrid"[^>]*SelectionMode="Extended"'){throw 'A lista de músicas da aba Pesquisas precisa permitir destacar várias linhas para BAIXAR APROVADAS.'}
if($source -match 'urlRecusada'){throw 'A interface não pode exibir nem usar a URL recusada na importação.'}

Write-Output "INTERFACES OK: $($requiredControls.Count) controles essenciais, diálogos próprios, metadados e avisos de recuperação validados."

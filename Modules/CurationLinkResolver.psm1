Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'Common.psm1')
Import-Module (Join-Path $PSScriptRoot 'Curation.psm1')

# Contorno temporário para faixas do celular sem link: o CuePoint (MediaSession) pode gravar só o
# soundcloud_urn, sem soundcloud_url. Quando o usuário pede ABRIR NO NAVEGADOR numa faixa assim, o
# CRIVO pergunta ao SoundCloud, pelo yt-dlp, qual é a página da faixa: uma consulta só, por clique,
# com tempo limite, sem baixar nada. Nunca em massa nem na importação.
#
# A resposta fica em Curadoria\links-resolvidos.json, chaveada pelo URN. É um dado do CRIVO: não
# sobrescreve o que veio do CuePoint e não se perde ao reimportar o backup, porque a importação só
# reescreve o curadoria.json. A URL do CuePoint sempre vence (Get-CurationEffectiveLink): quando um
# backup novo trouxer soundcloud_url, ela passa a valer e a resolvida é ignorada, sem conflito.
# Continua útil depois da correção no CuePoint, para as faixas antigas gravadas sem link.

$script:ResolvedLinksVersion = 1
# \A e \z (não ^ e $) para recusar um "\n" no fim; [0-9] (não \d) para recusar dígitos Unicode.
$script:UrnPattern = '\Asoundcloud:tracks:([0-9]+)\z'
# Pastas temporárias da consulta: %TEMP%\crivo-link-<guid sem hífens>. Só elas são apagadas.
$script:FolderPrefix = 'crivo-link-'
$script:FolderNamePattern = '\Acrivo-link-[0-9a-f]{32}\z'

function Get-CurationResolvedLinksPath {
    return Join-Path (Get-CrivoCurationFolder) 'links-resolvidos.json'
}

function New-ResolvedLinksSerializer {
    Add-Type -AssemblyName System.Web.Extensions
    $serializer = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $serializer.MaxJsonLength = [int]::MaxValue
    $serializer.RecursionLimit = 20
    return $serializer
}

function Read-ResolvedLinksEntries {
    # URN → @{ url; resolvidoEm }. Arquivo ausente ou ilegível vale como cache vazio: é só um atalho
    # para não consultar o SoundCloud de novo, e a próxima resolução o regrava inteiro.
    $entries = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $path = Get-CurationResolvedLinksPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return ,$entries }
    try {
        $data = (New-ResolvedLinksSerializer).DeserializeObject([IO.File]::ReadAllText($path, [Text.UTF8Encoding]::new($false, $true)))
    } catch { return ,$entries }
    if ($data -isnot [Collections.IDictionary] -or -not $data.ContainsKey('links') -or $data['links'] -isnot [Collections.IDictionary]) { return ,$entries }
    foreach ($urn in @($data['links'].Keys)) {
        $entry = $data['links'][$urn]
        if ($entry -isnot [Collections.IDictionary] -or -not $entry.ContainsKey('url')) { continue }
        $url = [string]$entry['url']
        if ([string]$urn -cnotmatch $script:UrnPattern -or (ConvertTo-NormalizedSoundCloudUrl -Url $url) -cne $url) { continue }
        $resolvedAt = ''
        if ($entry.ContainsKey('resolvidoEm')) { $resolvedAt = [string]$entry['resolvidoEm'] }
        $entries[[string]$urn] = [ordered]@{ url = $url; resolvidoEm = $resolvedAt }
    }
    return ,$entries
}

function Get-CurationResolvedLinks {
    # URN → URL de faixa normalizada, para Get-CurationEffectiveLink.
    $links = [Collections.Generic.Dictionary[string,string]]::new([StringComparer]::Ordinal)
    $entries = Read-ResolvedLinksEntries
    foreach ($urn in $entries.Keys) { $links[$urn] = [string]$entries[$urn]['url'] }
    return ,$links
}

function Save-CurationResolvedLink {
    # Guarda a URL resolvida de um URN. Só aceita URN de faixa e URL de faixa já normalizada.
    param([Parameter(Mandatory)][string]$Urn, [Parameter(Mandatory)][string]$Url)
    if ($Urn -cnotmatch $script:UrnPattern) { throw 'O identificador da faixa no SoundCloud não é válido.' }
    if ((ConvertTo-NormalizedSoundCloudUrl -Url $Url) -cne $Url) { throw 'O link resolvido não é um link de faixa do SoundCloud.' }
    $entries = Read-ResolvedLinksEntries
    $entries[$Urn] = [ordered]@{ url = $Url; resolvidoEm = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ss.fffZ', [Globalization.CultureInfo]::InvariantCulture) }
    $links = [ordered]@{}
    foreach ($key in @($entries.Keys | Sort-Object)) { $links[$key] = $entries[$key] }
    $document = [ordered]@{ versao = $script:ResolvedLinksVersion; links = $links }
    $path = Get-CurationResolvedLinksPath
    Write-CurationJsonAtomic -Path $path -Json ((New-ResolvedLinksSerializer).Serialize($document))
    return $path
}

function Read-ResolverOutput {
    # Lê a saída do yt-dlp mesmo se outro processo ainda tiver o arquivo aberto.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    try {
        $stream = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $reader = New-Object IO.StreamReader($stream, [Text.UTF8Encoding]::new($false), $true)
            try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
    } catch { return '' }
}

function Test-ResolverFolderPath {
    # Só uma pasta crivo-link-<guid> direto no %TEMP% pode ser apagada pelo resolvedor.
    param([AllowNull()][AllowEmptyString()][string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
        $parent = [IO.Path]::GetDirectoryName($full)
        $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
    } catch { return $false }
    return ([string]::Equals($parent, $temp, [StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($full) -cmatch $script:FolderNamePattern)
}

function Remove-ResolverFolder {
    # Apaga a pasta temporária da consulta (só out.txt e err.txt) com algumas tentativas, porque o
    # Windows pode segurar o arquivo por um instante depois que o processo morre. Não segue atalhos
    # (junction) nem apaga subpastas: o resolvedor nunca cria nada disso. $true quando a pasta sumiu.
    param([AllowNull()][AllowEmptyString()][string]$Path, [ValidateRange(1, 50)][int]$Attempts = 10)
    if (-not (Test-ResolverFolderPath -Path $Path)) { return $false }
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        if (-not [IO.Directory]::Exists($Path)) { return $true }
        try {
            $info = [IO.DirectoryInfo]::new($Path)
            if (($info.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            if (@($info.GetDirectories()).Count) { return $false }
            foreach ($file in @($info.GetFiles())) { $file.Attributes = [IO.FileAttributes]::Normal; $file.Delete() }
            $info.Delete($false)
        } catch {}
        if (-not [IO.Directory]::Exists($Path)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return (-not [IO.Directory]::Exists($Path))
}

function Get-ResolverProcessDescendants {
    # Processos filhos, netos etc. de $RootId (o yt-dlp.exe é um PyInstaller: o executável abre um
    # segundo processo Python, que faz a consulta). Um filho só conta se nasceu depois do pai, para
    # não confundir com um processo antigo cujo pai tinha o mesmo número (PID reaproveitado).
    param([Parameter(Mandatory)][int]$RootId)
    $result = [Collections.Generic.List[int]]::new()
    try { $all = @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ParentProcessId, CreationDate -ErrorAction Stop) } catch { return ,$result.ToArray() }
    $created = @{}; $children = @{}
    foreach ($item in $all) {
        $id = [int]$item.ProcessId; $parent = [int]$item.ParentProcessId
        $created[$id] = $item.CreationDate
        if ($id -eq $parent) { continue }
        if (-not $children.ContainsKey($parent)) { $children[$parent] = [Collections.Generic.List[int]]::new() }
        $children[$parent].Add($id)
    }
    $seen = @{ $RootId = $true }
    $queue = [Collections.Generic.Queue[int]]::new(); $queue.Enqueue($RootId)
    while ($queue.Count) {
        $current = $queue.Dequeue()
        if (-not $children.ContainsKey($current)) { continue }
        foreach ($child in $children[$current]) {
            if ($seen.ContainsKey($child)) { continue }
            $seen[$child] = $true
            if ($null -ne $created[$current] -and $null -ne $created[$child] -and $created[$child] -lt $created[$current]) { continue }
            $result.Add($child); $queue.Enqueue($child)
        }
    }
    return ,$result.ToArray()
}

function Stop-CurationLinkResolution {
    # Encerra a consulta inteira (o yt-dlp e todos os processos que ele abriu) e apaga a pasta
    # temporária. Matar só o processo principal deixaria o processo Python órfão, terminando a consulta
    # e segurando a pasta. Usado quando o tempo estoura e quando a janela do CRIVO fecha.
    # Devolve $true quando não sobrou processo da consulta nem a pasta.
    param([Parameter(Mandatory)]$Job)
    $process = $Job.Process
    $tree = [Collections.Generic.List[Diagnostics.Process]]::new()
    $running = $false
    try { $process.Refresh(); $running = -not $process.HasExited } catch {}
    if ($running) {
        # Primeiro anota a árvore (com handles: um PID reaproveitado depois não é atingido) e só então mata.
        foreach ($id in @(Get-ResolverProcessDescendants -RootId ([int]$process.Id))) {
            try { $tree.Add([Diagnostics.Process]::GetProcessById($id)) } catch {}
        }
        $taskkill = Join-Path ([Environment]::GetFolderPath('System')) 'taskkill.exe'
        try {
            $killer = Start-Process -FilePath $taskkill -ArgumentList ('/PID {0} /T /F' -f [int]$process.Id) -WindowStyle Hidden -PassThru
            [void]$killer.WaitForExit(10000)
        } catch {}
        try { if (-not $process.HasExited) { $process.Kill() } } catch {}
    }
    # Reforço: qualquer processo anotado que o taskkill não alcançou (por exemplo, já sem pai) morre aqui.
    foreach ($child in $tree) { try { $child.Refresh(); if (-not $child.HasExited) { $child.Kill() } } catch {} }
    $allExited = $true
    try { if (-not $process.WaitForExit(5000)) { $allExited = $false } } catch {}
    foreach ($child in $tree) {
        try { if (-not $child.WaitForExit(5000)) { $allExited = $false } } catch {}
        try { $child.Dispose() } catch {}
    }
    $folderRemoved = Remove-ResolverFolder -Path $Job.Folder
    return ($allExited -and $folderRemoved)
}

function Clear-CurationLinkResolverLeftovers {
    # Ao abrir o CRIVO: apaga pastas crivo-link-* que sobraram no %TEMP% (o app fechou à força, por
    # exemplo). Só as mais antigas que o limite: a consulta mais longa dura 5 minutos, então uma pasta
    # recente pode ser de outra janela do CRIVO ainda consultando. Devolve quantas foram apagadas.
    param([ValidateRange(0, 1440)][int]$OlderThanMinutes = 10)
    $removed = 0
    $limit = (Get-Date).AddMinutes(-$OlderThanMinutes)
    try { $candidates = @([IO.DirectoryInfo]::new([IO.Path]::GetTempPath()).GetDirectories($script:FolderPrefix + '*')) } catch { return 0 }
    foreach ($folder in $candidates) {
        if ($folder.Name -cnotmatch $script:FolderNamePattern -or $folder.LastWriteTime -gt $limit) { continue }
        if (Remove-ResolverFolder -Path $folder.FullName -Attempts 1) { $removed++ }
    }
    return $removed
}

function Start-CurationLinkResolution {
    # Inicia a consulta (não espera). A interface acompanha com Complete-CurationLinkResolution num
    # temporizador, sem travar. A saída vai para uma pasta temporária, apagada ao terminar.
    param(
        [Parameter(Mandatory)][string]$Urn,
        [Parameter(Mandatory)][string]$EnginePath,
        [ValidateRange(1, 300)][int]$TimeoutSeconds = 30
    )
    $apiUrl = ConvertTo-SoundCloudApiTrackUrl -Urn $Urn
    if ($null -eq $apiUrl) { throw 'O identificador da faixa no SoundCloud não é válido.' }
    if (-not (Test-Path -LiteralPath $EnginePath -PathType Leaf)) {
        throw [IO.FileNotFoundException]::new('O motor de download (yt-dlp) não está na pasta Tools do CRIVO DJ, e ele é necessário para descobrir o link desta faixa. Instale o CRIVO DJ pelo instalador (.msi) ou pelo pacote para Windows da versão, que já trazem os programas de download.')
    }
    $folder = Join-Path ([IO.Path]::GetTempPath()) ($script:FolderPrefix + [guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    $stdout = Join-Path $folder 'out.txt'; $stderr = Join-Path $folder 'err.txt'
    # Só a consulta: --simulate e --skip-download garantem que nada é baixado; --ignore-config evita
    # que uma configuração do usuário mude o comportamento; o tempo de rede é limitado.
    $socketTimeout = [Math]::Max(1, [Math]::Min(15, $TimeoutSeconds))
    $arguments = @('--ignore-config', '--simulate', '--skip-download', '--no-playlist', '--no-warnings', '--no-color', '--socket-timeout', [string]$socketTimeout, '--print', 'webpage_url', $apiUrl) -join ' '
    try {
        $process = Start-Process -FilePath $EnginePath -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
        # Guardar o handle agora: sem isso o Windows PowerShell pode perder o código de saída.
        $null = $process.Handle
    } catch {
        [void](Remove-ResolverFolder -Path $folder)
        throw
    }
    return [pscustomobject]@{ Urn = $Urn; Process = $process; Folder = $folder; StdOutPath = $stdout; StdErrPath = $stderr; StartedAt = Get-Date; TimeoutSeconds = $TimeoutSeconds }
}

function Get-CurationLinkResolutionMessage {
    param([Parameter(Mandatory)][string]$Status)
    switch ($Status) {
        'nao_encontrada' { return 'O SoundCloud não encontrou esta faixa. Ela pode ter sido apagada ou estar privada.' }
        'sem_internet' { return 'Não foi possível falar com o SoundCloud. Confira a conexão com a internet e tente de novo.' }
        'tempo_esgotado' { return 'O SoundCloud demorou demais para responder. Tente de novo em instantes.' }
        default { return 'Não foi possível descobrir o link desta faixa no SoundCloud. Tente de novo mais tarde.' }
    }
}

function Get-CurationLinkResolutionStatus {
    # Classifica a resposta do yt-dlp. Faixa apagada ou privada vem como HTTP 404/403/401.
    param([int]$ExitCode, [string]$Output, [string]$ErrorText)
    if ($ExitCode -eq 0) {
        foreach ($line in @($Output -split "\r?\n")) {
            $candidate = ConvertTo-NormalizedSoundCloudUrl -Url $line.Trim()
            if ($null -ne $candidate) { return [pscustomobject]@{ Status = 'ok'; Url = $candidate } }
        }
        return [pscustomobject]@{ Status = 'falhou'; Url = $null }
    }
    if ($ErrorText -match '(?i)HTTP Error (404|410|403|401)\b|\bprivate\b') { return [pscustomobject]@{ Status = 'nao_encontrada'; Url = $null } }
    # Tempo de rede do yt-dlp (--socket-timeout) estourado: o SoundCloud não respondeu a tempo.
    if ($ErrorText -match '(?i)\btimed out\b|TimeoutError') { return [pscustomobject]@{ Status = 'tempo_esgotado'; Url = $null } }
    if ($ErrorText -match '(?i)getaddrinfo|Failed to resolve|Name or service not known|Temporary failure in name resolution|Unable to connect|Failed to establish a new connection|No connection could be made|Network is unreachable|Connection refused|Connection reset|Errno 1100[14]|WinError 100(51|60|61|65)|ProxyError') {
        return [pscustomobject]@{ Status = 'sem_internet'; Url = $null }
    }
    return [pscustomobject]@{ Status = 'falhou'; Url = $null }
}

function Complete-CurationLinkResolution {
    # $null enquanto a consulta roda. Ao terminar (ou estourar o tempo) devolve
    # { Status = ok|nao_encontrada|sem_internet|tempo_esgotado|falhou; Url; Message } e apaga a pasta temporária.
    # Só a resposta certa (ok) vai para o cache; uma falha pode ser tentada de novo pelo usuário.
    param([Parameter(Mandatory)]$Job)
    $process = $Job.Process
    $process.Refresh()
    $status = $null; $url = $null
    if (-not $process.HasExited) {
        if (((Get-Date) - [datetime]$Job.StartedAt).TotalSeconds -le [int]$Job.TimeoutSeconds) { return $null }
        # Encerra a árvore inteira (e apaga a pasta) antes de responder.
        [void](Stop-CurationLinkResolution -Job $Job)
        $status = 'tempo_esgotado'
    } else {
        try { $process.WaitForExit() } catch {}
        $exitCode = -1
        try { $exitCode = [int]$process.ExitCode } catch {}
        $result = Get-CurationLinkResolutionStatus -ExitCode $exitCode -Output (Read-ResolverOutput -Path $Job.StdOutPath) -ErrorText (Read-ResolverOutput -Path $Job.StdErrPath)
        $status = $result.Status; $url = $result.Url
    }
    [void](Remove-ResolverFolder -Path $Job.Folder)
    # O cache é só um atalho: se não puder ser gravado, a faixa abre do mesmo jeito.
    if ($status -eq 'ok') { try { Save-CurationResolvedLink -Urn $Job.Urn -Url $url | Out-Null } catch {} }
    $message = if ($status -eq 'ok') { '' } else { Get-CurationLinkResolutionMessage -Status $status }
    return [pscustomobject]@{ Status = $status; Url = $url; Message = $message }
}

Export-ModuleMember -Function Get-CurationResolvedLinksPath, Get-CurationResolvedLinks, Save-CurationResolvedLink, Start-CurationLinkResolution, Complete-CurationLinkResolution, Stop-CurationLinkResolution, Clear-CurationLinkResolverLeftovers, Get-CurationLinkResolutionStatus, Get-CurationLinkResolutionMessage

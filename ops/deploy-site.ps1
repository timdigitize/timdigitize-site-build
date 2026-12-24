# timdigitize.com - otomatik yayin (sunucu tarafi)
# GitHub'daki timdigitize-site-build deposunun son halini indirir ve IIS site kokune senkronlar.
# Calistiran: zamanlanmis gorev "Timsan-SiteDeploy" (SYSTEM, 5 dakikada bir). Elle: powershell -File deploy-site.ps1 [-Force] [-DryRun]
param(
    [switch]$Force,
    [switch]$DryRun,
    [switch]$CheckAccess,      # yalnizca GitHub erisimini dener; siteye dokunmaz
    [string]$Repo = 'timdigitize/timdigitize-site-build'
)

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5'te ilerleme cubugu Invoke-WebRequest/Expand-Archive'i kat kat yavaslatir
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Api       = "https://api.github.com/repos/$Repo"
# Depo gizliyse okuma anahtari (set-token.ps1 yazar). Yoksa ya da gecersizse anahtarsiz denenir.
$TokenFile = 'C:\ProgramData\TimsanOps\github-token.txt'
$Branch    = 'main'
$SiteRoot  = 'C:\inetpub\wwwroot\timdigitize-site'
$Ops       = 'C:\ProgramData\TimsanOps\site-deploy'
$StateFile = Join-Path $Ops 'current-sha.txt'
$LogFile   = Join-Path $Ops 'deploy.log'
$BackupDir = Join-Path $Ops 'backup'
$HealthUrl = 'https://timdigitize.com/tr/'
# Sunucuya ozel, depoda olmayan dosyalar: asla silinmez / ustune yazilmaz
$KeepDirs  = @('App_Data', '.well-known')
$KeepFiles = @('capi.ashx')

New-Item -ItemType Directory -Force -Path $Ops, $BackupDir | Out-Null

function Log($msg) {
    $line = "{0:yyyy-MM-dd HH:mm:ss} {1}" -f (Get-Date), $msg
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    Write-Host $line
}

$Token = if (Test-Path $TokenFile) { "$(Get-Content $TokenFile -Raw)".Trim() } else { '' }
$script:TokenFailed = $false

function Invoke-GitHub([string]$Uri, [string]$Accept = 'application/vnd.github+json', [string]$OutFile = '') {
    $p = @{ Uri = $Uri; UseBasicParsing = $true; TimeoutSec = 300
            Headers = @{ 'User-Agent' = 'timsan-site-deploy'; 'Accept' = $Accept } }
    if ($OutFile) { $p.OutFile = $OutFile }
    if ($Token -and -not $script:TokenFailed) {
        $p.Headers['Authorization'] = "Bearer $Token"
        try { return Invoke-WebRequest @p }
        catch {
            $script:TokenFailed = $true
            Log "GitHub anahtariyla erisilemedi ($($_.Exception.Message)); anahtarsiz deneniyor. Suresi dolduysa set-token.ps1 ile yenileyin"
            $p.Headers.Remove('Authorization')
        }
    }
    Invoke-WebRequest @p
}

function Get-Text($Response) {
    if ($Response.Content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($Response.Content) }
    return [string]$Response.Content
}

function Get-ScriptText {
    # Betigin son hali; once API, olmazsa (depo aciksa) eski adres: guncelleme yolu tek noktaya bagli kalmasin
    try { $r = Invoke-GitHub "$Api/contents/ops/deploy-site.ps1?ref=$Branch" 'application/vnd.github.raw+json' }
    catch { $r = Invoke-WebRequest -Uri "https://raw.githubusercontent.com/$Repo/$Branch/ops/deploy-site.ps1" -UseBasicParsing -TimeoutSec 30 }
    return Get-Text $r
}

try {
    # Yalniz surum numarasi istenir: tam yanit buyuk yayinlarda PowerShell 5'in JSON sinirini asabilir
    $sha = (Get-Text (Invoke-GitHub "$Api/commits/$Branch" 'application/vnd.github.sha')).Trim()
    if ($sha -notmatch '^[0-9a-f]{40}$') { throw 'GitHub surum bilgisi okunamadi' }

    if ($CheckAccess) {
        $zip = Join-Path $Ops ('erisim-' + $PID + '.zip')
        try {
            Invoke-GitHub "$Api/zipball/$sha" -OutFile $zip | Out-Null
            $mb = [Math]::Round((Get-Item $zip).Length / 1MB, 1)
        } finally { Remove-Item $zip -Force -ErrorAction SilentlyContinue }
        $how = if ($Token -and -not $script:TokenFailed) { 'anahtarla' } else { 'ANAHTARSIZ' }
        Log "Erisim denemesi: $Repo $($sha.Substring(0, 7)), $mb MB indirildi, $how"
        if ($Token -and $script:TokenFailed) { exit 1 }
        exit 0
    }
    $current = if (Test-Path $StateFile) { (Get-Content $StateFile -Raw).Trim() } else { '' }

    if (-not $Force -and $sha -eq $current) {
        # Degisiklik yok; sessizce cik (log sisirmemek icin yazmiyoruz)
        exit 0
    }
    Log "Yeni surum: $sha (mevcut: $(if ($current) { $current } else { 'yok' }))"

    # Betik kendini gunceller (bir sonraki calismada devreye girer)
    try {
        $latest = Get-ScriptText
        $mine = Get-Content $PSCommandPath -Raw
        if ($latest -and $latest.Length -gt 1000 -and $latest.Trim() -ne $mine.Trim()) {
            [IO.File]::WriteAllText($PSCommandPath, $latest, (New-Object Text.UTF8Encoding $false))
            Log 'deploy-site.ps1 guncellendi (yeni surum bir sonraki calismada gecerli)'
        }
    } catch { Log "Betik guncelleme atlandi: $($_.Exception.Message)" }

    # Calisma klasoru: sha + zaman damgasi (ayni surum icin es zamanli iki calisma cakismasin)
    Get-ChildItem $Ops -Directory -Filter 'work-*' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-2) } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    $work = Join-Path $Ops ('work-' + $sha.Substring(0, 7) + '-' + (Get-Date -Format 'HHmmss') + '-' + $PID)
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $zip = Join-Path $work 'site.zip'

    Invoke-GitHub "$Api/zipball/$sha" -OutFile $zip | Out-Null
    Expand-Archive -Path $zip -DestinationPath $work -Force
    $src = Get-ChildItem -Path $work -Directory | Where-Object { $_.Name -like '*timdigitize-site-build-*' } | Select-Object -First 1
    if (-not $src) { throw 'Zip icinde site klasoru bulunamadi' }
    $srcPath = $src.FullName

    # Guvenlik kontrolleri: bos veya yarim derleme yayinlanmasin
    foreach ($must in @('index.html', 'web.config', 'tr\index.html', 'sitemap.xml', 'VERSION.txt')) {
        if (-not (Test-Path (Join-Path $srcPath $must))) { throw "Eksik dosya: $must - yayin iptal" }
    }
    $pageCount = (Get-ChildItem -Path $srcPath -Recurse -Filter index.html).Count
    if ($pageCount -lt 300) { throw "Sayfa sayisi supheli dusuk ($pageCount) - yayin iptal" }
    # Depo icindeki ops/ ve README sunucuya kopyalanmaz
    Remove-Item (Join-Path $srcPath 'ops') -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $srcPath 'README.md') -Force -ErrorAction SilentlyContinue

    # Mevcut canlinin yedegi (son 5 yedek tutulur)
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $BackupDir $stamp
    if (-not $DryRun) {
        robocopy $SiteRoot $backup /MIR /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
        Get-ChildItem $BackupDir -Directory | Sort-Object Name -Descending | Select-Object -Skip 5 | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }

    # Senkron: robocopy /MIR (kaynakta olmayani siler), sunucuya ozel dosyalar haric
    $rcArgs = @($srcPath, $SiteRoot, '/MIR', '/R:2', '/W:2', '/NFL', '/NDL', '/NJH', '/NP', '/XD') + $KeepDirs + @('/XF') + $KeepFiles
    if ($DryRun) { $rcArgs += '/L' }
    $out = & robocopy @rcArgs
    $rc = $LASTEXITCODE
    Log ("robocopy cikis kodu {0}{1}" -f $rc, $(if ($DryRun) { ' (DryRun)' } else { '' }))
    if ($rc -ge 8) { throw "robocopy hatasi ($rc)" }

    if ($DryRun) { Log 'DryRun bitti, degisiklik yapilmadi'; exit 0 }

    # Saglik kontrolu; basarisizsa yedege don
    Start-Sleep -Seconds 3
    try {
        $resp = Invoke-WebRequest -Uri $HealthUrl -UseBasicParsing -TimeoutSec 30 -Headers @{ 'Cache-Control' = 'no-cache' }
        if ($resp.StatusCode -ne 200 -or $resp.Content.Length -lt 5000) { throw "Beklenmeyen yanit: $($resp.StatusCode) / $($resp.Content.Length) bayt" }
        Log "Saglik kontrolu OK ($($resp.StatusCode), $($resp.Content.Length) bayt)"
    } catch {
        Log "SAGLIK KONTROLU BASARISIZ: $($_.Exception.Message) - yedege donuluyor"
        robocopy $backup $SiteRoot /MIR /R:1 /W:1 /NFL /NDL /NJH /NJS /NP /XD $KeepDirs /XF $KeepFiles | Out-Null
        throw 'Geri alindi'
    }

    Set-Content -Path $StateFile -Value $sha -Encoding ASCII
    $ver = Get-Content (Join-Path $srcPath 'VERSION.txt') -Raw
    Log ("YAYINLANDI {0} | {1}" -f $sha.Substring(0, 7), ($ver -replace "`r?`n", ' '))
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
    exit 0
}
catch {
    Log "HATA: $($_.Exception.Message)"
    exit 1
}

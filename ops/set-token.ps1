# GitHub okuma anahtarini sunucuya kaydeder (bir kez ve anahtar yenilenince; yonetici PowerShell ile)
#   powershell -ExecutionPolicy Bypass -File set-token.ps1
# Anahtar: yalnizca timdigitize-site-build ve timsantarim-site-build icin "Contents: Read-only" yetkili
# fine-grained personal access token. Ekrana yazilmaz; dosyayi yalnizca SYSTEM ve Administrators okuyabilir.

$ErrorActionPreference = 'Stop'
$Ops = 'C:\ProgramData\TimsanOps'
$TokenFile = Join-Path $Ops 'github-token.txt'

$secure = Read-Host 'GitHub anahtari (yapistirin, ekranda gorunmez)' -AsSecureString
$ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try { $token = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr).Trim() }
finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
if ($token -notmatch '^(github_pat_|ghp_)[A-Za-z0-9_]{20,}$') { throw 'Bu bir GitHub anahtarina benzemiyor; kaydedilmedi.' }

New-Item -ItemType Directory -Force -Path $Ops | Out-Null
# Once bos dosya ve izinler, sonra icerik: anahtar bir an bile herkese acik durmasin
$tmp = "$TokenFile.new"
New-Item -ItemType File -Force -Path $tmp | Out-Null
& icacls $tmp /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) { Remove-Item $tmp -Force; throw 'Dosya izinleri ayarlanamadi; anahtar kaydedilmedi.' }
Set-Content -Path $tmp -Value $token -Encoding ASCII
Move-Item -Path $tmp -Destination $TokenFile -Force
Write-Host "Kaydedildi: $TokenFile"

$ok = $true
foreach ($dir in 'site-deploy', 'timsantarim-deploy') {
    $script = Join-Path (Join-Path $Ops $dir) 'deploy-site.ps1'
    if (-not (Test-Path $script)) { continue }
    Write-Host "--- $dir"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -CheckAccess
    if ($LASTEXITCODE -ne 0) { $ok = $false }
}
if ($ok) { Write-Host 'TAMAM: anahtar calisiyor.' } else { Write-Host 'SORUN VAR: yukaridaki HATA satirina bakin.'; exit 1 }

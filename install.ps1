# Builds EmlToSpark.exe and registers it as the .eml handler for the current user.
# No admin rights needed. Usage:  powershell -ExecutionPolicy Bypass -File .\install.ps1
$ErrorActionPreference = 'Stop'

$installDir = Join-Path $env:LOCALAPPDATA 'Programs\EmlToSpark'
$exe        = Join-Path $installDir 'EmlToSpark.exe'
$spark      = Join-Path $env:LOCALAPPDATA 'Programs\SparkDesktop\Spark Desktop.exe'
$csc        = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'

if (-not (Test-Path $csc))   { throw "C# compiler not found at $csc (.NET Framework 4.x is required)." }
if (-not (Test-Path $spark)) { Write-Warning "Spark Desktop not found at $spark. Install Spark first, or the helper will not work." }

New-Item -ItemType Directory -Force $installDir | Out-Null
Get-Process EmlToSpark -ErrorAction SilentlyContinue | Stop-Process -Force

& $csc /nologo /target:winexe /optimize /out:"$exe" `
    /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll `
    (Join-Path $PSScriptRoot 'src\EmlToSpark.cs')
if ($LASTEXITCODE -ne 0) { throw "Build failed." }

# ProgID
$progId = 'HKCU:\Software\Classes\EmlToSpark.eml'
New-Item -Force "$progId\shell\open\command" | Out-Null
New-Item -Force "$progId\DefaultIcon" | Out-Null
Set-ItemProperty $progId '(default)' 'E-mail message'
Set-ItemProperty $progId 'FriendlyTypeName' 'E-mail message'
Set-ItemProperty "$progId\DefaultIcon" '(default)' "`"$spark`",0"
Set-ItemProperty "$progId\shell\open" 'FriendlyAppName' 'Spark (open .eml as draft)'
Set-ItemProperty "$progId\shell\open\command" '(default)' "`"$exe`" `"%1`""

# .eml -> ProgID
New-Item -Force 'HKCU:\Software\Classes\.eml\OpenWithProgids' | Out-Null
Set-ItemProperty 'HKCU:\Software\Classes\.eml' '(default)' 'EmlToSpark.eml'
Set-ItemProperty 'HKCU:\Software\Classes\.eml' 'Content Type' 'message/rfc822'
New-ItemProperty -Force 'HKCU:\Software\Classes\.eml\OpenWithProgids' -Name 'EmlToSpark.eml' -PropertyType None -Value ([byte[]]@()) | Out-Null

# Show up in Settings > Default apps
$caps = 'HKCU:\Software\EmlToSpark\Capabilities'
New-Item -Force "$caps\FileAssociations" | Out-Null
Set-ItemProperty $caps 'ApplicationName' 'Spark (open .eml as draft)'
Set-ItemProperty $caps 'ApplicationDescription' 'Opens .eml files as a new Spark draft with the original attached.'
Set-ItemProperty "$caps\FileAssociations" '.eml' 'EmlToSpark.eml'
New-Item -Force 'HKCU:\Software\RegisteredApplications' | Out-Null
Set-ItemProperty 'HKCU:\Software\RegisteredApplications' 'EmlToSpark' 'Software\EmlToSpark\Capabilities'

# Tell Explorer that associations changed
Add-Type -Namespace EmlToSparkInstall -Name Shell -MemberDefinition '[DllImport("shell32.dll")] public static extern void SHChangeNotify(int e, int f, IntPtr a, IntPtr b);'
[EmlToSparkInstall.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)

Write-Host "Installed to $exe"
Write-Host "If Windows asks which app to use for .eml, pick 'Spark (open .eml as draft)' and tick 'Always'."

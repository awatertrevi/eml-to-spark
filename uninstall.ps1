# Removes EmlToSpark and its .eml registration for the current user.
$ErrorActionPreference = 'SilentlyContinue'

Get-Process EmlToSpark | Stop-Process -Force
Remove-Item -Recurse -Force 'HKCU:\Software\Classes\EmlToSpark.eml'
Remove-ItemProperty 'HKCU:\Software\Classes\.eml\OpenWithProgids' -Name 'EmlToSpark.eml'
if ((Get-Item 'HKCU:\Software\Classes\.eml').GetValue('') -eq 'EmlToSpark.eml') {
    Remove-ItemProperty 'HKCU:\Software\Classes\.eml' -Name '(default)'
}
Remove-ItemProperty 'HKCU:\Software\RegisteredApplications' -Name 'EmlToSpark'
Remove-Item -Recurse -Force 'HKCU:\Software\EmlToSpark'
Remove-Item -Recurse -Force (Join-Path $env:LOCALAPPDATA 'Programs\EmlToSpark')

Add-Type -Namespace EmlToSparkUninstall -Name Shell -MemberDefinition '[DllImport("shell32.dll")] public static extern void SHChangeNotify(int e, int f, IntPtr a, IntPtr b);'
[EmlToSparkUninstall.Shell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
Write-Host 'EmlToSpark removed.'

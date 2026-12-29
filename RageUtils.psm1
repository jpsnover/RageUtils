Set-StrictMode -Version Latest

# Each file in Public holds one exported function of the same name. Also list it
# under FunctionsToExport in RageUtils.psd1.
$public = @(Get-ChildItem -Path "$PSScriptRoot/Public" -Filter *.ps1)
$private = @(Get-ChildItem -Path "$PSScriptRoot/Private" -Filter *.ps1)
foreach ($file in $private + $public) { . $file.FullName }

Export-ModuleMember -Function $public.BaseName

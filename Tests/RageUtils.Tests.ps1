#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

Describe 'RageUtils' {
    It 'exports exactly the functions in Public' {
        $module = Import-Module "$PSScriptRoot/../RageUtils.psd1" -Force -PassThru
        $files = (Get-ChildItem "$PSScriptRoot/../Public" -Filter *.ps1).BaseName | Sort-Object
        $module.ExportedFunctions.Keys | Sort-Object | Should -Be $files
    }
}

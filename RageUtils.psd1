@{
    RootModule           = 'RageUtils.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = 'b0c1f0a7-6a55-4f0e-9d53-3f1f6e7c2b94'
    Author               = 'jpsnover'
    Copyright            = '(c) 2026 jpsnover. MIT License.'
    Description          = 'PowerShell utilities that I rage coded'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport    = @('Show-Help')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            ProjectUri = 'https://github.com/jpsnover/RageUtils'
            LicenseUri = 'https://github.com/jpsnover/RageUtils/blob/main/LICENSE'
        }
    }
}

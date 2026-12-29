function Show-Help {
    <#
    .SYNOPSIS
        Browses the help of one or more modules' cmdlets in a two-pane terminal UI.

    .DESCRIPTION
        Lists the cmdlets and functions of the modules on the left, sorted by noun
        and then verb, and shows the full help of the selected one on the right.
        Runs in any ANSI-capable terminal on Windows, Linux and macOS, and needs no
        other modules.

        Keys:
          Up/Down, j/k        Move the selection, or scroll the help
          PgUp/PgDn, Space    Move by a page
          Home/End            Jump to the start or end
          Tab, Left/Right     Switch between the list and the help
          Enter               Go to the help
          /                   Filter the list (Enter keeps it, Esc clears it)
          q, Esc, Ctrl+C      Quit (Esc clears an active filter first)

    .PARAMETER Module
        One or more names of loaded or installed modules, or paths to them. A module
        that cannot be found by name is imported into the session.

    .EXAMPLE
        Show-Help -Module Microsoft.PowerShell.Utility

        Browses the help of the built-in utility cmdlets.

    .EXAMPLE
        Show-Help Microsoft.PowerShell.Utility, Microsoft.PowerShell.Management

        Browses the cmdlets of both modules in one list.

    .EXAMPLE
        Show-Help ./MyModule/MyModule.psd1

        Imports a module from disk and browses its help.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [ArgumentCompleter({
                param($commandName, $parameterName, $wordToComplete)
                Get-Module -ListAvailable -Name "$($wordToComplete.Trim('''"'))*" |
                    Sort-Object -Property Name -Unique |
                    ForEach-Object { $_.Name }
            })]
        [string[]] $Module
    )

    if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        throw 'Show-Help needs an interactive terminal; input or output is redirected.'
    }

    $commands = @(Get-ModuleCommand -Module $Module)
    if (-not $commands) { throw "No cmdlets or functions found in: $($Module -join ', ')" }

    $state = New-BrowserState -Title "Show-Help: $($Module -join ', ')" -Command $commands -Width ([Console]::WindowWidth) -Height ([Console]::WindowHeight)
    # Load the first topic before taking over the screen, because Windows
    # PowerShell may ask about Update-Help the first time Get-Help runs.
    Import-SelectedHelp -State $state
    Start-Browser -State $state
}

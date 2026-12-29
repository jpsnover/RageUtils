function Show-Help {
    <#
    .SYNOPSIS
        Browses the help of one or more modules' cmdlets in a two-pane terminal UI.

    .DESCRIPTION
        Lists the cmdlets and functions of the modules on the left, sorted by noun
        and then verb and followed by the modules' about_* topics, and shows the
        full help of the selected one on the right.
        Runs in any ANSI-capable terminal on Windows, Linux and macOS, and needs no
        other modules.

        Keys:
          Up/Down, j/k        Move the selection, or scroll the help
          PgUp/PgDn, Space    Move by a page
          Home/End            Jump to the start or end
          Tab, Left/Right     Switch between the list and the help
          Enter               Go to the help
          n/p                 Highlight the next or previous related link
          Enter               Open the highlighted link
          Backspace           Go back after following a link
          /                   Filter the list (Enter keeps it, Esc clears it)
          q, Esc, Ctrl+C      Quit (Esc clears an active filter first)

        Mouse: click a cmdlet to select it or a related link to open it, and use
        the wheel to scroll. Links to web pages open in the default browser. Most
        terminals still select text while Shift is held down.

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
        Show-Help Microsoft.PowerShell.Core

        Browses the core cmdlets and PowerShell's own about topics. If there are no
        topics, run Update-Help first.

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

    $commands = @(Get-HelpItem -Module $Module)
    if (-not $commands) { throw "No cmdlets, functions or about topics found in: $($Module -join ', ')" }

    $state = New-BrowserState -Title "Show-Help: $($Module -join ', ')" -Command $commands -Width ([Console]::WindowWidth) -Height ([Console]::WindowHeight)
    # Load the first topic before taking over the screen, because Windows
    # PowerShell may ask about Update-Help the first time Get-Help runs.
    Import-SelectedHelp -State $state
    Start-Browser -State $state
}

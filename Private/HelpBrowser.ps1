# Internals of Show-Help: module lookup, UI state, rendering and the event loop.

# Characters are built from code points so this file stays pure ASCII; Windows
# PowerShell 5.1 misreads non-ASCII characters in files without a BOM.
$script:Esc = [string][char]27
$script:Bar = [string][char]0x2502
$script:Ellipsis = [string][char]0x2026
$script:Reset = "$script:Esc[0m"

$script:MinWidth = 40
$script:MinHeight = 8

#region Data

function Find-ModuleCommand {
    param([string] $Module)

    # Get-Module and Get-Command look modules up by name only; paths get imported.
    if ($Module -match '[\\/]') { return }

    $types = 'Cmdlet', 'Function', 'Filter'
    # Get-Command hides a command shadowed by a same-named one from another
    # module, so ask loaded modules directly for what they export.
    foreach ($loaded in @(Get-Module -Name $Module)) {
        $loaded.ExportedCommands.Values | Where-Object { $_.CommandType -in $types }
    }
    # Covers modules that are installed but not loaded, and the built-in Core.
    Get-Command -Module $Module -CommandType $types -ErrorAction Ignore
}

function Get-ModuleCommand {
    # Finds the commands of loaded, installed, or path-specified modules,
    # sorted by noun and then verb.
    param([string[]] $Module)

    $resolved = foreach ($name in $Module) {
        if (Find-ModuleCommand -Module $name) { $name; continue }
        # Not discoverable by name: may be a path, or not on PSModulePath.
        $imported = @(Import-Module -Name $name -Global -PassThru -ErrorAction Stop)
        if ($imported | ForEach-Object { Find-ModuleCommand -Module $_.Name }) { $imported.Name }
        else { Write-Warning "Module '$name' has no cmdlets or functions." }
    }
    # Collect only after every import: in Windows PowerShell, importing a module
    # rewrites already fetched objects of the functions it shadows.
    $all = foreach ($name in $resolved) { Find-ModuleCommand -Module $name }
    # Commands not named Verb-Noun sort by their whole name. ModuleName keeps
    # same-named commands of different modules apart.
    $noun = { if ($_.Noun) { $_.Noun } else { $_.Name } }
    $all | Sort-Object -Property $noun, Verb, Name, ModuleName -Unique
}

function Get-QualifiedName {
    param([System.Management.Automation.CommandInfo] $Command)
    if ($Command.ModuleName) { "$($Command.ModuleName)\$($Command.Name)" } else { $Command.Name }
}

function Split-TextLine {
    # Cleans one line and hard-wraps whatever the help formatter left too long.
    param([string] $Text, [int] $Width)

    $clean = $Text -replace "$script:Esc\[[0-9;]*[A-Za-z]", '' -replace "`t", '    ' -replace '[\x00-\x1f\x7f]', ''
    $clean = $clean.TrimEnd()
    while ($clean.Length -gt $Width) {
        $clean.Substring(0, $Width)
        $clean = $clean.Substring($Width)
    }
    $clean
}

function Get-CommandHelpLine {
    param([System.Management.Automation.CommandInfo] $Command, [int] $Width)

    $ProgressPreference = 'SilentlyContinue'
    # Qualify the name so a same-named command elsewhere cannot win.
    $name = Get-QualifiedName -Command $Command
    try {
        $text = Get-Help -Name $name -Full -ErrorAction Stop | Out-String -Width $Width
    }
    catch {
        $text = "Help could not be loaded for $name.`n`n$($_.Exception.Message)"
    }
    foreach ($line in ($text.Trim("`r", "`n") -split '\r?\n')) {
        Split-TextLine -Text $line -Width $Width
    }
}

#endregion

#region State

function New-BrowserState {
    param([string] $Title, [object[]] $Command, [int] $Width, [int] $Height)

    $state = @{
        Title = $Title; All = $Command; Items = $Command
        Index = 0; ListTop = 0; HelpTop = 0
        Focus = 'List'; Filter = ''; Filtering = $false
        Quit = $false; Cache = @{}
        ShowModule = @($Command | Select-Object -ExpandProperty ModuleName -Unique).Count -gt 1
        Width = 0; Height = 0; ListWidth = 0; HelpWidth = 0; BodyHeight = 0
    }
    Set-BrowserSize -State $state -Width $Width -Height $Height
    $state
}

function Set-BrowserSize {
    param([hashtable] $State, [int] $Width, [int] $Height)

    $longest = ($State.All | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum
    $State.Width = $Width
    $State.Height = $Height
    $State.BodyHeight = [Math]::Max(1, $Height - 3)          # title, headers, footer
    $limit = [Math]::Max(16, [int][Math]::Floor($Width * 0.4))
    $State.ListWidth = [Math]::Min($limit, [Math]::Max(16, $longest + 2))
    $State.HelpWidth = [Math]::Max(10, $Width - $State.ListWidth - 3)
    $State.Cache = @{}                                       # wrapped for the old width
    Update-Scroll -State $State
}

function Get-SelectedCommand {
    param([hashtable] $State)
    if ($State.Items.Count) { $State.Items[$State.Index] }
}

function Get-CachedHelp {
    # Returns the lines array, or $null when not loaded yet.
    param([hashtable] $State)
    $command = Get-SelectedCommand -State $State
    if ($command) {
        $key = Get-QualifiedName -Command $command
        if ($State.Cache.ContainsKey($key)) { , $State.Cache[$key] }
    }
}

function Import-SelectedHelp {
    param([hashtable] $State)
    $command = Get-SelectedCommand -State $State
    if ($command) {
        $key = Get-QualifiedName -Command $command
        $State.Cache[$key] = @(Get-CommandHelpLine -Command $command -Width $State.HelpWidth)
    }
    Update-Scroll -State $State
}

function Update-Scroll {
    # Clamps the selection and both scroll offsets to valid positions.
    param([hashtable] $State)

    $body = $State.BodyHeight
    $count = $State.Items.Count
    $State.Index = [Math]::Max(0, [Math]::Min($State.Index, $count - 1))
    if ($State.Index -lt $State.ListTop) { $State.ListTop = $State.Index }
    if ($State.Index -ge $State.ListTop + $body) { $State.ListTop = $State.Index - $body + 1 }
    $State.ListTop = [Math]::Max(0, [Math]::Min($State.ListTop, $count - $body))

    $help = Get-CachedHelp -State $State
    if ($null -ne $help) {
        $State.HelpTop = [Math]::Max(0, [Math]::Min($State.HelpTop, $help.Count - $body))
    }
}

function Set-BrowserFilter {
    param([hashtable] $State, [string] $Filter)

    $before = Get-SelectedCommand -State $State
    $State.Filter = $Filter
    $State.Items = @($State.All | Where-Object {
            $_.Name.IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -ge 0
        })
    # Stay on the same command when it is still listed.
    $State.Index = if ($before) { [Math]::Max(0, [array]::IndexOf($State.Items, $before)) } else { 0 }
    if ((Get-SelectedCommand -State $State) -ne $before) { $State.HelpTop = 0 }
    Update-Scroll -State $State
}

function Invoke-BrowserKey {
    # Applies one key press to the state.
    param([hashtable] $State, [ConsoleKeyInfo] $Key)

    $control = ($Key.Modifiers -band [ConsoleModifiers]::Control) -ne 0
    if ($control -and $Key.Key -eq 'C') { $State.Quit = $true; return }

    if ($State.Filtering) {
        switch ($Key.Key) {
            'Enter' { $State.Filtering = $false; return }
            'Escape' { $State.Filtering = $false; Set-BrowserFilter -State $State -Filter ''; return }
            'Backspace' {
                if ($State.Filter) {
                    Set-BrowserFilter -State $State -Filter $State.Filter.Substring(0, $State.Filter.Length - 1)
                }
                return
            }
        }
        if (-not [char]::IsControl($Key.KeyChar)) {
            Set-BrowserFilter -State $State -Filter ($State.Filter + $Key.KeyChar)
            return
        }
        # Anything else (arrows, paging) still navigates while filtering.
    }

    switch -CaseSensitive ([string]$Key.KeyChar) {
        'q' { $State.Quit = $true; return }
        '/' { $State.Filtering = $true; $State.Focus = 'List'; return }
    }

    $move = 0
    switch ($Key.Key) {
        'Escape' {
            if ($State.Filter) { Set-BrowserFilter -State $State -Filter '' } else { $State.Quit = $true }
            return
        }
        'Tab' { $State.Focus = if ($State.Focus -eq 'List') { 'Help' } else { 'List' }; return }
        'Enter' { $State.Focus = 'Help'; return }
        'RightArrow' { $State.Focus = 'Help'; return }
        'LeftArrow' { $State.Focus = 'List'; return }
        'UpArrow' { $move = -1 }
        'K' { $move = -1 }
        'DownArrow' { $move = 1 }
        'J' { $move = 1 }
        'PageUp' { $move = -$State.BodyHeight }
        'PageDown' { $move = $State.BodyHeight }
        'Spacebar' { $move = $State.BodyHeight }
        'Home' { $move = -1000000 }
        'End' { $move = 1000000 }
    }
    if (-not $move) { return }

    if ($State.Focus -eq 'Help') {
        # Until the help has loaded there is no length to clamp against.
        if ($null -ne (Get-CachedHelp -State $State)) { $State.HelpTop += $move }
    }
    else {
        $before = $State.Index
        $State.Index += $move
        Update-Scroll -State $State
        if ($State.Index -ne $before) { $State.HelpTop = 0 }
    }
    Update-Scroll -State $State
}

#endregion

#region Rendering

function Format-Cell {
    # Pads or truncates to exactly $Width characters.
    param([string] $Text, [int] $Width)
    if ($Text.Length -gt $Width) { $Text = $Text.Substring(0, $Width - 1) + $script:Ellipsis }
    $Text.PadRight($Width)
}

function Format-BrowserFrame {
    # Returns one string (with ANSI styling) per terminal row.
    param([hashtable] $State)

    $e = $script:Esc
    $reset = $script:Reset
    if ($State.Width -lt $script:MinWidth -or $State.Height -lt $script:MinHeight) {
        $message = "Enlarge the terminal (min $($script:MinWidth)x$($script:MinHeight)); q quits"
        Format-Cell -Text $message -Width ([Math]::Max(2, $State.Width))
        for ($i = 1; $i -lt $State.Height; $i++) { ' ' * $State.Width }
        return
    }

    $active = "$e[1;36m"
    $dim = "$e[90m"
    $separator = " $dim$($script:Bar)$reset "
    $selected = Get-SelectedCommand -State $State
    $help = Get-CachedHelp -State $State
    $listFocused = $State.Focus -eq 'List'

    "$e[7m" + (Format-Cell -Text " $($State.Title)" -Width $State.Width) + $reset

    # Pane headers
    $position = if ($selected) { $State.Index + 1 } else { 0 }
    $left = Format-Cell -Text " Cmdlets $position/$($State.Items.Count)" -Width $State.ListWidth
    $right = if ($selected) { $selected.Name } else { '' }
    if ($null -ne $help -and $help.Count -gt $State.BodyHeight) {
        $percent = [int][Math]::Floor(100 * ($State.HelpTop + $State.BodyHeight) / $help.Count)
        $right += "  ($percent%)"
    }
    if ($selected -and $State.ShowModule) { $right += "  $($selected.ModuleName)" }
    $right = Format-Cell -Text $right -Width $State.HelpWidth
    $leftStyle, $rightStyle = if ($listFocused) { $active, $dim } else { $dim, $active }
    "$leftStyle$left$reset$separator$rightStyle$right$reset"

    # Body
    for ($row = 0; $row -lt $State.BodyHeight; $row++) {
        $item = $State.ListTop + $row
        if ($item -lt $State.Items.Count) {
            $left = Format-Cell -Text " $($State.Items[$item].Name)" -Width $State.ListWidth
            if ($item -eq $State.Index) {
                $style = if ($listFocused) { "$e[7m" } else { "$e[97;100m" }
                $left = "$style$left$reset"
            }
        }
        else { $left = ' ' * $State.ListWidth }

        $right = ''
        if ($null -ne $help) {
            $line = $State.HelpTop + $row
            if ($line -lt $help.Count) { $right = $help[$line] }
            # Section headings (NAME, SYNOPSIS, ...) are unindented capitals.
            if ($right -cmatch '^\p{Lu}[\p{Lu} ]+$') { $right = "$e[1;33m$right$reset" }
        }
        elseif ($row -eq 0) {
            $right = if ($selected) { "${dim}Loading help...$reset" } else { "${dim}No cmdlets match the filter.$reset" }
        }
        # Erase before writing: erasing after a full row would eat its last cell.
        "$left$separator$e[K$right"
    }

    # Footer
    $footer = if ($State.Filtering) { " Filter: $($State.Filter)_   Enter keep  Esc clear" }
    else {
        $keys = ' Up/Down move  Tab switch pane  PgUp/PgDn page  / filter  q quit'
        if ($State.Filter) { " [$($State.Filter)]$keys" } else { $keys }
    }
    "$e[7m" + (Format-Cell -Text $footer -Width $State.Width) + $reset
}

function Write-BrowserFrame {
    param([hashtable] $State)

    $buffer = New-Object System.Text.StringBuilder
    $row = 1
    foreach ($line in (Format-BrowserFrame -State $State)) {
        [void]$buffer.Append("$script:Esc[$row;1H").Append($line)
        $row++
    }
    # A single write avoids flicker.
    [Console]::Out.Write($buffer.ToString())
    [Console]::Out.Flush()
}

#endregion

function Start-Browser {
    # Owns the terminal: sets it up, runs the event loop, always restores it.
    param([hashtable] $State)

    $e = $script:Esc
    $oldEncoding = [Console]::OutputEncoding
    $oldControlC = [Console]::TreatControlCAsInput
    try {
        [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
        [Console]::TreatControlCAsInput = $true
        # Alternate screen, hidden cursor, no auto-wrap (clips over-wide text).
        [Console]::Out.Write("$e[?1049h$e[?25l$e[?7l$e[2J")

        while (-not $State.Quit) {
            Write-BrowserFrame -State $State

            # Load help only once keys stop arriving, so held arrows stay quick.
            if (-not [Console]::KeyAvailable -and (Get-SelectedCommand -State $State) -and
                $null -eq (Get-CachedHelp -State $State)) {
                Import-SelectedHelp -State $State
                continue
            }

            while (-not [Console]::KeyAvailable) {
                if ([Console]::WindowWidth -ne $State.Width -or [Console]::WindowHeight -ne $State.Height) { break }
                Start-Sleep -Milliseconds 20
            }
            if ([Console]::WindowWidth -ne $State.Width -or [Console]::WindowHeight -ne $State.Height) {
                Set-BrowserSize -State $State -Width ([Console]::WindowWidth) -Height ([Console]::WindowHeight)
                [Console]::Out.Write("$e[2J")
            }
            while ([Console]::KeyAvailable -and -not $State.Quit) {
                Invoke-BrowserKey -State $State -Key ([Console]::ReadKey($true))
            }
        }
    }
    finally {
        [Console]::Out.Write("$e[0m$e[?7h$e[?25h$e[?1049l")
        [Console]::Out.Flush()
        [Console]::TreatControlCAsInput = $oldControlC
        [Console]::OutputEncoding = $oldEncoding
    }
}

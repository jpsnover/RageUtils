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

function Find-AboutFile {
    # Returns the about_*.help.txt files of the best matching language in a folder.
    param([string] $Folder)

    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { return }
    $cultures = New-Object System.Collections.Generic.List[string]
    for ($c = Get-UICulture; $c.Name; $c = $c.Parent) { $cultures.Add($c.Name) }
    $cultures.Add('en-US')
    $cultures.Add('en')

    # Compare names here: file systems differ in case sensitivity.
    $children = @(Get-ChildItem -LiteralPath $Folder -Directory -ErrorAction Ignore)
    $folders = @(foreach ($culture in $cultures) { $children | Where-Object { $_.Name -eq $culture } }) + @(Get-Item -LiteralPath $Folder)
    foreach ($candidate in $folders) {
        $files = @(Get-ChildItem -LiteralPath $candidate.FullName -File -ErrorAction Ignore |
                Where-Object { $_.Name -match '^about_.+\.help\.txt$' })
        if ($files) { return $files }
    }
}

function Get-UpdatedHelpFolder {
    # Where PowerShell 7 saves help downloaded by Update-Help for the current user.
    if ($PSVersionTable.PSEdition -ne 'Core') { return }
    $data = if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
        Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'PowerShell'
    }
    elseif ($env:XDG_DATA_HOME) { Join-Path $env:XDG_DATA_HOME 'powershell' }
    else { Join-Path $HOME '.local/share/powershell' }
    Join-Path $data 'Help'
}

function Find-AboutTopic {
    # Finds the about topics a module ships or Update-Help downloaded for it.
    # Get-Help is no use here: it does not say which module a topic is from.
    param([string] $Module)

    $updated = Get-UpdatedHelpFolder
    $core = 'Microsoft.PowerShell.Core'
    $sources = @(
        if ($core -like $Module) {
            # PowerShell's own topics are not inside any module folder.
            @{ Name = $core; Folders = @(if ($updated) { $updated }) + $PSHOME }
        }
        $modules = @(Get-Module -Name $Module)
        if (-not $modules -or [WildcardPattern]::ContainsWildcardCharacters($Module)) {
            $modules += @(Get-Module -Name $Module -ListAvailable -ErrorAction Ignore | Sort-Object -Property Version -Descending)
        }
        # The loaded version comes first, else the newest one installed.
        foreach ($group in @($modules | Group-Object -Property Name)) {
            $info = $group.Group[0]
            $folders = @(
                if ($updated) {
                    Join-Path (Join-Path $updated $info.Name) "$($info.Version)"
                    Join-Path $updated $info.Name
                }
                # Some built-in modules live in $PSHOME, whose topics belong to Core.
                if ($info.ModuleBase -and $info.ModuleBase.TrimEnd('\', '/') -ne $PSHOME.TrimEnd('\', '/')) { $info.ModuleBase }
            )
            @{ Name = $info.Name; Folders = $folders }
        }
    )
    foreach ($source in $sources) {
        $seen = @{}
        foreach ($folder in $source.Folders) {
            foreach ($file in @(Find-AboutFile -Folder $folder)) {
                $name = $file.Name -replace '\.help\.txt$', ''
                if ($seen.ContainsKey($name)) { continue }
                $seen[$name] = $true
                [pscustomobject]@{ Name = $name; ModuleName = $source.Name; Path = $file.FullName }
            }
        }
    }
}

function Get-HelpItem {
    # Lists what to browse for loaded, installed, or path-specified modules:
    # commands sorted by noun and then verb, followed by about topics.
    param([string[]] $Module)

    $resolved = @(foreach ($name in $Module) {
            if (Find-ModuleCommand -Module $name) { $name; continue }
            # Not discoverable by name: may be a path, or not on PSModulePath.
            (Import-Module -Name $name -Global -PassThru -ErrorAction Stop).Name
        })
    # Collect only after every import: in Windows PowerShell, importing a module
    # rewrites already fetched objects of the functions it shadows.
    $commands = New-Object System.Collections.Generic.List[object]
    $topics = New-Object System.Collections.Generic.List[object]
    foreach ($name in $resolved) {
        $foundCommands = @(Find-ModuleCommand -Module $name)
        $foundTopics = @(Find-AboutTopic -Module $name)
        if (-not $foundCommands -and -not $foundTopics) { Write-Warning "Module '$name' has no cmdlets, functions or about topics." }
        $foundCommands | ForEach-Object { $commands.Add($_) }
        $foundTopics | ForEach-Object { $topics.Add($_) }
    }
    # Commands not named Verb-Noun sort by their whole name. ModuleName keeps
    # same-named items of different modules apart.
    $noun = { if ($_.Noun) { $_.Noun } else { $_.Name } }
    $commands | Sort-Object -Property $noun, Verb, Name, ModuleName -Unique
    $topics | Sort-Object -Property Name, ModuleName -Unique
}

function Get-QualifiedName {
    param([object] $Item)
    if ($Item.ModuleName) { "$($Item.ModuleName)\$($Item.Name)" } else { $Item.Name }
}

function Split-TextLine {
    # Cleans one line and wraps it at a space where possible, keeping its indent.
    param([string] $Text, [int] $Width)

    $clean = $Text -replace "$script:Esc\[[0-9;]*[A-Za-z]", '' -replace "`t", '    ' -replace '[\x00-\x1f\x7f]', ''
    $clean = $clean.TrimEnd()
    $indent = ' ' * [Math]::Min($clean.Length - $clean.TrimStart().Length, [int][Math]::Floor($Width / 2))
    while ($clean.Length -gt $Width) {
        $cut = $clean.LastIndexOf(' ', $Width)
        if ($cut -lt $clean.Length - $clean.TrimStart().Length) { $cut = $Width }
        $clean.Substring(0, $cut).TrimEnd()
        $clean = $indent + $clean.Substring($cut).TrimStart()
    }
    $clean
}
function ConvertTo-HelpLink {
    # Reads the related links of a help object. A link has either a Uri or a Topic.
    param([object] $Help)

    $related = if ($Help) { $Help.PSObject.Properties['relatedLinks'] }
    $entries = if ($related -and $related.Value) { $related.Value.PSObject.Properties['navigationLink'] }
    if (-not $entries) { return }
    foreach ($entry in @($entries.Value)) {
        if (-not $entry) { continue }
        $parts = foreach ($name in 'linkText', 'uri') {
            $property = $entry.PSObject.Properties[$name]
            if ($property -and "$($property.Value)".Trim()) { "$($property.Value)".Trim() }
        }
        if (-not $parts) { continue }
        $text = $parts -join ' '
        # Comment-based help may put the address in the text.
        if ($text -match 'https?://\S+') { @{ Text = $text; Uri = $Matches[0]; Topic = $null } }
        else { @{ Text = @($parts)[0]; Uri = $null; Topic = @($parts)[0] } }
    }
}

function Get-HelpPage {
    # Loads a help topic as wrapped lines. Kind (per line) drives the coloring;
    # LinkAt (per line) is an index into Links, or -1. With Path, the text comes
    # from that about file; by name, Get-Help could pick another module version.
    param([string] $Name, [int] $Width, [string] $Path)

    $ProgressPreference = 'SilentlyContinue'
    $links = @()
    try {
        if ($Path) { $text = [IO.File]::ReadAllText($Path) }
        else {
            $help = Get-Help -Name $Name -Full -ErrorAction Stop
            $text = $help | Out-String -Width $Width
            if (@($help).Count -eq 1) { $links = @(ConvertTo-HelpLink -Help $help) }
        }
    }
    catch {
        $text = "Help could not be loaded for $Name.`n`n$($_.Exception.Message)"
    }

    $lines = New-Object System.Collections.Generic.List[string]
    $kinds = New-Object System.Collections.Generic.List[string]
    $linkAt = New-Object System.Collections.Generic.List[int]
    $source = @(foreach ($line in ($text.Trim("`r", "`n") -split '\r?\n')) { Split-TextLine -Text $line -Width $Width })

    # Replace the rendered links with our own, so each line's target is known.
    # Some help has links but no such section; it then goes at the end.
    $linkHeading = 'RELATED LINKS'
    $insertAt = -1
    $resumeAt = $source.Count
    if ($links) {
        $insertAt = [array]::LastIndexOf($source, $linkHeading)
        if ($insertAt -lt 0) { $insertAt = $source.Count }
        for ($i = $insertAt + 1; $i -lt $source.Count; $i++) {
            if ($source[$i] -match '^\S') { $resumeAt = $i; break }
        }
    }

    $section = ''
    for ($i = 0; $i -le $source.Count; $i++) {
        if ($i -eq $insertAt) {
            if ($i -gt 0 -and $source[$i - 1]) { $lines.Add(''); $kinds.Add(''); $linkAt.Add(-1) }
            $lines.Add($linkHeading); $kinds.Add('Heading'); $linkAt.Add(-1)
            for ($n = 0; $n -lt $links.Count; $n++) {
                foreach ($piece in (Split-TextLine -Text $links[$n].Text -Width ($Width - 4))) {
                    $lines.Add("    $piece"); $kinds.Add('Link'); $linkAt.Add($n)
                }
            }
            if ($resumeAt -lt $source.Count) { $lines.Add(''); $kinds.Add(''); $linkAt.Add(-1) }
            $i = $resumeAt
        }
        if ($i -ge $source.Count) { break }

        $kind = ''
        # Section headings (NAME, SYNOPSIS, ...) are unindented capitals.
        if ($source[$i] -cmatch '^\p{Lu}[\p{Lu} ]+$') { $kind = 'Heading'; $section = $source[$i] }
        elseif ($section -eq 'PARAMETERS' -and $source[$i] -match '^ {4}(-\w|<CommonParameters>)') { $kind = 'Parameter' }
        $lines.Add($source[$i]); $kinds.Add($kind); $linkAt.Add(-1)
    }
    @{ Lines = $lines; Kinds = $kinds; LinkAt = $linkAt; Links = $links }
}

#endregion

#region State

function New-BrowserState {
    param([string] $Title, [object[]] $Command, [int] $Width, [int] $Height)

    $state = @{
        Title = $Title; All = $Command; Items = $Command
        Index = 0; ListTop = 0; HelpTop = 0
        Focus = 'List'; Filter = ''; Filtering = $false
        Quit = $false; Cache = @{}; Status = ''
        Topic = $null      # help topic shown instead of the selected command's
        LinkIndex = -1     # link highlighted with the keyboard
        History = New-Object System.Collections.Stack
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

function Get-PageName {
    # Name of the help topic the right pane shows, or $null.
    param([hashtable] $State)
    if ($State.Topic) { return $State.Topic }
    $command = Get-SelectedCommand -State $State
    if ($command) { Get-QualifiedName -Item $command }
}

function Get-CachedHelp {
    # Returns the page to show, or $null when it is not loaded yet.
    param([hashtable] $State)
    $name = Get-PageName -State $State
    if ($name) { $State.Cache[$name] }
}

function Import-SelectedHelp {
    param([hashtable] $State)
    $name = Get-PageName -State $State
    if ($name) {
        $page = @{ Name = $name; Width = $State.HelpWidth }
        $selected = Get-SelectedCommand -State $State
        if (-not $State.Topic -and $selected -isnot [System.Management.Automation.CommandInfo]) { $page.Path = $selected.Path }
        $State.Cache[$name] = Get-HelpPage @page
    }
    Update-Scroll -State $State
}

function Reset-HelpPage {
    # Shows the selected command's help from the top.
    param([hashtable] $State)
    $State.Topic = $null
    $State.HelpTop = 0
    $State.LinkIndex = -1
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
        $State.HelpTop = [Math]::Max(0, [Math]::Min($State.HelpTop, $help.Lines.Count - $body))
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
    if ((Get-SelectedCommand -State $State) -ne $before) { Reset-HelpPage -State $State; $State.History.Clear() }
    Update-Scroll -State $State
}

function Select-ListItem {
    # Moves the selection the way a user does, which ends any link navigation.
    param([hashtable] $State, [int] $Index)

    $before = $State.Index
    $State.Index = $Index
    Update-Scroll -State $State
    if ($State.Index -ne $before) { Reset-HelpPage -State $State; $State.History.Clear() }
}

function Select-ListCommand {
    # Selects a command or about topic, dropping the filter if that hides it.
    param([hashtable] $State, [object] $Command)

    if ([array]::IndexOf($State.Items, $Command) -lt 0) { $State.Filter = ''; $State.Items = $State.All }
    $State.Index = [Math]::Max(0, [array]::IndexOf($State.Items, $Command))
}

function Open-HelpLink {
    param([hashtable] $State, [int] $Index)

    $link = (Get-CachedHelp -State $State).Links[$Index]
    if ($link.Uri) { $State.Status = Open-Url -Url $link.Uri; return }

    $current = Get-SelectedCommand -State $State
    $State.History.Push(@{
            Command = $current; Topic = $State.Topic; HelpTop = $State.HelpTop; LinkIndex = $State.LinkIndex
        })
    # Prefer a listed command, and among those one from the same module.
    $target = @($State.All | Where-Object { $_.Name -eq $link.Topic -or (Get-QualifiedName -Item $_) -eq $link.Topic })
    if ($current) { $target = @($target | Where-Object { $_.ModuleName -eq $current.ModuleName }) + $target }
    Reset-HelpPage -State $State
    if ($target) { Select-ListCommand -State $State -Command $target[0] }
    else { $State.Topic = $link.Topic }
    $State.Focus = 'Help'
    Update-Scroll -State $State
}

function Undo-HelpLink {
    # Goes back to where the last link was followed.
    param([hashtable] $State)

    if (-not $State.History.Count) { return }
    $entry = $State.History.Pop()
    if ($entry.Command) { Select-ListCommand -State $State -Command $entry.Command }
    $State.Topic = $entry.Topic
    $State.HelpTop = $entry.HelpTop
    $State.LinkIndex = $entry.LinkIndex
    Update-Scroll -State $State
}

function Step-HelpLink {
    # Highlights the next or previous link and scrolls it into view.
    param([hashtable] $State, [int] $Step)

    $help = Get-CachedHelp -State $State
    if ($null -eq $help -or -not $help.Links.Count) { $State.Status = 'No links on this page'; return }
    $count = $help.Links.Count
    $State.LinkIndex = if ($State.LinkIndex -lt 0 -and $Step -lt 0) { $count - 1 }
    else { ($State.LinkIndex + $Step + $count) % $count }
    $State.Focus = 'Help'
    $line = $help.LinkAt.IndexOf($State.LinkIndex)
    if ($line -lt $State.HelpTop -or $line -ge $State.HelpTop + $State.BodyHeight) {
        $State.HelpTop = $line - [int][Math]::Floor($State.BodyHeight / 2)
    }
    Update-Scroll -State $State
}

function Invoke-BrowserMouse {
    # Applies a click or wheel turn at a zero-based window position.
    param([hashtable] $State, [string] $Action, [int] $X, [int] $Y)

    $State.Status = ''
    $row = $Y - 2                                            # below title and headers
    $helpColumn = $X - $State.ListWidth - 3
    if ($Action -ne 'Click') {
        $move = if ($Action -eq 'WheelUp') { -3 } else { 3 }
        if ($helpColumn -ge 0) { $State.HelpTop += $move; Update-Scroll -State $State }
        else { Select-ListItem -State $State -Index ($State.Index + $move) }
        return
    }
    if ($row -lt 0 -or $row -ge $State.BodyHeight) { return }

    $State.Filtering = $false
    if ($X -lt $State.ListWidth) {
        $State.Focus = 'List'
        $item = $State.ListTop + $row
        if ($item -ge $State.Items.Count) { return }
        # Clicking the selected command also leaves a topic opened from it.
        if ($State.Topic) { Reset-HelpPage -State $State; $State.History.Clear() }
        Select-ListItem -State $State -Index $item
    }
    elseif ($helpColumn -ge 0) {
        $State.Focus = 'Help'
        $help = Get-CachedHelp -State $State
        $line = $State.HelpTop + $row
        if ($null -eq $help -or $line -ge $help.Lines.Count) { return }
        $link = $help.LinkAt[$line]
        if ($link -ge 0 -and $helpColumn -ge 4 -and $helpColumn -lt $help.Lines[$line].Length) {
            $State.LinkIndex = $link
            Open-HelpLink -State $State -Index $link
        }
    }
}

function Invoke-BrowserKey {
    # Applies one key press to the state.
    param([hashtable] $State, [ConsoleKeyInfo] $Key)

    $State.Status = ''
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
        'n' { Step-HelpLink -State $State -Step 1; return }
        'p' { Step-HelpLink -State $State -Step -1; return }
    }

    $move = 0
    switch ($Key.Key) {
        'Escape' {
            if ($State.Filter) { Set-BrowserFilter -State $State -Filter '' } else { $State.Quit = $true }
            return
        }
        'Tab' { $State.Focus = if ($State.Focus -eq 'List') { 'Help' } else { 'List' }; return }
        'Enter' {
            if ($State.Focus -eq 'Help' -and $State.LinkIndex -ge 0 -and (Get-CachedHelp -State $State)) {
                Open-HelpLink -State $State -Index $State.LinkIndex
            }
            $State.Focus = 'Help'
            return
        }
        'Backspace' { Undo-HelpLink -State $State; return }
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
        Select-ListItem -State $State -Index ($State.Index + $move)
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
    $left = Format-Cell -Text " Topics $position/$($State.Items.Count)" -Width $State.ListWidth
    $right = if ($State.Topic) { $State.Topic } elseif ($selected) { $selected.Name } else { '' }
    if ($null -ne $help -and $help.Lines.Count -gt $State.BodyHeight) {
        $percent = [int][Math]::Floor(100 * ($State.HelpTop + $State.BodyHeight) / $help.Lines.Count)
        $right += "  ($percent%)"
    }
    if ($selected -and $State.ShowModule -and -not $State.Topic) { $right += "  $($selected.ModuleName)" }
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
            if ($line -lt $help.Lines.Count) {
                $right = $help.Lines[$line]
                switch ($help.Kinds[$line]) {
                    'Heading' { $right = "$e[1;33m$right$reset" }
                    'Parameter' { $right = $right -replace '^ {4}(-[\w-]+|<\w+>)', "    $e[1;32m`$1$reset" }
                    'Link' {
                        $style = if ($help.LinkAt[$line] -eq $State.LinkIndex) { "$e[7;4;94m" } else { "$e[4;94m" }
                        $right = "    $style$($right.Substring(4))$reset"
                    }
                }
            }
        }
        elseif ($row -eq 0) {
            $right = if (Get-PageName -State $State) { "${dim}Loading help...$reset" } else { "${dim}Nothing matches the filter.$reset" }
        }
        # Erase before writing: erasing after a full row would eat its last cell.
        "$left$separator$e[K$right"
    }

    # Footer
    $footer = if ($State.Filtering) { " Filter: $($State.Filter)_   Enter keep  Esc clear" }
    elseif ($State.Status) { " $($State.Status)" }
    else {
        $keys = ' Arrows move  Tab pane  n/p link  Enter open  Bksp back  / filter  q quit'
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
        Enable-TerminalInput

        while (-not $State.Quit) {
            Write-BrowserFrame -State $State

            # Load help only once keys stop arriving, so held arrows stay quick.
            if (-not (Test-TerminalInput) -and (Get-PageName -State $State) -and
                $null -eq (Get-CachedHelp -State $State)) {
                Import-SelectedHelp -State $State
                continue
            }

            while (-not (Test-TerminalInput)) {
                if ([Console]::WindowWidth -ne $State.Width -or [Console]::WindowHeight -ne $State.Height) { break }
                Start-Sleep -Milliseconds 20
            }
            if ([Console]::WindowWidth -ne $State.Width -or [Console]::WindowHeight -ne $State.Height) {
                Set-BrowserSize -State $State -Width ([Console]::WindowWidth) -Height ([Console]::WindowHeight)
                [Console]::Out.Write("$e[2J")
            }
            foreach ($item in @(Read-TerminalInput)) {
                if ($State.Quit) { break }
                if ($item.Kind -eq 'Key') { Invoke-BrowserKey -State $State -Key $item.Key }
                else { Invoke-BrowserMouse -State $State -Action $item.Action -X $item.X -Y $item.Y }
            }
        }
    }
    finally {
        Disable-TerminalInput
        [Console]::Out.Write("$e[0m$e[?7h$e[?25h$e[?1049l")
        [Console]::Out.Flush()
        [Console]::TreatControlCAsInput = $oldControlC
        [Console]::OutputEncoding = $oldEncoding
    }
}

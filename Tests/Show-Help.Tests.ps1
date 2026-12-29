#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }

BeforeDiscovery { Import-Module "$PSScriptRoot/../RageUtils.psd1" -Force }

Describe 'Show-Help' {
    It 'has a mandatory Module parameter' {
        Get-Command Show-Help | Should -HaveParameter Module -Mandatory
    }
}

InModuleScope RageUtils {
    Describe 'Browser' {
        BeforeAll {
            function Send([ConsoleKey] $Key, [char] $Char = 0, [bool] $Control = $false) {
                Invoke-BrowserKey -State $state -Key ([ConsoleKeyInfo]::new($Char, $Key, $false, $false, $Control))
            }
            function PlainFrame {
                Format-BrowserFrame -State $state | ForEach-Object { $_ -replace "$([char]27)\[[0-9;]*[A-Za-z]", '' }
            }
            $commands = @(Get-ModuleCommand -Module Microsoft.PowerShell.Management)
        }
        BeforeEach {
            $state = New-BrowserState -Title 'T' -Command $commands -Width 100 -Height 20
        }

        It 'reports an unknown module' {
            { Get-ModuleCommand -Module 'No.Such.Module' } | Should -Throw
        }
        It 'imports a module given by path' {
            $path = Join-Path $TestDrive 'ByPath.psm1'
            Set-Content $path 'function Get-ByPath { }'
            try { (Get-ModuleCommand -Module $path).Name | Should -Be 'Get-ByPath' }
            finally { Remove-Module ByPath -ErrorAction Ignore }
        }
        It 'sorts by noun, then verb, across modules' {
            $path = Join-Path $TestDrive 'Sorted.psm1'
            Set-Content $path 'function Set-Apple {}; function Get-Zebra {}; function Get-Apple {}; function mango {}'
            $other = Join-Path $TestDrive 'Other.psm1'
            Set-Content $other 'function New-Banana {}'
            try {
                (Get-ModuleCommand -Module $path, $other).Name -join ' ' |
                    Should -Be 'Get-Apple Set-Apple New-Banana mango Get-Zebra'
            }
            finally { Remove-Module Sorted, Other -ErrorAction Ignore }
        }
        It 'keeps same-named commands of different modules apart' {
            $paths = foreach ($m in 'DupA', 'DupB') {
                $p = Join-Path $TestDrive "$m.psm1"
                Set-Content $p "function Get-Dup {`n<#`n.SYNOPSIS`nFrom $m`n#>`n}"
                $p
            }
            try {
                $dups = @(Get-ModuleCommand -Module $paths)
                $dups.ModuleName | Should -Be 'DupA', 'DupB'
                # Both are loaded now, so DupB shadows DupA.
                (Get-ModuleCommand -Module DupA, DupB).ModuleName | Should -Be 'DupA', 'DupB'
                $state = New-BrowserState -Title 'T' -Command $dups -Width 100 -Height 20
                Import-SelectedHelp -State $state
                (PlainFrame) -join "`n" | Should -Match 'From DupA'
                Send DownArrow
                Import-SelectedHelp -State $state
                $frame = @(PlainFrame)
                $frame -join "`n" | Should -Match 'From DupB'
                $frame[1] | Should -Match 'Get-Dup .*DupB'
            }
            finally { Remove-Module DupA, DupB -ErrorAction Ignore }
        }
        It 'lists a command once when a module is given twice' {
            $twice = @(Get-ModuleCommand -Module Microsoft.PowerShell.Management, Microsoft.PowerShell.Management)
            $twice.Count | Should -Be $commands.Count
        }
        It 'renders exactly one row per terminal line, none too wide, at <W>x<H>' -ForEach @(
            @{ W = 100; H = 20 }, @{ W = 40; H = 8 }, @{ W = 20; H = 5 }, @{ W = 200; H = 60 }
        ) {
            Set-BrowserSize -State $state -Width $W -Height $H
            Import-SelectedHelp -State $state
            $rows = @(PlainFrame)
            $rows.Count | Should -Be $H
            ($rows | Measure-Object Length -Maximum).Maximum | Should -BeLessOrEqual $W
        }
        It 'shows the help of the newly selected cmdlet' {
            Send DownArrow
            Import-SelectedHelp -State $state
            $state.Index | Should -Be 1
            (PlainFrame) -join "`n" | Should -Match "NAME\s[\s\S]*$($commands[1].Name)"
        }
        It 'keeps the selection visible and in range' {
            Send End
            $state.Index | Should -Be ($commands.Count - 1)
            (PlainFrame) -join "`n" | Should -Match ([regex]::Escape($commands[-1].Name))
            Send DownArrow
            $state.Index | Should -Be ($commands.Count - 1)
            Send Home
            $state.Index | Should -Be 0
            $state.ListTop | Should -Be 0
        }
        It 'scrolls the help, not the list, when help has focus' {
            Import-SelectedHelp -State $state
            Send Tab
            Send DownArrow
            $state.Index | Should -Be 0
            $state.HelpTop | Should -Be 1
            Send UpArrow
            Send UpArrow
            $state.HelpTop | Should -Be 0
        }
        It 'filters, treats q as text while filtering, and clears on Esc' {
            Send Oem2 '/'
            foreach ($c in 'item'.ToCharArray()) { Send ([ConsoleKey]"$c".ToUpper()) $c }
            $state.Items.Count | Should -BeGreaterThan 0
            $state.Items.Name | Should -BeLike '*item*'
            Send Q 'q'
            $state.Quit | Should -BeFalse
            $state.Items.Count | Should -Be 0
            { PlainFrame } | Should -Not -Throw
            Send Escape
            $state.Items.Count | Should -Be $commands.Count
        }
        It 'quits on q, Esc and Ctrl+C' {
            Send Q 'q'; $state.Quit | Should -BeTrue
            $state.Quit = $false; Send Escape; $state.Quit | Should -BeTrue
            $state.Quit = $false; Send C ([char]3) $true; $state.Quit | Should -BeTrue
        }
    }

    Describe 'Links and parameters' {
        BeforeAll {
            function Send([ConsoleKey] $Key, [char] $Char = 0) {
                Invoke-BrowserKey -State $state -Key ([ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false))
            }
            function ClickLink([string] $Text) {
                $page = Get-CachedHelp -State $state
                $line = $page.Lines.IndexOf("    $Text")
                $state.HelpTop = $line
                Update-Scroll -State $state
                Invoke-BrowserMouse -State $state -Action Click -X ($state.ListWidth + 3 + 5) -Y ($line - $state.HelpTop + 2)
            }
            $path = Join-Path $TestDrive 'LinkDemo.psm1'
            Set-Content $path @(
                'function Get-One {', '<#', '.SYNOPSIS', 'One', '.PARAMETER Foo', 'Not a name: -Bar', '.LINK', 'Get-Two',
                '.LINK', 'Get-Date', '.LINK', 'https://example.com/a', '#>', 'param([string] $Foo) }',
                'function Get-Two {', '<#', '.SYNOPSIS', 'Two', '#>', '}'
            )
            $demo = @(Get-ModuleCommand -Module $path)
        }
        AfterAll { Remove-Module LinkDemo -ErrorAction Ignore }
        BeforeEach {
            $state = New-BrowserState -Title 'T' -Command $demo -Width 100 -Height 20
            Import-SelectedHelp -State $state
            Mock Open-Url { "Opened $Url" }
        }

        It 'selects a listed command, and Backspace returns' {
            ClickLink 'Get-Two'
            (Get-SelectedCommand -State $state).Name | Should -Be 'Get-Two'
            Send Backspace
            (Get-SelectedCommand -State $state).Name | Should -Be 'Get-One'
        }
        It 'drops a filter that hides the target' {
            Set-BrowserFilter -State $state -Filter 'One'
            ClickLink 'Get-Two'
            (Get-SelectedCommand -State $state).Name | Should -Be 'Get-Two'
            $state.Filter | Should -Be ''
        }
        It 'shows a topic that is not in the list, and leaves it when the list is clicked' {
            ClickLink 'Get-Date'
            $state.Topic | Should -Be 'Get-Date'
            Import-SelectedHelp -State $state
            (Get-CachedHelp -State $state).Lines -join "`n" | Should -Match 'Get-Date'
            Invoke-BrowserMouse -State $state -Action Click -X 2 -Y 2
            $state.Topic | Should -BeNullOrEmpty
        }
        It 'opens web links in the browser' {
            ClickLink 'https://example.com/a'
            Should -Invoke Open-Url -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://example.com/a' }
            $state.Status | Should -Match 'Opened'
        }
        It 'ignores clicks beside a link' {
            Invoke-BrowserMouse -State $state -Action Click -X 99 -Y 3
            $state.History.Count | Should -Be 0
        }
        It 'follows links from the keyboard' {
            Send N 'n'
            Send Enter
            (Get-SelectedCommand -State $state).Name | Should -Be 'Get-Two'
            Send Backspace
            Send P 'p'
            Send Enter
            Should -Invoke Open-Url -Times 1 -Exactly
        }
        It 'keeps a wrapped link clickable on every line' {
            Set-BrowserSize -State $state -Width 40 -Height 12
            Import-SelectedHelp -State $state
            $page = Get-CachedHelp -State $state
            @($page.LinkAt | Where-Object { $_ -eq 2 }).Count | Should -BeGreaterThan 1
        }
        It 'colors parameter names only' {
            $page = Get-CachedHelp -State $state
            $names = for ($i = 0; $i -lt $page.Lines.Count; $i++) { if ($page.Kinds[$i] -eq 'Parameter') { $page.Lines[$i].Trim() } }
            $names | Should -Be '-Foo <String>', '<CommonParameters>'
            $state.HelpTop = $page.Lines.IndexOf('PARAMETERS')
            Update-Scroll -State $state
            (Format-BrowserFrame -State $state) -join "`n" | Should -Match "\x1b\[1;32m-Foo\x1b\[0m <String>"
        }

    }

    Describe 'Open-Url' {
        It 'refuses <_>' -ForEach 'file:///etc/passwd', 'calc.exe', 'ms-settings:' {
            Mock Start-Process { }
            Open-Url -Url $_ | Should -Match 'Not a web link'
            Should -Invoke Start-Process -Times 0 -Exactly
        }
    }

    Describe 'ConvertFrom-KeySequence' {
        BeforeAll {
            function Keys([string] $Text) {
                [ConsoleKeyInfo[]]@($Text.ToCharArray() | ForEach-Object { [ConsoleKeyInfo]::new($_, 'A', $false, $false, $false) })
            }
            $e = [string][char]27
        }
        It 'decodes clicks and wheel turns between keys' {
            $events = @(ConvertFrom-KeySequence -Key (Keys "a$e[<0;5;7M$e[<0;5;7m[<64;1;2M$e[<65;1;2Mb"))
            $events.Kind | Should -Be 'Key', 'Mouse', 'Mouse', 'Mouse', 'Key'
            $events[1].X, $events[1].Y | Should -Be 4, 6
            $events[1..3].Action | Should -Be 'Click', 'WheelUp', 'WheelDown'
        }
        It 'passes ordinary brackets and Esc through' {
            @(ConvertFrom-KeySequence -Key (Keys "$e[<x")).Count | Should -Be 4
        }
    }
}

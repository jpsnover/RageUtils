# Keyboard and mouse input for terminal UIs.
#
# [Console]::ReadKey drops mouse events on Windows, so there the console API is
# read directly. Elsewhere the terminal sends mouse events as escape sequences,
# which ReadKey hands over one character at a time.
#
# Events are hashtables: @{ Kind = 'Key'; Key = <ConsoleKeyInfo> } or
# @{ Kind = 'Mouse'; Action = 'Click'|'WheelUp'|'WheelDown'; X = <int>; Y = <int> }
# with zero-based window coordinates.

$script:NativeInput = $false

$script:NativeInputSource = @'
using System;
using System.Runtime.InteropServices;

namespace RageUtils
{
    public static class ConsoleInput
    {
        [StructLayout(LayoutKind.Explicit, Size = 20)]
        private struct Record
        {
            [FieldOffset(0)] public ushort EventType;
            [FieldOffset(4)] public int KeyDown;
            [FieldOffset(10)] public ushort VirtualKey;
            [FieldOffset(14)] public ushort Char;
            [FieldOffset(16)] public uint KeyModifiers;
            [FieldOffset(4)] public short MouseX;
            [FieldOffset(6)] public short MouseY;
            [FieldOffset(8)] public uint Buttons;
            [FieldOffset(16)] public uint MouseFlags;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr GetStdHandle(int id);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetConsoleMode(IntPtr handle, out uint mode);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool SetConsoleMode(IntPtr handle, uint mode);
        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern bool GetNumberOfConsoleInputEvents(IntPtr handle, out uint count);
        [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "PeekConsoleInputW")]
        private static extern bool PeekConsoleInput(IntPtr handle, out Record record, uint length, out uint read);
        [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "ReadConsoleInputW")]
        private static extern bool ReadConsoleInput(IntPtr handle, out Record record, uint length, out uint read);

        private static IntPtr input;
        private static uint oldMode;

        public static bool Enable()
        {
            input = GetStdHandle(-10);
            if (!GetConsoleMode(input, out oldMode)) return false;
            // Mouse input on; quick edit (which swallows clicks) and VT input off.
            uint mode = (oldMode | 0x0010 | 0x0080) & ~(uint)0x0240;
            return SetConsoleMode(input, mode);
        }

        public static void Restore() { SetConsoleMode(input, oldMode | 0x0080); }

        private static int MouseAction(Record r)
        {
            if (r.MouseFlags == 4) return (int)r.Buttons > 0 ? 1 : 2;                      // wheel
            if ((r.MouseFlags == 0 || r.MouseFlags == 2) && (r.Buttons & 1) != 0) return 0; // left button
            return -1;
        }

        // Discards events nobody handles, so mouse movement does not look like input.
        public static bool Available()
        {
            uint count, read;
            Record r;
            while (GetNumberOfConsoleInputEvents(input, out count) && count > 0)
            {
                if (!PeekConsoleInput(input, out r, 1, out read) || read == 0) return false;
                if (r.EventType == 1 && r.KeyDown != 0) return true;
                if (r.EventType == 2 && MouseAction(r) >= 0) return true;
                ReadConsoleInput(input, out r, 1, out read);
            }
            return false;
        }

        // Call only after Available() returned true. Returns a ConsoleKeyInfo, or
        // for the mouse an int[] of action (0 click, 1 wheel up, 2 wheel down), x, y.
        public static object Read()
        {
            uint read;
            Record r;
            if (!ReadConsoleInput(input, out r, 1, out read) || read == 0) return null;
            if (r.EventType == 2) return new int[] { MouseAction(r), r.MouseX, r.MouseY };
            uint m = r.KeyModifiers;
            return new ConsoleKeyInfo((char)r.Char, (ConsoleKey)(r.VirtualKey & 0xFF),
                (m & 0x10) != 0, (m & 0x03) != 0, (m & 0x0C) != 0);
        }
    }
}
'@

function Enable-TerminalInput {
    $script:NativeInput = $false
    if ([Environment]::OSVersion.Platform -eq 'Win32NT') {
        try {
            if (-not ('RageUtils.ConsoleInput' -as [type])) { Add-Type -TypeDefinition $script:NativeInputSource }
            $script:NativeInput = [RageUtils.ConsoleInput]::Enable()
        }
        catch { Write-Verbose "Mouse input is unavailable: $_" }   # the keyboard still works
    }
    else { [Console]::Out.Write("$([char]27)[?1000h$([char]27)[?1006h") }
}

function Disable-TerminalInput {
    if ($script:NativeInput) { [RageUtils.ConsoleInput]::Restore() }
    elseif ([Environment]::OSVersion.Platform -ne 'Win32NT') {
        [Console]::Out.Write("$([char]27)[?1006l$([char]27)[?1000l")
    }
    $script:NativeInput = $false
}

function Test-TerminalInput {
    if ($script:NativeInput) { [RageUtils.ConsoleInput]::Available() } else { [Console]::KeyAvailable }
}

function ConvertFrom-KeySequence {
    # Turns raw key presses into events, decoding SGR mouse reports:
    # ESC [ < button ; column ; row M (press) or m (release).
    param([ConsoleKeyInfo[]] $Key)

    $text = -join $Key.KeyChar
    $report = [regex]'\G\x1b?\[<(\d+);(\d+);(\d+)([Mm])'
    for ($i = 0; $i -lt $Key.Count; $i++) {
        $match = $report.Match($text, $i)
        if (-not $match.Success) { @{ Kind = 'Key'; Key = $Key[$i] }; continue }
        $i += $match.Length - 1
        # Mask out the Shift, Alt and Ctrl bits.
        $action = switch ([int]$match.Groups[1].Value -band -29) {
            0 { 'Click' }
            64 { 'WheelUp' }
            65 { 'WheelDown' }
        }
        if ($action -and $match.Groups[4].Value -ceq 'M') {
            @{ Kind = 'Mouse'; Action = $action; X = [int]$match.Groups[2].Value - 1; Y = [int]$match.Groups[3].Value - 1 }
        }
    }
}

function Read-TerminalInput {
    # Returns every event that is waiting.
    if ($script:NativeInput) {
        while ([RageUtils.ConsoleInput]::Available()) {
            $record = [RageUtils.ConsoleInput]::Read()
            if ($record -is [ConsoleKeyInfo]) { @{ Kind = 'Key'; Key = $record } }
            elseif ($record) {
                @{
                    Kind = 'Mouse'; Action = ('Click', 'WheelUp', 'WheelDown')[$record[0]]
                    X = $record[1] - [Console]::WindowLeft; Y = $record[2] - [Console]::WindowTop
                }
            }
        }
        return
    }

    # A window resize also ends the wait for input, with no key to read.
    if (-not [Console]::KeyAvailable) { return }
    $keys = New-Object System.Collections.Generic.List[ConsoleKeyInfo]
    do {
        while ([Console]::KeyAvailable) { $keys.Add([Console]::ReadKey($true)) }
        # Give a mouse report that arrived in pieces a moment to complete.
        if ((-join $keys.KeyChar) -match '(\x1b|\x1b?\[(<[\d;]*)?)$') { Start-Sleep -Milliseconds 30 }
    } while ([Console]::KeyAvailable)
    if ($keys.Count) { ConvertFrom-KeySequence -Key $keys.ToArray() }
}

function Open-Url {
    # Opens a web page in the default browser and returns a status message.
    param([string] $Url)

    $uri = $Url -as [uri]
    if (-not $uri -or -not $uri.IsAbsoluteUri -or $uri.Scheme -notin 'http', 'https') { return "Not a web link: $Url" }
    $address = $uri.AbsoluteUri
    try {
        if ([Environment]::OSVersion.Platform -eq 'Win32NT') { Start-Process -FilePath $address -ErrorAction Stop }
        else {
            $opener = Get-Command -Name 'open', 'xdg-open' -CommandType Application -ErrorAction Ignore | Select-Object -First 1
            if (-not $opener) { return "No browser found. $address" }
            # Detached and silent, so the browser cannot draw over the UI.
            & sh -c '"$1" "$2" >/dev/null 2>&1 </dev/null &' sh $opener.Source $address
        }
        "Opened $address"
    }
    catch { "Could not open $address" }
}

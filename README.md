# RageUtils

PowerShell utilities that I rage coded. Works on Windows PowerShell 5.1 and
PowerShell 7+ (Windows, Linux, macOS).

```powershell
git clone https://github.com/jpsnover/RageUtils
Import-Module ./RageUtils/RageUtils.psd1
```

## Cmdlets

### Show-Help

Browse the help of one or more modules in a two-pane terminal UI: cmdlets on the
left (sorted by noun, then verb, followed by any `about_*` topics), help on the
right.

```powershell
Show-Help -Module Microsoft.PowerShell.Management, Microsoft.PowerShell.Utility
```

Use the arrow keys to move, Tab to switch panes, `/` to filter and `q` to quit.
Click a related link to open it (or use `n`/`p` and Enter); Backspace goes back.
See `Get-Help Show-Help` for all keys.

## Adding a cmdlet

1. Create `Public/Verb-Noun.ps1` containing the function `Verb-Noun`. Helpers go in `Private/`.
2. Add it to `FunctionsToExport` in `RageUtils.psd1`.
3. Add tests in `Tests/` and run `Invoke-Pester`.

## License

[MIT](LICENSE)

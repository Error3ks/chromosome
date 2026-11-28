param(
    [Parameter(Mandatory)]
    [ValidateSet('Start', 'Stop')]
    [string]$State,
    [switch]$Demo
)
$ErrorActionPreference = 'Stop'
try {
    $turnId = if ($Demo) { 'demo' } else { ([Console]::In.ReadToEnd() | ConvertFrom-Json).turn_id }
    if ($turnId -notmatch '^[a-zA-Z0-9_-]{1,128}$') { return }
    $folder = Join-Path $env:LOCALAPPDATA 'LumaDesktop\codex-turns'
    $marker = Join-Path $folder ($turnId + '.active')
    if ($State -eq 'Start') {
        [IO.Directory]::CreateDirectory($folder) | Out-Null
        $cutoff = [datetime]::UtcNow.AddHours(-1)
        Get-ChildItem -LiteralPath $folder -Filter '*.active' -File |
            Where-Object LastWriteTimeUtc -le $cutoff |
            ForEach-Object { [IO.File]::Delete($_.FullName) }
        [IO.File]::WriteAllText($marker, '')
    } else {
        [IO.File]::Delete($marker)
    }
} catch {
    # A widget integration must not interrupt a Codex turn.
}

param(
    [Parameter(Mandatory = $true)][string]$Path,
    # The window to photograph: a -like pattern on its title.
    [Parameter(Mandatory = $true)][string]$Title,
    [int]$Tries = 30
)
# A failed capture must not leave a blank picture behind and exit 0.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Path (Join-Path $PSScriptRoot 'capture_window.cs')

function Find-ShotWindow {
    for ($i = 0; $i -lt $Tries; $i++) {
        $found = Get-Process | Where-Object { $_.MainWindowTitle -like $Title } |
            Select-Object -First 1
        if ($found) { return $found.MainWindowHandle }
        Start-Sleep -Seconds 1
    }
    throw "no window titled '$Title'"
}

# Fits the window into the screen above the task bar and keeps it on top.
function Set-ShotWindow($handle) {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    [void][Shot.Native]::ShowWindow($handle, 9) # restore
    if (-not [Shot.Native]::SetWindowPos($handle, [IntPtr]-1, $area.X, $area.Y,
            $area.Width, $area.Height, 0x40)) {
        throw 'the window could not be moved'
    }
    [void][Shot.Native]::SetForegroundWindow($handle)
    Start-Sleep -Seconds 2 # repaint
}

# What the window draws, without its shadow and invisible resize border.
function Get-ShotBounds($handle) {
    $r = New-Object Shot.Rect
    if ([Shot.Native]::DwmGetWindowAttribute($handle, 9, [ref]$r, 16) -ne 0) {
        throw 'the window bounds could not be read'
    }
    # One pixel in: the border lets the desktop behind show through.
    New-Object System.Drawing.Rectangle ($r.Left + 1), ($r.Top + 1), ($r.Right - $r.Left - 2), ($r.Bottom - $r.Top - 2)
}

$window = Find-ShotWindow
$bitmap = $null
$g = $null
try {
    Set-ShotWindow $window
    $bounds = Get-ShotBounds $window
    $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    $g = [System.Drawing.Graphics]::FromImage($bitmap)
    $g.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
}
finally {
    if ($g) { $g.Dispose() }
    if ($bitmap) { $bitmap.Dispose() }
    # Not on top any more, or it would cover the next window to photograph.
    if ('Shot.Native' -as [type]) {
        [void][Shot.Native]::SetWindowPos($window, [IntPtr]-2, 0, 0, 0, 0, 0x3)
    }
}

# Measures what oidc_windows does to the app's window while a window of another
# process is in front and got the last mouse click, as after a sign-in in the
# browser. Every row of <Out>/window-front.jsonl has the order of the two
# windows and the foreground window, before and after.
#
# Each case starts with the browser in front. If it doesn't, the script tries
# again, and fails after three attempts. It also fails when a call fails.
# Whether the app's window came up is the result and fails nothing.
param(
  [Parameter(Mandatory)] [string] $App,
  [Parameter(Mandatory)] [string] $Browser,
  [Parameter(Mandatory)] [string] $Out,
  [int] $Rounds = 3
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

public static class Win
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Point { public int X; public int Y; }

    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr GetTopWindow(IntPtr parent);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr window, uint which);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr window);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr window, int how);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr window, uint which);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int index);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint process);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] public static extern IntPtr GetWindowLongPtr(IntPtr window, int index);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string title);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr window, StringBuilder name, int size);
    [DllImport("user32.dll", SetLastError = true)] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int w, int h, uint flags);
    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)] public static extern bool ReadParameter(uint action, uint p, out uint value, uint flags);
    [DllImport("user32.dll", EntryPoint = "SendMessageW")] public static extern IntPtr SendMessage(IntPtr window, uint message, IntPtr w, IntPtr l);

    public static string ClassOf(IntPtr window)
    {
        StringBuilder name = new StringBuilder(256);
        GetClassName(window, name, name.Capacity);
        return name.ToString();
    }

    public static IntPtr RootAt(int x, int y)
    {
        Point point = new Point();
        point.X = x;
        point.Y = y;
        return GetAncestor(WindowFromPoint(point), 2);
    }
}
'@
Add-Type -AssemblyName System.Drawing

# The app is at 50,50 and the browser at 250,200, both 500 x 400.
$overlap = 400, 300
$browserOnly = 700, 550
$appOnly = 100, 120

$results = Join-Path $Out 'window-front.jsonl'
$flashLog = Join-Path $Out 'flashes.txt'
New-Item -ItemType Directory -Force $Out | Out-Null
New-Item -ItemType File -Force $results, $flashLog | Out-Null

function Write-Row($row) {
  $line = $row | ConvertTo-Json -Compress -Depth 6
  Add-Content -Path $results -Value $line
  Write-Host $line
}

# Windows 11 and Server 2025 mark the button of a window that wants attention
# with a red background. Counts the red pixels of the taskbar.
function Get-TaskbarRed {
  $width = [Win]::GetSystemMetrics(0)
  $height = 48
  $image = [System.Drawing.Bitmap]::new($width, $height)
  $graphics = [System.Drawing.Graphics]::FromImage($image)
  try {
    $graphics.CopyFromScreen(0, [Win]::GetSystemMetrics(1) - $height, 0, 0, $image.Size)
    $red = 0
    foreach ($x in 0..($width - 1)) {
      foreach ($y in 0..($height - 1)) {
        $pixel = $image.GetPixel($x, $y)
        if ($pixel.R - $pixel.G -gt 40 -and $pixel.R - $pixel.B -gt 40) { $red++ }
      }
    }
    return $red
  } finally {
    $graphics.Dispose()
    $image.Dispose()
  }
}

function Save-Screen([string] $name) {
  $width = [Win]::GetSystemMetrics(0)
  $height = [Win]::GetSystemMetrics(1)
  $image = [System.Drawing.Bitmap]::new($width, $height)
  $graphics = [System.Drawing.Graphics]::FromImage($image)
  try {
    $graphics.CopyFromScreen(0, 0, 0, 0, $image.Size)
    $image.Save((Join-Path $Out "$name.png"))
  } catch {
    Write-Host "no screenshot: $_"
  } finally {
    $graphics.Dispose()
    $image.Dispose()
  }
}

function Wait-Until([scriptblock] $condition, [int] $seconds) {
  $end = [DateTime]::UtcNow.AddSeconds($seconds)
  while ([DateTime]::UtcNow -lt $end) {
    if (& $condition) { return $true }
    Start-Sleep -Milliseconds 100
  }
  return $false
}

function Get-Name([IntPtr] $window) {
  if ($window -eq [IntPtr]::Zero) { return 'none' }
  if ($window -eq $script:appWindow) { return 'app' }
  if ($window -eq $script:browserWindow) { return 'browser' }
  return "other: $([Win]::ClassOf($window))"
}

function Get-State {
  # From the top down, only what is visible.
  $order = [System.Collections.Generic.List[string]]::new()
  $window = [Win]::GetTopWindow([IntPtr]::Zero)
  while ($window -ne [IntPtr]::Zero) {
    if ([Win]::IsWindowVisible($window)) { $order.Add((Get-Name $window)) }
    $window = [Win]::GetWindow($window, 2)
  }
  $appAt = $order.IndexOf('app')
  $browserAt = $order.IndexOf('browser')
  [ordered]@{
    foreground = Get-Name ([Win]::GetForegroundWindow())
    app_position = $appAt
    browser_position = $browserAt
    app_above_browser = $appAt -ge 0 -and $appAt -lt $browserAt
    seen_where_both_are = Get-Name ([Win]::RootAt($overlap[0], $overlap[1]))
    app_always_on_top = ([Win]::GetWindowLongPtr($script:appWindow, -20).ToInt64() -band 8) -ne 0
    app_minimized = [Win]::IsIconic($script:appWindow)
  }
}

function Invoke-App([string] $path) {
  $answer = Invoke-RestMethod "http://127.0.0.1:$env:PROBE_PORT$path" -TimeoutSec 30
  if ($answer.PSObject.Properties['error']) { throw "the app answered $path with: $($answer.error)" }
  return $answer.result
}

function Get-ForegroundLock {
  [uint32] $value = 0
  if (-not [Win]::ReadParameter(0x2000, 0, [ref] $value, 0)) { throw 'the foreground lock could not be read' }
  return $value
}

function Get-Flashes {
  $wanted = $script:appWindow.ToInt64().ToString()
  return @(Get-Content $flashLog | Where-Object { $_ -eq $wanted }).Count
}

# A click makes the window's process the one with the last input.
function Invoke-Click([int[]] $at, [IntPtr] $window) {
  foreach ($attempt in 1..5) {
    $there = [Win]::RootAt($at[0], $at[1])
    if ($there -eq $window) { break }
    $class = [Win]::ClassOf($there)
    Write-Host "in the way of the click: $class"
    if ($class -in 'Progman', 'WorkerW', 'Shell_TrayWnd') { break }
    [void] [Win]::ShowWindow($there, 6)
    Start-Sleep -Milliseconds 500
  }
  [void] [Win]::SetCursorPos($at[0], $at[1])
  Start-Sleep -Milliseconds 100
  [Win]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  [Win]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
  [void] (Wait-Until { [Win]::GetForegroundWindow() -eq $window } 5)
}

function Invoke-BrowserClick { Invoke-Click $browserOnly $script:browserWindow }

function Reset-Windows {
  [void] [Win]::ShowWindow($script:appWindow, 4)
  [void] (Invoke-App "/always-on-top?window=$($script:appWindow)&on=0")
  $noOrderNoActivate = 0x0004 -bor 0x0010
  [void] [Win]::SetWindowPos($script:appWindow, [IntPtr]::Zero, 50, 50, 500, 400, $noOrderNoActivate)
  [void] [Win]::SetWindowPos($script:browserWindow, [IntPtr]::Zero, 250, 200, 500, 400, $noOrderNoActivate)
  # The app first: a click raises only a window that doesn't have the focus
  # yet, and the focus takes the mark off the app's taskbar button.
  Invoke-Click $appOnly $script:appWindow
  Invoke-BrowserClick
}

# What is wrong with the state a case starts from, or nothing.
function Get-WrongStart([string] $case, $state, [int] $redMore) {
  if ($state.foreground -ne 'browser') { return "the focus is with '$($state.foreground)'" }
  if ($redMore -gt 500) { return 'the taskbar button is still marked' }
  if ($case -eq 'plugin_always_on_top') {
    if (-not $state.app_always_on_top) { return 'the app is not always on top' }
  } elseif ($case -eq 'plugin_minimized') {
    if (-not $state.app_minimized) { return 'the app is not minimized' }
  } elseif ($state.app_above_browser -or $state.seen_where_both_are -ne 'browser') {
    return 'the browser is not above the app'
  }
}

$cases = [ordered]@{
  # The control: nothing raises the window by itself.
  no_call = @{ act = { $true } }
  # Only the first step of the plugin, and other ways to go on after it.
  # 2 is FLASHW_TRAY, 14 is FLASHW_TRAY | FLASHW_TIMERNOFG.
  set_foreground_only = @{ act = { Invoke-App "/steps?window=$($script:appWindow)&raise=0&flash=0" } }
  raise_and_flash_3x = @{ act = { Invoke-App "/steps?window=$($script:appWindow)&raise=1&flash=2" } }
  raise_and_flash_on = @{ act = { Invoke-App "/steps?window=$($script:appWindow)&raise=1&flash=14" } }
  plugin = @{ act = { Invoke-App '/plugin' } }
  plugin_always_on_top = @{
    prepare = {
      [void] (Invoke-App "/always-on-top?window=$($script:appWindow)&on=1")
      Invoke-BrowserClick
    }
    act = { Invoke-App '/plugin' }
  }
  plugin_minimized = @{
    prepare = {
      [void] [Win]::ShowWindow($script:appWindow, 7)
      Invoke-BrowserClick
    }
    act = { Invoke-App '/plugin' }
  }
  # The whole way: the loopback redirect arrives, and the package calls the
  # native code by itself.
  sign_in = @{
    prepare = {
      $script:redirect = Invoke-App '/sign-in'
      Invoke-BrowserClick
    }
    act = {
      [void] (Invoke-WebRequest $script:redirect -TimeoutSec 30 -UseBasicParsing)
      Invoke-App '/signed-in'
    }
  }
}

$processes = @()
$problems = @()
try {
  $env:PROBE_PORT = '45871'
  $processes += Start-Process $App -NoNewWindow -PassThru
  $script:appWindow = [IntPtr]::Zero
  if (-not (Wait-Until {
        $script:appWindow = [Win]::FindWindow('FLUTTER_RUNNER_WIN32_WINDOW', 'example')
        $script:appWindow -ne [IntPtr]::Zero -and [Win]::IsWindowVisible($script:appWindow)
      } 60)) { throw 'the app showed no window' }
  if (-not (Wait-Until { try { Invoke-App '/ready' } catch { $false } } 60)) { throw 'the app does not answer' }

  $processes += Start-Process $Browser -ArgumentList "`"$flashLog`"" -NoNewWindow -PassThru
  $script:browserWindow = [IntPtr]::Zero
  if (-not (Wait-Until {
        $script:browserWindow = [Win]::FindWindow([NullString]::Value, 'window-front-probe-browser')
        $script:browserWindow -ne [IntPtr]::Zero -and [Win]::IsWindowVisible($script:browserWindow)
      } 60)) { throw 'the browser stand-in showed no window' }

  $lockFound = Get-ForegroundLock
  Reset-Windows
  $os = Get-CimInstance Win32_OperatingSystem
  Write-Row ([ordered]@{
      kind = 'environment'
      windows = "$($os.Caption) $($os.Version)"
      screen = "$([Win]::GetSystemMetrics(0))x$([Win]::GetSystemMetrics(1))"
      foreground_lock_ms = $lockFound
      state = Get-State
    })
  $redClean = Get-TaskbarRed
  Save-Screen 'start'

  # How long after the last input Windows refuses the foreground to other
  # processes. 200000 is the default of Windows. Some tools set it to 0, and
  # then Windows refuses nothing.
  foreach ($lock in 200000, 0) {
    Reset-Windows
    [void] [Win]::SendMessage($script:browserWindow, 0x8001, [IntPtr]::new($lock), [IntPtr]::Zero)
    $lockNow = Get-ForegroundLock
    if ($lockNow -ne $lock) {
      $problems += "the foreground lock is $lockNow ms instead of $lock ms"
      continue
    }
    # Without the lock there is nothing to compare, so one round is enough.
    foreach ($round in 1..$(if ($lock -eq 0) { 1 } else { $Rounds })) {
      foreach ($name in $cases.Keys) {
        $case = $cases[$name]
        $row = [ordered]@{ kind = 'case'; foreground_lock_ms = $lock; case = $name; round = $round }
        try {
          # Nothing is measured from a wrong starting position.
          foreach ($attempt in 1..3) {
            Reset-Windows
            if ($case.ContainsKey('prepare')) { & $case.prepare }
            Start-Sleep -Milliseconds 300
            $row.before = Get-State
            $redBefore = Get-TaskbarRed
            $wrong = Get-WrongStart $name $row.before ($redBefore - $redClean)
            $row.attempts = $attempt
            if (-not $wrong) { break }
            Write-Host "$lock ms, $name, round ${round}, attempt ${attempt}: $wrong"
          }
          if ($wrong) { throw "wrong starting position after 3 attempts: $wrong" }
          $row.valid = $true
          $flashes = Get-Flashes
          $row.returned = & $case.act
          Start-Sleep -Milliseconds 2500
          $row.after = Get-State
          # When the flashing is over.
          Start-Sleep -Milliseconds 5000
          $row.flashes = (Get-Flashes) - $flashes
          $row.taskbar_red_pixels = [ordered]@{ before = $redBefore; after = Get-TaskbarRed }
          $row.button_stays_marked = $row.taskbar_red_pixels.after - $redBefore -gt 500
          if ($round -eq 1) { Save-Screen "$lock-$name" }

          if ($row.returned -is [bool] -and -not $row.returned) { $problems += "$lock ms, $name, round ${round}: returned $($row.returned)" }
        } catch {
          $row.valid = $false
          $row.error = "$_"
          $problems += "$lock ms, $name, round ${round}: $_"
        }
        Write-Row $row
      }
    }
  }
} catch {
  $problems += "$_"
  Save-Screen 'failed'
} finally {
  foreach ($process in $processes) {
    if (-not $process.HasExited) { $process.Kill() }
  }
}

$rows = @(Get-Content $results | ConvertFrom-Json | Where-Object { $_.kind -eq 'case' })
$table = @('| Foreground lock (ms), case | Valid | App above the browser | Foreground | Always on top | Flashes | Button stays marked | Returned |', '|---|---|---|---|---|---|---|---|')
foreach ($group in $rows | Group-Object foreground_lock_ms, case) {
  $after = @($group.Group | Where-Object { $_.PSObject.Properties['after'] })
  $table += '| {0} | {1}/{2} | {3}/{4} | {5} | {6}/{4} | {7} | {8}/{4} | {9} |' -f $group.Name,
    @($group.Group | Where-Object valid).Count, $group.Count,
    @($after | Where-Object { $_.after.app_above_browser }).Count, $after.Count,
    (($after | ForEach-Object { $_.after.foreground }) -join ', '),
    @($after | Where-Object { $_.after.app_always_on_top }).Count,
    (($after | ForEach-Object { $_.flashes }) -join ', '),
    @($after | Where-Object { $_.button_stays_marked }).Count,
    (($after | ForEach-Object { $_.returned | ConvertTo-Json -Compress }) -join ', ')
}
$table | ForEach-Object { Write-Host $_ }
if ($env:GITHUB_STEP_SUMMARY) { $table | Add-Content $env:GITHUB_STEP_SUMMARY }
Write-Row ([ordered]@{ kind = 'problems'; problems = @($problems) })
if ($problems.Count -gt 0) {
  $problems | ForEach-Object { Write-Host "::error::$_" }
  exit 1
}

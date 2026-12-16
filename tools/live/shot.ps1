# Screenshot Discord's window without the server list, for looking at our UI on
# the test account:
#     pwsh tools/live/shot.ps1 out.png [x y w h]
# The rectangle is in window coordinates as the inspector prints them. The left
# 76 of those (the server list is 72) are cut before the file is written,
# always: the user doesn't want them captured.
param([Parameter(Mandatory)][string]$Out, [double]$X = 0, [double]$Y = 0, [double]$W = 0, [double]$H = 0)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Shot {
 [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
 [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, int[] r);
 [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, int[] r);
 [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, int[] p);
 [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint f);
}
'@
[void][Shot]::SetProcessDpiAwarenessContext([IntPtr](-4))
$p = Get-Process Discord, Discord.original -ErrorAction Ignore | Where-Object { $_.Path -like '*\phoenix-*' -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { throw 'no Phoenix window' }
$hwnd = $p.MainWindowHandle
$scale = [Shot]::GetDpiForWindow($hwnd) / 96
$win = [int[]]::new(4); [void][Shot]::GetWindowRect($hwnd, $win)
$client = [int[]]::new(4); [void][Shot]::GetClientRect($hwnd, $client)
$origin = [int[]]::new(2); [void][Shot]::ClientToScreen($hwnd, $origin)
$left = 76
if ($W -le 0) { $W = $client[2] / $scale - $X }
if ($H -le 0) { $H = $client[3] / $scale - $Y }
$right = $X + $W
$X = [Math]::Max($X, $left)
if ($right -le $X) { throw 'that is the server list' }
$full = [System.Drawing.Bitmap]::new($win[2] - $win[0], $win[3] - $win[1])
$g = [System.Drawing.Graphics]::FromImage($full)
$dc = $g.GetHdc(); [void][Shot]::PrintWindow($hwnd, $dc, 2); $g.ReleaseHdc($dc); $g.Dispose()
$area = [System.Drawing.Rectangle]::new(
  [int]($origin[0] - $win[0] + $X * $scale), [int]($origin[1] - $win[1] + $Y * $scale),
  [int](($right - $X) * $scale), [int]($H * $scale))
$area.Intersect([System.Drawing.Rectangle]::new(0, 0, $full.Width, $full.Height))
$part = $full.Clone($area, $full.PixelFormat); $full.Dispose()
$part.Save($Out); "$($part.Width)x$($part.Height) scale $scale"

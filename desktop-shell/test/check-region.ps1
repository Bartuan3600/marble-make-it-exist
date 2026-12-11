param([long]$Hwnd, [string]$Points)
$ErrorActionPreference = 'Stop'
# Inspect the native hit region of just the owned Electron overlay HWND.
# No global cursor reads, input hooks, screen pixels or windows from other apps.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PipRegion {
  [DllImport("user32.dll")] public static extern int GetWindowRgn(IntPtr w, IntPtr r);
  [DllImport("gdi32.dll")] public static extern IntPtr CreateRectRgn(int x, int y, int a, int b);
  [DllImport("gdi32.dll")] public static extern bool PtInRegion(IntPtr r, int x, int y);
  [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr r);
}
'@
$region = [PipRegion]::CreateRectRgn(0,0,0,0)
try {
  if ([PipRegion]::GetWindowRgn([IntPtr]$Hwnd,$region) -eq 0) { throw 'No native window region' }
  foreach ($point in $Points.Split(';')) {
    $xy = $point.Split(',')
    [PipRegion]::PtInRegion($region, [int]$xy[0], [int]$xy[1])
  }
} finally {
  [void][PipRegion]::DeleteObject($region)
}

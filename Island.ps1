# Island.ps1 - a Dynamic Island-style bar for the top middle of your Windows screen.
#
#   * Compact pill: active app icon, open-window count, battery
#   * Hover to expand: clock, battery detail, media/volume controls, open windows
#   * Click a window to jump to it, click the x to close it
#   * Pops up an alert when you plug in / unplug the charger or the battery gets low
#   * Hides itself while a fullscreen app (video, game, slideshow) is in front
#   * Tray icon: show/hide, start with Windows, quit
#
# Requires Windows 10/11 and Windows PowerShell 5.1 (built in). No installs needed.

# --- settings (edit these) -----------------------------------------------------
$Config = @{
  CompactWidth       = 210      # width of the small pill
  ExpandedWidth      = 440      # width when hovered
  TopOffset          = 6        # gap from the top of the screen
  HoverDelayMs       = 140      # how long the mouse must rest on it before it opens (click opens instantly)
  CollapseDelayMs    = 250      # how long after the mouse leaves before it shrinks
  ShowNowPlaying     = $true    # album art, song + waveform from any app using Windows media controls
  ShowStats          = $true    # Wi-Fi, CPU and memory chips in the expanded panel
  LowBatteryAlerts   = @(20, 10) # battery % that trigger a red alert
  AutoHideFullscreen = $true    # hide while a fullscreen app is in front
  AlertSeconds       = 2.6      # how long charger/battery alerts stay up
}

# --- single instance -------------------------------------------------------------
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'DynamicIslandBar_Mutex', [ref]$created)
if (-not $created) { exit }

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace Island {
  public class WinInfo { public IntPtr Handle; public string Title; public uint Pid; }
  public static class Win {
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern int GetWindowTextLength(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
    [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int i);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int v, int size);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] static extern IntPtr GetDesktopWindow();
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);

    public static List<WinInfo> List(uint skipPid) {
      var result = new List<WinInfo>();
      EnumWindows((h, l) => {
        if (!IsWindowVisible(h)) return true;
        if (GetWindow(h, 4) != IntPtr.Zero) return true;            // owned popup
        int ex = GetWindowLong(h, -20);
        if ((ex & 0x80) != 0) return true;                          // tool window
        int cloaked; DwmGetWindowAttribute(h, 14, out cloaked, 4);
        if (cloaked != 0) return true;                              // hidden UWP / other desktop
        int len = GetWindowTextLength(h);
        if (len == 0) return true;
        var sb = new StringBuilder(len + 1);
        GetWindowText(h, sb, sb.Capacity);
        string t = sb.ToString();
        if (t == "Program Manager") return true;
        uint pid; GetWindowThreadProcessId(h, out pid);
        if (pid == skipPid) return true;
        result.Add(new WinInfo { Handle = h, Title = t, Pid = pid });
        return true;
      }, IntPtr.Zero);
      return result;
    }

    public static bool IsFullscreen(IntPtr h, int sw, int sh) {
      if (h == IntPtr.Zero || h == GetShellWindow() || h == GetDesktopWindow()) return false;
      if (IsZoomed(h)) return false;                                // maximized != fullscreen
      var sb = new StringBuilder(64); GetClassName(h, sb, 64);
      string c = sb.ToString();
      if (c == "WorkerW" || c == "Progman" || c == "Shell_TrayWnd") return false;
      RECT r; if (!GetWindowRect(h, out r)) return false;
      return r.L <= 0 && r.T <= 0 && r.R >= sw && r.B >= sh;
    }

    public static void Activate(IntPtr h) { if (IsIconic(h)) ShowWindow(h, 9); SetForegroundWindow(h); }
    public static void Close(IntPtr h) { PostMessage(h, 0x10, IntPtr.Zero, IntPtr.Zero); }
    public static IntPtr Foreground() { return GetForegroundWindow(); }
    public static void Key(byte vk) { keybd_event(vk, 0, 1, UIntPtr.Zero); keybd_event(vk, 0, 3, UIntPtr.Zero); }

    // CPU % since the last call, and memory load %
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    static long pIdle, pKernel, pUser;
    public static int Cpu() {
      long i, k, u; GetSystemTimes(out i, out k, out u);
      long di = i - pIdle, total = (k - pKernel) + (u - pUser);
      pIdle = i; pKernel = k; pUser = u;
      if (total <= 0) return 0;
      return (int)Math.Max(0, Math.Min(100, Math.Round((total - di) * 100.0 / total)));
    }
    [StructLayout(LayoutKind.Sequential)]
    class MEMSTATUSEX { public uint dwLength = 64; public uint dwMemoryLoad; public ulong a, b, c, d, e, f, g; }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx([In, Out] MEMSTATUSEX m);
    public static int Mem() { var m = new MEMSTATUSEX(); GlobalMemoryStatusEx(m); return (int)m.dwMemoryLoad; }
  }
}
'@

# --- UI --------------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Island" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" ShowActivated="False"
        Width="480" Height="720" FontFamily="Segoe UI Variable Display, Segoe UI">
  <Window.Resources>
    <Style x:Key="RoundBtn" TargetType="Border">
      <Setter Property="Width" Value="38"/>
      <Setter Property="Height" Value="38"/>
      <Setter Property="CornerRadius" Value="19"/>
      <Setter Property="Background" Value="#1AFFFFFF"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="4,0"/>
    </Style>
    <Style x:Key="Glyph" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe Fluent Icons, Segoe MDL2 Assets"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="HorizontalAlignment" Value="Center"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="Chip" TargetType="Border">
      <Setter Property="Background" Value="#1C1C1E"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="10,5"/>
      <Setter Property="Margin" Value="0,0,6,0"/>
    </Style>
    <Style x:Key="ChipText" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#D0D0D5"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="TextTrimming" Value="CharacterEllipsis"/>
    </Style>
    <Style x:Key="Bar" TargetType="Rectangle">
      <Setter Property="Width" Value="2.6"/>
      <Setter Property="Height" Value="14"/>
      <Setter Property="RadiusX" Value="1.3"/>
      <Setter Property="RadiusY" Value="1.3"/>
      <Setter Property="Fill" Value="#5AC8FA"/>
      <Setter Property="Margin" Value="1,0"/>
      <Setter Property="RenderTransformOrigin" Value="0.5,0.5"/>
    </Style>
  </Window.Resources>
  <Grid>
    <Border x:Name="Pill" Background="#000000" CornerRadius="19" Width="210" Height="38"
            VerticalAlignment="Top" HorizontalAlignment="Center" Margin="0,6,0,0" ClipToBounds="True">
      <Border.Effect>
        <DropShadowEffect BlurRadius="14" ShadowDepth="2" Opacity="0.35" Color="#000000"/>
      </Border.Effect>
      <Grid>
        <!-- compact -->
        <Grid x:Name="Compact" Margin="10,0,14,0">
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Left" VerticalAlignment="Center">
            <Grid Width="22" Height="22">
              <Image x:Name="ActiveIcon" Width="20" Height="20"/>
              <Border x:Name="ArtSmall" CornerRadius="6" Background="#2C2C2E" Visibility="Collapsed">
                <TextBlock x:Name="ArtSmallNote" Style="{StaticResource Glyph}" FontSize="11" Text="&#xE8D6;"/>
              </Border>
            </Grid>
            <Border Background="#2A2A2E" CornerRadius="8" Margin="8,0,0,0" Padding="7,1,7,2" VerticalAlignment="Center">
              <TextBlock x:Name="TabCount" Foreground="#D0D0D5" FontSize="11" FontWeight="SemiBold"/>
            </Border>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
            <StackPanel x:Name="Wave" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,12,0" Visibility="Collapsed">
              <Rectangle Style="{StaticResource Bar}"><Rectangle.RenderTransform><ScaleTransform ScaleY="0.4"/></Rectangle.RenderTransform></Rectangle>
              <Rectangle Style="{StaticResource Bar}"><Rectangle.RenderTransform><ScaleTransform ScaleY="0.7"/></Rectangle.RenderTransform></Rectangle>
              <Rectangle Style="{StaticResource Bar}"><Rectangle.RenderTransform><ScaleTransform ScaleY="0.5"/></Rectangle.RenderTransform></Rectangle>
              <Rectangle Style="{StaticResource Bar}"><Rectangle.RenderTransform><ScaleTransform ScaleY="0.8"/></Rectangle.RenderTransform></Rectangle>
            </StackPanel>
            <TextBlock x:Name="BoltSmall" Text="&#x26A1;" FontFamily="Segoe UI Symbol" Foreground="#FFD60A"
                       FontSize="11" VerticalAlignment="Center" Margin="0,0,3,0" Visibility="Collapsed"/>
            <TextBlock x:Name="PctSmall" Foreground="White" FontSize="12.5" FontWeight="SemiBold"
                       VerticalAlignment="Center" Margin="0,0,6,1"/>
            <Grid Width="25" Height="12" VerticalAlignment="Center">
              <Border BorderBrush="#99FFFFFF" BorderThickness="1.2" CornerRadius="3.5" Width="22" HorizontalAlignment="Left">
                <Border x:Name="FillSmall" Background="White" CornerRadius="1.5" HorizontalAlignment="Left" Margin="1.3" Width="10"/>
              </Border>
              <Border Width="2" Height="5" Background="#99FFFFFF" CornerRadius="0,1,1,0" HorizontalAlignment="Right" Margin="0,0,1,0"/>
            </Grid>
          </StackPanel>
        </Grid>

        <!-- alert (charger / low battery) -->
        <Grid x:Name="Alert" Opacity="0" IsHitTestVisible="False" Width="320" Margin="22,0" HorizontalAlignment="Center">
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center" HorizontalAlignment="Left">
            <TextBlock x:Name="AlertIcon" Text="&#x26A1;" FontFamily="Segoe UI Symbol" FontSize="20"
                       VerticalAlignment="Center" Margin="0,0,10,0"/>
            <TextBlock x:Name="AlertText" Foreground="White" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock x:Name="AlertPct" FontSize="22" FontWeight="SemiBold" HorizontalAlignment="Right" VerticalAlignment="Center"/>
        </Grid>

        <!-- expanded -->
        <Grid x:Name="Expanded" Opacity="0" IsHitTestVisible="False" Width="400" Margin="20,16,20,14"
              HorizontalAlignment="Center" VerticalAlignment="Top">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <Grid Grid.Row="0">
            <StackPanel HorizontalAlignment="Left">
              <TextBlock x:Name="BigTime" Foreground="White" FontSize="30" FontWeight="Light"/>
              <TextBlock x:Name="DateText" Foreground="#8E8E93" FontSize="12" Margin="1,-2,0,0"/>
            </StackPanel>
            <StackPanel HorizontalAlignment="Right" VerticalAlignment="Center">
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Right">
                <TextBlock x:Name="BoltBig" Text="&#x26A1;" FontFamily="Segoe UI Symbol" Foreground="#FFD60A"
                           FontSize="15" VerticalAlignment="Center" Margin="0,0,4,0" Visibility="Collapsed"/>
                <TextBlock x:Name="PctBig" Foreground="White" FontSize="22" FontWeight="SemiBold"
                           VerticalAlignment="Center" Margin="0,0,8,2"/>
                <Grid Width="42" Height="20" VerticalAlignment="Center">
                  <Border BorderBrush="#99FFFFFF" BorderThickness="1.6" CornerRadius="6" Width="38" HorizontalAlignment="Left">
                    <Border x:Name="FillBig" Background="White" CornerRadius="3.5" HorizontalAlignment="Left" Margin="2" Width="20"/>
                  </Border>
                  <Border Width="3" Height="8" Background="#99FFFFFF" CornerRadius="0,1.5,1.5,0" HorizontalAlignment="Right" Margin="0,0,1,0"/>
                </Grid>
              </StackPanel>
              <TextBlock x:Name="BatStatus" Foreground="#8E8E93" FontSize="12" HorizontalAlignment="Right" Margin="0,2,2,0"/>
            </StackPanel>
          </Grid>

          <!-- Wi-Fi / CPU / memory -->
          <StackPanel x:Name="Stats" Grid.Row="1" Orientation="Horizontal" Margin="0,12,0,0">
            <Border Style="{StaticResource Chip}">
              <StackPanel Orientation="Horizontal">
                <TextBlock x:Name="NetGlyph" Style="{StaticResource Glyph}" FontSize="12" Text="&#xE701;" Margin="0,0,6,0"/>
                <TextBlock x:Name="NetText" Style="{StaticResource ChipText}" MaxWidth="150"/>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource Chip}"><TextBlock x:Name="CpuText" Style="{StaticResource ChipText}"/></Border>
            <Border Style="{StaticResource Chip}"><TextBlock x:Name="MemText" Style="{StaticResource ChipText}"/></Border>
          </StackPanel>

          <!-- now playing -->
          <Border x:Name="NowPlaying" Grid.Row="2" Background="#1C1C1E" CornerRadius="18" Padding="10" Margin="0,10,0,0" Visibility="Collapsed">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>
              <Border x:Name="ArtBig" Width="54" Height="54" CornerRadius="10" Background="#2C2C2E">
                <TextBlock x:Name="ArtBigNote" Style="{StaticResource Glyph}" FontSize="20" Foreground="#8E8E93" Text="&#xE8D6;"/>
              </Border>
              <StackPanel Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center">
                <TextBlock x:Name="NpTitle" Foreground="White" FontSize="14" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="NpArtist" Foreground="#A1A1A6" FontSize="12" TextTrimming="CharacterEllipsis"/>
                <TextBlock x:Name="NpApp" Foreground="#6E6E73" FontSize="10.5" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
            </Grid>
          </Border>

          <!-- media + volume (Tag = virtual key code) -->
          <StackPanel x:Name="MediaBar" Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,12,0,0">
            <Border Style="{StaticResource RoundBtn}" Tag="177" ToolTip="Previous track"><TextBlock Style="{StaticResource Glyph}" Text="&#xE892;"/></Border>
            <Border Style="{StaticResource RoundBtn}" Tag="179" ToolTip="Play / pause" Width="46" Height="46" CornerRadius="23"><TextBlock x:Name="PlayGlyph" Style="{StaticResource Glyph}" FontSize="17" Text="&#xE768;"/></Border>
            <Border Style="{StaticResource RoundBtn}" Tag="176" ToolTip="Next track"><TextBlock Style="{StaticResource Glyph}" Text="&#xE893;"/></Border>
            <Border Width="1" Height="22" Background="#33FFFFFF" Margin="12,0"/>
            <Border Style="{StaticResource RoundBtn}" Tag="174" ToolTip="Volume down"><TextBlock Style="{StaticResource Glyph}" Text="&#xE993;"/></Border>
            <Border Style="{StaticResource RoundBtn}" Tag="175" ToolTip="Volume up"><TextBlock Style="{StaticResource Glyph}" Text="&#xE995;"/></Border>
            <Border Style="{StaticResource RoundBtn}" Tag="173" ToolTip="Mute"><TextBlock Style="{StaticResource Glyph}" Text="&#xE74F;"/></Border>
          </StackPanel>

          <TextBlock x:Name="ListHeader" Grid.Row="4" Foreground="#8E8E93" FontSize="10.5" FontWeight="SemiBold"
                     Margin="4,16,0,6"/>
          <ScrollViewer Grid.Row="5" MaxHeight="300" VerticalScrollBarVisibility="Hidden">
            <StackPanel x:Name="WinList"/>
          </ScrollViewer>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
foreach ($n in 'Pill','Compact','Alert','AlertIcon','AlertText','AlertPct','Expanded','ActiveIcon','TabCount',
               'BoltSmall','PctSmall','FillSmall','BigTime','DateText','BoltBig','PctBig','FillBig','BatStatus',
               'MediaBar','ListHeader','WinList','ArtSmall','ArtSmallNote','Wave','Stats','NetGlyph','NetText',
               'CpuText','MemText','NowPlaying','ArtBig','ArtBigNote','NpTitle','NpArtist','NpApp','PlayGlyph') {
  $ui[$n] = $win.FindName($n)
}
$ui.Pill.Width = $Config.CompactWidth
$ui.Pill.Margin = New-Object System.Windows.Thickness 0, $Config.TopOffset, 0, 0
$ui.Expanded.Width = $Config.ExpandedWidth - 40
$win.Width = $Config.ExpandedWidth + 40

# --- helpers -----------------------------------------------------------------------
$bc = New-Object System.Windows.Media.BrushConverter
function Brush([string]$s) { $b = $bc.ConvertFromString($s); $b.Freeze(); $b }
$brClear   = Brush '#00FFFFFF'
$brHover   = Brush '#22FFFFFF'
$brActive  = Brush '#14FFFFFF'
$brWhite   = Brush '#FFFFFF'
$brGreen   = Brush '#30D158'
$brRed     = Brush '#FF453A'
$brYellow  = Brush '#FFD60A'
$brGrey    = Brush '#8E8E93'
$brCloseBg = Brush '#33FFFFFF'
$brBtn     = Brush '#1AFFFFFF'
$brBtnHov  = Brush '#3AFFFFFF'
$brArtBg   = Brush '#2C2C2E'

function Animate($el, $prop, [double]$to, [int]$ms = 380, [bool]$bounce = $true) {
  $a = New-Object System.Windows.Media.Animation.DoubleAnimation
  $a.To = $to
  $a.Duration = [TimeSpan]::FromMilliseconds($ms)
  if ($bounce) { $e = New-Object System.Windows.Media.Animation.BackEase; $e.Amplitude = 0.25 }
  else { $e = New-Object System.Windows.Media.Animation.CubicEase }
  $e.EasingMode = 'EaseOut'
  $a.EasingFunction = $e
  $el.BeginAnimation($prop, $a)
}
$WidthP   = [System.Windows.FrameworkElement]::WidthProperty
$HeightP  = [System.Windows.FrameworkElement]::HeightProperty
$OpacityP = [System.Windows.UIElement]::OpacityProperty

# Fade exactly one of the three faces (Compact / Alert / Expanded) in.
function Show-Face([string]$name) {
  foreach ($f in 'Compact','Alert','Expanded') {
    $on = ($f -eq $name)
    Animate $ui[$f] $OpacityP ($(if ($on) { 1 } else { 0 })) ($(if ($on) { 300 } else { 120 })) $false
    $ui[$f].IsHitTestVisible = $on
  }
}
function Set-PillShape([double]$w, [double]$h, [double]$radius, [int]$ms = 400, [bool]$bounce = $true) {
  $ui.Pill.CornerRadius = New-Object System.Windows.CornerRadius $radius
  Animate $ui.Pill $WidthP $w $ms $bounce
  Animate $ui.Pill $HeightP $h $ms $bounce
}

$procCache = @{}
function Get-ProcInfo([uint32]$procId) {
  if ($procCache.ContainsKey($procId)) { return $procCache[$procId] }
  $icon = $null; $name = ''
  try {
    $p = Get-Process -Id $procId -ErrorAction Stop
    $name = if ($p.Description) { $p.Description } else { $p.ProcessName }
    if ($p.Path) {
      $ico = [System.Drawing.Icon]::ExtractAssociatedIcon($p.Path)
      $icon = [System.Windows.Interop.Imaging]::CreateBitmapSourceFromHIcon(
        $ico.Handle, [System.Windows.Int32Rect]::Empty,
        [System.Windows.Media.Imaging.BitmapSizeOptions]::FromEmptyOptions())
      $icon.Freeze()
    }
  } catch {}
  $info = [pscustomobject]@{ Icon = $icon; Name = $name }
  $procCache[$procId] = $info
  $info
}

# --- state -------------------------------------------------------------------------
$script:expanded    = $false
$script:alerting    = $false
$script:hidden      = $false
$script:userHidden  = $false
$script:myHwnd      = [IntPtr]::Zero
$script:lastFg      = [IntPtr]::Zero
$script:windows     = @()
$script:listSig     = ''
$script:prevCharge  = $null
$script:lowWarned   = @{}

# --- alerts ------------------------------------------------------------------------
$alertTimer = New-Object System.Windows.Threading.DispatcherTimer
$alertTimer.Interval = [TimeSpan]::FromSeconds($Config.AlertSeconds)
$alertTimer.Add_Tick({
  $alertTimer.Stop()
  $script:alerting = $false
  if (-not $script:expanded) {
    Set-PillShape (Get-CompactWidth) 38 19 380
    Show-Face 'Compact'
  }
})

function Show-Alert([string]$text, [string]$pct, $color, [string]$icon) {
  if ($script:expanded -or $script:hidden) { return }
  $ui.AlertText.Text = $text
  $ui.AlertPct.Text = $pct
  $ui.AlertPct.Foreground = $color
  $ui.AlertIcon.Text = $icon
  $ui.AlertIcon.Foreground = $color
  $script:alerting = $true
  Set-PillShape 364 56 28 450
  Show-Face 'Alert'
  $alertTimer.Stop(); $alertTimer.Start()
}

# --- battery -----------------------------------------------------------------------
function Update-Battery {
  $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
  $hasBattery = (([int]$ps.BatteryChargeStatus) -band 128) -eq 0
  $charging = $ps.PowerLineStatus -eq 'Online'
  if (-not $hasBattery) {
    $pct = 100; $pctText = 'AC'; $status = 'Plugged in (no battery)'
  } else {
    $pct = [math]::Min(100, [math]::Round($ps.BatteryLifePercent * 100))
    $pctText = "$pct%"
    if ($charging) {
      $status = if ($pct -ge 100) { 'Fully charged' } else { 'Charging' }
    } elseif ($ps.BatteryLifeRemaining -gt 0) {
      $t = [TimeSpan]::FromSeconds($ps.BatteryLifeRemaining)
      $status = '{0}h {1}m left' -f [int][math]::Floor($t.TotalHours), $t.Minutes
    } else { $status = 'On battery' }
  }
  $fill = if ($charging) { $brGreen } elseif ($hasBattery -and $pct -le 20) { $brRed } else { $brWhite }
  $vis  = if ($charging -and $hasBattery) { 'Visible' } else { 'Collapsed' }

  $ui.PctSmall.Text = $pctText;  $ui.PctBig.Text = $pctText
  $ui.FillSmall.Background = $fill; $ui.FillBig.Background = $fill
  $ui.FillSmall.Width = [math]::Max(1.5, 16.2 * $pct / 100)
  $ui.FillBig.Width   = [math]::Max(2, 31 * $pct / 100)
  $ui.BoltSmall.Visibility = $vis; $ui.BoltBig.Visibility = $vis
  $ui.BatStatus.Text = $status

  if (-not $hasBattery) { return }
  # charger plugged / unplugged
  if ($null -ne $script:prevCharge -and $charging -ne $script:prevCharge) {
    if ($charging) { Show-Alert 'Charging' $pctText $brGreen ([string][char]0x26A1) }
    else           { Show-Alert 'On battery' $pctText $brWhite ([string][char]0x25AE) }
  }
  $script:prevCharge = $charging
  # low battery
  if ($charging) { $script:lowWarned = @{} }
  else {
    foreach ($lvl in ($Config.LowBatteryAlerts | Sort-Object)) {
      if ($pct -le $lvl -and -not $script:lowWarned.ContainsKey($lvl)) {
        foreach ($l2 in $Config.LowBatteryAlerts) { if ($l2 -ge $lvl) { $script:lowWarned[$l2] = $true } }
        Show-Alert 'Low battery' $pctText $brRed ([string][char]0x26A0)
        break
      }
    }
  }
}

# --- media buttons -----------------------------------------------------------------
foreach ($b in $ui.MediaBar.Children) {
  if ($null -eq $b.Tag) { continue }
  $b.Add_MouseEnter({ param($s, $e) $s.Background = $brBtnHov })
  $b.Add_MouseLeave({ param($s, $e) $s.Background = $brBtn })
  $b.Add_MouseLeftButtonUp({ param($s, $e) [Island.Win]::Key([byte][int]$s.Tag) })
}

# --- now playing (Windows media session: Spotify, browsers, Media Player, ...) ------
$script:playing   = $false
$script:mediaMgr  = $null
$script:trackKey  = ''
$script:artBrush  = $null
$asTask = $null
if ($Config.ShowNowPlaying) {
  try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime]
    $null = [Windows.Storage.Streams.IRandomAccessStreamWithContentType, Windows.Storage.Streams, ContentType=WindowsRuntime]
    $asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
      $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
      $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
  } catch { $Config.ShowNowPlaying = $false }
}
function Await($op, [Type]$type) {
  $task = $asTask.MakeGenericMethod($type).Invoke($null, @($op))
  if ($task.Wait(1500)) { $task.Result } else { $null }
}
function Get-MediaManager {
  if (-not $script:mediaMgr) {
    $script:mediaMgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) `
                             ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
  }
  $script:mediaMgr
}
function Get-AppLabel([string]$id) {
  if (-not $id) { return '' }
  if ($id -match '!(.+)$') { $id = $Matches[1] }
  $id = $id -replace '\.exe$', ''
  ($id -split '\.')[-1]
}
function Get-ArtBrush($props) {
  try {
    if (-not $props.Thumbnail) { return $null }
    $ras = Await ($props.Thumbnail.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
    if (-not $ras) { return $null }
    $src = [System.IO.WindowsRuntimeStreamExtensions]::AsStreamForRead($ras)
    $ms = New-Object System.IO.MemoryStream
    $src.CopyTo($ms); $src.Dispose(); $ms.Position = 0
    $bi = New-Object System.Windows.Media.Imaging.BitmapImage
    $bi.BeginInit(); $bi.CacheOption = 'OnLoad'; $bi.StreamSource = $ms; $bi.EndInit(); $bi.Freeze()
    $br = New-Object System.Windows.Media.ImageBrush $bi
    $br.Stretch = 'UniformToFill'; $br.Freeze()
    $br
  } catch { $null }
}

function Set-Art($border, $note, $brush) {
  if ($brush) { $border.Background = $brush; $note.Visibility = 'Collapsed' }
  else        { $border.Background = $brArtBg; $note.Visibility = 'Visible' }
}

function Update-Media {
  if (-not $Config.ShowNowPlaying) { return }
  $session = $null; $props = $null; $isPlaying = $false
  try {
    $mgr = Get-MediaManager
    if ($mgr) { $session = $mgr.GetCurrentSession() }
    if ($session) {
      $isPlaying = $session.GetPlaybackInfo().PlaybackStatus -eq 'Playing'
      $props = Await ($session.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    }
  } catch { $session = $null }

  $hasTrack = $props -and $props.Title
  if ($hasTrack) {
    $key = "$($session.SourceAppUserModelId)|$($props.Title)|$($props.Artist)"
    if ($key -ne $script:trackKey) {
      $script:trackKey = $key
      $script:artBrush = Get-ArtBrush $props
      Set-Art $ui.ArtBig $ui.ArtBigNote $script:artBrush
      Set-Art $ui.ArtSmall $ui.ArtSmallNote $script:artBrush
      $ui.NpTitle.Text  = $props.Title
      $ui.NpArtist.Text = if ($props.Artist) { $props.Artist } elseif ($props.AlbumTitle) { $props.AlbumTitle } else { '' }
      $ui.NpArtist.Visibility = if ($ui.NpArtist.Text) { 'Visible' } else { 'Collapsed' }
    }
    $state = if ($isPlaying) { 'Playing' } else { 'Paused' }
    $ui.NpApp.Text = "$state  $([char]0xB7)  $(Get-AppLabel $session.SourceAppUserModelId)"
  } else { $script:trackKey = '' }

  $wasVisible = $ui.NowPlaying.Visibility -eq 'Visible'
  $ui.NowPlaying.Visibility = if ($hasTrack) { 'Visible' } else { 'Collapsed' }
  $ui.PlayGlyph.Text = if ($isPlaying) { [string][char]0xE769 } else { [string][char]0xE768 }

  $nowPlaying = [bool]($hasTrack -and $isPlaying)
  if ($nowPlaying -ne $script:playing) {
    $script:playing = $nowPlaying
    $v = if ($nowPlaying) { 'Visible' } else { 'Collapsed' }
    $ui.ArtSmall.Visibility = $v; $ui.Wave.Visibility = $v
    $ui.ActiveIcon.Visibility = if ($nowPlaying) { 'Hidden' } else { 'Visible' }
    if (-not $script:expanded -and -not $script:alerting) { Set-PillShape (Get-CompactWidth) 38 19 420 }
  }
  if ($script:expanded -and ($wasVisible -ne ($ui.NowPlaying.Visibility -eq 'Visible'))) {
    Animate $ui.Pill $HeightP (Get-ExpandedHeight) 300 $false
  }
}

function Get-CompactWidth { if ($script:playing) { $Config.CompactWidth + 46 } else { $Config.CompactWidth } }

# waveform bars bounce forever; they're only visible while something plays
$durations = 0.42, 0.58, 0.36, 0.50
for ($i = 0; $i -lt $ui.Wave.Children.Count; $i++) {
  $a = New-Object System.Windows.Media.Animation.DoubleAnimation
  $a.From = 0.25; $a.To = 1.0
  $a.Duration = [TimeSpan]::FromSeconds($durations[$i])
  $a.AutoReverse = $true
  $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
  $a.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
  $ui.Wave.Children[$i].RenderTransform.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $a)
}

# --- Wi-Fi / CPU / memory ---------------------------------------------------------------
$script:netTick = 0
function Update-Network {
  $ssid = $null; $signal = $null
  try {
    foreach ($line in (netsh wlan show interfaces 2>$null)) {
      if ($line -match '^\s+SSID\s+:\s*(.+)$')   { $ssid = $Matches[1].Trim() }
      if ($line -match '^\s+Signal\s+:\s*(\d+)%') { $signal = $Matches[1] }
    }
  } catch {}
  if ($ssid) {
    $ui.NetGlyph.Text = [string][char]0xE701
    $ui.NetText.Text = if ($signal) { "$ssid  $signal%" } else { $ssid }
    $ui.NetGlyph.Foreground = $brWhite
  } elseif ([System.Net.NetworkInformation.NetworkInterface]::GetIsNetworkAvailable()) {
    $ui.NetGlyph.Text = [string][char]0xE839
    $ui.NetText.Text = 'Wired'
    $ui.NetGlyph.Foreground = $brWhite
  } else {
    $ui.NetGlyph.Text = [string][char]0xE701
    $ui.NetText.Text = 'Offline'
    $ui.NetGlyph.Foreground = $brRed
  }
}
function Update-Stats {
  if (-not $Config.ShowStats) { $ui.Stats.Visibility = 'Collapsed'; return }
  $cpu = [Island.Win]::Cpu()
  if ($script:expanded) {
    $ui.CpuText.Text = "CPU  $cpu%"
    $ui.MemText.Text = "Memory  $([Island.Win]::Mem())%"
  }
  if ($script:netTick -le 0) { Update-Network; $script:netTick = 10 }
  $script:netTick--
}

# --- window list -------------------------------------------------------------------
$onRowEnter = {
  param($s, $e)
  $s.Background = $brHover
  $s.Child.Children[2].Opacity = 1
}
$onRowLeave = {
  param($s, $e)
  $s.Background = if ($s.Tag -eq $script:lastFg) { $brActive } else { $brClear }
  $s.Child.Children[2].Opacity = 0
}
$onRowClick = {
  param($s, $e)
  $e.Handled = $true
  [Island.Win]::Activate([IntPtr]$s.Tag)
  $script:lastFg = [IntPtr]$s.Tag
  Collapse-Island
}
$onCloseEnter = { param($s, $e) $s.Background = $brCloseBg }
$onCloseLeave = { param($s, $e) $s.Background = $brClear }
$onCloseClick = {
  param($s, $e)
  $e.Handled = $true
  [Island.Win]::Close([IntPtr]$s.Tag)
}

function New-Row($w) {
  $info = Get-ProcInfo $w.Pid
  $row = New-Object System.Windows.Controls.Border
  $row.CornerRadius = New-Object System.Windows.CornerRadius 10
  $row.Padding = New-Object System.Windows.Thickness 8, 6, 6, 6
  $row.Margin  = New-Object System.Windows.Thickness 0, 1, 0, 1
  $row.Cursor  = [System.Windows.Input.Cursors]::Hand
  $row.Tag     = $w.Handle
  $row.Background = if ($w.Handle -eq $script:lastFg) { $brActive } else { $brClear }

  $g = New-Object System.Windows.Controls.Grid
  foreach ($wd in @([System.Windows.GridLength]::Auto,
                    (New-Object System.Windows.GridLength 1, 'Star'),
                    [System.Windows.GridLength]::Auto)) {
    $cd = New-Object System.Windows.Controls.ColumnDefinition; $cd.Width = $wd
    $g.ColumnDefinitions.Add($cd)
  }

  $img = New-Object System.Windows.Controls.Image
  $img.Width = 22; $img.Height = 22; $img.VerticalAlignment = 'Center'
  $img.Margin = New-Object System.Windows.Thickness 0, 0, 10, 0
  if ($info.Icon) { $img.Source = $info.Icon }
  [System.Windows.Controls.Grid]::SetColumn($img, 0)

  $sp = New-Object System.Windows.Controls.StackPanel
  $sp.VerticalAlignment = 'Center'
  $t1 = New-Object System.Windows.Controls.TextBlock
  $t1.Text = $w.Title; $t1.Foreground = $brWhite; $t1.FontSize = 12.5
  $t1.TextTrimming = 'CharacterEllipsis'
  $sp.Children.Add($t1) | Out-Null
  if ($info.Name -and $info.Name -ne $w.Title) {
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = $info.Name; $t2.Foreground = $brGrey; $t2.FontSize = 10.5
    $t2.TextTrimming = 'CharacterEllipsis'
    $sp.Children.Add($t2) | Out-Null
  }
  [System.Windows.Controls.Grid]::SetColumn($sp, 1)

  $x = New-Object System.Windows.Controls.Border
  $x.Width = 22; $x.Height = 22; $x.CornerRadius = New-Object System.Windows.CornerRadius 11
  $x.Background = $brClear; $x.Opacity = 0; $x.Tag = $w.Handle
  $x.Margin = New-Object System.Windows.Thickness 6, 0, 0, 0
  $x.ToolTip = 'Close window'
  $xt = New-Object System.Windows.Controls.TextBlock
  $xt.Text = [char]0x2715; $xt.Foreground = $brWhite; $xt.FontSize = 10
  $xt.HorizontalAlignment = 'Center'; $xt.VerticalAlignment = 'Center'
  $x.Child = $xt
  $x.Add_MouseEnter($onCloseEnter); $x.Add_MouseLeave($onCloseLeave)
  $x.Add_MouseLeftButtonUp($onCloseClick)
  [System.Windows.Controls.Grid]::SetColumn($x, 2)

  $g.Children.Add($img) | Out-Null
  $g.Children.Add($sp)  | Out-Null
  $g.Children.Add($x)   | Out-Null
  $row.Child = $g

  $row.Add_MouseEnter($onRowEnter); $row.Add_MouseLeave($onRowLeave)
  $row.Add_MouseLeftButtonUp($onRowClick)
  $row
}

function Build-List {
  $ui.WinList.Children.Clear()
  foreach ($w in $script:windows) { $ui.WinList.Children.Add((New-Row $w)) | Out-Null }
  $ui.ListHeader.Text = "OPEN WINDOWS  $([char]0xB7)  $($script:windows.Count)"
}

function Get-ExpandedHeight {
  $ui.Expanded.UpdateLayout()   # makes sure the window list is laid out before measuring
  $ui.Expanded.Measure((New-Object System.Windows.Size $Config.ExpandedWidth, ([double]::PositiveInfinity)))
  [math]::Ceiling($ui.Expanded.DesiredSize.Height)
}

function Update-Windows {
  $fg = [Island.Win]::Foreground()
  if ($fg -ne $script:myHwnd -and $fg -ne [IntPtr]::Zero) { $script:lastFg = $fg }

  $script:windows = @([Island.Win]::List([uint32]$PID))
  $ui.TabCount.Text = "$($script:windows.Count)"

  $active = $script:windows | Where-Object { $_.Handle -eq $script:lastFg } | Select-Object -First 1
  if (-not $active -and $script:windows.Count) { $active = $script:windows[0] }
  $ui.ActiveIcon.Source = if ($active) { (Get-ProcInfo $active.Pid).Icon } else { $null }

  $sig = (($script:windows | ForEach-Object { "$($_.Handle)|$($_.Title)" }) -join "`n") + "#$($script:lastFg)"
  if ($script:expanded -and $sig -ne $script:listSig) {
    $script:listSig = $sig
    Build-List
    Animate $ui.Pill $HeightP (Get-ExpandedHeight) 300 $false
  }

  # fullscreen auto-hide
  if ($Config.AutoHideFullscreen -and -not $script:expanded) {
    $sb = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $full = [Island.Win]::IsFullscreen($fg, $sb.Width, $sb.Height)
    Set-Hidden ($full -or $script:userHidden)
  }
}

function Set-Hidden([bool]$h) {
  if ($h -eq $script:hidden) { return }
  $script:hidden = $h
  if ($h) { Animate $ui.Pill $OpacityP 0 200 $false; $ui.Pill.IsHitTestVisible = $false }
  else    { Animate $ui.Pill $OpacityP 1 250 $false; $ui.Pill.IsHitTestVisible = $true }
}

function Update-Clock {
  $now = Get-Date
  $ui.BigTime.Text  = $now.ToString('h:mm')
  $ui.DateText.Text = $now.ToString('dddd, MMMM d')
}

# --- expand / collapse -------------------------------------------------------------
function Expand-Island {
  if ($script:expanded) { return }
  $alertTimer.Stop(); $script:alerting = $false
  $script:expanded = $true
  Update-Windows
  Update-Stats
  Update-Media
  $script:listSig = ''
  Build-List
  Set-PillShape $Config.ExpandedWidth (Get-ExpandedHeight) 30 420
  Show-Face 'Expanded'
}

function Collapse-Island {
  if (-not $script:expanded) { return }
  $script:expanded = $false
  Set-PillShape (Get-CompactWidth) 38 19 380
  Show-Face 'Compact'
}

$collapseTimer = New-Object System.Windows.Threading.DispatcherTimer
$collapseTimer.Interval = [TimeSpan]::FromMilliseconds($Config.CollapseDelayMs)
$collapseTimer.Add_Tick({ $collapseTimer.Stop(); Collapse-Island })
$hoverTimer = New-Object System.Windows.Threading.DispatcherTimer
$hoverTimer.Interval = [TimeSpan]::FromMilliseconds([math]::Max(1, $Config.HoverDelayMs))
$hoverTimer.Add_Tick({ $hoverTimer.Stop(); Expand-Island })
$ui.Pill.Add_MouseEnter({ $collapseTimer.Stop(); if (-not $script:expanded) { $hoverTimer.Start() } })
$ui.Pill.Add_MouseLeave({ $hoverTimer.Stop(); $collapseTimer.Start() })
$ui.Pill.Add_MouseLeftButtonUp({ if (-not $script:expanded) { $hoverTimer.Stop(); Expand-Island } })

# --- start with Windows ------------------------------------------------------------
$RunKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$RunName = 'Island'
$RunCmd  = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$PSCommandPath`""
function Get-Autostart { $null -ne (Get-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue) }
function Set-Autostart([bool]$on) {
  if ($on) { Set-ItemProperty -Path $RunKey -Name $RunName -Value $RunCmd }
  else     { Remove-ItemProperty -Path $RunKey -Name $RunName -ErrorAction SilentlyContinue }
}

# --- tray icon ---------------------------------------------------------------------
function New-TrayIcon {
  $bmp = New-Object System.Drawing.Bitmap 32, 32
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = 'AntiAlias'
  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $path.AddArc(2, 9, 14, 14, 90, 180); $path.AddArc(16, 9, 14, 14, 270, 180); $path.CloseFigure()
  $g.FillPath([System.Drawing.Brushes]::Black, $path)
  $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(200, 255, 255, 255)), 1.6
  $g.DrawPath($pen, $path)
  $g.FillEllipse((New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(48, 209, 88))), 20, 13, 6, 6)
  $g.Dispose()
  [System.Drawing.Icon]::FromHandle($bmp.GetHicon())
}

$tray = New-Object System.Windows.Forms.NotifyIcon
$tray.Icon = New-TrayIcon
$tray.Text = 'Island'
$trayMenu = New-Object System.Windows.Forms.ContextMenuStrip

$miShow = New-Object System.Windows.Forms.ToolStripMenuItem 'Show island'
$miShow.CheckOnClick = $true; $miShow.Checked = $true
$miShow.Add_Click({ $script:userHidden = -not $miShow.Checked; Set-Hidden $script:userHidden })

$miAuto = New-Object System.Windows.Forms.ToolStripMenuItem 'Start with Windows'
$miAuto.CheckOnClick = $true; $miAuto.Checked = (Get-Autostart)
$miAuto.Add_Click({ Set-Autostart $miAuto.Checked })

$miQuit = New-Object System.Windows.Forms.ToolStripMenuItem 'Quit'
$miQuit.Add_Click({ $win.Close() })

[void]$trayMenu.Items.Add($miShow)
[void]$trayMenu.Items.Add($miAuto)
[void]$trayMenu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
[void]$trayMenu.Items.Add($miQuit)
$tray.ContextMenuStrip = $trayMenu
$tray.Visible = $true

# right-click the island -> same quick options
$menu = New-Object System.Windows.Controls.ContextMenu
$quit = New-Object System.Windows.Controls.MenuItem
$quit.Header = 'Quit Island'
$quit.Add_Click({ $win.Close() })
$menu.Items.Add($quit) | Out-Null
$ui.Pill.ContextMenu = $menu

# --- placement + ticking -----------------------------------------------------------
function Place-Window {
  $win.Left = ([System.Windows.SystemParameters]::PrimaryScreenWidth - $win.Width) / 2
  $win.Top  = 0
}
$win.Add_SourceInitialized({
  $script:myHwnd = (New-Object System.Windows.Interop.WindowInteropHelper $win).Handle
  Place-Window
})

$tick = New-Object System.Windows.Threading.DispatcherTimer
$tick.Interval = [TimeSpan]::FromSeconds(1)
$tick.Add_Tick({
  try {
    Update-Clock
    Update-Battery
    Update-Windows
    try { Update-Media } catch {}
    try { Update-Stats } catch {}
    if (-not $win.Topmost) { $win.Topmost = $true }
    $wantLeft = ([System.Windows.SystemParameters]::PrimaryScreenWidth - $win.Width) / 2
    if ([math]::Abs($win.Left - $wantLeft) -gt 1) { Place-Window }   # screen size changed
  } catch {}
})

Update-Clock; Update-Battery; Update-Windows
try { Update-Media } catch {}
try { Update-Stats } catch {}
$tick.Start()
try { $win.ShowDialog() | Out-Null }
finally {
  $tray.Visible = $false
  $tray.Dispose()
  $mutex.ReleaseMutex()
}

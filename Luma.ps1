param([switch]$SelfTest, [switch]$AtLogon)
$ErrorActionPreference = 'Stop'
trap {
    $details = $_.Exception.Message
    if ($SelfTest) { Write-Error -ErrorAction Continue $details; exit 1 }
    $logPath = Join-Path $env:LOCALAPPDATA 'LumaDesktop\startup-error.log'
    try {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($logPath)) | Out-Null
        [IO.File]::WriteAllText($logPath, ($_ | Out-String))
    } catch {}
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [Windows.Forms.MessageBox]::Show("Не удалось запустить Хромосому.`n`n$details", 'Хромосома') | Out-Null
    } catch {}
    exit 1
}

$activate = $null
$instance = $null
if (-not $SelfTest) {
    $activate = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, 'Local\LumaDesktop.Activation.v2')
    $instance = [Threading.Mutex]::new($false, 'Local\LumaDesktop.Instance.v2')
    try { $ownsInstance = $instance.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $ownsInstance = $true }
    if (-not $ownsInstance) {
        if (-not $AtLogon) { $activate.Set() | Out-Null }
        $activate.Dispose()
        $instance.Dispose()
        return
    }
}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Drawing, System.Windows.Forms
Add-Type -ReferencedAssemblies 'System.Drawing','System.Windows.Forms' -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public sealed class ScreenTint : System.Windows.Forms.Form {
    public ScreenTint() {
        FormBorderStyle = System.Windows.Forms.FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = System.Windows.Forms.FormStartPosition.Manual;
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override System.Windows.Forms.CreateParams CreateParams {
        get {
            var parameters = base.CreateParams;
            parameters.ExStyle |= 0x00080000 | 0x00000020 | 0x08000000 | 0x00000080;
            return parameters;
        }
    }

    public void Apply(int gray, double opacity) {
        var bounds = System.Windows.Forms.SystemInformation.VirtualScreen;
        if (Bounds != bounds) Bounds = bounds;
        var color = System.Drawing.Color.FromArgb(gray, gray, gray);
        if (BackColor != color) BackColor = color;
        if (Opacity != opacity) Opacity = opacity;
        if (!Visible) Show();
    }
}

public static class SystemAudio {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class DeviceEnumerator { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDeviceEnumerator {
        void EnumAudioEndpoints(int flow, uint stateMask, out IntPtr collection);
        void GetDefaultAudioEndpoint(int flow, int role, out IDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDevice {
        void Activate(ref Guid id, uint context, IntPtr activationParameters, [MarshalAs(UnmanagedType.IUnknown)] out object value);
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IEndpointVolume {
        void RegisterControlChangeNotify(IntPtr callback);
        void UnregisterControlChangeNotify(IntPtr callback);
        void GetChannelCount(out uint count);
        void SetMasterVolumeLevel(float level, IntPtr context);
        void SetMasterVolumeLevelScalar(float level, IntPtr context);
        void GetMasterVolumeLevel(out float level);
        void GetMasterVolumeLevelScalar(out float level);
        void SetChannelVolumeLevel(uint channel, float level, IntPtr context);
        void SetChannelVolumeLevelScalar(uint channel, float level, IntPtr context);
        void GetChannelVolumeLevel(uint channel, out float level);
        void GetChannelVolumeLevelScalar(uint channel, out float level);
        void SetMute([MarshalAs(UnmanagedType.Bool)] bool muted, IntPtr context);
        void GetMute([MarshalAs(UnmanagedType.Bool)] out bool muted);
    }

    public static int ReadOrSet(int percent) {
        IDeviceEnumerator enumerator = null;
        IDevice device = null;
        object volumeObject = null;
        try {
            enumerator = (IDeviceEnumerator)new DeviceEnumerator();
            enumerator.GetDefaultAudioEndpoint(0, 1, out device); // eRender, eMultimedia
            Guid id = typeof(IEndpointVolume).GUID;
            device.Activate(ref id, 23, IntPtr.Zero, out volumeObject); // CLSCTX_ALL
            var volume = (IEndpointVolume)volumeObject;
            float level;
            bool muted;
            volume.GetMasterVolumeLevelScalar(out level);
            volume.GetMute(out muted);
            if (percent >= 0) {
                volume.SetMasterVolumeLevelScalar(Math.Min(100, percent) / 100f, IntPtr.Zero);
                if (muted && percent > 0) {
                    volume.SetMute(false, IntPtr.Zero);
                    muted = false;
                }
                volume.GetMasterVolumeLevelScalar(out level);
            }
            return muted ? 0 : (int)Math.Round(level * 100);
        } finally {
            if (volumeObject != null) Marshal.ReleaseComObject(volumeObject);
            if (device != null) Marshal.ReleaseComObject(device);
            if (enumerator != null) Marshal.ReleaseComObject(enumerator);
        }
    }
}

public static class LumaDesktop {
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern bool SystemParametersInfo(uint action, uint parameter, string path, uint flags);
    [DllImport("user32.dll")]
    public static extern bool DestroyIcon(IntPtr handle);

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct MonitorInfo {
        public int Size;
        public Rect Monitor, Work;
        public int Flags;
    }

    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern IntPtr GetShellWindow();
    [DllImport("user32.dll")] private static extern bool IsZoomed(IntPtr window);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr window, out Rect rect);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll")] private static extern bool GetMonitorInfo(IntPtr monitor, ref MonitorInfo info);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern int GetClassName(IntPtr window, System.Text.StringBuilder value, int max);

    public static bool IsFullscreen() {
        IntPtr window = GetForegroundWindow();
        if (window == IntPtr.Zero || window == GetShellWindow() || IsZoomed(window)) return false;
        var name = new System.Text.StringBuilder(128);
        GetClassName(window, name, name.Capacity);
        if (name.ToString() == "Progman" || name.ToString() == "WorkerW" ||
            name.ToString() == "Shell_TrayWnd" || name.ToString() == "Shell_SecondaryTrayWnd") return false;
        IntPtr monitor = MonitorFromWindow(window, 2);
        var info = new MonitorInfo { Size = Marshal.SizeOf(typeof(MonitorInfo)) };
        Rect rect;
        if (!GetWindowRect(window, out rect) || !GetMonitorInfo(monitor, ref info)) return false;
        var screen = info.Monitor;
        const int tolerance = 3;
        return Math.Abs(rect.Left - screen.Left) <= tolerance && Math.Abs(rect.Top - screen.Top) <= tolerance &&
               Math.Abs(rect.Right - screen.Right) <= tolerance && Math.Abs(rect.Bottom - screen.Bottom) <= tolerance;
    }
}
"@

[xml]$layout = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="Хромосома" ShowActivated="False" Width="380" SizeToContent="Height" WindowStyle="None" ResizeMode="NoResize"
 AllowsTransparency="True" Background="Transparent" ShowInTaskbar="False" Topmost="True"
 UseLayoutRounding="True" TextOptions.TextFormattingMode="Display" Foreground="#F4F1FF" FontFamily="Segoe UI">
 <Window.Resources>
  <Style TargetType="Button">
   <Setter Property="Foreground" Value="#F4F1FF"/>
   <Setter Property="Background" Value="#272439"/>
   <Setter Property="Padding" Value="12,8"/>
   <Setter Property="Cursor" Value="Hand"/>
   <Setter Property="Template">
    <Setter.Value>
     <ControlTemplate TargetType="Button">
      <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="10" Padding="{TemplateBinding Padding}">
       <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
      </Border>
      <ControlTemplate.Triggers>
       <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Opacity" Value="0.78"/></Trigger>
       <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Surface" Property="BorderBrush" Value="#C9AFFF"/><Setter TargetName="Surface" Property="BorderThickness" Value="1"/></Trigger>
      </ControlTemplate.Triggers>
     </ControlTemplate>
    </Setter.Value>
   </Setter>
  </Style>
 </Window.Resources>
 <StackPanel>
  <Button x:Name="Pill" Width="157" Height="36" HorizontalAlignment="Center" ToolTip="Нажми, чтобы открыть. Потяни, чтобы переместить." Background="#171423">
   <StackPanel Orientation="Horizontal">
    <Ellipse x:Name="Indicator" Width="7" Height="7" Fill="#BC9CFF" Margin="0,0,9,0"/>
    <TextBlock x:Name="PillTitle" Text="Хромосома" FontSize="11" FontWeight="SemiBold" MaxWidth="113" TextTrimming="CharacterEllipsis"/>
   </StackPanel>
  </Button>
  <Border x:Name="Panel" Margin="10,7,10,12" CornerRadius="22" Padding="19" Background="#FA151321" BorderBrush="#44375E" BorderThickness="1" Visibility="Collapsed">
    <Border.Effect><DropShadowEffect x:Name="PanelShadow" Color="Black" BlurRadius="22" ShadowDepth="3" Opacity="0.76"/></Border.Effect>
    <ScrollViewer x:Name="PanelScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <StackPanel>
    <DockPanel Margin="0,0,0,12">
     <Button x:Name="Close" DockPanel.Dock="Right" Content="×" Width="34" Padding="4" ToolTip="Свернуть панель" AutomationProperties.Name="Свернуть панель"/>
     <TextBlock Text="Хромосома" FontSize="23" FontWeight="SemiBold"/>
    </DockPanel>
    <TextBlock Text="Обои" FontWeight="SemiBold" Margin="0,0,0,8"/>
    <Border x:Name="PreviewBox" CornerRadius="12" Background="#232037" Margin="0,0,0,9" Height="104" Visibility="Collapsed"/>
    <UniformGrid Columns="4">
     <Button x:Name="Preset" Content="Сияние" Margin="0,0,3,0"/>
     <Button x:Name="GrayWallpaper" Content="Серые" Margin="2,0"/>
     <Button x:Name="BlackWallpaper" Content="Чёрные" Margin="3,0"/>
     <Button x:Name="ChooseWallpaper" Content="Свои…" Margin="4,0,0,0"/>
    </UniformGrid>
    <TextBlock x:Name="ThemeLabel" Text="Тема панели" FontWeight="SemiBold" Margin="0,14,0,7"/>
    <UniformGrid Columns="3">
     <Button x:Name="ThemeBlack" Content="Чёрная" Margin="0,0,3,0"/>
     <Button x:Name="ThemeGray" Content="Серая" Margin="3,0"/>
     <Button x:Name="ThemeViolet" Content="Фиолетовая" Margin="3,0,0,0"/>
    </UniformGrid>
    <TextBlock Text="Подсветка панели" FontWeight="SemiBold" Margin="0,17,0,7"/>
    <UniformGrid Columns="5">
     <Button x:Name="Violet" Content="Лиловая" Padding="3,8" Margin="0,0,2,0"/>
     <Button x:Name="Blue" Content="Голубая" Padding="3,8" Margin="2,0"/>
     <Button x:Name="Pink" Content="Розовая" Padding="3,8" Margin="2,0"/>
     <Button x:Name="Gray" Content="Серая" Padding="3,8" Margin="2,0"/>
     <Button x:Name="Black" Content="Чёрная" Padding="3,8" Margin="2,0,0,0"/>
    </UniformGrid>
    <Slider x:Name="Glow" Minimum="0" Maximum="1" Value="0.72" Margin="2,8,2,0" ToolTip="Яркость подсветки панели" AutomationProperties.Name="Яркость подсветки панели"/>
    <Expander x:Name="Extras" Header="Экран и быстрые действия" Foreground="#E2D8FA" Margin="0,12,0,2">
     <StackPanel Margin="0,9,0,2">
      <DockPanel>
       <TextBlock x:Name="BrightnessValue" Text="—" DockPanel.Dock="Right"/>
       <TextBlock Text="Яркость экрана"/>
      </DockPanel>
      <Slider x:Name="Brightness" Minimum="20" Maximum="100" Value="100" TickFrequency="1" IsSnapToTickEnabled="True" Margin="2,6,2,4" AutomationProperties.Name="Яркость экрана"/>
      <TextBlock x:Name="BrightnessMode" Foreground="#C0B7D5" FontSize="11" Margin="0,0,0,9"/>
      <TextBlock x:Name="ScreenTintLabel" Text="Оттенок всего экрана" FontWeight="SemiBold" Margin="0,0,0,6"/>
      <UniformGrid Columns="3">
       <Button x:Name="ScreenOriginal" Content="Обычный" Margin="0,0,3,0"/>
       <Button x:Name="ScreenGray" Content="Серый" Margin="3,0"/>
       <Button x:Name="ScreenBlack" Content="Чёрный" Margin="3,0,0,0"/>
      </UniformGrid>
      <Slider x:Name="TintStrength" Minimum="0" Maximum="45" Value="20" TickFrequency="1" IsSnapToTickEnabled="True"
       Margin="2,6,2,9" IsEnabled="False" ToolTip="Сила оттенка" AutomationProperties.Name="Сила оттенка"/>
      <CheckBox x:Name="Startup" Content="Запускать при входе в Windows" Foreground="#E2D8FA" Margin="0,3"/>
      <CheckBox x:Name="Shadows" Content="Чёрная тень панели" Foreground="#E2D8FA" IsChecked="True" Margin="0,3"/>
      <CheckBox x:Name="Clock" Content="Часы в верхней кнопке" Foreground="#E2D8FA" Margin="0,3,0,8"/>
      <UniformGrid Columns="3">
       <Button x:Name="Explorer" Content="Проводник" Margin="0,0,3,0"/>
       <Button x:Name="Calculator" Content="Калькулятор" Margin="3,0"/>
       <Button x:Name="Focus" Content="Фокус 25 мин" Margin="3,0,0,0"/>
      </UniformGrid>
      <Button x:Name="ExitApp" Content="Выйти из приложения" HorizontalAlignment="Left" Margin="0,8,0,0"/>
      <TextBlock x:Name="CodexStatus" Foreground="#C0B7D5" Margin="0,8,0,0" TextWrapping="Wrap"/>
     </StackPanel>
    </Expander>
    <Expander x:Name="Launcher" Header="Быстрый запуск Windows" Foreground="#E2D8FA" Margin="0,8,0,0">
     <StackPanel Margin="0,8,0,0">
      <TextBlock Text="Мой браузер" FontWeight="SemiBold" Margin="0,0,0,6"/>
      <DockPanel Margin="0,0,0,11">
       <Button x:Name="OpenBrowser" Content="Открыть браузер" DockPanel.Dock="Right" Margin="6,0,0,0"/>
       <ComboBox x:Name="BrowserChoice" DisplayMemberPath="Name" MinHeight="29"
        AutomationProperties.Name="Мой браузер"/>
      </DockPanel>
      <Separator Margin="0,0,0,8" Background="#52496A"/>
      <DockPanel Margin="0,0,0,8">
       <Button x:Name="AppsFolder" Content="Мои программы" DockPanel.Dock="Right" Margin="6,0,0,0"/>
       <ComboBox x:Name="LaunchCategory" MinHeight="29" AutomationProperties.Name="Категория приложений"/>
      </DockPanel>
      <Button x:Name="AddProgram" Content="+ Добавить программу" HorizontalAlignment="Left" Margin="0,0,0,8" Visibility="Collapsed"/>
      <TextBlock Text="Поиск приложений и команд" Foreground="#C0B7D5" FontSize="11" Margin="0,0,0,5"/>
      <TextBox x:Name="LaunchSearch" AutomationProperties.Name="Поиск приложений и команд" MaxLength="120"
       Background="#232037" Foreground="#F4F1FF" CaretBrush="#FFFFFF" BorderBrush="#52496A" Padding="7,5"/>
      <ListBox x:Name="LaunchResults" Margin="0,7,0,7" Height="155" Background="#242036" BorderThickness="0"
       ScrollViewer.HorizontalScrollBarVisibility="Disabled" AutomationProperties.Name="Результаты поиска">
       <ListBox.ItemContainerStyle>
        <Style TargetType="ListBoxItem">
         <Setter Property="Foreground" Value="#F4F1FF"/>
         <Setter Property="Padding" Value="1"/>
         <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
         <Setter Property="Cursor" Value="Hand"/>
        </Style>
       </ListBox.ItemContainerStyle>
       <ListBox.ItemTemplate>
        <DataTemplate>
         <DockPanel>
          <Button Tag="{Binding}" CommandParameter="Remove" Content="Убрать" DockPanel.Dock="Right" Padding="6,4"
           Margin="3,1,1,1" Visibility="{Binding RemoveVisibility, FallbackValue=Collapsed}"/>
         <Button Tag="{Binding}" AutomationProperties.Name="{Binding Name}" HorizontalContentAlignment="Left"
          Background="#272439" Padding="8,5" Margin="1">
          <StackPanel>
           <TextBlock Text="{Binding Name}" FontWeight="SemiBold"/>
           <TextBlock Text="{Binding Detail}" FontSize="11" Opacity="0.78"/>
          </StackPanel>
         </Button>
         </DockPanel>
        </DataTemplate>
       </ListBox.ItemTemplate>
      </ListBox>
      <TextBlock x:Name="LaunchStatus" Foreground="#D2C4F4" FontSize="11" TextWrapping="Wrap" Margin="0,5,0,0" Visibility="Collapsed"/>
     </StackPanel>
    </Expander>
    <TextBlock Text="Музыка" FontWeight="SemiBold" Margin="0,14,0,7"/>
    <Border x:Name="MusicSurface" Background="#242036" CornerRadius="12" Padding="12">
     <StackPanel>
      <TextBlock x:Name="Track" Text="Ничего не играет" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="Artist" Text="Открой аудиофайл или включи музыку в другом приложении" Foreground="#C0B7D5" FontSize="11" TextWrapping="Wrap" Margin="0,3,0,8"/>
      <StackPanel Orientation="Horizontal">
       <Button x:Name="Toggle" Content="▶ / Ⅱ" Width="62" IsEnabled="False" ToolTip="Пауза или воспроизведение"/>
       <Button x:Name="OpenAudio" Content="Открыть файл…" Margin="7,0,0,0"/>
       <Button x:Name="CloseAudioFile" Content="Закрыть файл" Margin="7,0,0,0" Visibility="Collapsed"/>
      </StackPanel>
      <DockPanel Margin="0,9,0,0">
       <TextBlock x:Name="VolumeValue" Text="—" DockPanel.Dock="Right" Foreground="#F4F1FF"/>
       <TextBlock Text="Громкость Windows" Foreground="#C0B7D5"/>
      </DockPanel>
      <Slider x:Name="VolumeSlider" Minimum="0" Maximum="100" TickFrequency="1" IsSnapToTickEnabled="True"
       IsMoveToPointEnabled="True" IsEnabled="False" Margin="0,5,0,0" AutomationProperties.Name="Громкость Windows"/>
      <Expander x:Name="LyricsPanel" Header="Текст песни" Foreground="#E2D8FA" Margin="0,9,0,0">
       <StackPanel Margin="0,7,0,0">
        <CheckBox x:Name="AutoLyrics" Content="Искать автоматически в LRCLIB" Foreground="#E2D8FA" Margin="0,0,0,7"/>
        <Button x:Name="FindLyrics" Content="Найти текст" HorizontalAlignment="Left" IsEnabled="False"/>
        <TextBlock x:Name="LyricsStatus" Foreground="#C0B7D5" FontSize="11" TextWrapping="Wrap" Margin="0,6,0,0"/>
        <TextBox x:Name="LyricsText" IsReadOnly="True" TextWrapping="Wrap" MaxHeight="170" VerticalScrollBarVisibility="Auto"
         Background="#151321" Foreground="#F4F1FF" BorderThickness="0" Padding="8" Margin="0,5,0,0" Visibility="Collapsed"
         AutomationProperties.Name="Текст песни"/>
       </StackPanel>
      </Expander>
     </StackPanel>
    </Border>
    <TextBlock x:Name="Status" Foreground="#D2C4F4" FontSize="11" TextWrapping="Wrap" Margin="0,8,0,0" Visibility="Collapsed"/>
   </StackPanel>
    </ScrollViewer>
  </Border>
 </StackPanel>
</Window>
"@
$reader = New-Object System.Xml.XmlNodeReader $layout
$window = [Windows.Markup.XamlReader]::Load($reader)
$ui = @{}
foreach ($name in 'Pill','PillTitle','Indicator','Panel','PanelShadow','PanelScroll','ThemeLabel','ThemeBlack','ThemeGray','ThemeViolet','MusicSurface','Close','ExitApp','PreviewBox','Preset','BlackWallpaper','GrayWallpaper','Gray','Black','Extras','Launcher','LaunchCategory','AppsFolder','AddProgram','BrowserChoice','OpenBrowser','LaunchSearch','LaunchResults','LaunchStatus','Brightness','BrightnessValue','BrightnessMode','ScreenTintLabel','ScreenOriginal','ScreenGray','ScreenBlack','TintStrength','Startup','Shadows','Clock','Explorer','Calculator','Focus','CodexStatus','ChooseWallpaper','Violet','Blue','Pink','Glow','Track','Artist','Toggle','OpenAudio','CloseAudioFile','VolumeSlider','VolumeValue','LyricsPanel','AutoLyrics','FindLyrics','LyricsStatus','LyricsText','Status') {
    $ui[$name] = $window.FindName($name)
}
$presetPath = Join-Path $PSScriptRoot 'Aurora.jpg'
$ui.Preset.IsEnabled = Test-Path -LiteralPath $presetPath
if ($ui.Preset.IsEnabled) {
    $preview = New-Object Windows.Media.Imaging.BitmapImage ([uri]$presetPath)
    $ui.PreviewBox.Background = New-Object Windows.Media.ImageBrush $preview
    $ui.PreviewBox.Background.Stretch = 'UniformToFill'
    $ui.PreviewBox.Visibility = 'Visible'
}

function Set-Status([string]$message) {
    $ui.Status.Text = $message
    $ui.Status.Visibility = 'Visible'
}

function Set-Wallpaper([string]$path) {
    $folder = $dataFolder
    [IO.Directory]::CreateDirectory($folder) | Out-Null
    $target = Join-Path $folder 'Wallpaper.bmp'
    $source = [Drawing.Image]::FromFile($path)
    try { $source.Save($target, [Drawing.Imaging.ImageFormat]::Bmp) }
    finally { $source.Dispose() }
    if (-not [LumaDesktop]::SystemParametersInfo(20, 0, $target, 3)) {
        throw 'Windows не удалось применить обои.'
    }
}

function Choose-File([string]$filter) {
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Filter = $filter
    if ($dialog.ShowDialog($window)) { return $dialog.FileName }
}

$dataFolder = Join-Path $env:LOCALAPPDATA 'LumaDesktop'
$settingsPath = Join-Path $dataFolder 'settings.json'
$codexPath = Join-Path $dataFolder 'codex-turns'
$startupPath = Join-Path ([Environment]::GetFolderPath('Startup')) 'Luma Desktop.lnk'
$script:color = '#BC9CFF'
$script:panelTheme = 'Violet'
$panelThemes = @{
    Black = @{ Panel = '#FF0B0B0D'; Music = '#19191D'; Name = 'чёрная' }
    Gray = @{ Panel = '#FF333338'; Music = '#424248'; Name = 'серая' }
    Violet = @{ Panel = '#FA151321'; Music = '#242036'; Name = 'фиолетовая' }
}
$script:focusUntil = $null
$script:positionLeft = $null
$script:positionTop = $null
$script:dragOrigin = $null
$script:dragging = $false
$script:gameMode = $false
$lifetime = [Windows.Threading.DispatcherFrame]::new()
$script:codexActive = $false
$script:brightnessDevices = @()
$script:brightnessProbed = $false
$script:loadingBrightness = $false
$script:softwareBrightness = 100
$script:screenTone = 'Original'
$script:screenSuppressed = $false
$screenOverlay = [ScreenTint]::new()

function Save-Settings {
    if ($SelfTest) { return }
    try {
        [IO.Directory]::CreateDirectory($dataFolder) | Out-Null
        $settings = @{
            Color = $script:color
            PanelTheme = $script:panelTheme
            BrowserId = $ui.BrowserChoice.SelectedItem.Id
            CustomPrograms = @($script:customPrograms | ForEach-Object { $_.Target })
            AutoLyrics = [bool]$ui.AutoLyrics.IsChecked
            SoftwareBrightness = $script:softwareBrightness
            ScreenTone = $script:screenTone
            TintStrength = $ui.TintStrength.Value
            PanelLeft = $script:positionLeft
            PanelTop = $script:positionTop
            Glow = $ui.Glow.Value
            Shadows = [bool]$ui.Shadows.IsChecked
            Clock = [bool]$ui.Clock.IsChecked
        } | ConvertTo-Json
        $temp = $settingsPath + '.tmp'
        [IO.File]::WriteAllText($temp, $settings)
        if ([IO.File]::Exists($settingsPath)) { [IO.File]::Replace($temp, $settingsPath, [NullString]::Value) }
        else { [IO.File]::Move($temp, $settingsPath) }
    } catch { Set-Status 'Не удалось сохранить настройки.' }
}

function Set-Startup([bool]$enabled) {
    if ($enabled) {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($startupPath)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $shortcut.Arguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '" -AtLogon'
        $shortcut.WorkingDirectory = $PSScriptRoot
        $shortcut.Description = 'Хромосома'
        $shortcut.Save()
    } elseif ([IO.File]::Exists($startupPath)) {
        [IO.File]::Delete($startupPath)
    }
}

function Set-SolidWallpaper([string]$name, [Drawing.Color]$color) {
    [IO.Directory]::CreateDirectory($dataFolder) | Out-Null
    $solidPath = Join-Path $dataFolder ($name + '.bmp')
    $bitmap = [Drawing.Bitmap]::new(1920, 1080)
    try {
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try { $graphics.Clear($color) } finally { $graphics.Dispose() }
        $bitmap.Save($solidPath, [Drawing.Imaging.ImageFormat]::Bmp)
    }
    finally { $bitmap.Dispose() }
    Set-Wallpaper $solidPath
}

function Get-ScreenOverlayStyle {
    $shade = 1 - $script:softwareBrightness / 100.0
    $tint = if ($script:screenTone -eq 'Original') { 0 } else { $ui.TintStrength.Value / 100.0 }
    $opacity = $shade + $tint * (1 - $shade)
    $gray = if ($script:screenTone -eq 'Gray' -and $opacity -gt 0) {
        [int](145 * $tint * (1 - $shade) / $opacity)
    } else { 0 }
    return @{ Gray = $gray; Opacity = [Math]::Min(0.82, $opacity) }
}

function Update-ScreenOverlay {
    $style = Get-ScreenOverlayStyle
    if ($script:screenSuppressed -or $style.Opacity -le 0) {
        if ($screenOverlay.Visible) { $screenOverlay.Hide() }
        return
    }
    $screenOverlay.Apply($style.Gray, $style.Opacity)
}

function Update-ScreenControls {
    $ui.BrightnessValue.Text = [string][int]$ui.Brightness.Value + '%'
    $ui.BrightnessMode.Text = if ($script:brightnessDevices.Count) { 'Подсветка дисплея' } else { 'Программное затемнение' }
    $ui.TintStrength.IsEnabled = $script:screenTone -ne 'Original'
    $label = @{ Original = 'обычный'; Gray = 'серый'; Black = 'чёрный' }
    $ui.ScreenTintLabel.Text = 'Оттенок всего экрана · ' + $label[$script:screenTone]
}

function Load-Brightness {
    if ($script:brightnessProbed) { return }
    $script:brightnessProbed = $true
    try {
        $devices = @(Get-CimInstance -Namespace 'root/WMI' -ClassName WmiMonitorBrightnessMethods -OperationTimeoutSec 2 | Where-Object Active)
        $display = Get-CimInstance -Namespace 'root/WMI' -ClassName WmiMonitorBrightness -OperationTimeoutSec 2 | Where-Object Active | Select-Object -First 1
        if ($display -and $devices.Count -and $script:softwareBrightness -eq 100) {
            $script:brightnessDevices = $devices
            $script:loadingBrightness = $true
            try { $ui.Brightness.Value = $display.CurrentBrightness }
            finally { $script:loadingBrightness = $false }
        }
    } catch {}
    Update-ScreenControls
}
function Open-SystemItem([string]$target) {
    try { Start-Process -FilePath $target }
    catch { Set-Status 'Не удалось открыть приложение.' }
}
function Get-RegisteredBrowserPaths {
    foreach ($root in 'HKCU:\Software\Clients\StartMenuInternet', 'HKLM:\Software\Clients\StartMenuInternet', 'HKLM:\Software\WOW6432Node\Clients\StartMenuInternet') {
        foreach ($browser in Get-ChildItem -LiteralPath $root -ErrorAction SilentlyContinue) {
            $key = Get-Item -LiteralPath ($browser.PSPath + '\shell\open\command') -ErrorAction SilentlyContinue
            if (-not $key) { continue }
            $command = [Environment]::ExpandEnvironmentVariables([string]$key.GetValue(''))
            if ($command -match '^\s*"(?<path>[^"]+\.exe)"' -or $command -match '^\s*(?<path>[^"]+?\.exe)(?:\s|$)') {
                $path = $Matches.path
                if ($path -match '^[a-zA-Z]:\\' -and [IO.File]::Exists($path)) { $path }
            }
        }
    }
}

function Get-BrowserChoices {
    [pscustomobject]@{ Id = 'Default'; Category = 'Браузеры'; Name = 'По умолчанию в Windows'; Detail = 'Google в браузере по умолчанию'; Keywords = 'браузер browser интернет'; Target = 'https://www.google.com/' }

    $registeredPaths = @(Get-RegisteredBrowserPaths)
    foreach ($root in 'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths', 'HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths', 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths') {
        foreach ($exe in 'firefox.exe','browser.exe') {
            $key = Get-Item -LiteralPath (Join-Path $root $exe) -ErrorAction SilentlyContinue
            if ($key) {
                $registered = [Environment]::ExpandEnvironmentVariables([string]$key.GetValue('')).Trim('"')
                if ($registered -match '^[a-zA-Z]:\\' -and [IO.File]::Exists($registered)) { $registeredPaths += $registered }
            }
        }
    }
    $installRoots = @($env:LOCALAPPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ } | Select-Object -Unique
    $supported = @(
        @{ Id = 'Yandex'; Name = 'Яндекс Браузер'; Download = 'https://browser.yandex.ru/c/browser-windows'; Pattern = '\\Yandex\\.*\\browser\.exe$'; Paths = @('Yandex\YandexBrowser\Application\browser.exe') }
        @{ Id = 'Firefox'; Name = 'Firefox'; Download = 'https://www.mozilla.org/ru/firefox/new/'; Pattern = '\\firefox\.exe$'; Paths = @('Mozilla Firefox\firefox.exe', 'Mozilla Firefox Beta\firefox.exe', 'Programs\Mozilla Firefox\firefox.exe') }
        @{ Id = 'Chrome'; Name = 'Google Chrome'; Pattern = '\\chrome\.exe$'; Paths = @('Google\Chrome\Application\chrome.exe') }
        @{ Id = 'Brave'; Name = 'Brave'; Pattern = '\\brave\.exe$'; Paths = @('BraveSoftware\Brave-Browser\Application\brave.exe') }
        @{ Id = 'Opera'; Name = 'Opera'; Pattern = '\\Opera(?:\\| Stable\\).*(?:launcher|opera)\.exe$'; Paths = @('Programs\Opera\launcher.exe','Opera\launcher.exe','Programs\Opera\opera.exe') }
        @{ Id = 'OperaGX'; Name = 'Opera GX'; Pattern = '\\Opera GX\\.*(?:launcher|opera)\.exe$'; Paths = @('Programs\Opera GX\launcher.exe','Opera GX\launcher.exe','Programs\Opera GX\opera.exe') }
        @{ Id = 'Vivaldi'; Name = 'Vivaldi'; Pattern = '\\vivaldi\.exe$'; Paths = @('Vivaldi\Application\vivaldi.exe') }
        @{ Id = 'Edge'; Name = 'Microsoft Edge'; Pattern = '\\msedge\.exe$'; Paths = @('Microsoft\Edge\Application\msedge.exe') }
    )
    foreach ($browser in $supported) {
        $path = $registeredPaths | Where-Object { $_ -match $browser.Pattern } | Select-Object -First 1
        if (-not $path) {
            $path = foreach ($root in $installRoots) {
                foreach ($relative in $browser.Paths) {
                    $candidate = Join-Path $root $relative
                    if ([IO.File]::Exists($candidate)) { $candidate }
                }
            }
            $path = $path | Select-Object -First 1
        }
        if ($path -or $browser.Download) {
            [pscustomobject]@{
                Id = $browser.Id
                Category = 'Браузеры'
                Name = if ($path) { $browser.Name } else { $browser.Name + ' (скачать)' }
                Detail = if ($path) { 'Запустить браузер' } else { 'Официальная страница загрузки' }
                NeedsInstall = -not $path
                Keywords = 'браузер browser интернет ' + $browser.Id
                Target = if ($path) { $path } else { $browser.Download }
            }
        }
    }
}

$browserChoices = @(Get-BrowserChoices)
$ui.BrowserChoice.ItemsSource = $browserChoices
$ui.BrowserChoice.SelectedIndex = 0

$systemTools = Join-Path $env:SystemRoot 'System32'
$launchEntries = $browserChoices + @(
    [pscustomobject]@{ Name = 'Проводник'; Category = 'Приложения'; Detail = 'Файлы и папки'; Keywords = 'explorer файлы'; Target = (Join-Path $env:SystemRoot 'explorer.exe') }
    [pscustomobject]@{ Name = 'Параметры Windows'; Category = 'Настройки'; Detail = 'Главная страница настроек'; Keywords = 'settings'; Target = 'ms-settings:' }
    [pscustomobject]@{ Name = 'Диспетчер задач'; Category = 'Приложения'; Detail = 'Процессы и производительность'; Keywords = 'taskmgr task manager'; Target = (Join-Path $systemTools 'Taskmgr.exe') }
    [pscustomobject]@{ Name = 'Ножницы'; Category = 'Приложения'; Detail = 'Снимки экрана'; Keywords = 'snipping screenshot скриншот'; Target = 'ms-screenclip:' }
    [pscustomobject]@{ Name = 'Калькулятор'; Category = 'Приложения'; Detail = 'Приложение Windows'; Keywords = 'calc calculator'; Target = (Join-Path $systemTools 'calc.exe') }
    [pscustomobject]@{ Name = 'Блокнот'; Category = 'Приложения'; Detail = 'Текстовый редактор'; Keywords = 'notepad текст'; Target = (Join-Path $systemTools 'notepad.exe') }
    [pscustomobject]@{ Name = 'Paint'; Category = 'Приложения'; Detail = 'Рисование и правка изображений'; Keywords = 'mspaint рисунок'; Target = (Join-Path $systemTools 'mspaint.exe') }
    [pscustomobject]@{ Name = 'Загрузки'; Category = 'Папки'; Detail = 'Открыть папку'; Keywords = 'downloads файлы'; Target = (Join-Path $env:SystemRoot 'explorer.exe'); Arguments = 'shell:Downloads' }
    [pscustomobject]@{ Name = 'Документы'; Category = 'Папки'; Detail = 'Открыть папку'; Keywords = 'documents файлы'; Target = (Join-Path $env:SystemRoot 'explorer.exe'); Arguments = 'shell:Personal' }
    [pscustomobject]@{ Name = 'Командная строка'; Category = 'Команды'; Detail = 'CMD'; Keywords = 'cmd консоль терминал'; Target = (Join-Path $systemTools 'cmd.exe'); Arguments = '/d' }
    [pscustomobject]@{ Name = 'PowerShell'; Category = 'Команды'; Detail = 'Консоль Windows'; Keywords = 'powershell терминал'; Target = (Join-Path $systemTools 'WindowsPowerShell\v1.0\powershell.exe'); Arguments = '-NoLogo -NoProfile' }
    [pscustomobject]@{ Name = 'Сетевые адреса'; Category = 'Команды'; Detail = 'CMD · ipconfig'; Keywords = 'ipconfig ip cmd сеть'; Target = (Join-Path $systemTools 'cmd.exe'); Arguments = '/d /k ipconfig' }
    [pscustomobject]@{ Name = 'Сведения о системе'; Category = 'Команды'; Detail = 'CMD · systeminfo'; Keywords = 'systeminfo cmd пк компьютер'; Target = (Join-Path $systemTools 'cmd.exe'); Arguments = '/d /k systeminfo' }
    [pscustomobject]@{ Name = 'Имя пользователя'; Category = 'Команды'; Detail = 'CMD · whoami'; Keywords = 'whoami cmd аккаунт'; Target = (Join-Path $systemTools 'cmd.exe'); Arguments = '/d /k whoami' }
    [pscustomobject]@{ Name = 'Версия Windows'; Category = 'Команды'; Detail = 'Номер версии и сборки'; Keywords = 'winver сборка'; Target = (Join-Path $systemTools 'winver.exe') }
    [pscustomobject]@{ Name = 'Панель управления'; Category = 'Настройки'; Detail = 'Классические настройки'; Keywords = 'control panel'; Target = (Join-Path $systemTools 'control.exe') }
    [pscustomobject]@{ Name = 'Экран'; Category = 'Настройки'; Detail = 'Разрешение, масштаб и яркость'; Keywords = 'display монитор'; Target = 'ms-settings:display' }
    [pscustomobject]@{ Name = 'Звук'; Category = 'Настройки'; Detail = 'Громкость, динамики и микрофон'; Keywords = 'sound аудио микрофон'; Target = 'ms-settings:sound' }
    [pscustomobject]@{ Name = 'Wi-Fi'; Category = 'Настройки'; Detail = 'Беспроводная сеть'; Keywords = 'wifi интернет сеть'; Target = 'ms-settings:network-wifi' }
    [pscustomobject]@{ Name = 'Bluetooth'; Category = 'Настройки'; Detail = 'Наушники, мыши и другие устройства'; Keywords = 'блютуз устройства'; Target = 'ms-settings:bluetooth' }
    [pscustomobject]@{ Name = 'Установленные приложения'; Category = 'Настройки'; Detail = 'Список программ Windows'; Keywords = 'apps программы'; Target = 'ms-settings:appsfeatures' }
    [pscustomobject]@{ Name = 'Обновление Windows'; Category = 'Настройки'; Detail = 'Центр обновления'; Keywords = 'update'; Target = 'ms-settings:windowsupdate' }
    [pscustomobject]@{ Name = 'Память устройства'; Category = 'Настройки'; Detail = 'Свободное место на диске'; Keywords = 'storage диск хранилище'; Target = 'ms-settings:storagesense' }
    [pscustomobject]@{ Name = 'Персонализация Windows'; Category = 'Настройки'; Detail = 'Темы и оформление системы'; Keywords = 'personalization фон обои'; Target = 'ms-settings:personalization' }
    [pscustomobject]@{ Name = 'Буфер обмена'; Category = 'Настройки'; Detail = 'Настройки истории буфера'; Keywords = 'clipboard копировать'; Target = 'ms-settings:clipboard' }
)

$script:customPrograms = @()
$ui.LaunchCategory.ItemsSource = @('Все ярлыки','Приложения','Браузеры','Папки','Настройки','Команды','Мои программы')
$ui.LaunchCategory.SelectedIndex = 0

function New-ProgramShortcut([string]$path) {
    if ($path -notmatch '^(?:[A-Za-z]:\\|\\\\)' -or [IO.Path]::GetExtension($path) -notin '.exe','.lnk') { return }
    [pscustomobject]@{
        Name = [IO.Path]::GetFileNameWithoutExtension($path)
        Detail = [IO.Path]::GetFileName($path)
        Target = $path
        Category = 'Мои программы'
        RemoveVisibility = 'Visible'
    }
}

function Update-LaunchResults {
    $category = $ui.LaunchCategory.SelectedItem
    $ui.AddProgram.Visibility = if ($category -eq 'Мои программы') { 'Visible' } else { 'Collapsed' }
    $query = $ui.LaunchSearch.Text.Trim().ToLowerInvariant().Replace('ё','е')
    $terms = @($query -split '\s+' | Where-Object { $_ })
    $matches = @(
        foreach ($entry in ($launchEntries + $script:customPrograms)) {
            if ($category -ne 'Все ярлыки' -and $entry.Category -ne $category) { continue }
            $index = ('{0} {1} {2}' -f $entry.Name,$entry.Detail,$entry.Keywords).ToLowerInvariant().Replace('ё','е')
            $found = $true
            foreach ($term in $terms) {
                if (-not $index.Contains($term)) { $found = $false; break }
            }
            if ($found) { $entry }
        }
    )
    $ui.LaunchResults.ItemsSource = $matches
    $ui.LaunchResults.SelectedIndex = if ($matches.Count) { 0 } else { -1 }
    $ui.LaunchStatus.Text = if ($category -eq 'Мои программы' -and -not $terms.Count) {
        'Папка пуста. Добавь приложение или ярлык.'
    } else { 'Ничего не найдено' }
    $ui.LaunchStatus.Visibility = if ($matches.Count) { 'Collapsed' } else { 'Visible' }
    if ($matches.Count) { $ui.LaunchResults.ScrollIntoView($matches[0]) }
}

function Start-LauncherEntry($entry) {
    if (-not $entry) { return }
    try {
        $launchOptions = @{ FilePath = $entry.Target }
        if ($entry.Arguments) { $launchOptions.ArgumentList = $entry.Arguments }
        Start-Process @launchOptions
        $ui.LaunchStatus.Visibility = 'Collapsed'
        $ui.Panel.Visibility = 'Collapsed'
    } catch {
        $ui.LaunchStatus.Text = 'Не удалось открыть «' + $entry.Name + '» на этом компьютере.'
        $ui.LaunchStatus.Visibility = 'Visible'
        $ui.LaunchStatus.BringIntoView()
    }
}

function Start-SelectedShortcut {
    Start-LauncherEntry $ui.LaunchResults.SelectedItem
}

$ui.BrowserChoice.Add_SelectionChanged({
    $ui.OpenBrowser.Content = if ($ui.BrowserChoice.SelectedItem.NeedsInstall) { 'Скачать' } else { 'Открыть браузер' }
})
$ui.OpenBrowser.Add_Click({ Start-LauncherEntry $ui.BrowserChoice.SelectedItem })
$ui.LaunchCategory.Add_SelectionChanged({ Update-LaunchResults })
$ui.AppsFolder.Add_Click({
    $ui.LaunchSearch.Clear()
    $ui.LaunchCategory.SelectedItem = 'Мои программы'
})
$ui.AddProgram.Add_Click({
    $path = Choose-File 'Программы и ярлыки|*.exe;*.lnk'
    if (-not $path -or $path -in @($script:customPrograms.Target)) { return }
    $shortcut = New-ProgramShortcut $path
    if ($shortcut) {
        $script:customPrograms += $shortcut
        $ui.LaunchSearch.Clear()
        Update-LaunchResults
        Save-Settings
    }
})
$ui.LaunchSearch.Add_TextChanged({ Update-LaunchResults })
$ui.Launcher.Add_Expanded({ $ui.LaunchSearch.Focus() | Out-Null })
$ui.LaunchSearch.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Enter') { $eventArgs.Handled = $true; Start-SelectedShortcut }
    if ($eventArgs.Key -eq 'Down' -and $ui.LaunchResults.SelectedItem) {
        $eventArgs.Handled = $true
        $ui.LaunchResults.UpdateLayout()
        $item = $ui.LaunchResults.ItemContainerGenerator.ContainerFromItem($ui.LaunchResults.SelectedItem)
        if ($item) { $item.Focus() | Out-Null }
    }
})
$ui.LaunchResults.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Enter' -and ($eventArgs.OriginalSource -as [Windows.Controls.Button]).CommandParameter -ne 'Remove') {
        $eventArgs.Handled = $true
        $focusedRow = $eventArgs.OriginalSource -as [Windows.Controls.Button]
        if ($focusedRow -and $focusedRow.Tag -and $focusedRow.CommandParameter -ne 'Remove') { Start-LauncherEntry $focusedRow.Tag }
        else { Start-SelectedShortcut }
    }
})
$ui.LaunchResults.AddHandler([Windows.Controls.Button]::ClickEvent, [Windows.RoutedEventHandler]{
    param($sender, $eventArgs)
    $row = $eventArgs.OriginalSource -as [Windows.Controls.Button]
    if ($row -and $row.Tag) {
        $eventArgs.Handled = $true
        if ($row.CommandParameter -eq 'Remove') {
            $script:customPrograms = @($script:customPrograms | Where-Object Target -ne $row.Tag.Target)
            Update-LaunchResults
            Save-Settings
        } else { Start-LauncherEntry $row.Tag }
    }
})
Update-LaunchResults
$glow = New-Object Windows.Media.Effects.DropShadowEffect
$glow.ShadowDepth = 0
$glow.BlurRadius = 12
$ui.Indicator.Effect = $glow

function Update-PanelTheme {
    $theme = $panelThemes[$script:panelTheme]
    $ui.Panel.Background = $theme.Panel
    $ui.MusicSurface.Background = $theme.Music
    $ui.LaunchResults.Background = $theme.Music
    $ui.ThemeLabel.Text = 'Тема панели · ' + $theme.Name
}

function Update-Glow {
    $brush = [Windows.Media.BrushConverter]::new().ConvertFromString($script:color)
    $ui.Indicator.Fill = $brush
    $ui.Panel.BorderBrush = $brush
    $ui.Indicator.Stroke = if ($script:color -eq '#050505') { '#77777D' } else { 'Transparent' }
    $ui.Pill.Background = if ($script:color -eq '#050505') { '#080808' } elseif ($script:color -eq '#A6A6AD') { '#26262A' } else { '#171423' }
    $ui.PanelShadow.Opacity = if ($ui.Shadows.IsChecked) { 0.76 } else { 0 }
    $glow.Color = $brush.Color
    $glow.Opacity = $ui.Glow.Value
    $ui.Indicator.Opacity = 0.35 + 0.65 * $ui.Glow.Value
}

$player = New-Object Windows.Media.MediaPlayer
$script:localTrack = $null
$script:localAudioPath = $null
$script:localPlaying = $false
$script:sessionManager = $null
$script:currentSession = $null
$script:requestOperation = $null
$script:metadataOperation = $null
$script:metadata = $null

function Convert-MediaOperation($operation, [type]$resultType) {
    $method = $script:asTask.MakeGenericMethod($resultType)
    return ,$method.Invoke($null, @($operation))
}

$script:lyricsKey = ''
$script:lyricsTitle = ''
$script:lyricsArtist = ''
$script:lyricsAttempted = $false
$script:lyricsClient = $null
$script:lyricsTask = $null
$script:lyricsCancellation = $null

function Clear-LyricsRequest {
    if ($script:lyricsCancellation) {
        $script:lyricsCancellation.Cancel()
        $script:lyricsCancellation.Dispose()
        $script:lyricsCancellation = $null
    }
    if ($script:lyricsTask -and $script:lyricsTask.Status -eq 'RanToCompletion') {
        $script:lyricsTask.Result.Dispose()
    }
    $script:lyricsTask = $null
}

function Format-Lyrics([string]$text) {
    $text = [regex]::Replace($text, '(?m)^\s*\[(?:ar|al|ti|au|by|offset|re|ve|length):[^\]]*\][ \t]*\r?$', '')
    return ([regex]::Replace($text, '(?m)(?:\[\d{1,3}:\d{2}(?:[.:]\d{1,3})?\])+', '')).Trim()
}

function Show-Lyrics([string]$text, [string]$status) {
    $ui.LyricsStatus.Text = $status
    $ui.LyricsText.Text = $text
    $ui.LyricsText.Visibility = if ($text) { 'Visible' } else { 'Collapsed' }
    $ui.LyricsText.ScrollToHome()
}

function Start-LyricsLookup {
    if (-not $script:lyricsTitle -or $script:lyricsTask) { return }
    $script:lyricsAttempted = $true
    try {
        if (-not $script:lyricsClient) {
            Add-Type -AssemblyName System.Net.Http
            $script:lyricsClient = [Net.Http.HttpClient]::new()
            $script:lyricsClient.Timeout = [TimeSpan]::FromSeconds(10)
            $script:lyricsClient.MaxResponseContentBufferSize = 1048576
            $script:lyricsClient.DefaultRequestHeaders.UserAgent.ParseAdd('Chromosome/1.0')
        }
        $query = 'track_name=' + [uri]::EscapeDataString($script:lyricsTitle)
        if ($script:lyricsArtist) { $query += '&artist_name=' + [uri]::EscapeDataString($script:lyricsArtist) }
        $script:lyricsCancellation = [Threading.CancellationTokenSource]::new()
        $script:lyricsTask = $script:lyricsClient.GetAsync(('https://lrclib.net/api/search?' + $query), $script:lyricsCancellation.Token)
        $ui.FindLyrics.IsEnabled = $false
        $ui.LyricsStatus.Text = 'Поиск в LRCLIB…'
    } catch {
        Clear-LyricsRequest
        $ui.LyricsStatus.Text = 'Не удалось начать поиск. Попробуй ещё раз.'
    }
}

function Select-LyricsMatch($rows, [string]$title, [string]$artist) {
    $matches = @($rows | Where-Object {
        ([string]$_.trackName).Trim() -eq $title -and
        (-not $artist -or ([string]$_.artistName).Trim() -eq $artist) -and
        ($_.plainLyrics -or $_.syncedLyrics) -and -not $_.instrumental
    })
    if ($matches.Count -and ($artist -or @($matches | Select-Object -ExpandProperty artistName -Unique).Count -eq 1)) {
        return $matches[0]
    }
}

function Update-Lyrics([string]$title, [string]$artist, [string]$localPath, [bool]$playing) {
    $title = $title.Trim()
    $artist = ($artist -replace '\s+-\s+Topic$', '').Trim()
    if ($localPath) {
        $artist = ''
        if ($title -match '^(?<artist>.+?)\s+-\s+(?<title>.+)$') {
            $artist = $Matches.artist.Trim()
            $title = $Matches.title.Trim()
        }
    }
    $key = "$title|$artist|$localPath"
    if ($key -ne $script:lyricsKey) {
        Clear-LyricsRequest
        $script:lyricsKey = $key
        $script:lyricsTitle = $title
        $script:lyricsArtist = $artist
        $script:lyricsAttempted = $false
        $status = if ($title) { 'Поиск отправляет название и исполнителя в LRCLIB.' } else { 'Запусти трек, чтобы найти текст.' }
        Show-Lyrics '' $status
        if ($localPath) {
            $lrcPath = [IO.Path]::ChangeExtension($localPath, '.lrc')
            try {
                if ([IO.File]::Exists($lrcPath) -and [IO.FileInfo]::new($lrcPath).Length -le 262144) {
                    $localLyrics = Format-Lyrics ([IO.File]::ReadAllText($lrcPath))
                    if ($localLyrics) { Show-Lyrics $localLyrics 'Локальный файл .lrc'; $script:lyricsAttempted = $true }
                }
            } catch {}
        }
    }

    if ($script:lyricsTask -and $script:lyricsTask.IsCompleted) {
        try {
            $response = $script:lyricsTask.GetAwaiter().GetResult()
            $response.EnsureSuccessStatusCode() | Out-Null
            $data = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
            $match = Select-LyricsMatch $data $title $artist
            if ($match) {
                $text = if ($match.plainLyrics) { [string]$match.plainLyrics } else { Format-Lyrics $match.syncedLyrics }
                Show-Lyrics $text 'Источник · LRCLIB'
            } else { Show-Lyrics '' 'Текст для этого трека не найден в LRCLIB.' }
        } catch { $ui.LyricsStatus.Text = 'LRCLIB сейчас недоступен. Попробуй ещё раз.' }
        finally { Clear-LyricsRequest }
    }
    if ($playing -and $ui.AutoLyrics.IsChecked -and -not $script:lyricsAttempted -and $title) { Start-LyricsLookup }
    $ui.FindLyrics.IsEnabled = [bool]$title -and -not $script:lyricsTask
}

$ui.FindLyrics.Add_Click({ Start-LyricsLookup })
$ui.AutoLyrics.Add_Click({ Save-Settings })

$script:syncingVolume = $false
$volumeTimer = [Windows.Threading.DispatcherTimer]::new()
$volumeTimer.Interval = [TimeSpan]::FromMilliseconds(70)

function Update-SystemVolume([int]$percent = -1) {
    if ($percent -lt 0 -and ($volumeTimer.IsEnabled -or $ui.VolumeSlider.IsMouseCaptureWithin)) { return }
    $script:syncingVolume = $true
    try {
        $level = [SystemAudio]::ReadOrSet($percent)
        if ($percent -lt 0 -or -not $ui.VolumeSlider.IsMouseCaptureWithin) { $ui.VolumeSlider.Value = $level }
        $ui.VolumeValue.Text = [string]$level + '%'
        $ui.VolumeValue.ToolTip = 'Системная громкость'
        $ui.VolumeSlider.IsEnabled = $true
    } catch {
        $ui.VolumeValue.Text = '—'
        $ui.VolumeValue.ToolTip = 'Нет доступного аудиовыхода'
        $ui.VolumeSlider.IsEnabled = $false
        if ($percent -ge 0) { Set-Status 'Не удалось изменить громкость аудиовыхода.' }
    } finally { $script:syncingVolume = $false }
}

$volumeTimer.Add_Tick({
    $volumeTimer.Stop()
    Update-SystemVolume -percent ([int]$ui.VolumeSlider.Value)
})
$ui.VolumeSlider.Add_ValueChanged({
    if ($script:syncingVolume) { return }
    $ui.VolumeValue.Text = [string][int]$ui.VolumeSlider.Value + '%'
    if (-not $volumeTimer.IsEnabled) { $volumeTimer.Start() }
})
$ui.Panel.Add_IsVisibleChanged({ if ($ui.Panel.IsVisible -and -not $SelfTest) { Update-SystemVolume } })
function Update-Music {
    $title = ''
    $artist = ''
    $playing = $false
    $canToggle = $false
    $hasLocal = [bool]$script:localTrack
    if ($hasLocal) {
        $title = $script:localTrack
        $artist = 'Аудиофайл'
        $playing = $script:localPlaying
        $canToggle = $true
    } elseif ($script:sessionManager) {
        try {
            $session = $script:sessionManager.GetCurrentSession()
            if (-not [object]::Equals($session, $script:currentSession)) {
                $script:metadata = $null
                $script:metadataOperation = $null
            }
            $script:currentSession = $session
            if ($session) {
                $info = $session.GetPlaybackInfo()
                $playing = $info.PlaybackStatus.ToString() -eq 'Playing'
                $canToggle = $info.Controls.IsPlayPauseToggleEnabled
                if ($script:metadataOperation -and $script:metadataOperation.IsCompleted) {
                    if ($script:metadataOperation.Status -eq 'RanToCompletion') {
                        $script:metadata = $script:metadataOperation.Result
                    }
                    $script:metadataOperation = $null
                }
                if (-not $script:metadataOperation) {
                    $script:metadataOperation = Convert-MediaOperation ($session.TryGetMediaPropertiesAsync()) $script:propertiesType
                }
                if ($script:metadata) {
                    $title = $script:metadata.Title
                    $artist = $script:metadata.Artist
                }

            }
        } catch {
            $script:metadataOperation = $null
        }
    }
    Update-Lyrics $title $artist $script:localAudioPath $playing
    $ui.Track.Text = if ($title) { $title } elseif ($playing) { 'Сейчас играет' } else { 'Ничего не играет' }
    $ui.Artist.Text = if ($title) { $artist } else { 'Открой аудиофайл или включи музыку в другом приложении' }
    $remaining = $null
    if ($script:focusUntil) {
        $remaining = $script:focusUntil - [datetime]::UtcNow
        if ($remaining.TotalSeconds -le 0) {
            $script:focusUntil = $null
            $remaining = $null
            Set-Status '25 минут прошло. Время передохнуть.'
            $ui.Panel.Visibility = 'Visible'
        }
    }
    $ui.Focus.Content = if ($remaining) { 'Стоп ' + $remaining.ToString('mm\:ss') } else { 'Фокус 25 мин' }
    $ui.CodexStatus.Text = if ($script:codexActive) { 'Codex печатает…' } else { '' }
    $ui.CodexStatus.Visibility = if ($script:codexActive) { 'Visible' } else { 'Collapsed' }
    $ui.PillTitle.Text = if ($script:codexActive) { 'Codex печатает…' }
        elseif ($playing -and $title) { $title }
        elseif ($remaining) { $remaining.ToString('mm\:ss') }
        elseif ($ui.Clock.IsChecked) { Get-Date -Format 'HH:mm' }
        else { 'Хромосома' }
    $ui.Toggle.Content = if ($playing) { 'Ⅱ' } else { '▶' }
    $ui.Toggle.IsEnabled = $canToggle
    $ui.CloseAudioFile.Visibility = if ($hasLocal) { 'Visible' } else { 'Collapsed' }
}

function Update-GameVisibility {
    $shouldHide = $script:gameMode -or [LumaDesktop]::IsFullscreen()
    $script:screenSuppressed = $shouldHide
    Update-ScreenOverlay
    if ($shouldHide -and $window.IsVisible) { $window.Hide() }
    if (-not $shouldHide -and -not $window.IsVisible) { $window.Show() }
}

function Show-Panel {
    if (-not $SelfTest) { Update-GameVisibility }
    if (-not $window.IsVisible) { return }
    $ui.Panel.Visibility = 'Visible'
    $window.Activate() | Out-Null
}

function New-TrayIcon {
    $bitmap = [Drawing.Bitmap]::new(32, 32)
    $canvas = [Drawing.Graphics]::FromImage($bitmap)
    try {
        $canvas.SmoothingMode = 'AntiAlias'
        $canvas.FillEllipse([Drawing.Brushes]::MidnightBlue, 1, 1, 30, 30)
        $canvas.FillEllipse([Drawing.Brushes]::Lavender, 8, 6, 18, 20)
        $canvas.FillEllipse([Drawing.Brushes]::MidnightBlue, 14, 3, 15, 17)
        $handle = $bitmap.GetHicon()
        try { return [Drawing.Icon]::FromHandle($handle).Clone() }
        finally { [LumaDesktop]::DestroyIcon($handle) | Out-Null }
    } finally {
        $canvas.Dispose()
        $bitmap.Dispose()
    }
}

$trayIcon = New-TrayIcon
$trayMenu = [Windows.Forms.ContextMenuStrip]::new()
$trayOpen = $trayMenu.Items.Add('Открыть панель')
$trayProcess = $trayMenu.Items.Add("Диспетчер задач · PID $PID")
$trayProcess.Enabled = $false
$trayDisplays = [Windows.Forms.ToolStripMenuItem]::new('Перенести на монитор')
$trayMenu.Items.Add($trayDisplays) | Out-Null
$trayReset = $trayMenu.Items.Add('Вернуть панель наверх')
$trayGame = $trayMenu.Items.Add('Игровой режим')
$trayGame.CheckOnClick = $true
$trayExit = $trayMenu.Items.Add('Выйти из приложения')
$tray = [Windows.Forms.NotifyIcon]::new()
$tray.Icon = $trayIcon
$tray.Text = 'Хромосома'
$tray.ContextMenuStrip = $trayMenu
$trayOpen.Add_Click({ Show-Panel })
$tray.Add_MouseClick({ param($sender, $eventArgs) if ($eventArgs.Button -eq 'Left') { Show-Panel } })
$trayExit.Add_Click({ $window.Close() })
$trayMenu.Add_Opening({ Update-MonitorMenu })
$trayGame.Add_Click({
    $script:gameMode = $trayGame.Checked
    Update-GameVisibility
})
$trayReset.Add_Click({
    $script:positionLeft = $null
    $script:positionTop = $null
    Apply-PanelPosition
    Save-Settings
})

function Get-DesktopScale {
    $bounds = [Windows.Forms.Screen]::PrimaryScreen.Bounds
    return [Windows.Point]::new(
        $bounds.Width / [Windows.SystemParameters]::PrimaryScreenWidth,
        $bounds.Height / [Windows.SystemParameters]::PrimaryScreenHeight
    )
}

function Get-DesktopPointer {
    $cursor = [Windows.Forms.Cursor]::Position
    $scale = Get-DesktopScale
    return [Windows.Point]::new($cursor.X / $scale.X, $cursor.Y / $scale.Y)
}

function Move-PanelWithPointer([Windows.Point]$point) {
    $window.Left = $script:dragOrigin.Left + $point.X - $script:dragOrigin.Pointer.X
    $window.Top = $script:dragOrigin.Top + $point.Y - $script:dragOrigin.Pointer.Y
}

function Complete-PanelDrag($pointer = $null) {
    if (-not $script:dragging) { $script:dragOrigin = $null; return }
    $script:positionLeft = $window.Left
    $script:positionTop = $window.Top
    if ($null -ne $pointer) {
        $area = Get-DesktopWorkArea $pointer
        $script:positionLeft = [Math]::Max($area.Left, [Math]::Min($script:positionLeft, $area.Right - $window.Width))
        $script:positionTop = [Math]::Max($area.Top, [Math]::Min($script:positionTop, $area.Bottom - 36))
    }
    $script:dragging = $false
    $script:dragOrigin = $null
    Apply-PanelPosition
    Save-Settings
}

$ui.Pill.AddHandler([Windows.UIElement]::PreviewMouseLeftButtonDownEvent, [Windows.Input.MouseButtonEventHandler]{
    $script:dragOrigin = @{ Pointer = Get-DesktopPointer; Left = $window.Left; Top = $window.Top }
}, $true)
$ui.Pill.AddHandler([Windows.UIElement]::PreviewMouseMoveEvent, [Windows.Input.MouseEventHandler]{
    param($sender, $eventArgs)
    if ($eventArgs.LeftButton -ne 'Pressed' -or -not $script:dragOrigin) { return }
    $point = Get-DesktopPointer
    if (-not $script:dragging) {
        if ([Math]::Abs($point.X - $script:dragOrigin.Pointer.X) -lt [Windows.SystemParameters]::MinimumHorizontalDragDistance -and
            [Math]::Abs($point.Y - $script:dragOrigin.Pointer.Y) -lt [Windows.SystemParameters]::MinimumVerticalDragDistance) { return }
        $script:dragging = $true
    }
    $eventArgs.Handled = $true
    Move-PanelWithPointer $point
}, $true)
$ui.Pill.AddHandler([Windows.UIElement]::PreviewMouseLeftButtonUpEvent, [Windows.Input.MouseButtonEventHandler]{
    param($sender, $eventArgs)
    if ($script:dragging) {
        $eventArgs.Handled = $true
        $point = Get-DesktopPointer
        Move-PanelWithPointer $point
        Complete-PanelDrag $point
        $ui.Pill.ReleaseMouseCapture()
    } else { $script:dragOrigin = $null }
}, $true)
$ui.Pill.Add_LostMouseCapture({ Complete-PanelDrag })
$ui.Pill.Add_Click({
    $ui.Panel.Visibility = if ($ui.Panel.Visibility -eq 'Visible') { 'Collapsed' } else { 'Visible' }
})
$window.Add_KeyDown({ param($sender, $eventArgs) if ($eventArgs.Key -eq 'Escape') { $ui.Panel.Visibility = 'Collapsed' } })
$ui.Close.Add_Click({ $ui.Panel.Visibility = 'Collapsed' })
$ui.ExitApp.Add_Click({ $window.Close() })
$ui.Startup.IsChecked = [IO.File]::Exists($startupPath)
if ($ui.Startup.IsChecked -and -not $SelfTest -and -not $AtLogon) {
    try { Set-Startup $true }
    catch { Set-Status 'Не удалось обновить ярлык автозапуска.' }
}
try {
    if (-not $SelfTest -and [IO.File]::Exists($settingsPath)) {
        $settings = Get-Content -LiteralPath $settingsPath -Raw | ConvertFrom-Json
        if ($settings.Color -in '#BC9CFF','#72DAFF','#FF91C9','#A6A6AD','#050505') { $script:color = $settings.Color }
        if ($settings.ScreenTone -in 'Original','Gray','Black') { $script:screenTone = $settings.ScreenTone }
        if ($null -ne $settings.TintStrength) { $ui.TintStrength.Value = [double]$settings.TintStrength }
        if ($null -ne $settings.SoftwareBrightness) {
            $ui.Brightness.Value = [double]$settings.SoftwareBrightness
            $script:softwareBrightness = $ui.Brightness.Value
        }
        $ui.AutoLyrics.IsChecked = [bool]$settings.AutoLyrics
        $script:customPrograms = @(
            foreach ($path in @($settings.CustomPrograms | Select-Object -Unique)) {
                if ($path -is [string]) { New-ProgramShortcut $path }
            }
        )
        Update-LaunchResults
        $selectedBrowser = $browserChoices | Where-Object Id -eq $settings.BrowserId | Select-Object -First 1
        if ($selectedBrowser) { $ui.BrowserChoice.SelectedItem = $selectedBrowser }
        if ($settings.PanelTheme -in 'Black','Gray','Violet') { $script:panelTheme = $settings.PanelTheme }
        if ($null -ne $settings.Glow) { $ui.Glow.Value = $settings.Glow }
        if ($null -ne $settings.Shadows) { $ui.Shadows.IsChecked = [bool]$settings.Shadows }
        $ui.Clock.IsChecked = [bool]$settings.Clock
        if ($null -ne $settings.PanelLeft -and $null -ne $settings.PanelTop) {
            $script:positionLeft = [double]$settings.PanelLeft
            $script:positionTop = [double]$settings.PanelTop
        }
    }
} catch {}
$ui.Startup.Add_Click({
    try {
        Set-Startup ([bool]$ui.Startup.IsChecked)
        Set-Status $(if ($ui.Startup.IsChecked) { 'Хромосома запустится при следующем входе в Windows.' } else { 'Автозапуск выключен.' })
    } catch {
        $ui.Startup.IsChecked = [IO.File]::Exists($startupPath)
        Set-Status 'Не удалось изменить автозапуск.'
    }
})
$ui.BrowserChoice.Add_SelectionChanged({ Save-Settings })
$ui.ThemeBlack.Add_Click({ $script:panelTheme = 'Black'; Update-PanelTheme; Save-Settings })
$ui.ThemeGray.Add_Click({ $script:panelTheme = 'Gray'; Update-PanelTheme; Save-Settings })
$ui.ThemeViolet.Add_Click({ $script:panelTheme = 'Violet'; Update-PanelTheme; Save-Settings })
$ui.Shadows.Add_Click({ Update-Glow; Save-Settings })
$ui.Clock.Add_Click({ Update-Music; Save-Settings })
$ui.GrayWallpaper.Add_Click({
    try { Set-SolidWallpaper 'Gray' ([Drawing.Color]::FromArgb(82, 82, 88)); Set-Status 'Серые обои применены.' }
    catch { Set-Status 'Не удалось применить серые обои.' }
})
$ui.BlackWallpaper.Add_Click({
    try { Set-SolidWallpaper 'Black' ([Drawing.Color]::Black); Set-Status 'Чёрные обои применены.' }
    catch { Set-Status 'Не удалось применить чёрные обои.' }
})
$ui.Gray.Add_Click({ $script:color = '#A6A6AD'; Update-Glow; Save-Settings })
$ui.Black.Add_Click({ $script:color = '#050505'; Update-Glow; Save-Settings })
$ui.Explorer.Add_Click({ Open-SystemItem 'explorer.exe' })
$ui.Calculator.Add_Click({ Open-SystemItem 'calc.exe' })
$ui.Focus.Add_Click({
    if ($script:focusUntil) { $script:focusUntil = $null }
    else { $script:focusUntil = [datetime]::UtcNow.AddMinutes(25) }
    Update-Music
})
$ui.Extras.Add_Expanded({ if (-not $SelfTest) { Load-Brightness } })
$ui.ScreenOriginal.Add_Click({ $script:screenTone = 'Original'; Update-ScreenControls; Update-ScreenOverlay; Save-Settings })
$ui.ScreenGray.Add_Click({ $script:screenTone = 'Gray'; Update-ScreenControls; Update-ScreenOverlay; Save-Settings })
$ui.ScreenBlack.Add_Click({ $script:screenTone = 'Black'; Update-ScreenControls; Update-ScreenOverlay; Save-Settings })
$ui.TintStrength.Add_ValueChanged({ Update-ScreenOverlay; Save-Settings })
Update-ScreenControls
$brightnessTimer = New-Object Windows.Threading.DispatcherTimer
$brightnessTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$brightnessTimer.Add_Tick({
    $brightnessTimer.Stop()
    try {
        foreach ($device in $script:brightnessDevices) {
            $result = Invoke-CimMethod -InputObject $device -MethodName WmiSetBrightness -Arguments @{
                Timeout = [uint32]0
                Brightness = [byte]$ui.Brightness.Value
            } -OperationTimeoutSec 2
            if ($result.ReturnValue -ne 0) { throw 'Brightness command failed.' }
        }
    } catch {
        $script:brightnessDevices = @()
        $script:softwareBrightness = $ui.Brightness.Value
        Update-ScreenControls
        Update-ScreenOverlay
    }
    Save-Settings
})
$ui.Brightness.Add_ValueChanged({
    if ($script:loadingBrightness) { return }
    Update-ScreenControls
    if (-not $script:brightnessDevices.Count) {
        $script:softwareBrightness = $ui.Brightness.Value
        Update-ScreenOverlay
    }
    $brightnessTimer.Stop()
    $brightnessTimer.Start()
})
$ui.Violet.Add_Click({ $script:color = '#BC9CFF'; Update-Glow; Save-Settings })
$ui.Blue.Add_Click({ $script:color = '#72DAFF'; Update-Glow; Save-Settings })
$ui.Pink.Add_Click({ $script:color = '#FF91C9'; Update-Glow; Save-Settings })
$ui.Glow.Add_ValueChanged({ Update-Glow; Save-Settings })
$ui.Preset.Add_Click({
    try { Set-Wallpaper $presetPath; Set-Status 'Обои применены.' }
    catch { Set-Status 'Не удалось применить обои.' }
})
$ui.ChooseWallpaper.Add_Click({
    try {
        $path = Choose-File 'Изображения|*.jpg;*.jpeg;*.png;*.bmp'
        if ($path) { Set-Wallpaper $path; Set-Status 'Обои применены.' }
    } catch { Set-Status 'Не удалось открыть изображение или применить обои.' }
})
$ui.OpenAudio.Add_Click({
    $path = Choose-File 'Аудио|*.mp3;*.wav;*.wma;*.m4a;*.aac;*.flac'
    if ($path) {
        $player.Close()
        $script:localAudioPath = $path
        $script:localTrack = [IO.Path]::GetFileNameWithoutExtension($path)
        $script:localPlaying = $true
        $ui.Status.Visibility = 'Collapsed'
        $player.Open([uri]$path)
        $player.Play()
        Update-Music
    }
})
$ui.CloseAudioFile.Add_Click({
    $player.Close()
    $script:localTrack = $null
    $script:localAudioPath = $null
    $script:localPlaying = $false
    Update-Music
})
$player.Add_MediaEnded({ $player.Stop(); $script:localPlaying = $false; Update-Music })
$player.Add_MediaFailed({
    $player.Close()
    $script:localTrack = $null
    $script:localAudioPath = $null
    $script:localPlaying = $false
    Set-Status 'Не удалось воспроизвести этот аудиофайл.'
    Update-Music
})
$ui.Toggle.Add_Click({
    if ($script:localTrack) {
        if ($script:localPlaying) { $player.Pause() } else { $player.Play() }
        $script:localPlaying = -not $script:localPlaying
    } elseif ($script:currentSession) {
        try { $script:currentSession.TryTogglePlayPauseAsync() | Out-Null }
        catch { Set-Status 'Управление этим плеером недоступно.' }
    }
    Update-Music
})

function Update-MonitorMenu {
    while ($trayDisplays.DropDownItems.Count) { $trayDisplays.DropDownItems[0].Dispose() }
    $index = 0
    foreach ($display in [Windows.Forms.Screen]::AllScreens) {
        $index++
        $kind = if ($display.Primary) { 'основной' } else { 'дополнительный' }
        $label = "Экран $index · $kind · $($display.Bounds.Width)×$($display.Bounds.Height)"
        $item = $trayDisplays.DropDownItems.Add($label)
        $item.Tag = $display
        $item.Add_Click({
            param($sender, $eventArgs)
            $screen = $sender.Tag.WorkingArea
            $scale = Get-DesktopScale
            $script:positionLeft = ($screen.Left + $screen.Width / 2) / $scale.X - $window.Width / 2
            $script:positionTop = $screen.Top / $scale.Y
            Apply-PanelPosition
            Save-Settings
        })
    }
}

function Get-DesktopWorkArea([Windows.Point]$point) {
    $scale = Get-DesktopScale
    $pixels = [Drawing.Point]::new([int][Math]::Round($point.X * $scale.X), [int][Math]::Round($point.Y * $scale.Y))
    $area = [Windows.Forms.Screen]::FromPoint($pixels).WorkingArea
    return [Windows.Rect]::new($area.X / $scale.X, $area.Y / $scale.Y, $area.Width / $scale.X, $area.Height / $scale.Y)
}

function Get-PanelWorkArea($left, $top) {
    if ($null -eq $left -or $null -eq $top) { return [Windows.SystemParameters]::WorkArea }
    return Get-DesktopWorkArea ([Windows.Point]::new($left + $window.Width / 2, $top + 18))
}
function Apply-PanelPosition {
    if ($script:dragging) { return }
    $screen = Get-PanelWorkArea $script:positionLeft $script:positionTop
    $ui.PanelScroll.MaxHeight = [Math]::Max(160, $screen.Height - 95)
    $left = if ($null -eq $script:positionLeft) { ($screen.Left + $screen.Right - $window.Width) / 2 } else { $script:positionLeft }
    $top = if ($null -eq $script:positionTop) { $screen.Top } else { $script:positionTop }
    $height = [Math]::Max(36, $window.ActualHeight)
    $targetLeft = [Math]::Max($screen.Left, [Math]::Min($left, $screen.Right - $window.Width))
    $targetTop = [Math]::Max($screen.Top, [Math]::Min($top, $screen.Bottom - $height))

    if ($window.Left -ne $targetLeft) { $window.Left = $targetLeft }
    if ($window.Top -ne $targetTop) { $window.Top = $targetTop }
}
$window.Add_SizeChanged({ Apply-PanelPosition })
Update-PanelTheme
Update-Glow
Apply-PanelPosition
$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(900)
$timer.Add_Tick({
    Apply-PanelPosition
    Update-GameVisibility
    if ($activate -and $activate.WaitOne(0)) {
        Show-Panel
    }
    $cutoff = [datetime]::UtcNow.AddHours(-1)
    $script:codexActive = [bool](Get-ChildItem -LiteralPath $codexPath -Filter '*.active' -File -ErrorAction SilentlyContinue |
        Where-Object LastWriteTimeUtc -gt $cutoff | Select-Object -First 1)
    if ($script:requestOperation -and $script:requestOperation.IsCompleted) {
        try { $script:sessionManager = $script:requestOperation.GetAwaiter().GetResult() } catch {}
        $script:requestOperation = $null
    }
    Update-Music
    if ($ui.Panel.IsVisible) { Update-SystemVolume }
})
$window.Add_Closed({
    Clear-LyricsRequest
    if ($script:lyricsClient) { $script:lyricsClient.Dispose() }
    $screenOverlay.Dispose()
    $tray.Visible = $false
    $tray.Dispose()
    $trayMenu.Dispose()
    $trayIcon.Dispose()
    $timer.Stop()
    $brightnessTimer.Stop()
    $volumeTimer.Stop()
    $player.Close()
    $lifetime.Continue = $false
})

try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $managerType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType=WindowsRuntime]
    $script:propertiesType = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType=WindowsRuntime]
    $script:asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $script:requestOperation = Convert-MediaOperation ($managerType::RequestAsync()) $managerType
} catch {
    $script:requestOperation = $null
}

if ($SelfTest) {
    $ui.Pill.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Visibility -ne 'Visible' -or $window.Top -ne [Windows.SystemParameters]::WorkArea.Top) { throw 'Panel state test failed.' }
    $ui.Blue.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($glow.Color.ToString() -ne '#FF72DAFF') { throw 'Color change test failed.' }
    $ui.Pill.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Visibility -ne 'Collapsed') { throw 'Panel collapse test failed.' }
    if (-not $ui.Preset.IsEnabled) { throw 'Wallpaper preview is missing.' }
    $window.Show()
    $window.UpdateLayout()
    if ($window.ActualHeight -ne 36) { throw 'Collapsed widget has an unexpected size.' }
    $ui.Pill.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $window.UpdateLayout()
    if ($window.ActualHeight -le 300) { throw 'Expanded widget did not render.' }
    if ($ui.LaunchResults.Items.Count -ne $launchEntries.Count) { throw 'Launcher catalog did not load.' }
    if ($ui.BrowserChoice.SelectedItem.Id -ne 'Default') { throw 'Default browser choice missing.' }
    $ui.LaunchSearch.Text = 'браузер'
    if ($ui.LaunchResults.Items.Count -lt $browserChoices.Count) { throw 'Browser search is missing choices.' }
    $ui.LaunchSearch.Clear()
    $ui.LaunchCategory.SelectedItem = 'Команды'
    if ($ui.LaunchResults.Items.Count -lt 3 -or @($ui.LaunchResults.Items | Where-Object Category -ne 'Команды').Count) { throw 'Category filter failed.' }
    $ui.LaunchSearch.Text = 'cmd ipconfig'
    if ($ui.LaunchResults.Items.Count -ne 1 -or $ui.LaunchResults.SelectedItem.Arguments -ne '/d /k ipconfig') { throw 'Launcher search failed.' }
    $ui.LaunchSearch.Text = 'unmatched test'
    if ($ui.LaunchResults.Items.Count -or $ui.LaunchStatus.Visibility -ne 'Visible') { throw 'Launcher empty state failed.' }
    $ui.AppsFolder.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.LaunchCategory.SelectedItem -ne 'Мои программы' -or $ui.AddProgram.Visibility -ne 'Visible') { throw 'Program folder did not open.' }
    $script:customPrograms = @(New-ProgramShortcut (Join-Path $systemTools 'notepad.exe'))
    Update-LaunchResults
    if ($ui.LaunchResults.Items.Count -ne 1 -or $ui.LaunchResults.SelectedItem.Target -ne (Join-Path $systemTools 'notepad.exe')) { throw 'Program folder did not show saved shortcut.' }
    $script:customPrograms = @()
    $ui.LaunchCategory.SelectedIndex = 0
    $buttonBrush = $ui.Preset.Background.ToString()
    $glowBeforeTheme = $glow.Color
    $ui.ThemeBlack.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Background.ToString() -ne '#FF0B0B0D') { throw 'Black panel theme failed.' }
    $ui.ThemeGray.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Background.ToString() -ne '#FF333338') { throw 'Gray panel theme failed.' }
    if ($ui.Preset.Background.ToString() -ne $buttonBrush -or $glow.Color -ne $glowBeforeTheme) { throw 'Panel theme affected buttons or glow.' }
    $ui.ThemeViolet.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Background.ToString() -ne '#FA151321') { throw 'Violet panel theme failed.' }
    $ui.Gray.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($glow.Color.ToString() -ne '#FFA6A6AD') { throw 'Gray theme test failed.' }
    $ui.Black.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($glow.Color.ToString() -ne '#FF050505') { throw 'Black theme test failed.' }
    $ui.Violet.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($glow.Color.ToString() -ne '#FFBC9CFF') { throw 'Violet theme test failed.' }
    $ui.Focus.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Focus.Content -notlike 'Стоп *') { throw 'Focus timer test failed.' }
    $script:codexActive = $true
    Update-Music
    if ($ui.PillTitle.Text -ne 'Codex печатает…') { throw 'Codex indicator test failed.' }
    $ui.Close.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if (-not $window.IsVisible -or $ui.Panel.Visibility -ne 'Collapsed') { throw 'Close button must collapse only the panel.' }
    $ui.Pill.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($ui.Panel.Visibility -ne 'Visible') { throw 'Panel did not reopen.' }
    $ui.Close.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $trayOpen.PerformClick()
    if ($ui.Panel.Visibility -ne 'Visible') { throw 'Tray menu did not reopen the panel.' }
    $screen = [Windows.SystemParameters]::WorkArea
    $script:positionLeft = $screen.Left + 15
    $script:positionTop = $screen.Top + 15
    Apply-PanelPosition
    if ($window.Left -ne ($screen.Left + 15) -or $window.Top -ne ($screen.Top + 15)) { throw 'Panel position did not update.' }
    $scale = Get-DesktopScale
    $scaleX = $scale.X
    $scaleY = $scale.Y
    foreach ($display in [Windows.Forms.Screen]::AllScreens) {
        $area = $display.WorkingArea
        $script:positionLeft = ($area.Left + $area.Width / 2) / $scaleX - $window.Width / 2
        $script:positionTop = ($area.Top + $area.Height / 2) / $scaleY - 18
        Apply-PanelPosition
        if ($window.Left -lt $area.Left / $scaleX -or $window.Left -ge $area.Right / $scaleX -or
            $window.Top -lt $area.Top / $scaleY -or $window.Top -ge $area.Bottom / $scaleY) {
            throw ('Panel was clamped to the wrong display: ' + $display.DeviceName)
        }
    }
    Update-MonitorMenu
    Update-MonitorMenu
    if ($trayDisplays.DropDownItems.Count -ne [Windows.Forms.Screen]::AllScreens.Count) { throw 'Monitor menu is incomplete.' }
    foreach ($item in $trayDisplays.DropDownItems) {
        $item.PerformClick()
        $area = $item.Tag.WorkingArea
        if ($window.Left -lt $area.Left / $scaleX -or $window.Left -ge $area.Right / $scaleX) { throw 'Monitor menu moved panel to the wrong screen.' }
    }
    $script:dragOrigin = @{ Pointer = [Windows.Point]::new(50,50); Left = $window.Left; Top = $window.Top }
    $script:dragging = $true
    $other = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $destinationX = ($other.Left + $other.Width / 2) / $scaleX - $window.Width / 2
    $destinationY = ($other.Top + $other.Height / 2) / $scaleY - 18
    Move-PanelWithPointer ([Windows.Point]::new(50 + $destinationX - $window.Left, 50 + $destinationY - $window.Top))
    Complete-PanelDrag
    if ([Math]::Abs($script:positionLeft - $destinationX) -gt 0.1 -or
        [Math]::Abs($script:positionTop - $destinationY) -gt 0.1) { throw 'Drag did not save the destination.' }
    $secondary = [Windows.Forms.Screen]::AllScreens | Where-Object { -not $_.Primary } | Select-Object -First 1
    if ($secondary) {
        $area = $secondary.WorkingArea
        $script:dragging = $true
        $pointer = [Windows.Point]::new(($area.Left + 10) / $scaleX, ($area.Top + 10) / $scaleY)
        Complete-PanelDrag $pointer
        if ($window.Left -lt $area.Left / $scaleX -or $window.Left -ge $area.Right / $scaleX -or
            $window.Top -lt $area.Top / $scaleY -or $window.Top -ge $area.Bottom / $scaleY) {
            throw 'Releasing the mouse on the secondary display did not move the panel there.'
        }
    }
    Write-Output ('Panel drag drop and tray placement passed for ' + [Windows.Forms.Screen]::AllScreens.Count + ' available display(s).')
    $trayReset.PerformClick()
    if ($null -ne $script:positionLeft -or $null -ne $script:positionTop) { throw 'Panel position reset failed.' }
    $trayGame.PerformClick()
    if ($window.IsVisible -or -not $script:gameMode) { throw 'Game mode did not hide the window.' }
    $trayGame.PerformClick()
    if ([LumaDesktop]::IsFullscreen()) { $window.Show() }
    if (-not $window.IsVisible -or $script:gameMode) { throw 'Window did not return from game mode.' }
    $ui.Brightness.Value = 60
    $style = Get-ScreenOverlayStyle
    if ($style.Gray -ne 0 -or [Math]::Abs($style.Opacity - 0.4) -gt 0.001) { throw 'Software brightness test failed.' }
    $ui.ScreenGray.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $style = Get-ScreenOverlayStyle
    if ($style.Gray -le 0 -or -not $screenOverlay.Visible) { throw 'Gray screen tint test failed.' }
    $trayGame.PerformClick()
    if ($screenOverlay.Visible) { throw 'Game mode did not hide the screen overlay.' }
    $trayGame.PerformClick()
    $ui.ScreenOriginal.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $ui.Brightness.Value = 100
    if ($screenOverlay.Visible) { throw 'Reset left the screen overlay visible.' }
    $trayExit.PerformClick()
    if ($window.IsVisible) { throw 'Exit button did not close the window.' }
    Write-Output 'Window, placement, toggle, glow, and bundled wallpaper OK.'
    try {
        if ($script:requestOperation -and $script:requestOperation.Wait(3000)) {
            $manager = $script:requestOperation.GetAwaiter().GetResult()
            $null = $manager.GetCurrentSession()
            Write-Output 'Windows media API ready.'
        } else { Write-Output 'Windows media API unavailable.' }
    } catch {
        Write-Output ('Windows media API: ' + $_.Exception.GetBaseException().Message)
    }
    return
}
if (-not $AtLogon) { $ui.Panel.Visibility = 'Visible' }
$tray.Visible = $true
$timer.Start()
try {
    Update-GameVisibility
    [Windows.Threading.Dispatcher]::PushFrame($lifetime)
}
finally {
    $activate.Dispose()
    $instance.ReleaseMutex()
    $instance.Dispose()
}

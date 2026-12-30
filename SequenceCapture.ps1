#Requires -Version 5.1
# Sequence Capture v7.10 - immediate Info Stamp reposition on crop select/reset.
[CmdletBinding()] param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Use one uniform 96-DPI design canvas. Windows scales the completed window as a
# single unit on high-DPI displays, keeping fonts, boxes, margins, and buttons proportional.
# This must be established before WinForms is loaded or any window is created.
$nativeDpiSource = 'using System; using System.Runtime.InteropServices; namespace SequenceCapture { public static class NativeDpi { [DllImport("user32.dll", SetLastError=true)] private static extern bool SetProcessDpiAwarenessContext(IntPtr value); public static bool EnableUniformScaling() { return SetProcessDpiAwarenessContext(new IntPtr(-1)); } } }'
if (-not ('SequenceCapture.NativeDpi' -as [type])) {
    Add-Type -TypeDefinition $nativeDpiSource
}
try {
    [void][SequenceCapture.NativeDpi]::EnableUniformScaling()
}
catch {
    # Do not prevent Sequence Capture from opening if DPI setup is unavailable.
}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Physical monitor geometry and capture remain independent from the DPI-virtualized UI.
Add-Type -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public static class PhysicalDisplayCapture
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DEVMODE
    {
        private const int CCHDEVICENAME = 32;
        private const int CCHFORMNAME = 32;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHDEVICENAME)] public string dmDeviceName;
        public ushort dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public uint dmFields;
        public int dmPositionX, dmPositionY;
        public uint dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = CCHFORMNAME)] public string dmFormName;
        public ushort dmLogPixels;
        public uint dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public uint dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2;
        public uint dmPanningWidth, dmPanningHeight;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
    [DllImport("user32.dll")] private static extern IntPtr GetDC(IntPtr hwnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hwnd, IntPtr dc);
    [DllImport("gdi32.dll")] private static extern bool BitBlt(IntPtr hdcDest, int xDest, int yDest, int width, int height, IntPtr hdcSrc, int xSrc, int ySrc, uint rop);
    private const int ENUM_CURRENT_SETTINGS = -1;
    private const uint SRCCOPY = 0x00CC0020;
    private const uint CAPTUREBLT = 0x40000000;

    public static Rectangle GetBounds(string deviceName)
    {
        DEVMODE mode = new DEVMODE();
        mode.dmSize = (ushort)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(deviceName, ENUM_CURRENT_SETTINGS, ref mode))
            throw new InvalidOperationException("Unable to read physical display settings for " + deviceName + ".");
        return new Rectangle(mode.dmPositionX, mode.dmPositionY, (int)mode.dmPelsWidth, (int)mode.dmPelsHeight);
    }
    public static Bitmap Capture(string deviceName)
    {
        Rectangle bounds = GetBounds(deviceName);
        Bitmap bitmap = new Bitmap(bounds.Width, bounds.Height, PixelFormat.Format24bppRgb);
        using (Graphics destination = Graphics.FromImage(bitmap))
        {
            IntPtr destinationDc = destination.GetHdc();
            IntPtr sourceDc = GetDC(IntPtr.Zero);
            try
            {
                if (!BitBlt(destinationDc, 0, 0, bounds.Width, bounds.Height, sourceDc, bounds.X, bounds.Y, SRCCOPY | CAPTUREBLT))
                    throw new InvalidOperationException("Physical screen capture failed.");
            }
            finally
            {
                ReleaseDC(IntPtr.Zero, sourceDc);
                destination.ReleaseHdc(destinationDc);
            }
        }
        return bitmap;
    }
}
'@ -ReferencedAssemblies System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Simple animated GIF writer. Each captured frame is first encoded as a normal
# GIF, then its palette and image data are assembled into a multi-frame GIF.
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;

public static class SimpleAnimatedGif
{
    private static byte[] EncodeFrame(Bitmap bitmap)
    {
        using (var stream = new MemoryStream())
        {
            bitmap.Save(stream, ImageFormat.Gif);
            return stream.ToArray();
        }
    }

    private static int FindImageSeparator(byte[] gif, int start)
    {
        for (int i = start; i < gif.Length; i++)
            if (gif[i] == 0x2C) return i;
        throw new InvalidDataException("GIF image separator was not found.");
    }

    private static int GlobalTableLength(byte packed)
    {
        if ((packed & 0x80) == 0) return 0;
        return 3 * (1 << ((packed & 0x07) + 1));
    }

    private static void WriteLoopExtension(BinaryWriter writer)
    {
        writer.Write(new byte[] {
            0x21, 0xFF, 0x0B,
            (byte)'N',(byte)'E',(byte)'T',(byte)'S',(byte)'C',(byte)'A',(byte)'P',(byte)'E',(byte)'2',(byte)'.',(byte)'0',
            0x03, 0x01, 0x00, 0x00, 0x00
        });
    }

    private static void WriteGraphicControl(BinaryWriter writer, int delayCs)
    {
        delayCs = Math.Max(1, Math.Min(65535, delayCs));
        writer.Write((byte)0x21);
        writer.Write((byte)0xF9);
        writer.Write((byte)0x04);
        writer.Write((byte)0x04); // disposal method 1, no transparency
        writer.Write((ushort)delayCs);
        writer.Write((byte)0x00);
        writer.Write((byte)0x00);
    }

    public static void Save(IList<Bitmap> frames, string fileName, int delayMs)
    {
        if (frames == null || frames.Count == 0)
            throw new ArgumentException("At least one frame is required.");

        int delayCs = Math.Max(1, delayMs / 10);
        byte[] first = EncodeFrame(frames[0]);
        int firstGctLength = GlobalTableLength(first[10]);
        int firstDataStart = 13 + firstGctLength;

        using (var file = File.Create(fileName))
        using (var writer = new BinaryWriter(file))
        {
            writer.Write(first, 0, 13 + firstGctLength);
            WriteLoopExtension(writer);

            foreach (Bitmap frame in frames)
            {
                byte[] gif = EncodeFrame(frame);
                int gctLength = GlobalTableLength(gif[10]);
                int imageAt = FindImageSeparator(gif, 13 + gctLength);

                WriteGraphicControl(writer, delayCs);
                writer.Write((byte)0x2C);

                // Copy image descriptor and force a local color table.
                byte[] descriptor = new byte[9];
                Buffer.BlockCopy(gif, imageAt + 1, descriptor, 0, 9);
                descriptor[8] = (byte)((descriptor[8] & 0x78) | 0x80 | (gif[10] & 0x07));
                writer.Write(descriptor);

                // Use this frame's own palette to preserve colors.
                writer.Write(gif, 13, gctLength);

                // Copy LZW minimum code size and all data sub-blocks.
                int p = imageAt + 10;
                writer.Write(gif[p++]);
                while (p < gif.Length)
                {
                    byte size = gif[p++];
                    writer.Write(size);
                    if (size == 0) break;
                    writer.Write(gif, p, size);
                    p += size;
                }
            }

            writer.Write((byte)0x3B);
        }
    }
}
'@ -ReferencedAssemblies System.Drawing

$screen = [Windows.Forms.Screen]::PrimaryScreen
$script:selectedScreen = $screen
$aspect = $script:selectedScreen.Bounds.Width / $script:selectedScreen.Bounds.Height
$clientWidth = 960
$previewWidth = $clientWidth - 54
$previewHeight = 320
$clientHeight = $previewHeight + 575
$form = New-Object Windows.Forms.Form
$form.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None

# Use the icon embedded in the compiled EXE for the title bar and taskbar.
# Keep the Icon object alive for the entire form lifetime.
$script:SequenceCaptureRuntimeIcon = $null
try {
    $processPath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if (Test-Path -LiteralPath $processPath) {
        $script:SequenceCaptureRuntimeIcon = [System.Drawing.Icon]::ExtractAssociatedIcon($processPath)
        if ($script:SequenceCaptureRuntimeIcon) {
            $form.Icon = $script:SequenceCaptureRuntimeIcon
            $form.ShowIcon = $true
            $form.ShowInTaskbar = $true
        }
    }
}
catch {
    # An icon failure must never prevent Sequence Capture from starting.
}
$form.Text = 'Sequence Capture'
$form.StartPosition = 'CenterScreen'
$form.ClientSize = New-Object Drawing.Size($clientWidth,$clientHeight)
$form.MinimumSize = New-Object Drawing.Size(($clientWidth+16),($clientHeight+39))
$form.Font = New-Object Drawing.Font('Segoe UI',9)
$form.BackColor = [Drawing.Color]::FromArgb(246,247,248)

$title = New-Object Windows.Forms.Label
$title.Text = 'Sequence Capture'
$title.Font = New-Object Drawing.Font('Segoe UI Semibold',19)
$title.AutoSize = $true
$title.Location = '27,20'
$form.Controls.Add($title)

$sub = New-Object Windows.Forms.Label
$sub.Text = "Selected monitor will appear here   |   Output: $(Get-Location)"
$sub.AutoSize = $false
$sub.Size = New-Object Drawing.Size(($clientWidth-54),24)
$sub.Anchor = 'Top,Left,Right'
$sub.ForeColor = 'DimGray'
$sub.Location = '30,61'
$form.Controls.Add($sub)

$monitorLabel = New-Object Windows.Forms.Label
$monitorLabel.Text = 'Capture source'
$monitorLabel.Location = New-Object Drawing.Point(27,88)
$monitorLabel.AutoSize = $true
$form.Controls.Add($monitorLabel)

$monitorSelect = New-Object Windows.Forms.ComboBox
$monitorSelect.DropDownStyle = 'DropDownList'
$monitorSelect.Location = New-Object Drawing.Point(125,82)
$monitorSelect.Size = New-Object Drawing.Size(430,28)
$monitorSelect.Anchor = 'Top,Left'
$form.Controls.Add($monitorSelect)

$refreshMonitor = New-Object Windows.Forms.Button
$refreshMonitor.Text = 'Refresh Preview'
$refreshMonitor.Location = New-Object Drawing.Point(565,81)
$refreshMonitor.Size = New-Object Drawing.Size(120,30)
$refreshMonitor.Anchor = 'Top,Left'
$form.Controls.Add($refreshMonitor)

$script:monitorMap = @()
$script:updatingMonitorList = $false

# Display-only capture source.
$script:captureSourceMap = @()
$script:selectedCaptureSource = $null

# Rectangle-crop state is stored in original captured-image pixels.
$script:cropRectangle = $null
$script:cropDragStart = $null
$script:cropDragCurrent = $null
$script:cropDragging = $false
# Predeclare crop UI references for StrictMode. The controls are created later.
$cropInfo = $null
$resetCrop = $null

function Get-FullCaptureSourceFrame {
    $selectedMonitor = Get-SelectedMonitor
    return [PhysicalDisplayCapture]::Capture($selectedMonitor.DeviceName)
}
function Get-CaptureSourceFrame {
    $full = Get-FullCaptureSourceFrame
    if (-not $script:cropRectangle) { return $full }
    try {
        $r = $script:cropRectangle
        $safe = [Drawing.Rectangle]::Intersect(
            (New-Object Drawing.Rectangle(0,0,$full.Width,$full.Height)),
            $r
        )
        if ($safe.Width -lt 2 -or $safe.Height -lt 2) { return $full }
        $cropped = $full.Clone($safe,$full.PixelFormat)
        $full.Dispose()
        return $cropped
    }
    catch {
        $full.Dispose()
        throw
    }
}
function Get-PhysicalMonitorBounds {
    param([Windows.Forms.Screen]$Monitor)
    return [PhysicalDisplayCapture]::GetBounds($Monitor.DeviceName)
}
function Get-SelectedMonitor {
    if ($script:selectedScreen -is [Windows.Forms.Screen]) {
        return $script:selectedScreen
    }

    $script:selectedScreen = [Windows.Forms.Screen]::PrimaryScreen
    return $script:selectedScreen
}
function Get-MonitorDescription {
    param([Windows.Forms.Screen]$Monitor,[int]$Index)
    $primaryText = if ($Monitor.Primary) { ' - Primary' } else { '' }
    $physical = Get-PhysicalMonitorBounds -Monitor $Monitor
    'Display {0} - {1}x{2}{3}' -f ($Index+1),$physical.Width,$physical.Height,$primaryText
}

function Update-MonitorMetadata {
    $selectedMonitor = Get-SelectedMonitor
    if (-not $selectedMonitor) { return }
    $b = Get-PhysicalMonitorBounds -Monitor $selectedMonitor
    $sub.Text = 'Selected: {0}x{1} at X:{2} Y:{3}   |   Output: {4}' -f $b.Width,$b.Height,$b.X,$b.Y,(Get-Location)
}

function Update-MonitorPreview {
    if (-not $preview -or -not $script:selectedCaptureSource) { return }
    try {
        $bmp = Get-FullCaptureSourceFrame
        if (Test-InfoStampEnabled) { Add-SimulatedInfoStamp -Bitmap $bmp -Bounds $script:cropRectangle }
        $old = $preview.Image
        $preview.Image = $bmp
        if ($old) { $old.Dispose() }
        Update-MonitorMetadata
    }
    catch {
        if ($activityLog) { Write-ActivityLog ('Preview failed: {0}' -f $_.Exception.Message) }
    }
}

function Refresh-MonitorList {
    $preferredDevice = if ($script:selectedScreen) { $script:selectedScreen.DeviceName } else { $null }
    $script:updatingMonitorList = $true
    try {
        $monitorSelect.Items.Clear()
        $script:captureSourceMap = @()
        $screens = @([Windows.Forms.Screen]::AllScreens | ForEach-Object { $_ })
        for ($i=0; $i -lt $screens.Count; $i++) {
            $s = $screens[$i]
            $label = Get-MonitorDescription -Monitor $s -Index $i
            $script:captureSourceMap += [pscustomobject]@{ Kind='Display'; Name=$label; Screen=$s }
            [void]$monitorSelect.Items.Add($label)
        }
        if ($screens.Count -eq 0) { return }
        $selectedIndex = -1
        if ($preferredDevice) {
            for ($i=0; $i -lt $screens.Count; $i++) { if ($screens[$i].DeviceName -eq $preferredDevice) { $selectedIndex=$i; break } }
        }
        if ($selectedIndex -lt 0) {
            for ($i=0; $i -lt $screens.Count; $i++) { if ($screens[$i].Primary) { $selectedIndex=$i; break } }
        }
        if ($selectedIndex -lt 0) { $selectedIndex=0 }
        $monitorSelect.SelectedIndex=$selectedIndex
        $script:selectedScreen=$screens[$selectedIndex]
        $script:selectedCaptureSource=$script:captureSourceMap[$selectedIndex]
    }
    finally { $script:updatingMonitorList=$false }
    Update-MonitorPreview
}

$preview = New-Object Windows.Forms.PictureBox
$preview.Location = '13,126'
$preview.Size = New-Object Drawing.Size($previewWidth,$previewHeight)
$preview.Anchor = 'Top,Left,Right'
$preview.BackColor = [Drawing.Color]::FromArgb(34,39,42)
$preview.BorderStyle = 'FixedSingle'
$preview.SizeMode = 'Zoom'
$form.Controls.Add($preview)

# Convert the displayed Zoom image area to preview-client coordinates.
function Get-PreviewImageDisplayRectangle {
    if (-not $preview.Image -or $preview.ClientSize.Width -le 0 -or $preview.ClientSize.Height -le 0) {
        return [Drawing.Rectangle]::Empty
    }
    $imageAspect = $preview.Image.Width / [double]$preview.Image.Height
    $boxAspect = $preview.ClientSize.Width / [double]$preview.ClientSize.Height
    if ($imageAspect -gt $boxAspect) {
        $w = $preview.ClientSize.Width
        $h = [int][Math]::Round($w / $imageAspect)
        $x = 0
        $y = [int][Math]::Floor(($preview.ClientSize.Height - $h) / 2)
    }
    else {
        $h = $preview.ClientSize.Height
        $w = [int][Math]::Round($h * $imageAspect)
        $x = [int][Math]::Floor(($preview.ClientSize.Width - $w) / 2)
        $y = 0
    }
    return New-Object Drawing.Rectangle($x,$y,$w,$h)
}
function Convert-PreviewPointToImagePoint {
    param([Drawing.Point]$Point)
    $display = Get-PreviewImageDisplayRectangle
    if ($display.IsEmpty -or -not $preview.Image) { return $null }
    $px = [Math]::Max($display.Left,[Math]::Min($display.Right-1,$Point.X))
    $py = [Math]::Max($display.Top,[Math]::Min($display.Bottom-1,$Point.Y))
    $ix = [int][Math]::Floor((($px-$display.Left) / [double]$display.Width) * $preview.Image.Width)
    $iy = [int][Math]::Floor((($py-$display.Top) / [double]$display.Height) * $preview.Image.Height)
    return New-Object Drawing.Point(
        [Math]::Max(0,[Math]::Min($preview.Image.Width-1,$ix)),
        [Math]::Max(0,[Math]::Min($preview.Image.Height-1,$iy))
    )
}
function Get-NormalizedRectangle {
    param([Drawing.Point]$A,[Drawing.Point]$B)
    $x=[Math]::Min($A.X,$B.X); $y=[Math]::Min($A.Y,$B.Y)
    $w=[Math]::Abs($B.X-$A.X)+1; $h=[Math]::Abs($B.Y-$A.Y)+1
    return New-Object Drawing.Rectangle($x,$y,$w,$h)
}
function Update-CropUi {
    if ($script:cropRectangle) {
        $r=$script:cropRectangle
        $cropInfo.Text='Crop: X {0}  Y {1}  {2} x {3}' -f $r.X,$r.Y,$r.Width,$r.Height
        $resetCrop.Enabled = -not $script:recording
    }
    else {
        $cropInfo.Text='Crop: Full monitor  |  Drag on preview to select'
        $resetCrop.Enabled = $false
    }

    # Crop bounds are part of the Info Stamp preview coordinate system.
    # Refresh immediately so selecting/resetting a crop repositions the stamp.
    if ($preview -and $preview.Image -and -not $script:recording) {
        Update-MonitorPreview
    }
    else {
        $preview.Invalidate()
    }
}
function Reset-CropSelection {
    $script:cropRectangle=$null
    $script:cropDragStart=$null
    $script:cropDragCurrent=$null
    $script:cropDragging=$false
    if ($null -ne $cropInfo -and $null -ne $resetCrop) { Update-CropUi }
}
$preview.Cursor=[Windows.Forms.Cursors]::Cross
$preview.Add_MouseDown({
    param($sender,$e)
    if ($script:recording -or $e.Button -ne [Windows.Forms.MouseButtons]::Left -or -not $preview.Image) { return }
    $display=Get-PreviewImageDisplayRectangle
    if (-not $display.Contains($e.Location)) { return }
    $p=Convert-PreviewPointToImagePoint -Point $e.Location
    if (-not $p) { return }
    $script:cropDragging=$true
    $script:cropDragStart=$p
    $script:cropDragCurrent=$p
    $preview.Capture=$true
    $preview.Invalidate()
})
$preview.Add_MouseMove({
    param($sender,$e)
    if (-not $script:cropDragging) { return }
    $p=Convert-PreviewPointToImagePoint -Point $e.Location
    if ($p) { $script:cropDragCurrent=$p; $preview.Invalidate() }
})
$preview.Add_MouseUp({
    param($sender,$e)
    if (-not $script:cropDragging) { return }
    $script:cropDragging=$false
    $preview.Capture=$false
    $p=Convert-PreviewPointToImagePoint -Point $e.Location
    if ($p) { $script:cropDragCurrent=$p }
    $r=Get-NormalizedRectangle -A $script:cropDragStart -B $script:cropDragCurrent
    if ($r.Width -ge 4 -and $r.Height -ge 4) {
        $script:cropRectangle=$r
        Write-ActivityLog ('Crop selected: X {0}, Y {1}, {2} x {3}' -f $r.X,$r.Y,$r.Width,$r.Height)
    }
    else { $script:cropRectangle=$null }
    Update-CropUi
})
$preview.Add_Paint({
    param($sender,$e)
    if (-not $preview.Image) { return }
    $r = if ($script:cropDragging -and $script:cropDragStart -and $script:cropDragCurrent) {
        Get-NormalizedRectangle -A $script:cropDragStart -B $script:cropDragCurrent
    } else { $script:cropRectangle }
    if (-not $r) { return }
    $display=Get-PreviewImageDisplayRectangle
    $sx=$display.Width/[double]$preview.Image.Width
    $sy=$display.Height/[double]$preview.Image.Height
    $draw=New-Object Drawing.Rectangle(
        [int][Math]::Round($display.Left+($r.X*$sx)),
        [int][Math]::Round($display.Top+($r.Y*$sy)),
        [Math]::Max(1,[int][Math]::Round($r.Width*$sx)),
        [Math]::Max(1,[int][Math]::Round($r.Height*$sy))
    )
    $shade=New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(80,0,0,0))
    $pen=New-Object Drawing.Pen([Drawing.Color]::FromArgb(0,174,239),2)
    try {
        $e.Graphics.FillRectangle($shade,$display)
        $e.Graphics.DrawImage($preview.Image,$draw,$r,[Drawing.GraphicsUnit]::Pixel)
        $e.Graphics.DrawRectangle($pen,$draw)
    }
    finally { $pen.Dispose(); $shade.Dispose() }
})

$actionTop = 108 + $previewHeight
$controlsTop = $actionTop + 56
$fpsLabel = New-Object Windows.Forms.Label
$fpsLabel.Text = 'Frame rate'
$fpsLabel.Location = New-Object Drawing.Point(27,$controlsTop)
$fpsLabel.AutoSize = $true
$form.Controls.Add($fpsLabel)

$fps = New-Object Windows.Forms.ComboBox
$fps.DropDownStyle = 'DropDownList'
$fps.Location = New-Object Drawing.Point(27,($controlsTop+24))
$fps.Size = '130,28'
[void]$fps.Items.AddRange(@('0.5 FPS','1 FPS','2 FPS','5 FPS'))
$fps.SelectedItem = '1 FPS'
$form.Controls.Add($fps)

$limitLabel = New-Object Windows.Forms.Label
$limitLabel.Text = 'Clip length'
$limitLabel.Location = New-Object Drawing.Point(180,$controlsTop)
$limitLabel.AutoSize = $true
$form.Controls.Add($limitLabel)

$limit = New-Object Windows.Forms.ComboBox
$limit.DropDownStyle = 'DropDownList'
$limit.Location = New-Object Drawing.Point(180,($controlsTop+24))
$limit.Size = '140,28'
[void]$limit.Items.AddRange(@('10 seconds','15 seconds','30 seconds','60 seconds','2 minutes','5 minutes'))
$limit.SelectedItem = '60 seconds'
$form.Controls.Add($limit)

$clipsLabel = New-Object Windows.Forms.Label
$clipsLabel.Text = 'Number of clips'
$clipsLabel.Location = New-Object Drawing.Point(345,$controlsTop)
$clipsLabel.AutoSize = $true
$form.Controls.Add($clipsLabel)

$clips = New-Object Windows.Forms.NumericUpDown
$clips.Location = New-Object Drawing.Point(345,($controlsTop+24))
$clips.Size = '110,28'
$clips.Minimum = 1
$clips.Maximum = 999
$clips.Value = 1
$form.Controls.Add($clips)

$note = New-Object Windows.Forms.Label
$note.Text = 'Tip: Minimize this window after recording starts if you do not want it in the capture.'
$note.Location = New-Object Drawing.Point(27,($controlsTop+66))
$note.Size = New-Object Drawing.Size(($clientWidth-54),30)
$note.ForeColor = 'DimGray'
$form.Controls.Add($note)

$optionsLabel = New-Object Windows.Forms.Label
$optionsLabel.Text = 'Options'
$optionsLabel.Location = New-Object Drawing.Point(27,($controlsTop+96))
$optionsLabel.AutoSize = $true
$form.Controls.Add($optionsLabel)

$stampEnabled = New-Object Windows.Forms.CheckBox
$stampEnabled.Text = 'Info stamp'
$stampEnabled.Location = New-Object Drawing.Point(95,($controlsTop+92))
$stampEnabled.Size = '95,28'
$stampEnabled.Checked = $false
$form.Controls.Add($stampEnabled)

$stampDate = New-Object Windows.Forms.CheckBox
$stampDate.AutoSize = $true
$stampDate.Text = 'Date/time'
$stampDate.Location = New-Object Drawing.Point(200,($controlsTop+92))
$stampDate.Size = '95,28'
$stampDate.Checked = $true
$form.Controls.Add($stampDate)

$stampSession = New-Object Windows.Forms.CheckBox
$stampSession.AutoSize = $true
$stampSession.Text = 'Sequence/clip'
$stampSession.Location = New-Object Drawing.Point(305,($controlsTop+92))
$stampSession.Size = '120,28'
$stampSession.Checked = $true
$form.Controls.Add($stampSession)

$stampPositionLabel = New-Object Windows.Forms.Label
$stampPositionLabel.Text = 'Position'
$stampPositionLabel.Location = New-Object Drawing.Point(445,($controlsTop+96))
$stampPositionLabel.AutoSize = $true
$form.Controls.Add($stampPositionLabel)

$stampPosition = New-Object Windows.Forms.ComboBox
$stampPosition.DropDownStyle = 'DropDownList'
$stampPosition.Location = New-Object Drawing.Point(502,($controlsTop+92))
$stampPosition.Size = '120,28'
[void]$stampPosition.Items.AddRange(@('Lower Right','Lower Left'))
$stampPosition.SelectedItem = 'Lower Right'
$form.Controls.Add($stampPosition)

$statusTop = $controlsTop + 136
$status = New-Object Windows.Forms.Label
$status.Text = 'Ready.'
$status.Location = New-Object Drawing.Point(27,$statusTop)
$status.Size = New-Object Drawing.Size(($clientWidth-300),30)
$status.ForeColor = 'DimGray'
$form.Controls.Add($status)
$status.Visible = $false
$status.Visible = $false
$logLabel = New-Object Windows.Forms.Label
$logLabel.Text = 'Activity Log'
$logLabel.Location = New-Object Drawing.Point(27,($statusTop+34))
$logLabel.AutoSize = $true
$form.Controls.Add($logLabel)

$clearLog = New-Object Windows.Forms.Button
$clearLog.Text = 'Clear Log'
$clearLog.Size = '90,27'
$clearLog.Location = New-Object Drawing.Point(($clientWidth-117),($statusTop+28))
$clearLog.Anchor = 'Top,Right'
$form.Controls.Add($clearLog)

$activityLog = New-Object Windows.Forms.RichTextBox
$activityLog.Location = New-Object Drawing.Point(27,($statusTop+64))
$activityLog.Size = New-Object Drawing.Size(($clientWidth-54),112)
$activityLog.Anchor = 'Top,Bottom,Left,Right'
$activityLog.ReadOnly = $true
$activityLog.BackColor = [Drawing.Color]::White
$activityLog.ForeColor = [Drawing.Color]::FromArgb(55,60,64)
$activityLog.Font = New-Object Drawing.Font('Consolas',8)
$activityLog.ScrollBars = 'Vertical'
$activityLog.WordWrap = $false
$form.Controls.Add($activityLog)

function Write-ActivityLog {
    param([string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return }
    $line = '[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'),$Message
    if ($activityLog.TextLength -gt 0) { $activityLog.AppendText([Environment]::NewLine) }
    $activityLog.AppendText($line)
    $activityLog.SelectionStart = $activityLog.TextLength
    $activityLog.ScrollToCaret()
}
function Copy-LastSavedPath {
    $folder = $script:lastOutputFolder
    if ([string]::IsNullOrWhiteSpace($folder) -or -not (Test-Path -LiteralPath $folder -PathType Container)) {
        Write-ActivityLog 'No capture folder is available yet.'
        return
    }
    try {
        [Windows.Forms.Clipboard]::SetText($folder)
        Write-ActivityLog ('Copied folder path: {0}' -f $folder)
    }
    catch { Write-ActivityLog ('Clipboard folder copy failed: {0}' -f $_.Exception.Message) }
}

function Copy-LastSavedImage {
    if (-not $script:lastCapturedBitmap) {
        Write-ActivityLog 'No captured frame is available to copy.'
        return
    }
    try {
        [Windows.Forms.Clipboard]::SetImage($script:lastCapturedBitmap)
        Write-ActivityLog 'Copied captured frame to clipboard.'
    }
    catch { Write-ActivityLog ('Clipboard image copy failed: {0}' -f $_.Exception.Message) }
}

$clearLog.Add_Click({
    $activityLog.Clear()
    Write-ActivityLog 'Log cleared.'
})

$openFolder = New-Object Windows.Forms.Button
$openFolder.Text = 'Open Folder'
$openFolder.Size = '110,38'
$openFolder.Location = New-Object Drawing.Point(($clientWidth-488),$actionTop)
$openFolder.Anchor = 'Top,Right'
$openFolder.Add_Click({
    $saveFolder = if ($script:lastOutputFolder -and (Test-Path -LiteralPath $script:lastOutputFolder -PathType Container)) {
        $script:lastOutputFolder
    }
    else {
        (Get-Location).Path
    }
    Start-Process -FilePath 'explorer.exe' -ArgumentList @($saveFolder)
    Write-ActivityLog ("Opened folder: {0}" -f $saveFolder)
})
$form.Controls.Add($openFolder)
$close = New-Object Windows.Forms.Button
$close.Text = 'Close'
$close.Size = '100,38'
$close.Location = New-Object Drawing.Point(($clientWidth-365),$actionTop)
$close.Anchor = 'Top,Right'
$form.Controls.Add($close)

$start = New-Object Windows.Forms.Button
$start.Text = 'Start Capture'
$start.Size = '125,38'
$start.Location = New-Object Drawing.Point(($clientWidth-252),$actionTop)
$start.Anchor = 'Top,Right'
$start.BackColor = [Drawing.Color]::FromArgb(23,107,81)
$start.ForeColor = 'White'
$start.FlatStyle = 'Flat'
$form.Controls.Add($start)

# ------------------------------------------------------------
# Final responsive lower grid
# ------------------------------------------------------------
$note.Visible = $false

# Remove controls from the form before placing them in containers.
foreach ($control in @(
    $fpsLabel,$fps,$limitLabel,$limit,$clipsLabel,$clips,
    $optionsLabel,$stampEnabled,$stampDate,$stampSession,
    $stampPositionLabel,$stampPosition,
    $logLabel,$clearLog,$openFolder,$close,$start
)) {
    [void]$form.Controls.Remove($control)
}

$gridTop = 142 + $previewHeight

$settingsGrid = New-Object Windows.Forms.TableLayoutPanel
$settingsGrid.Location = New-Object Drawing.Point(27,$gridTop)
$settingsGrid.Size = New-Object Drawing.Size(($clientWidth-54),156)
$settingsGrid.Anchor = 'Top,Left,Right'
$settingsGrid.ColumnCount = 2
$settingsGrid.RowCount = 1
$settingsGrid.Padding = New-Object Windows.Forms.Padding(0)
$settingsGrid.Margin = New-Object Windows.Forms.Padding(0)
[void]$settingsGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,45)))
[void]$settingsGrid.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,55)))
[void]$settingsGrid.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,100)))
$form.Controls.Add($settingsGrid)

$captureGroup = New-Object Windows.Forms.GroupBox
$captureGroup.Text = 'Capture'
$captureGroup.Dock = 'Fill'
$captureGroup.Margin = New-Object Windows.Forms.Padding(0,0,8,0)
$settingsGrid.Controls.Add($captureGroup,0,0)

$stampGroup = New-Object Windows.Forms.GroupBox
$stampGroup.Text = 'Info Stamp'
$stampGroup.Dock = 'Fill'
$stampGroup.Margin = New-Object Windows.Forms.Padding(8,0,0,0)
$settingsGrid.Controls.Add($stampGroup,1,0)

# Capture settings: three equal columns.
$captureLayout = New-Object Windows.Forms.TableLayoutPanel
$captureLayout.Dock = 'Fill'
$captureLayout.Padding = New-Object Windows.Forms.Padding(8,5,8,5)
$captureLayout.ColumnCount = 3
$captureLayout.RowCount = 4
for ($column = 0; $column -lt 3; $column++) {
    [void]$captureLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,33.333)))
}
[void]$captureLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,23)))
[void]$captureLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,31)))
[void]$captureLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,23)))
[void]$captureLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,100)))
$captureGroup.Controls.Add($captureLayout)

$outputLabel = New-Object Windows.Forms.Label
$outputLabel.Text = 'Output format'
$outputLabel.AutoSize = $true
$outputFormat = New-Object Windows.Forms.ComboBox
$outputFormat.DropDownStyle = 'DropDownList'
$outputFormat.Dock = 'Top'
[void]$outputFormat.Items.AddRange(@('Animated GIF','PNG Sequence'))
$outputFormat.SelectedItem = 'Animated GIF'

$createSubfolder = New-Object Windows.Forms.CheckBox
$createSubfolder.Text = 'Create subfolder'
$createSubfolder.Dock = 'Fill'
$createSubfolder.Checked = $false

$captureLayout.Controls.Add($outputLabel,0,0)
$createSubfolder.AutoSize=$true
$createSubfolder.Dock='Fill'
$captureLayout.Controls.Add($createSubfolder,1,0)
$captureLayout.SetColumnSpan($createSubfolder,2)
$captureLayout.Controls.Add($outputFormat,0,1)
$captureLayout.SetColumnSpan($outputFormat,2)

# GIF mode controls.
$fpsLabel.AutoSize = $true
$limitLabel.AutoSize = $true
$clipsLabel.AutoSize = $true
$fps.Dock = 'Top'
$limit.Dock = 'Top'
$clips.Dock = 'Top'
$captureLayout.Controls.Add($fpsLabel,0,2)
$captureLayout.Controls.Add($limitLabel,1,2)
$captureLayout.Controls.Add($clipsLabel,2,2)
$captureLayout.Controls.Add($fps,0,3)
$captureLayout.Controls.Add($limit,1,3)
$captureLayout.Controls.Add($clips,2,3)

# PNG Sequence mode controls, in requested order.
$pngIntervalLabel = New-Object Windows.Forms.Label
$pngIntervalLabel.Text = 'Image interval'
$pngIntervalLabel.AutoSize = $true
$pngInterval = New-Object Windows.Forms.ComboBox
$pngInterval.DropDownStyle = 'DropDownList'
$pngInterval.Dock = 'Top'
[void]$pngInterval.Items.AddRange(@('Every 0.2 seconds','Every 0.5 seconds','Every 1 second','Every 1.5 seconds','Every 2 seconds','Every 5 seconds','Every 10 seconds'))
$pngInterval.SelectedItem = 'Every 1 second'

$pngDurationLabel = New-Object Windows.Forms.Label
$pngDurationLabel.Text = 'Duration'
$pngDurationLabel.AutoSize = $true
$pngDuration = New-Object Windows.Forms.ComboBox
$pngDuration.DropDownStyle = 'DropDownList'
$pngDuration.Dock = 'Top'
[void]$pngDuration.Items.AddRange(@('10 seconds','15 seconds','30 seconds','60 seconds','120 seconds','5 minutes','10 minutes'))
$pngDuration.SelectedItem = '15 seconds'

$pngImagesLabel = New-Object Windows.Forms.Label
$pngImagesLabel.Text = 'Images'
$pngImagesLabel.AutoSize = $true
$pngImages = New-Object Windows.Forms.TextBox
$pngImages.Dock = 'Top'
$pngImages.ReadOnly = $true
$pngImages.TextAlign = 'Right'
$pngImages.Text = '15'

$captureLayout.Controls.Add($pngIntervalLabel,0,2)
$captureLayout.Controls.Add($pngDurationLabel,1,2)
$captureLayout.Controls.Add($pngImagesLabel,2,2)
$captureLayout.Controls.Add($pngInterval,0,3)
$captureLayout.Controls.Add($pngDuration,1,3)
$captureLayout.Controls.Add($pngImages,2,3)

function Get-PngIntervalSeconds {
    switch ([string]$pngInterval.SelectedItem) {
        'Every 0.2 seconds' { 0.2 }
        'Every 0.5 seconds' { 0.5 }
        'Every 1 second'    { 1.0 }
        'Every 1.5 seconds'  { 1.5 }
        'Every 5 seconds'   { 5.0 }
        'Every 10 seconds'  { 10.0 }
        default             { 2.0 }
    }
}

function Get-PngDurationSeconds {
    switch ([string]$pngDuration.SelectedItem) {
        '10 seconds'  { 10 }
        '15 seconds'  { 15 }
        '30 seconds'  { 30 }
        '60 seconds'  { 60 }
        '5 minutes'   { 300 }
        '10 minutes'  { 600 }
        default       { 120 }
    }
}

function Update-PngImageCount {
    $intervalSeconds = Get-PngIntervalSeconds
    $durationSeconds = Get-PngDurationSeconds
    $pngImages.Text = [string][Math]::Max(1,[int][Math]::Floor($durationSeconds / $intervalSeconds))
}

function Update-OutputModeControls {
    $pngMode = ([string]$outputFormat.SelectedItem -eq 'PNG Sequence')
    foreach ($control in @($fpsLabel,$fps,$limitLabel,$limit,$clipsLabel,$clips)) { $control.Visible = -not $pngMode }
    foreach ($control in @($pngIntervalLabel,$pngInterval,$pngDurationLabel,$pngDuration,$pngImagesLabel,$pngImages)) { $control.Visible = $pngMode }
    if ($pngMode) { $createSubfolder.Checked = $true }
    Update-PngImageCount
}

$monitorSelect.Add_SelectedIndexChanged({
    if ($script:updatingMonitorList) { return }
    $index=$monitorSelect.SelectedIndex
    if ($index -ge 0 -and $index -lt $script:captureSourceMap.Count) {
        $script:selectedCaptureSource=$script:captureSourceMap[$index]
        $script:selectedScreen=$script:selectedCaptureSource.Screen
        Reset-CropSelection
        Update-MonitorPreview
        if ($activityLog) { Write-ActivityLog ('Capture source selected: {0}' -f $monitorSelect.SelectedItem) }
    }
})

$refreshMonitor.Add_Click({
    Update-MonitorPreview
    Write-ActivityLog ('Monitor preview refreshed: {0}' -f $monitorSelect.SelectedItem)
})
$outputFormat.Add_SelectedIndexChanged({
    $script:lastOutputFolder = (Get-Location).Path
    $script:captureOutputFolder = (Get-Location).Path
    Update-OutputModeControls
})
$pngInterval.Add_SelectedIndexChanged({ Update-PngImageCount })
$pngDuration.Add_SelectedIndexChanged({ Update-PngImageCount })
$createSubfolder.Add_CheckedChanged({
    if (-not $script:recording -and -not $createSubfolder.Checked) {
        $script:lastOutputFolder = (Get-Location).Path
        $script:captureOutputFolder = (Get-Location).Path
    }
})
Update-OutputModeControls
# Info stamp settings use a compact two-row grid.
$stampLayout = New-Object Windows.Forms.TableLayoutPanel
$stampLayout.Dock = 'Fill'
$stampLayout.Padding = New-Object Windows.Forms.Padding(8,6,8,6)
$stampLayout.ColumnCount = 4
$stampLayout.RowCount = 2
[void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,24)))
[void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,24)))
[void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,28)))
[void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,24)))
[void]$stampLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,34)))
[void]$stampLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,100)))
$stampGroup.Controls.Add($stampLayout)

$stampEnabled.Dock = 'Fill'
$stampDate.Dock = 'None'
$stampSession.Dock = 'None'
$stampPositionLabel.AutoSize = $true
$stampPositionLabel.Anchor = 'Left'
$stampPosition.Dock = 'Top'
$stampLayout.Controls.Add($stampEnabled,0,0)
$stampLayout.Controls.Add($stampDate,1,0)
$stampLayout.Controls.Add($stampSession,2,0)
$stampLayout.Controls.Add($stampPositionLabel,0,1)
$stampLayout.Controls.Add($stampPosition,1,1)
$stampLayout.SetColumnSpan($stampPosition,2)

# One status line between settings and Activity Log.
$statusTop = $gridTop + 166
$status.Location = New-Object Drawing.Point(27,$statusTop)
$status.Size = New-Object Drawing.Size(($clientWidth-54),27)
$status.Anchor = 'Top,Left,Right'

# Activity header: label at left, actions flowing from the right.
$activityHeaderTop = $gridTop + 166
$activityHeader = New-Object Windows.Forms.Panel
$activityHeader.Location = New-Object Drawing.Point(27,$activityHeaderTop)
$activityHeader.Size = New-Object Drawing.Size(($clientWidth-54),30)
$activityHeader.Anchor = 'Top,Left,Right'
$form.Controls.Add($activityHeader)

$logLabel.Location = New-Object Drawing.Point(0,7)
$logLabel.AutoSize = $true
$activityHeader.Controls.Add($logLabel)
$status.Add_TextChanged({
    if ([string]::IsNullOrWhiteSpace($status.Text)) {
        $logLabel.Text = 'Activity Log'
    }
    else {
        $logLabel.Text = 'Activity Log   |   ' + $status.Text
    }
})
$logLabel.Text = 'Activity Log   |   ' + $status.Text
$status.Add_TextChanged({
    if ([string]::IsNullOrWhiteSpace($status.Text)) {
        $logLabel.Text = 'Activity Log'
    }
    else {
        $logLabel.Text = 'Activity Log   |   ' + $status.Text
    }
})
$logLabel.Text = 'Activity Log   |   ' + $status.Text



# Activity Log expands with all remaining vertical space.
$activityLogTop = $activityHeaderTop + 32
$activityLog.Location = New-Object Drawing.Point(27,$activityLogTop)
$activityLog.Size = New-Object Drawing.Size(($clientWidth-54),112)
$activityLog.Anchor = 'Top,Bottom,Left,Right'

# Compact restored size with a useful Activity Log and small bottom margin.
$defaultLogHeight = 126
$bottomMargin = 22
$clientHeight = $activityLogTop + $defaultLogHeight + 64
$form.ClientSize = New-Object Drawing.Size($clientWidth,$clientHeight)

# Compact but safe minimum size. The preview may shrink, while settings/actions remain visible.
$minimumClientWidth = 900
$minimumPreviewHeight = 230
$fixedBelowPreview = $clientHeight - $previewHeight
$minimumClientHeight = $fixedBelowPreview + $minimumPreviewHeight
$form.MinimumSize = New-Object Drawing.Size(($minimumClientWidth+16),($minimumClientHeight+39))
$helpButton = New-Object Windows.Forms.Button
$helpButton.Text = 'Help'
$helpButton.Size = '75,30'
$helpButton.Add_Click({
    $helpForm = New-Object Windows.Forms.Form
    $helpForm.Text = 'Sequence Capture Help'
    $helpForm.StartPosition = 'CenterParent'
    $helpForm.FormBorderStyle = 'FixedSingle'
    $helpForm.MaximizeBox = $false
    $helpForm.MinimizeBox = $false
    $helpForm.ShowInTaskbar = $false
    $helpForm.AutoScaleMode = [Windows.Forms.AutoScaleMode]::None
    $helpForm.ClientSize = New-Object Drawing.Size(720,640)
    $helpForm.MinimumSize = New-Object Drawing.Size(736,679)
    $helpForm.MaximumSize = $helpForm.MinimumSize

    if ($script:SequenceCaptureRuntimeIcon) {
        $helpForm.Icon = $script:SequenceCaptureRuntimeIcon
        $helpForm.ShowIcon = $true
    }

    $helpLayout = New-Object Windows.Forms.TableLayoutPanel
    $helpLayout.Dock = 'Fill'
    $helpLayout.Padding = New-Object Windows.Forms.Padding(16,14,16,12)
    $helpLayout.Margin = New-Object Windows.Forms.Padding(0)
    $helpLayout.ColumnCount = 1
    $helpLayout.RowCount = 3
    [void]$helpLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))
    [void]$helpLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,92)))
    [void]$helpLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,100)))
    [void]$helpLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,42)))

    $helpHeader = New-Object Windows.Forms.TableLayoutPanel
    $helpHeader.Dock = 'Fill'
    $helpHeader.Margin = New-Object Windows.Forms.Padding(0)
    $helpHeader.ColumnCount = 2
    $helpHeader.RowCount = 1
    [void]$helpHeader.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Absolute,92)))
    [void]$helpHeader.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))

    $logo = New-Object Windows.Forms.PictureBox
    $logo.Dock = 'Fill'
    $logo.Margin = New-Object Windows.Forms.Padding(0,0,12,0)
    $logo.SizeMode = 'Zoom'
    if ($script:SequenceCaptureRuntimeIcon) { $logo.Image = $script:SequenceCaptureRuntimeIcon.ToBitmap() }

    $titlePanel = New-Object Windows.Forms.Panel
    $titlePanel.Dock = 'Fill'
    $helpTitle = New-Object Windows.Forms.Label
    $helpTitle.Text = 'Sequence Capture'
    $helpTitle.Font = New-Object Drawing.Font('Segoe UI Semibold',16)
    $helpTitle.AutoSize = $true
    $helpTitle.Location = New-Object Drawing.Point(0,14)
    $helpSub = New-Object Windows.Forms.Label
    $helpSub.Text = 'Quick tutorial'
    $helpSub.Font = New-Object Drawing.Font('Segoe UI',9)
    $helpSub.ForeColor = 'DimGray'
    $helpSub.AutoSize = $true
    $helpSub.Location = New-Object Drawing.Point(2,48)
    $titlePanel.Controls.Add($helpTitle)
    $titlePanel.Controls.Add($helpSub)
    $helpHeader.Controls.Add($logo,0,0)
    $helpHeader.Controls.Add($titlePanel,1,0)

    $helpText = New-Object Windows.Forms.RichTextBox
    $helpText.Dock = 'Fill'
    $helpText.Margin = New-Object Windows.Forms.Padding(0,4,0,8)
    $helpText.ReadOnly = $true
    $helpText.BorderStyle = 'FixedSingle'
    $helpText.BackColor = [Drawing.Color]::White
    $helpText.Font = New-Object Drawing.Font('Segoe UI',9.5)
    $helpText.WordWrap = $true
    $helpText.ScrollBars = 'Vertical'
    $helpText.Text = @"
QUICK START

1. Choose an Output format.
   - Animated GIF creates an animated screen capture.
   - PNG Sequence saves individual screenshots for easy review or sharing.

2. Choose capture settings.
   Animated GIF: Frame rate, Clip length, and Number of clips.
   PNG Sequence: Image interval, Capture duration, and calculated Images.

3. Optional: Enable Create subfolder to keep one capture session together.

4. Optional: Select Date/time, Sequence/clip, or both. Choosing either enables the stamp. Set Position, Size, and Color.

5. Choose a Capture monitor. The preview shows the selected display. Use Refresh Preview whenever you want a fresh still preview.
6. Optional: drag a rectangle directly on the preview to capture only that region. Reset Crop returns to the full monitor.

7. Select Start Capture. Capture-source controls are locked while recording.

8. Select Stop & Save to finish early. Automatic captures stop when their configured duration or clip count is complete.

OUTPUT & REVIEW

- Open Folder opens the current capture output folder in File Explorer.
- Activity Log shows capture progress, saved files, and errors.
- Clear Log clears only the on-screen log. It does not delete captures.

PNG TIP

Every 1.5 seconds for 30 seconds creates 20 PNG images.

INFO STAMP

Lower Right is lifted above the Windows clock/date area for easier reading.

WINDOW SIZE

Sequence Capture uses a fixed 96-DPI design canvas that Windows scales uniformly on high-DPI displays.
"@

    $footer = New-Object Windows.Forms.FlowLayoutPanel
    $footer.Dock = 'Fill'
    $footer.FlowDirection = 'RightToLeft'
    $footer.WrapContents = $false
    $footer.Margin = New-Object Windows.Forms.Padding(0)
    $helpClose = New-Object Windows.Forms.Button
    $helpClose.Text = 'Close'
    $helpClose.Size = '90,30'
    $helpClose.Margin = New-Object Windows.Forms.Padding(0,5,0,0)
    $helpClose.Add_Click({ $helpForm.Close() })
    $footer.Controls.Add($helpClose)

    $helpLayout.Controls.Add($helpHeader,0,0)
    $helpLayout.Controls.Add($helpText,0,1)
    $helpLayout.Controls.Add($footer,0,2)
    $helpForm.Controls.Add($helpLayout)
    $helpForm.AcceptButton = $helpClose
    $helpForm.CancelButton = $helpClose

    [void]$helpForm.ShowDialog($form)
    if ($logo.Image) { $logo.Image.Dispose() }
    $helpForm.Dispose()
})
# Bottom clipboard actions operate explicitly on the most recently saved result.
$resetCrop = New-Object Windows.Forms.Button
$resetCrop.Text = 'Reset Crop'
$resetCrop.Size = '90,30'
$resetCrop.Enabled = $false
$resetCrop.Add_Click({
    Reset-CropSelection
    Write-ActivityLog 'Crop reset to full monitor.'
})
$cropInfo = New-Object Windows.Forms.Label
$cropInfo.AutoSize = $false
$cropInfo.TextAlign = 'MiddleRight'
$cropInfo.ForeColor = 'DimGray'
$cropInfo.Text = 'Crop: Full monitor  |  Drag on preview to select'
$cropInfo.Location = New-Object Drawing.Point(390,3)
$cropInfo.Size = New-Object Drawing.Size(([Math]::Max(100,$activityHeader.Width-390)),26)
$cropInfo.Anchor = 'Top,Left,Right'
$activityHeader.Controls.Add($cropInfo)

$copyPathButton = New-Object Windows.Forms.Button
$copyPathButton.Text = 'Copy Path'
$copyPathButton.Size = '88,30'
$copyPathButton.Add_Click({ Copy-LastSavedPath })

# ------------------------------------------------------------
# Clean row-based UI
# One layout owner per control. No form-relative anchors or SizeChanged math.
# ------------------------------------------------------------
$form.SuspendLayout()
try {
    # Remove visible controls from legacy parents before rebuilding the canvas.
    foreach ($control in @(
        $title,$sub,$monitorLabel,$monitorSelect,$refreshMonitor,$preview,
        $settingsGrid,$activityHeader,$activityLog,$clearLog,$helpButton,
        $copyPathButton,$resetCrop,$cropInfo,$openFolder,$close,$start
    )) {
        if ($control -and $control.Parent) {
            [void]$control.Parent.Controls.Remove($control)
        }
    }

    # Legacy controls superseded by the final grid are kept for logic only.
    foreach ($legacy in @($note,$optionsLabel,$status)) {
        if ($legacy) { $legacy.Visible = $false }
    }

    $singleFrame = New-Object Windows.Forms.Button
$singleFrame.Text='Capture Frame'
$singleFrame.BackColor=[Drawing.Color]::FromArgb(0,120,215)
$singleFrame.ForeColor=[Drawing.Color]::White
$singleFrame.FlatStyle='Flat'
$singleFrame.FlatAppearance.BorderSize=0
$singleFrame.Dock='None'
$singleFrame.Size='108,30'
$singleFrame.Margin=New-Object Windows.Forms.Padding(0,4,8,4)
$singleFrame.Add_Click({
    $singleFrame.Enabled=$false
    try {
        $bmp=Get-CaptureSourceFrame
        try {
            if (Test-InfoStampEnabled) { Add-SimulatedInfoStamp -Bitmap $bmp }
            Set-PreviewFromCapturedFrame -Bitmap $bmp
            $folder=(Get-Location).Path
            $name='SC-{0}.png' -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff')
            $path=Join-Path $folder $name
            $bmp.Save($path,[Drawing.Imaging.ImageFormat]::Png)
            if ($script:lastCapturedBitmap) { $script:lastCapturedBitmap.Dispose() }
            $script:lastCapturedBitmap = New-Object Drawing.Bitmap($bmp)
            $script:lastSavedFile=$path
            $script:lastOutputFolder=$folder
            $script:captureOutputFolder=$folder

            # Clipboard gets its own bitmap instance. The retained in-memory frame remains
            # alive for the application lifetime (or until the next Capture Frame).
            $clipboardBitmap = New-Object Drawing.Bitmap($script:lastCapturedBitmap)
            try {
                [Windows.Forms.Clipboard]::SetImage($clipboardBitmap)
            }
            finally { $clipboardBitmap.Dispose() }
            Write-ActivityLog ('Frame saved + copied: {0}' -f (Split-Path -Leaf $path))
        }
        finally { $bmp.Dispose() }
    }
    catch { Write-ActivityLog ('Single frame failed: {0}' -f $_.Exception.Message) }
    finally { $singleFrame.Enabled=$true }
})

$mainLayout = New-Object Windows.Forms.TableLayoutPanel
    $mainLayout.Name = 'mainLayout'
    $mainLayout.Dock = 'Fill'
    $mainLayout.Padding = New-Object Windows.Forms.Padding(16,14,16,12)
    $mainLayout.Margin = New-Object Windows.Forms.Padding(0)
    $mainLayout.ColumnCount = 1
    $mainLayout.RowCount = 8
    $mainLayout.BackColor = $form.BackColor
    [void]$mainLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,72)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,38)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Percent,72)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,156)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,32)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,76)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,8)))
    [void]$mainLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,46)))

    # Row 1: title and metadata.
    $headerPanel = New-Object Windows.Forms.Panel
    $headerPanel.Dock = 'Fill'
    $headerPanel.Margin = New-Object Windows.Forms.Padding(0)
    $title.AutoSize = $true
    $title.Location = New-Object Drawing.Point(0,4)
    $title.Anchor = 'Top,Left'
    $sub.AutoSize = $false
    $sub.Location = New-Object Drawing.Point(2,40)
    $sub.Height = 24
    $sub.Anchor = 'Top,Left,Right'
    $headerPanel.Controls.Add($title)
    $headerPanel.Controls.Add($sub)
    $headerPanel.Add_Resize({ $sub.Width = [Math]::Max(100,$headerPanel.ClientSize.Width-4) })

    # Row 2: source label, flexible selector, fixed refresh button.
    $sourceRow = New-Object Windows.Forms.TableLayoutPanel
    $sourceRow.Dock = 'Fill'
    $sourceRow.Margin = New-Object Windows.Forms.Padding(0)
    $sourceRow.Padding = New-Object Windows.Forms.Padding(0)
    $sourceRow.ColumnCount = 4
    $sourceRow.RowCount = 1
    [void]$sourceRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::AutoSize)))
    [void]$sourceRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))
    [void]$sourceRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Absolute,128)))
    [void]$sourceRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Absolute,98)))
    $monitorLabel.AutoSize = $true
    $monitorLabel.Anchor = 'Left'
    $monitorLabel.Margin = New-Object Windows.Forms.Padding(0,0,10,0)
    $monitorSelect.Dock = 'Fill'
    $monitorSelect.Margin = New-Object Windows.Forms.Padding(0,3,10,3)
    $refreshMonitor.Dock = 'Fill'
    $refreshMonitor.Margin = New-Object Windows.Forms.Padding(0,2,8,2)
    $sourceRow.Controls.Add($monitorLabel,0,0)
    $sourceRow.Controls.Add($monitorSelect,1,0)
    $sourceRow.Controls.Add($refreshMonitor,2,0)

    # Row 3: preview fills all available room with a narrow 6 px visual inset.
    $previewHost = New-Object Windows.Forms.Panel
    $previewHost.Dock = 'Fill'
    $previewHost.Padding = New-Object Windows.Forms.Padding(6,4,6,8)
    $previewHost.Margin = New-Object Windows.Forms.Padding(0)
    $preview.Dock = 'Fill'
    $preview.Margin = New-Object Windows.Forms.Padding(0)
    $preview.SizeMode = 'Zoom'
    $previewHost.Controls.Add($preview)

    # Row 4: retain the proven Capture/Info Stamp controls, but let one grid own them.
    $settingsGrid.Dock = 'Fill'
    $settingsGrid.Margin = New-Object Windows.Forms.Padding(0,4,0,4)
    $settingsGrid.Anchor = 'None'

    # Row 5: activity heading and live status.
    $activityHeader.Dock = 'Fill'
    $activityHeader.Margin = New-Object Windows.Forms.Padding(0)
    $logLabel.Location = New-Object Drawing.Point(2,8)
    $logLabel.Anchor = 'Top,Left'

    # Row 6: activity log consumes remaining vertical space.
    $activityLog.Dock = 'Fill'
    $activityLog.Margin = New-Object Windows.Forms.Padding(0,0,0,5)

    # Row 8: two flow groups separated by a percentage spring.
    $commandRow = New-Object Windows.Forms.TableLayoutPanel
    $commandRow.Dock = 'Fill'
    $commandRow.Margin = New-Object Windows.Forms.Padding(0)
    $commandRow.ColumnCount = 3
    $commandRow.RowCount = 1
    [void]$commandRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::AutoSize)))
    [void]$commandRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))
    [void]$commandRow.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::AutoSize)))

    $leftCommands = New-Object Windows.Forms.FlowLayoutPanel
    $leftCommands.AutoSize = $true
    $leftCommands.AutoSizeMode = 'GrowAndShrink'
    $leftCommands.WrapContents = $false
    $leftCommands.FlowDirection = 'LeftToRight'
    $leftCommands.Anchor = 'Left'
    $leftCommands.Margin = New-Object Windows.Forms.Padding(0)

    $rightCommands = New-Object Windows.Forms.FlowLayoutPanel
    $rightCommands.AutoSize = $true
    $rightCommands.AutoSizeMode = 'GrowAndShrink'
    $rightCommands.WrapContents = $false
    $rightCommands.FlowDirection = 'LeftToRight'
    $rightCommands.Anchor = 'Right'
    $rightCommands.Margin = New-Object Windows.Forms.Padding(0)

    foreach ($button in @($clearLog,$helpButton,$copyPathButton,$openFolder,$resetCrop,$singleFrame,$start,$close)) {
        $button.Anchor = 'None'
        $button.Height = 30
        $button.Margin = New-Object Windows.Forms.Padding(0,4,8,4)
    }
    $start.Margin = New-Object Windows.Forms.Padding(0,4,0,4)
    $leftCommands.Controls.Add($clearLog)
    $leftCommands.Controls.Add($helpButton)
    $rightCommands.Controls.Add($copyPathButton)
    $rightCommands.Controls.Add($openFolder)
    $rightCommands.Controls.Add($singleFrame)
    $rightCommands.Controls.Add($start)
    $rightCommands.Controls.Add($close)
    $commandRow.Controls.Add($leftCommands,0,0)
    $commandRow.Controls.Add($rightCommands,2,0)
    $resetCrop.Dock = 'Fill'
    $resetCrop.Margin = New-Object Windows.Forms.Padding(0,2,0,2)
    $sourceRow.Controls.Add($resetCrop,3,0)

    $mainLayout.Controls.Add($headerPanel,0,0)
    $mainLayout.Controls.Add($sourceRow,0,1)
    $mainLayout.Controls.Add($previewHost,0,2)
    $mainLayout.Controls.Add($settingsGrid,0,3)
    $mainLayout.Controls.Add($activityHeader,0,4)
    $mainLayout.Controls.Add($activityLog,0,5)
    $mainLayout.Controls.Add($commandRow,0,7)

    $form.Controls.Clear()
    $form.Controls.Add($mainLayout)

    # Minimum width is the maximum of the three dense rows, not an arbitrary 900 px.
    $sourceMinimum = 16 + $monitorLabel.PreferredWidth + 10 + 210 + 10 + 128 + 16
    $settingsMinimum = 16 + 360 + 16 + 340 + 16
    $commandsMinimum = 16 + $leftCommands.PreferredSize.Width + 36 + $rightCommands.PreferredSize.Width + 16
    $minimumClientWidth = [Math]::Max($sourceMinimum,[Math]::Max($settingsMinimum,$commandsMinimum))
    $chromeWidth = [Math]::Max(16,$form.Width-$form.ClientSize.Width)
    $chromeHeight = [Math]::Max(39,$form.Height-$form.ClientSize.Height)
    # Lock the restored window to the smallest clean row-layout footprint.
    # MaximumSize equals MinimumSize so crossing monitors cannot accumulate height.
    # Set the initial preview content area to 16:9 at the chosen startup width.
    $previewContentWidth = [Math]::Max(320,$minimumClientWidth - 44)
    $previewContentHeight = [int][Math]::Round($previewContentWidth * 9.0 / 16.0)
    # Main padding + header/source/settings/activity/log/spacer/commands + preview-host inset.
    $compactClientHeight = 26 + 48 + 38 + ($previewContentHeight + 12) + 156 + 32 + 76 + 8 + 46
    $compactOuterWidth = $minimumClientWidth + $chromeWidth
    $compactOuterHeight = $compactClientHeight + $chromeHeight
    $script:lockedCompactClientSize = New-Object Drawing.Size($minimumClientWidth,$compactClientHeight)
    $script:lockedCompactOuterSize = New-Object Drawing.Size($compactOuterWidth,$compactOuterHeight)
    # Resizing test mode: preserve the known-good compact size as the starting size,
    # but allow expansion and controlled shrinking so layout limits can be observed.
    $testMinimumClientWidth = [Math]::Max(760,[int]($minimumClientWidth * 0.82))
    $testMinimumClientHeight = 560
    $testMinimumOuterWidth = $testMinimumClientWidth + $chromeWidth
    $testMinimumOuterHeight = $testMinimumClientHeight + $chromeHeight
    # Lock horizontal resizing at the known-good width, while keeping vertical resizing available.
    $lockedOuterWidth = $compactOuterWidth
    $form.MinimumSize = New-Object Drawing.Size($lockedOuterWidth,$testMinimumOuterHeight)
    $form.MaximumSize = New-Object Drawing.Size($lockedOuterWidth,10000)
    $form.ClientSize = $script:lockedCompactClientSize
    # Maximize remains disabled; height can still be adjusted manually.
    $form.MaximizeBox = $false
}
finally {
    $form.ResumeLayout($true)
}
# ------------------------------------------------------------
# Capture-source UI polish
# ------------------------------------------------------------
function Test-InfoStampEnabled {
    return (($stampDate -and $stampDate.Checked) -or ($stampSession -and $stampSession.Checked))
}

function Get-SimulatedInfoStampText {
    $parts = New-Object System.Collections.Generic.List[string]
    if ($stampDate -and $stampDate.Checked) { $parts.Add((Get-Date -Format 'yyyy-MM-dd HH:mm:ss')) }
    if ($stampSession -and $stampSession.Checked) {
        $sequence = Get-Variable -Name sequenceNumber -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($null -eq $sequence) { $sequence = 1 }
        $parts.Add(('S{0:000} C{1:000}' -f [int]$sequence,[int][Math]::Max(1,$script:clipNumber)))
    }
    $parts -join ' | '
}

function Add-SimulatedInfoStamp {
    param(
        [Drawing.Bitmap]$Bitmap,
        [Nullable[Drawing.Rectangle]]$Bounds = $null
    )
    $text = Get-SimulatedInfoStampText
    if ([string]::IsNullOrWhiteSpace($text)) { return }

    # PowerShell unwraps Nullable[Rectangle] parameters when a Rectangle value is supplied,
    # so do not call Nullable.HasValue/Value here. A real Rectangle means crop-preview bounds;
    # otherwise render against the complete bitmap.
    $target = if ($Bounds -is [Drawing.Rectangle]) {
        [Drawing.Rectangle]$Bounds
    }
    else {
        New-Object Drawing.Rectangle(0,0,$Bitmap.Width,$Bitmap.Height)
    }
    $target = [Drawing.Rectangle]::Intersect(
        (New-Object Drawing.Rectangle(0,0,$Bitmap.Width,$Bitmap.Height)),
        $target
    )
    if ($target.Width -lt 2 -or $target.Height -lt 2) { return }

    $g = [Drawing.Graphics]::FromImage($Bitmap)
    $fontSize = [Math]::Max(8,[Math]::Round(($target.Width / 115) * (Get-StampFontScale)))
    $font = New-Object Drawing.Font('Segoe UI Semibold',[single]$fontSize,[Drawing.FontStyle]::Bold)
    $format = [Drawing.StringFormat]::GenericTypographic
    $size = $g.MeasureString($text,$font,[int]$target.Width,$format)
    $padX = [Math]::Max(6,[int]($fontSize * 0.8))
    $padY = [Math]::Max(4,[int]($fontSize * 0.45))
    $boxW = [Math]::Min($target.Width,[int][Math]::Ceiling($size.Width) + ($padX * 2))
    $boxH = [Math]::Min($target.Height,[int][Math]::Ceiling($size.Height) + ($padY * 2))
    $margin = [Math]::Max(4,[Math]::Min([int]($fontSize * 1.1),[int]([Math]::Min($target.Width,$target.Height) / 8)))
    $position = if ($stampPosition.SelectedItem) { [string]$stampPosition.SelectedItem } else { 'Lower Right' }

    switch ($position) {
        'Top Left'   { $x=$target.Left+$margin; $y=$target.Top+$margin }
        'Top Right'  { $x=$target.Right-$boxW-$margin; $y=$target.Top+$margin }
        'Lower Left' { $x=$target.Left+$margin; $y=$target.Bottom-$boxH-$margin }
        'Center'     { $x=$target.Left+[int](($target.Width-$boxW)/2); $y=$target.Top+[int](($target.Height-$boxH)/2) }
        default      { $x=$target.Right-$boxW-$margin; $y=$target.Bottom-$boxH-$margin }
    }
    $x=[Math]::Max($target.Left,[Math]::Min($target.Right-$boxW,$x))
    $y=[Math]::Max($target.Top,[Math]::Min($target.Bottom-$boxH,$y))
    $background = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(170,0,0,0))
    $foreground = New-Object Drawing.SolidBrush((Get-StampForegroundColor))
    try {
        $g.FillRectangle($background,$x,$y,$boxW,$boxH)
        $g.DrawString($text,$font,$foreground,[single]($x+$padX),[single]($y+$padY),$format)
    }
    finally {
        $foreground.Dispose(); $background.Dispose(); $font.Dispose(); $g.Dispose()
    }
}

# The metadata sentence above the preview duplicated what the selector already shows.
$sub.Visible = $false
$mainLayout.RowStyles[0].Height = 48

# Stamp decoration options. Normal + White preserve the existing appearance.
$stampSize = New-Object Windows.Forms.ComboBox
$stampSize.DropDownStyle = 'DropDownList'
$stampSize.Width = 82
[void]$stampSize.Items.AddRange([object[]]@('Small','Normal','Large'))
$stampSize.SelectedItem = 'Normal'

$stampColor = New-Object Windows.Forms.ComboBox
$stampColor.DropDownStyle = 'DropDownList'
$stampColor.Width = 82
[void]$stampColor.Items.AddRange([object[]]@('White','Yellow','Cyan','Green','Red'))
$stampColor.SelectedItem = 'White'

function Get-StampFontScale {
    # v7.9: deliberately larger stamp scale for cropped captures.
    # Keep clear separation between all three choices.
    switch ([string]$stampSize.SelectedItem) {
        'Small' { return 1.50 }
        'Large' { return 2.50 }
        default { return 2.00 }
    }
}
function Get-StampForegroundColor {
    switch ([string]$stampColor.SelectedItem) {
        'Yellow' { return [Drawing.Color]::Yellow }
        'Cyan'   { return [Drawing.Color]::Cyan }
        'Green'  { return [Drawing.Color]::Lime }
        'Red'    { return [Drawing.Color]::Red }
        default  { return [Drawing.Color]::White }
    }
}

# Build one clean Info Stamp layout instead of inherited nested cells.
$stampHost = $stampEnabled.Parent
while ($stampHost.Parent -and -not ($stampHost -is [Windows.Forms.GroupBox])) { $stampHost = $stampHost.Parent }
if ($stampHost) {
    $stampHost.SuspendLayout()
    try {
        $stampHost.Controls.Clear()
        $stampLayout = New-Object Windows.Forms.TableLayoutPanel
        $stampLayout.Dock = 'Fill'
        $stampLayout.Padding = New-Object Windows.Forms.Padding(12,8,12,8)
        $stampLayout.Margin = New-Object Windows.Forms.Padding(0)
        $stampLayout.ColumnCount = 2
        $stampLayout.RowCount = 3
        [void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::AutoSize)))
        [void]$stampLayout.ColumnStyles.Add((New-Object Windows.Forms.ColumnStyle([Windows.Forms.SizeType]::Percent,100)))
        [void]$stampLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,30)))
        [void]$stampLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,34)))
        [void]$stampLayout.RowStyles.Add((New-Object Windows.Forms.RowStyle([Windows.Forms.SizeType]::Absolute,34)))

        foreach($check in @($stampDate,$stampSession)) {
            $check.AutoSize=$true
            $check.Dock='None'
            $check.Anchor='Left'
            $check.Margin=New-Object Windows.Forms.Padding(0,4,16,4)
        }
        $stampEnabled.Visible = $false
        $checks = New-Object Windows.Forms.FlowLayoutPanel
        $checks.Dock='Fill'
        $checks.FlowDirection='LeftToRight'
        $checks.WrapContents=$false
        $checks.Margin=New-Object Windows.Forms.Padding(0)
        $checks.Controls.Add($stampDate)
        $checks.Controls.Add($stampSession)

        $positionLabel = New-Object Windows.Forms.Label
        $positionLabel.Text='Position'
        $positionLabel.AutoSize=$true
        $positionLabel.Anchor='Left'
        $positionLabel.Margin=New-Object Windows.Forms.Padding(0,5,8,0)

        # Row 2: position uses its own full-width line.
        $positionRow = New-Object Windows.Forms.FlowLayoutPanel
        $positionRow.Dock='Fill'
        $positionRow.FlowDirection='LeftToRight'
        $positionRow.WrapContents=$false
        $positionRow.Margin=New-Object Windows.Forms.Padding(0)
        $positionRow.Padding=New-Object Windows.Forms.Padding(0)
        $positionRow.Controls.Add($positionLabel)
        $stampPosition.Dock='None'
        $stampPosition.Anchor='Left'
        $stampPosition.Width=126
        $stampPosition.Margin=New-Object Windows.Forms.Padding(0,2,0,2)
        $positionRow.Controls.Add($stampPosition)

        # Row 3: Size and Color have a dedicated line with comfortable widths.
        $styleRow = New-Object Windows.Forms.FlowLayoutPanel
        $styleRow.Dock='Fill'
        $styleRow.FlowDirection='LeftToRight'
        $styleRow.WrapContents=$false
        $styleRow.Margin=New-Object Windows.Forms.Padding(0)
        $styleRow.Padding=New-Object Windows.Forms.Padding(0)
        $sizeLabel = New-Object Windows.Forms.Label
        $sizeLabel.Text='Size'
        $sizeLabel.AutoSize=$true
        $sizeLabel.Anchor='Left'
        $sizeLabel.Margin=New-Object Windows.Forms.Padding(0,5,8,0)
        $styleRow.Controls.Add($sizeLabel)
        $stampSize.Width=96
        $stampSize.Margin=New-Object Windows.Forms.Padding(0,2,18,2)
        $styleRow.Controls.Add($stampSize)
        $colorLabel = New-Object Windows.Forms.Label
        $colorLabel.Text='Color'
        $colorLabel.AutoSize=$true
        $colorLabel.Anchor='Left'
        $colorLabel.Margin=New-Object Windows.Forms.Padding(0,5,8,0)
        $styleRow.Controls.Add($colorLabel)
        $stampColor.Width=104
        $stampColor.Margin=New-Object Windows.Forms.Padding(0,2,0,2)
        $styleRow.Controls.Add($stampColor)

        $stampLayout.Controls.Add($checks,0,0)
        $stampLayout.SetColumnSpan($checks,2)
        $stampLayout.Controls.Add($positionRow,0,1)
        $stampLayout.SetColumnSpan($positionRow,2)
        $stampLayout.Controls.Add($styleRow,0,2)
        $stampLayout.SetColumnSpan($styleRow,2)
        $stampHost.Controls.Add($stampLayout)
    }
    finally { $stampHost.ResumeLayout($true) }
}

# Normalize stamp positions and preserve Lower Right as the default.
$stampPosition.Items.Clear()
[void]$stampPosition.Items.AddRange([object[]]@('Lower Right','Lower Left','Top Right','Top Left','Center'))
$stampPosition.SelectedItem='Lower Right'

# Update the simulated overlay immediately when stamp settings change.
$stampDate.Add_CheckedChanged({ Update-MonitorPreview })
$stampSession.Add_CheckedChanged({ Update-MonitorPreview })
$stampPosition.Add_SelectedIndexChanged({ Update-MonitorPreview })
$stampSize.Add_SelectedIndexChanged({ Update-MonitorPreview })
$stampColor.Add_SelectedIndexChanged({ Update-MonitorPreview })

# Capture one source frame without starting a timed GIF/PNG session.

function Set-PreviewFromCapturedFrame {
    param([Drawing.Bitmap]$Bitmap)
    if (-not $Bitmap -or -not $preview) { return }

    if ($script:cropRectangle) {
        # The captured bitmap is already cropped. During recording, refresh the
        # full-monitor preview separately so the crop rectangle stays mapped to
        # original monitor coordinates while the live content behind it updates.
        if ($script:recording) {
            Update-MonitorPreview
        }
        return
    }

    $previewCopy = New-Object Drawing.Bitmap($Bitmap)
    $old = $preview.Image
    $preview.Image = $previewCopy
    if ($old) { $old.Dispose() }
    $preview.Invalidate()
}
$displayRefreshTimer = New-Object Windows.Forms.Timer
$displayRefreshTimer.Interval = 750
$displayRefreshTimer.Add_Tick({
    $displayRefreshTimer.Stop()
    Refresh-MonitorList
    Write-ActivityLog 'Display configuration changed; monitor list and preview refreshed.'
})

$script:displaySettingsHandler = [System.EventHandler]{
    param($sender,$eventArgs)
    if ($form -and -not $form.IsDisposed) {
        [void]$form.BeginInvoke([Windows.Forms.MethodInvoker]{
            $displayRefreshTimer.Stop()
            $displayRefreshTimer.Start()
        })
    }
}
[Microsoft.Win32.SystemEvents]::add_DisplaySettingsChanged($script:displaySettingsHandler)
$timer = New-Object Windows.Forms.Timer
$script:frames = New-Object 'System.Collections.Generic.List[System.Drawing.Bitmap]'
$script:recording = $false
$script:started = $null
$script:maxFrames = 60
$script:delayMs = 1000
$script:clipNumber = 1
$script:clipCount = 1
$script:lastSavedFile = $null
$script:lastCapturedBitmap = $null

# Sequence = number of times Sequence Capture has been launched from this folder.
$script:sequenceStateFile = Join-Path (Get-Location) '.gcap-sequence.txt'
$lastSequence = 0
if (Test-Path -LiteralPath $script:sequenceStateFile) {
    $storedSequence = 0
    $storedText = (Get-Content -LiteralPath $script:sequenceStateFile -Raw).Trim()
    if ([int]::TryParse($storedText,[ref]$storedSequence)) { $lastSequence = $storedSequence }
}
$script:sequenceNumber = $lastSequence + 1
if ($script:sequenceNumber -gt 999) { $script:sequenceNumber = 1 }
Set-Content -LiteralPath $script:sequenceStateFile -Value $script:sequenceNumber -Encoding ASCII

$script:pngMode = $false
$script:pngFrameNumber = 0
$script:pngTargetImages = 0
$script:pngBaseName = $null
$script:pngOutputFolder = $null
$script:gifOutputFolder = $null
$script:captureOutputFolder = (Get-Location).Path
$script:lastOutputFolder = (Get-Location).Path
function Get-CaptureSettings {
    $script:pngMode = ([string]$outputFormat.SelectedItem -eq 'PNG Sequence')

    if ($script:pngMode) {
        $intervalSeconds = Get-PngIntervalSeconds
        $durationSeconds = Get-PngDurationSeconds
        $script:delayMs = [Math]::Max(100,[int][Math]::Round($intervalSeconds * 1000))
        $script:pngTargetImages = [Math]::Max(1,[int][Math]::Floor($durationSeconds / $intervalSeconds))
        $script:maxFrames = $script:pngTargetImages
        $script:clipCount = 1
        $timer.Interval = $script:delayMs
        Update-PngImageCount
        return
    }

    switch ([string]$fps.SelectedItem) {
        '0.5 FPS' { $script:delayMs = 2000 }
        '2 FPS'   { $script:delayMs = 500 }
        '5 FPS'   { $script:delayMs = 200 }
        default   { $script:delayMs = 1000 }
    }
    $seconds = switch ([string]$limit.SelectedItem) {
        '10 seconds' { 10 }
        '15 seconds' { 15 }
        '30 seconds' { 30 }
        '2 minutes'  { 120 }
        '5 minutes'  { 300 }
        default      { 60 }
    }
    $script:maxFrames = [Math]::Max(1,[int](($seconds * 1000) / $script:delayMs))
    $script:clipCount = [int]$clips.Value
    $timer.Interval = $script:delayMs
}

function Initialize-CaptureOutput {
    $baseFolder = (Get-Location).Path
    $sessionStamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    # Reset stale output state at the start of every capture.
    $script:pngOutputFolder = $null
    $script:gifOutputFolder = $null
    $script:captureOutputFolder = $baseFolder
    $script:lastOutputFolder = $baseFolder

    if ($script:pngMode) {
        $script:pngFrameNumber = 0
        $script:pngBaseName = 'GC-{0}' -f $sessionStamp
        $folderName = $script:pngBaseName
    }
    else {
        # One folder per GIF capture session; all configured clips stay together.
        $folderName = 'GC-{0}-S{1:000}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'),$script:sequenceNumber
    }

    if ($createSubfolder.Checked) {
        $script:captureOutputFolder = Join-Path $baseFolder $folderName
        New-Item -ItemType Directory -Path $script:captureOutputFolder -Force | Out-Null
    }

    $script:lastOutputFolder = $script:captureOutputFolder

    if ($script:pngMode) {
        $script:pngOutputFolder = $script:captureOutputFolder
        Write-ActivityLog ('PNG capture started: {0} images, {1}, {2}; folder: {3}' -f `
            $script:pngTargetImages,[string]$pngInterval.SelectedItem,[string]$pngDuration.SelectedItem,$script:pngOutputFolder)
    }
    else {
        $script:gifOutputFolder = $script:captureOutputFolder
        Write-ActivityLog ('GIF capture started: S{0:000}, {1} clip(s); folder: {2}' -f `
            $script:sequenceNumber,$script:clipCount,$script:gifOutputFolder)
    }
}
function Add-InfoStamp {
    param([System.Drawing.Bitmap]$Bitmap)

    if (-not (Test-InfoStampEnabled)) { return }

    $parts = New-Object 'System.Collections.Generic.List[string]'

    if ($stampDate.Checked) {
        $parts.Add((Get-Date -Format 'yyyyMMdd'))
    }
    if ($stampSession.Checked) {
        $parts.Add(('S{0:000}C{1:000}' -f $script:sequenceNumber,$script:clipNumber))
    }
    if ($stampDate.Checked) {
        $parts.Add((Get-Date -Format 'HH:mm:ss'))
    }    if ($parts.Count -eq 0) { return }

    $textValue = ($parts -join ' | ')
    $graphics = [Drawing.Graphics]::FromImage($Bitmap)
    $renderFontSize = [single](11 * (Get-StampFontScale))
    $font = New-Object Drawing.Font('Segoe UI',$renderFontSize,[Drawing.FontStyle]::Bold)
    $textBrush = New-Object Drawing.SolidBrush((Get-StampForegroundColor))
    $backBrush = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(150,0,0,0))

    try {
        $size = $graphics.MeasureString($textValue,$font)
        $paddingX = 10
        $paddingY = 6
        $boxWidth = [int][Math]::Ceiling($size.Width) + ($paddingX * 2)
        $boxHeight = [int][Math]::Ceiling($size.Height) + ($paddingY * 2)
        $margin = 16

        if ([string]$stampPosition.SelectedItem -eq 'Lower Left') {
            $x = $margin
            $y = [Math]::Max(
                $margin,
                $Bitmap.Height - $boxHeight - $margin
            )
        }
        else {
            # Lower Right: move 64 px upward to avoid the captured
            # taskbar/date-time area.
            $lowerRightOffset = 64

            $x = [Math]::Max(
                $margin,
                $Bitmap.Width - $boxWidth - $margin
            )

            $y = [Math]::Max(
                $margin,
                $Bitmap.Height - $boxHeight - $margin - $lowerRightOffset
            )
        }

        $graphics.FillRectangle($backBrush,$x,$y,$boxWidth,$boxHeight)
        $graphics.DrawString($textValue,$font,$textBrush,($x+$paddingX),($y+$paddingY))
    }
    finally {
        $backBrush.Dispose()
        $textBrush.Dispose()
        $font.Dispose()
        $graphics.Dispose()
    }
}

# Clean capture engine v1
# Get-CaptureSourceFrame owns acquisition; Capture-Frame owns processing and routing;
# PNG frames are written immediately; GIF frames are retained only until Save-CurrentClip.
function Capture-Frame {
    if (-not $script:recording) { return }

    $bitmap = $null
    try {
        $bitmap = Get-CaptureSourceFrame
        if (-not $bitmap) { throw 'The selected capture source returned no bitmap.' }

        if (Test-InfoStampEnabled) {
            if (Get-Command Add-SimulatedInfoStamp -ErrorAction SilentlyContinue) {
                Add-SimulatedInfoStamp -Bitmap $bitmap
            }
            else {
                Add-InfoStamp -Bitmap $bitmap
            }
        }
        Set-PreviewFromCapturedFrame -Bitmap $bitmap


        if ($script:pngMode) {
            $script:pngFrameNumber++
            $fileName = '{0}-{1:0000}.png' -f $script:pngBaseName,$script:pngFrameNumber
            $filePath = Join-Path $script:pngOutputFolder $fileName
            $bitmap.Save($filePath,[Drawing.Imaging.ImageFormat]::Png)
            $script:lastSavedFile = $filePath
            $script:lastOutputFolder = $script:pngOutputFolder
            Write-ActivityLog ('PNG frame {0}/{1} saved: {2}' -f $script:pngFrameNumber,$script:pngTargetImages,$filePath)
            $bitmap.Dispose()
            $bitmap = $null

            if ($script:pngFrameNumber -ge $script:pngTargetImages) {
                Finish-Capture
            }
            return
        }

        # GIF mode owns each bitmap until Save-CurrentClip finalizes/disposes it.
        [void]$script:frames.Add($bitmap)
        $bitmap = $null
        Write-ActivityLog ('GIF frame {0}/{1} captured for C{2:000}.' -f $script:frames.Count,$script:maxFrames,$script:clipNumber)

        if ($script:frames.Count -ge $script:maxFrames) {
            Save-CurrentClip
        }
    }
    catch {
        if ($bitmap) { $bitmap.Dispose() }
        Write-ActivityLog ('Capture failed: {0}' -f $_.Exception.Message)
        Finish-Capture
    }
}

function Save-CurrentClip {
    if ($script:frames.Count -eq 0) { return }

    $timer.Stop()
    $status.Text = ('Encoding S{0:000} C{1:000}...' -f $script:sequenceNumber,$script:clipNumber)
    [Windows.Forms.Application]::DoEvents()

    # Keep the working behavior: save in the folder from which the app was launched.
    $fileName = 'GC-{0}-S{1:000}C{2:000}-{3}.gif' -f `
        (Get-Date -Format 'yyyyMMdd'), `
        $script:sequenceNumber, `
        $script:clipNumber, `
        (Get-Date -Format 'HHmmss')
    $path = Join-Path $script:gifOutputFolder $fileName

    try {
        [SimpleAnimatedGif]::Save($script:frames,$path,$script:delayMs)
        $script:lastSavedFile = $path
        $status.Text = "Last saved: $path"
        Write-ActivityLog ('Saved: {0}' -f (Split-Path -Leaf $path))
    }
    catch {
        $status.Text = 'Encoding failed.'
        Write-ActivityLog ('ERROR: {0}' -f $_.Exception.Message)
        [Windows.Forms.MessageBox]::Show($_.Exception.Message,'Sequence Capture error','OK','Error') | Out-Null
        $script:recording = $false
    }
    finally {
        foreach ($frame in $script:frames) { $frame.Dispose() }
        $script:frames.Clear()
    }

    if (-not $script:recording) { return }

    if ($script:clipNumber -lt $script:clipCount) {
        $script:clipNumber++
        Write-ActivityLog ('Clip C{0:000} started.' -f $script:clipNumber)
        $script:started = [DateTime]::Now
        Capture-Frame
        $timer.Start()
    }
    else {
        Finish-Capture
    }
}

function Finish-Capture {
    $timer.Stop()
    $script:recording = $false
    Write-ActivityLog ('Sequence S{0:000} finished.' -f $script:sequenceNumber)
    $start.Text = 'Start Capture'
    $start.Enabled = $true
    $close.Enabled = $true
    $fps.Enabled = $true
    $limit.Enabled = $true
    $clips.Enabled = $true
    $outputFormat.Enabled = $true
    $monitorSelect.Enabled = $true
    $refreshMonitor.Enabled = $true
    $createSubfolder.Enabled = $true
    $pngInterval.Enabled = $true
    $pngDuration.Enabled = $true
    $stampDate.Enabled = $true
    $stampSession.Enabled = $true
    $stampPosition.Enabled = $true
    $stampSize.Enabled = $true
    $stampColor.Enabled = $true
    $resetCrop.Enabled = ($null -ne $script:cropRectangle)

    if ($script:lastSavedFile) {
        $status.Text = "Last saved: $($script:lastSavedFile)"
    }
    else {
        $status.Text = 'Ready.'
    }
}

function Stop-Capture {
    if (-not $script:recording) { return }
    Save-CurrentClip

    # If Save-CurrentClip rotated because more clips were configured,
    # manual Stop means stop the new clip immediately rather than continue.
    if ($script:recording) {
        Finish-Capture
    }
}
$timer.Add_Tick({
    if (-not $script:recording) { return }
    Capture-Frame
})

$start.Add_Click({
    if ($script:recording) {
        Stop-Capture
        return
    }

    Get-CaptureSettings
    Initialize-CaptureOutput
    foreach ($frame in $script:frames) { $frame.Dispose() }
    $script:frames.Clear()
    $script:clipNumber = 1
    $script:lastSavedFile = $null
    $script:recording = $true
    Write-ActivityLog ('Sequence S{0:000} started; {1} clip(s), {2}' -f $script:sequenceNumber,$script:clipCount,[string]$limit.SelectedItem)
    Write-ActivityLog ('Clip C{0:000} started.' -f $script:clipNumber)
    $script:started = [DateTime]::Now
    $fps.Enabled = $false
    $limit.Enabled = $false
    $clips.Enabled = $false
    $outputFormat.Enabled = $false
    $monitorSelect.Enabled = $false
    $refreshMonitor.Enabled = $false
    $createSubfolder.Enabled = $false
    $pngInterval.Enabled = $false
    $pngDuration.Enabled = $false
    $stampDate.Enabled = $false
    $stampSession.Enabled = $false
    $stampPosition.Enabled = $false
    $stampSize.Enabled = $false
    $stampColor.Enabled = $false
    $resetCrop.Enabled = $false
    $start.Text = 'Stop && Save'
    Capture-Frame
    $timer.Start()
})

$close.Add_Click({
    if ($script:recording) {
        $answer = [Windows.Forms.MessageBox]::Show('Stop and save the current recording before closing?','GIF Capture','YesNoCancel','Question')
        if ($answer -eq 'Cancel') { return }
        if ($answer -eq 'Yes') { Stop-Capture }
        if ($answer -eq 'No') {
            $timer.Stop()
            foreach ($frame in $script:frames) { $frame.Dispose() }
            $script:frames.Clear()
            $script:recording = $false
        }
    }
    $form.Close()
})

$form.Add_FormClosing({
    param($sender,$e)
    if ($script:recording) {
        $e.Cancel = $true
        $close.PerformClick()
    }
})

$form.Add_Shown({
    Refresh-MonitorList
    Update-CropUi
    Write-ActivityLog ('Ready. Sequence S{0:000}' -f $script:sequenceNumber)
})

$form.Add_FormClosed({
    try {
        if ($script:displaySettingsHandler) {
            [Microsoft.Win32.SystemEvents]::remove_DisplaySettingsChanged($script:displaySettingsHandler)
        }
    }
    catch { }
    $displayRefreshTimer.Dispose()
    if ($script:lastCapturedBitmap) {
        $script:lastCapturedBitmap.Dispose()
        $script:lastCapturedBitmap = $null
    }
})
[void]$form.ShowDialog()
if ($preview.Image) { $preview.Image.Dispose() }





















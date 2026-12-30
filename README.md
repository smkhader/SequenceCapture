# Sequence Capture

A lightweight Windows screen-capture tool that records a monitor, or a region of it, as an **animated GIF** or a **PNG image sequence**, with an optional on-image date/time and sequence stamp.

Written in PowerShell with Windows Forms. No installation required.

## Features

- **Two output formats**
  - **Animated GIF**: frame rate (0.5 to 5 FPS), clip length (10 seconds to 5 minutes) and number of clips
  - **PNG Sequence**: image interval (every 0.2 to 10 seconds) and duration, with the image count calculated automatically
- **Monitor selection** with a live preview (multi-monitor aware)
- **Rectangle select**: drag on the preview to capture only a region; **Reset Crop** returns to the full monitor
- **Single-frame capture** to a PNG
- **Info Stamp**: date/time and/or sequence/clip number burned into each image, with a choice of position, size and color
- **Optional subfolder** per capture session
- **Activity Log** showing progress, saved files and errors
- **High-DPI aware**: the window scales evenly on high-resolution displays

## Requirements

- Windows 10 or 11
- Windows PowerShell 5.1 (built into Windows)

## Install

Open **PowerShell**, go to the folder where you want it, and paste **one** of these.
A `Sequence-Capture` folder is created and `Sequence-Capture.exe` is built inside it.

**Option A: no Git needed**
```powershell
$r='https://raw.githubusercontent.com/smkhader/Sequence-Capture/main'; ni Sequence-Capture -ItemType Directory -Force | Out-Null; cd Sequence-Capture; 'Sequence-Capture.ps1','Sequence-Capture.ico','build.bat','README.md' | % { irm "$r/$_" -OutFile $_ }; .\build.bat
```

**Option B: with Git (easier to update)**
```powershell
git clone https://github.com/smkhader/Sequence-Capture.git; cd Sequence-Capture; .\build.bat
```

Then double-click `Sequence-Capture.exe`.

**Updating:** Option A, run the same command again from the same starting folder. Option B, `cd Sequence-Capture; git pull; .\build.bat`

The first build installs the free ps2exe tool (once only). The .exe is built on your own PC, so Windows shows no download warning.

## Usage

### Run the script

```powershell
powershell -ExecutionPolicy Bypass -File .\Sequence-Capture.ps1
```

### Or build an .exe

Run `build.bat`. It installs the [ps2exe](https://github.com/MScholtes/PS2EXE) module the first time, then creates `Sequence-Capture.exe` using `Sequence-Capture.ico`.

### Quick start

1. Choose an **Output format** (Animated GIF or PNG Sequence).
2. Set the capture options.
3. Optional: enable **Create subfolder** and set up the **Info Stamp**.
4. Choose a **Capture source** monitor. Optional: drag a rectangle on the preview to capture a region.
5. Click **Start Capture**. Click **Stop & Save** to finish early.
6. Click **Open Folder** to view your captures.

Tip: minimize the window after recording starts if you don't want it in the capture.

Files are saved to the current working folder and named like `GC-YYYYMMDD-S###C###-HHMMSS.gif` and `SC-YYYYMMDD-HHMMSS-fff.png`.

## Files

| File | Purpose |
|------|---------|
| `Sequence-Capture.ps1` | The application |
| `build.bat` | Builds `Sequence-Capture.exe` with ps2exe |
| `Sequence-Capture.ico` | Application icon |

## Version

**v7.10**: the Info Stamp now moves immediately when you select or reset the crop.

## Author

M. Khader ([@smkhader](https://github.com/smkhader))


# TK300 Monitor

TK300 Monitor updates the built-in LCD on the Kooforway TK300 Mini PC
without using WinRing0. One Windows executable provides a desktop control
panel, silent monitoring after sign-in, and a Windows service that can run
before anyone signs in.

The program reads system statistics through Windows APIs and GPU temperature
through AMD ADLX. It sends the readings directly to the display over USB HID.
It does not install a kernel driver or remove any existing monitoring software.

## What the panel shows

| Field | Reading | Panel address |
| --- | --- | --- |
| TEMP | Radeon 780M GPU temperature in °C | `0x0004` |
| CPU | CPU busy time over the sampling interval | `0x0000` |
| RAM | Percentage of physical memory in use | `0x0020` |
| SSD | Percentage of capacity used on drive C | `0x0024` |

TEMP measures the GPU. SSD measures occupied space, independent of disk activity.
If temperature is unavailable, the monitor skips that field and continues
updating the other three. The panel may retain the last temperature.

## Compatibility

- 64-bit Windows on an x86-64 PC.
- TK300 USB HID display with vendor ID `3767` and product ID `1616` (hex).
- For temperature, the current code selects a Radeon 780M and loads
  `C:\Windows\System32\amdadlx64.dll` from the installed AMD graphics driver.

The monitor discovers the display automatically by USB vendor ID, product
ID and 65-byte HID output report length. It caches the path and searches
again if the cached interface cannot be opened or no longer matches.
If discovery finds multiple matching interfaces, it stops the update
instead of guessing which one to use.

## Build from source

1. Install Lazarus with Free Pascal for Win64. Development used Lazarus 4.8
   and Free Pascal 3.2.2.
2. Open [TK300.lpi](TK300.lpi) in Lazarus.
3. Select the **x64** build mode and choose **Run → Build**.
4. Find the executable at `bin\TK300x64.exe`. The Default build mode produces
   `bin\TK300_dbg.exe` instead.

## Try the display

1. Close any other utility that writes to the panel. Only one TK300 Monitor
   instance can run across Windows sessions.
2. Launch `TK300x64.exe` without arguments.
3. Use **Test GPU Temp** to check the sensor. Enter sample values from 0 to
   100 and select **Preview and Send** to inspect the packets before sending.
4. Enable **Automatic Monitoring** to display live readings.

## Run in the background

| Mode | Command line | When it runs |
| --- | --- | --- |
| Desktop | `TK300x64.exe` | Interactive testing and monitoring |
| Silent | `TK300x64.exe -silent` | In the user's session without a window |
| Service | `TK300x64.exe -service` | Started by the Windows Service Control Manager |

The optional second argument `-t:2500` sets the background wait to 2,500 ms.
For example, run `.\TK300x64.exe -silent -t:2500` in PowerShell.
Sampling and three 50 ms gaps between four reports add to the wait.
Without an override, the first wait is 1,500 ms and subsequent waits are
1,350 ms. A failed update triggers a five-second retry delay.

### Configure automatic startup

**Choose one startup method.** Place the executable in its permanent location
first. For a service, use an administrator-controlled directory such as
`C:\Program Files\TK300`. The service runs as LocalSystem by default.

Open the desktop application and click the copy button beside the desired
PowerShell command. The command uses the running executable's full path and
filename. Review it, close the application, then run the command in an
elevated Windows PowerShell window.

- **Registry** adds `TK300Monitor` under
  `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Run` with `-silent`.
  Monitoring starts at sign-in.
- **System service** creates the automatic `TK300Monitor` service with
  `-service`. Start it immediately with `Start-Service TK300Monitor` or
  let Windows start it at the next boot.

Both commands register the Application log source if needed. For an existing
installation, skip service creation and register just the source once from
elevated Windows PowerShell.

```powershell
if (-not [System.Diagnostics.EventLog]::SourceExists('TK300Monitor')) {
    [System.Diagnostics.EventLog]::CreateEventSource('TK300Monitor', 'Application')
}
```

### Remove automatic startup

Run only the commands for the method you installed, using elevated PowerShell.

**Registry startup**

```powershell
Remove-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run' -Name 'TK300Monitor'
```

**Windows service**

```powershell
Stop-Service TK300Monitor
sc.exe delete TK300Monitor
```

## Diagnostics

For silent and service modes, open **Event Viewer → Windows Logs → Application**
and filter by source **TK300Monitor**.

| Event ID | Meaning |
| --- | --- |
| 100 / 101 | Monitor started / stopped normally |
| 102 | Startup failure or unexpected termination |
| 200 / 201 | Panel update failed / recovered |
| 300 / 301 | GPU temperature unavailable / recovered |

During a continuous outage, the logger reports the first failure and then
one reminder every five minutes per category. Panel and GPU failures are
tracked independently.

If the desktop application reports an existing instance, stop the service
before opening the GUI. For repeated panel errors, check whether Windows
detects the panel and whether another application has exclusive access. Each pending HID write
has a one-second timeout.

## Source guide

| File | Responsibility |
| --- | --- |
| [TK300.lpr](TK300.lpr) | Startup mode and single-instance control |
| [frmmain.pas](src/frmmain.pas) | Desktop controls, setup commands and packet encoder |
| [tkbkg.pas](src/tkbkg.pas) | Service lifecycle, polling and byte-by-byte protocol notes |
| [hiddevice.pas](src/hiddevice.pas) | Automatic panel discovery and interface validation |
| [panelio.pas](src/panelio.pas) | USB HID writes, timeout and cancellation |
| [amdtemp.pas](src/amdtemp.pas) | AMD ADLX interface and temperature readings |
| [systemstats.pas](src/systemstats.pas) | CPU, memory and volume statistics |
| [winevent.pas](src/winevent.pas) | Windows event reporting and repeat suppression |

Each field uses a separate 65-byte HID write buffer. The panel-specific
frame uses a CRC-16/MODBUS checksum. It is not a standard Modbus RTU request.
See [the protocol notes](src/tkbkg.pas) for offsets and a worked example.

## License

Copyright © 2026 Eric Hoffman. Distributed under the [MIT License](LICENSE).

TK300 Monitor is an independent project unaffiliated with Kooforway or AMD.
AMD ADLX is supplied by the installed graphics driver and remains subject
to AMD's applicable license terms.

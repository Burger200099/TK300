unit TKBkg;

{$mode objfpc}{$H+}

// TK300 background monitor and panel protocol
// ============================================
// Both service and standalone modes use Monitor. UpdatePanel collects one
// sample and sends up to four independent USB HID output reports. The GUI
// and this unit share Device, AddrMap and Packet in frmMain.pas.
// PanelIO defines TReport and handles timed, cancellable writes.
//
// What is Modbus here?
// Only the checksum algorithm is CRC-16/MODBUS. This is a panel-specific
// frame, not a standard Modbus RTU write. In particular, do not interpret
// 10 hex as a standard Write Multiple Registers request. The code sends
// neither a register count nor a following byte count in that format.
//
// Windows write buffer (VID 3767, PID 1616, both hex)
// Offsets are decimal, zero based, inclusive. Byte values below are hex.
// Each WritePanel supplies all 65 bytes, including the report ID slot.
//
//  Offset   Bytes       Meaning in this encoder
//   0       00          Windows HID report ID slot, outside the panel frame
//   1..2    5A A5       Fixed frame header
//   3       0D          13 bytes follow through the CRC (offsets 4..16)
//   4       10          Fixed command byte, presumed write
//   5..6    00 AA       Field address, high byte first. AA = AddrMap[I]
//   7..13   00 x 7      Reserved here as zeros, included in the checksum
//  14       VV          Unsigned integer reading, one binary byte
//  15..16   LL HH       CRC low byte first, then high byte
//  17..64   00 x 48     HID padding, outside the length and checksum
//
// Offsets 7..14 look like a big-endian 64-bit value, but Packet accepts
// only a Byte. Only offset 14 varies with the reading. The firmware's
// interpretation of the upper seven bytes is unconfirmed. No ASCII,
// decimal point, unit suffix or percent sign is sent.
//
//  Index   Address   Reading
//    0      0004     Radeon 780M GPU temperature, rounded degrees C
//    1      0000     CPU busy time over the sample interval, percent
//    2      0020     Physical memory load, percent
//    3      0024     Capacity used on volume C, percent (not disk activity)
//
// CRC recipe: start at FFFF. For each byte from 4 through 14, XOR it into
// the low byte of the accumulator. Shift right eight times, XORing A001
// after each shift whose outgoing bit was 1. No final XOR. The address
// and the seven zeros count. The header, length and HID padding do not.
//
// Example: 45 degrees C = 2D hex at address 0004. CRC = F9A0.
//   ID | header | len | cmd | addr  | value                   | CRC
//   00 | 5A A5  | 0D  | 10  | 00 04 | 00 00 00 00 00 00 00 2D | A0 F9
// Append 48 zero bytes. The bars are visual separators only. A successful
// write confirms the host accepted the bytes. This code reads no reply
// and cannot verify that the panel displayed the new number.
interface

procedure RunBackground(AsService: Boolean);

implementation

uses
  Windows, SysUtils, PanelIO, frmMain, SystemStats, AMDTemp, WinEvent;

const
  Svc: PAnsiChar = 'TK300Monitor';

var
  // One manual-reset event connects the service callback to both waits.
  // The handler signals it once. The monitor owns cleanup and never resets it.
  DoneEvent: THandle;
  MonitorDelay: DWORD;
  StatusHandle: PtrUInt;

  // The dispatcher expects a null pair after the last service entry.
  // Global zero initialization supplies that terminator in Table[1].
  Table: array[0..1] of record
    Name: PAnsiChar;
    Proc: Pointer;
  end;

// Windows Service Control Manager functions

function Dispatch(P: Pointer): LongBool; stdcall;
  external 'advapi32.dll'
  name 'StartServiceCtrlDispatcherA';

function RegisterCtrl(
  N: PAnsiChar;
  P: Pointer
): PtrUInt; stdcall;
  external 'advapi32.dll'
  name 'RegisterServiceCtrlHandlerA';

function ReportStatus(
  H: PtrUInt;
  P: Pointer
): LongBool; stdcall;
  external 'advapi32.dll'
  name 'SetServiceStatus';

// Report current service state to Windows

procedure Report(State: DWORD; Err: DWORD = 0);
var
  S: TServiceStatus;
begin
  FillChar(S, SizeOf(S), 0);

  S.dwServiceType := SERVICE_WIN32_OWN_PROCESS;
  S.dwCurrentState := State;
  S.dwWin32ExitCode := Err;

  if State = SERVICE_RUNNING then
    S.dwControlsAccepted :=
      SERVICE_ACCEPT_STOP or
      SERVICE_ACCEPT_SHUTDOWN;

  if State = SERVICE_STOP_PENDING then
  begin
    // Windows receives a ten-second estimate for cleanup. This hint
    // does not impose a timeout on the worker or cancel a pending write.
    S.dwCheckPoint := 1;
    S.dwWaitHint := 10000;
  end;

  ReportStatus(StatusHandle, @S);
end;

// Handle service stop and Windows shutdown

procedure Control(Code: DWORD); stdcall;
begin
  if Code in [
    SERVICE_CONTROL_STOP,
    SERVICE_CONTROL_SHUTDOWN
  ] then
  begin
    Report(SERVICE_STOP_PENDING);
    SetEvent(DoneEvent);
  end;
end;

// Collect statistics and update physical display

procedure UpdatePanel;
var
  V: array[0..3] of Integer;
  I: Integer;
  R: TReport;
  H: THandle;
begin
  // Keep signed samples until the availability check. Passing -1 to
  // Packet's Byte parameter could otherwise produce 255 or a range error.
  // A failed GPU read closes ADLX so the next cycle can initialize afresh.
  V[0] := -1;

  // Initialize ADLX if necessary.
  // InitAMDTemperature returns immediately
  // when already initialized.

  if InitAMDTemperature then
  begin
    V[0] := Round(GetGPUTemperature);

    if V[0] < 0 then
      CloseAMDTemperature;
  end;

  if V[0] < 0 then
    LogFault(mfGPU, AMDTemperatureError + ' Remaining fields will still be sent.')
  else
    LogRecovery(mfGPU);

  V[1] := GetCPUUsage;
  V[2] := GetRAMUsage;
  V[3] := GetSSDUsage('C');

  // Open once per batch. A later cycle can reopen the device after
  // a transient failure, provided its configured HID path still matches.
  H := OpenPanel(frmMain.Device);

  try
    for I := 0 to 3 do
    begin
      // Skip unavailable measurements
      if V[I] < 0 then
        Continue;

      // Index I must match the address table above. An omitted reading
      // does not clear its field. A later failure cannot undo earlier writes.
      R := Packet(AddrMap[I], V[I]);

      if not WritePanel(H, R, DoneEvent) then Exit;

      // Interruptible delay between HID reports
      if (I < 3) and
         (WaitForSingleObject(DoneEvent, 50)
          <> WAIT_TIMEOUT) then
        Exit;
    end;

  finally
    ClosePanel(H);
  end;
  // A cancelled batch exits through finally without reporting recovery.
  LogRecovery(mfUpdate);
end;

// Optional second argument for -service or -silent, e.g. -silent -t:2000.
// The value is the actual wait in milliseconds. HID writes and sampling
// add to the elapsed cycle time. Zero internally means use legacy timing.
function ParseMonitorDelay(const Arg: string): DWORD;
var
  I: Integer;
  Value: Int64;
begin
  Result := 0;
  if (Length(Arg) < 4) or not SameText(Copy(Arg, 1, 3), '-t:') then
    Exit;

  // Accept decimal digits only. Avoid a busy loop (0) and the Windows
  // INFINITE sentinel. Invalid or missing values keep the old defaults.
  for I := 4 to Length(Arg) do
    if not (Arg[I] in ['0'..'9']) then
      Exit;

  if TryStrToInt64(Copy(Arg, 4, MaxInt), Value) and
     (Value > 0) and (Value < Int64(High(DWORD))) then
    Result := DWORD(Value);
end;

// Background monitoring loop

procedure Monitor(const Mode: string);
var
  Delay, WaitResult: DWORD;
begin
  try
    // Seed the cumulative counters before waiting for the first sample.
    // This call is outside the retry block, so a startup failure propagates.
    ResetCPUUsage;

    Delay := MonitorDelay;
    if Delay = 0 then
      Delay := 1500;

    LogInfo(EventStarted, Mode + ' started. Initial wait: ' +
      UIntToStr(Delay) + ' ms.');
    while True do
    begin
      WaitResult := WaitForSingleObject(DoneEvent, Delay);
      if WaitResult = WAIT_OBJECT_0 then Break;
      if WaitResult <> WAIT_TIMEOUT then RaiseLastOSError;
      try
        UpdatePanel;

        // Only the default timing compensates for the three HID waits.
        // With four writes, 1350 + 3 * 50 gives roughly 1500 ms per pass,
        // plus sampling and I/O time. Skipped fields can shorten the pass.
        Delay := MonitorDelay;
        if Delay = 0 then
          Delay := 1350;

      except
        on E: Exception do
        begin
          LogFault(mfUpdate, E.Message + ' Retrying in five seconds.');
          OutputDebugStringA(
            PAnsiChar('TK300: ' + E.Message)
          );

          // Retry after five seconds
          Delay := 5000;
        end;
      end;
    end;

  finally
    CloseAMDTemperature;
  end;
  LogInfo(EventStopped, Mode + ' stopped.');
end;

// Windows service entry point

procedure ServiceMain(
  Argc: DWORD;
  Argv: Pointer
); stdcall;
var
  Err: DWORD;
begin
  StatusHandle := RegisterCtrl(
    Svc, @Control
  );

  if StatusHandle = 0 then
  begin
    LogError(EventFatal, 'Cannot register service handler: ' +
      SysErrorMessage(GetLastError));
    Exit;
  end;

  Err := 0;

  Report(SERVICE_RUNNING);

  try
    Monitor('TK300 service');
  except
    on E: Exception do
    begin
      Err := 1064; // ERROR_EXCEPTION_IN_SERVICE
      LogError(EventFatal, 'Service terminated: ' + E.Message);
    end;
    else
    begin
      Err := 1064;
      LogError(EventFatal, 'Service terminated unexpectedly.');
    end;
  end;

  Report(SERVICE_STOPPED, Err);
end;

// Public entry point for both background modes

procedure RunBackground(AsService: Boolean);
begin
  // Read once before Windows can call ServiceMain on another thread.
  MonitorDelay := ParseMonitorDelay(ParamStr(2));
  IsMultiThread := True;

  // Unnamed, manual reset, initially unsignaled. Create it before
  // registering the callback and keep it alive until Dispatch returns.
  DoneEvent := CreateEvent(
    nil, True, False, nil
  );

  if DoneEvent = 0 then
    RaiseLastOSError;

  try
    if AsService then
    begin
      Table[0].Name := Svc;
      Table[0].Proc := @ServiceMain;

      if not Dispatch(@Table[0]) then
      begin
        ExitCode := GetLastError;
        LogError(EventFatal, 'Service dispatcher failed: ' + SysErrorMessage(ExitCode));
      end;
    end
    else
      Monitor('TK300 silent monitor');

  finally
    CloseHandle(DoneEvent);
  end;
end;

end.

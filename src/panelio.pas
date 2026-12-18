unit PanelIO;

{$mode objfpc}{$H+}

interface

uses Windows, SysUtils, HIDDevice;

const
  WriteTimeoutMs = 1000;

type
  TReport = array[0..TK300_REPORT_SIZE - 1] of Byte;

function OpenPanel: THandle;
function WritePanel(var H: THandle; const Report: TReport; StopEvent: THandle = 0): Boolean;
procedure ClosePanel(var H: THandle);

implementation

{ **********************************************************
  function CancelRequest
  Ask Windows to cancel the specified overlapped write.
********************************************************** }
function CancelRequest(H: THandle; Op: POverlapped): BOOL; stdcall;
  external 'kernel32.dll' name 'CancelIoEx';

var
  // Only one writer runs (GUI thread OR background monitor). Keep the
  // report and OVERLAPPED alive even if a driver delays cancellation.
  Buffer: TReport;
  Op: TOverlapped;
  Retired: THandle;

{ **********************************************************
  procedure ClosePanel
  Close the active panel handle and clear the caller's copy.
********************************************************** }
procedure ClosePanel(var H: THandle);
begin
  if H <> 0 then
    CloseHandle(H);
  H := 0;
end;

{ **********************************************************
  procedure ReapCancelled
  Release a cancelled request only after Windows signals completion.
********************************************************** }
procedure ReapCancelled;
begin
  if Retired <> 0 then
  begin
    if WaitForSingleObject(Op.hEvent, 0) <> WAIT_OBJECT_0 then
      raise Exception.Create('Previous HID write is still cancelling');
    ClosePanel(Retired);
    CloseHandle(Op.hEvent);
    Op.hEvent := 0;
  end;
end;

{ **********************************************************
  function OpenPanel
  Open the HID interface for overlapped writes.
********************************************************** }
function OpenPanel: THandle;
begin
  ReapCancelled;
  Result := OpenTK300Device;
end;

{ **********************************************************
  function AwaitWrite
  Wait for completion, shutdown or timeout. Shutdown returns False.
********************************************************** }
function AwaitWrite(var H: THandle; StopEvent: THandle; out Written: DWORD): Boolean;
var
  Events: array[0..1] of THandle;
  Count, Status, Err: DWORD;
begin
  Events[0] := Op.hEvent;
  Events[1] := StopEvent;
  Count := 1 + Ord(StopEvent <> 0);
  Status := WaitForMultipleObjects(Count, PWOHandleArray(@Events), False, WriteTimeoutMs);
  Err := GetLastError;
  Result := Status = WAIT_OBJECT_0;
  if Result then
  begin
    if not GetOverlappedResult(H, Op, Written, False) then
      RaiseLastOSError;
  end
  else
  begin
    // Cancellation is asynchronous and may race normal completion.
    // Retain the handle and buffer until the completion event signals.
    CancelRequest(H, @Op);
    Retired := H;
    H := 0;
    if Status = WAIT_TIMEOUT then
      raise Exception.CreateFmt('HID write timed out after %d ms', [WriteTimeoutMs]);
    if Status <> WAIT_OBJECT_0 + 1 then
      RaiseLastOSError(Err);
  end;
end;

{ **********************************************************
  function WritePanel
  Send one complete report. Shutdown returns False and I/O errors raise exceptions.
********************************************************** }
function WritePanel(var H: THandle; const Report: TReport; StopEvent: THandle): Boolean;
var
  Written: DWORD;
begin
  ReapCancelled;
  Result := (StopEvent = 0) or (WaitForSingleObject(StopEvent, 0) <> WAIT_OBJECT_0);
  if Result then
  begin
    Buffer := Report;
    FillChar(Op, SizeOf(Op), 0);
    Op.hEvent := CreateEvent(nil, True, False, nil);
    if Op.hEvent = 0 then
      RaiseLastOSError;
    try
      if not WriteFile(H, Buffer, SizeOf(Buffer), Written, @Op) then
      begin
        if GetLastError <> ERROR_IO_PENDING then
          RaiseLastOSError;
        Result := AwaitWrite(H, StopEvent, Written);
      end;
      if Result and (Written <> SizeOf(Buffer)) then
        raise Exception.CreateFmt('Incomplete HID write (%d of %d bytes)', [Written, SizeOf(Buffer)]);
    finally
      if Retired = 0 then
        CloseHandle(Op.hEvent);
    end;
  end;
end;

finalization
  // Never block shutdown on a broken driver. Windows reclaims any
  // still-pending request and its two handles when the process exits.
  if (Retired <> 0) and (WaitForSingleObject(Op.hEvent, 0) = WAIT_OBJECT_0) then
    ReapCancelled;
end.

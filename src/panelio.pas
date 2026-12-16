unit PanelIO;

{$mode objfpc}{$H+}

interface

uses Windows, SysUtils;

const
  WriteTimeoutMs = 1000;

type
  TReport = array[0..64] of Byte;

function OpenPanel(const Path: string): THandle;
// False means the service requested shutdown. I/O failures raise exceptions.
function WritePanel(var H: THandle; const Report: TReport;
  StopEvent: THandle = 0): Boolean;
procedure ClosePanel(var H: THandle);

implementation

function CancelRequest(H: THandle; Op: POverlapped): BOOL; stdcall;
  external 'kernel32.dll' name 'CancelIoEx';

var
  // Only one writer runs (GUI thread OR background monitor). Keep the
  // report and OVERLAPPED alive even if a driver delays cancellation.
  Buffer: TReport;
  Op: TOverlapped;
  Retired: THandle;

procedure ClosePanel(var H: THandle);
begin
  if H <> 0 then CloseHandle(H);
  H := 0;
end;

procedure ReapCancelled;
begin
  if Retired = 0 then Exit;
  if WaitForSingleObject(Op.hEvent, 0) <> WAIT_OBJECT_0 then
    raise Exception.Create('Previous HID write is still cancelling');
  ClosePanel(Retired);
  CloseHandle(Op.hEvent);
  Op.hEvent := 0;
end;

function OpenPanel(const Path: string): THandle;
begin
  ReapCancelled;
  Result := CreateFileW(PWideChar(UTF8Decode(Path)), GENERIC_WRITE,
    FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING,
    FILE_FLAG_OVERLAPPED, 0);
  if Result = INVALID_HANDLE_VALUE then RaiseLastOSError;
end;

function WritePanel(var H: THandle; const Report: TReport;
  StopEvent: THandle): Boolean;
var
  Events: array[0..1] of THandle;
  Count, Written, Status, Err: DWORD;
begin
  Result := False;
  ReapCancelled;
  if (StopEvent <> 0) and (WaitForSingleObject(StopEvent, 0) = WAIT_OBJECT_0) then
    Exit;

  Buffer := Report;
  FillChar(Op, SizeOf(Op), 0);
  Op.hEvent := CreateEvent(nil, True, False, nil);
  if Op.hEvent = 0 then RaiseLastOSError;
  try
    if not WriteFile(H, Buffer, SizeOf(Buffer), Written, @Op) then
    begin
      if GetLastError <> ERROR_IO_PENDING then RaiseLastOSError;
      Events[0] := Op.hEvent;
      Events[1] := StopEvent;
      Count := 1 + Ord(StopEvent <> 0);
      Status := WaitForMultipleObjects(Count, PWOHandleArray(@Events),
        False, WriteTimeoutMs);
      if Status <> WAIT_OBJECT_0 then
      begin
        Err := GetLastError;
        // Cancellation is asynchronous and may race normal completion.
        // Transfer ownership until the completion event signals. Never
        // reuse the buffer or queue another report while it is pending.
        CancelRequest(H, @Op);
        Retired := H;
        H := 0;
        if Status = WAIT_OBJECT_0 + 1 then Exit;
        if Status = WAIT_TIMEOUT then
          raise Exception.CreateFmt('HID write timed out after %d ms', [WriteTimeoutMs]);
        RaiseLastOSError(Err);
      end;
      if not GetOverlappedResult(H, Op, Written, False) then RaiseLastOSError;
    end;
    if Written <> SizeOf(Buffer) then
      raise Exception.CreateFmt('Incomplete HID write (%d of %d bytes)',
        [Written, SizeOf(Buffer)]);
    Result := True;
  finally
    if Retired = 0 then CloseHandle(Op.hEvent);
  end;
end;

finalization
  // Never block shutdown on a broken driver. Windows reclaims any
  // still-pending request and its two handles when the process exits.
  if (Retired <> 0) and (WaitForSingleObject(Op.hEvent, 0) = WAIT_OBJECT_0) then
    ReapCancelled;
end.

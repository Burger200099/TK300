unit WinEvent;

{$mode objfpc}{$H+}

interface

// Event Viewer > Windows Logs > Application. Run the setup command once
// as administrator so Event Viewer can render the single message string.
// Monitoring itself never needs permission to edit the registry.
const
  EventSourceName = 'TK300Monitor';
  RegisterSourceCommand =
    'if (-not [System.Diagnostics.EventLog]::SourceExists(''TK300Monitor'')) ' +
    '{ [System.Diagnostics.EventLog]::CreateEventSource(''TK300Monitor'', ''Application'') }; ';

  EventStarted = 100;
  EventStopped = 101;
  EventFatal = 102;
  EventUpdateFailed = 200;
  EventUpdateRecovered = 201;
  EventGPUFailed = 300;
  EventGPURecovered = 301;

type
  TMonitorFault = (mfUpdate, mfGPU);

procedure LogInfo(ID: Cardinal; const Msg: string);
procedure LogError(ID: Cardinal; const Msg: string);
procedure LogFault(Kind: TMonitorFault; const Detail: string);
procedure LogRecovery(Kind: TMonitorFault);

implementation

uses Windows, SysUtils;

const
  ReminderMs = 5 * 60 * 1000;
  FailureID: array[TMonitorFault] of DWORD = (EventUpdateFailed, EventGPUFailed);
  RecoveryID: array[TMonitorFault] of DWORD = (EventUpdateRecovered, EventGPURecovered);
  Severity: array[TMonitorFault] of Word = (EVENTLOG_ERROR_TYPE, EVENTLOG_WARNING_TYPE);
  Subject: array[TMonitorFault] of string = ('Panel update', 'GPU temperature');

var
  // Only the monitoring thread updates these records. The service control
  // callback signals an event and never performs synchronous log writes.
  Faults: array[TMonitorFault] of record
    Active: Boolean;
    LastReport: QWord;
    Suppressed: QWord;
  end;

procedure Emit(Level: Word; ID: DWORD; const Msg: string);
var
  Source: THandle;
  Text: UnicodeString;
  Arg: PWideChar;
begin
  // Logging is best effort. A disabled or full log must never stop the
  // display, change the retry interval or recursively log its own errors.
  try
    Text := Copy(UTF8Decode(Msg), 1, 8000);
    Arg := PWideChar(Text);
    Source := RegisterEventSourceW(nil, EventSourceName);
    if Source <> 0 then
    try
      if ReportEventW(Source, Level, 0, ID, nil, 1, 0, @Arg, nil) then Exit;
    finally
      DeregisterEventSource(Source);
    end;
    OutputDebugStringW(PWideChar(UnicodeString('TK300 event log unavailable: ') + Text));
  except
    OutputDebugStringA('TK300 event logging failed');
  end;
end;

procedure LogInfo(ID: Cardinal; const Msg: string);
begin
  Emit(EVENTLOG_INFORMATION_TYPE, ID, Msg);
end;

procedure LogError(ID: Cardinal; const Msg: string);
begin
  Emit(EVENTLOG_ERROR_TYPE, ID, Msg);
end;

function RepeatSummary(Count: QWord): string;
begin
  if Count = 0 then Exit('');
  Result := ' Additional failures suppressed: ' + UIntToStr(Count) + '.';
end;

procedure LogFault(Kind: TMonitorFault; const Detail: string);
var
  Tick: QWord;
begin
  // One immediate event per outage, then at most one reminder per five
  // minutes even if a driver returns different messages on each attempt.
  Tick := GetTickCount64;
  with Faults[Kind] do
  begin
    if Active and (Tick - LastReport < ReminderMs) then
    begin
      Inc(Suppressed);
      Exit;
    end;
    Emit(Severity[Kind], FailureID[Kind], Subject[Kind] + ' failed. ' +
      Detail + RepeatSummary(Suppressed));
    Active := True;
    LastReport := Tick;
    Suppressed := 0;
  end;
end;

procedure LogRecovery(Kind: TMonitorFault);
begin
  with Faults[Kind] do
  begin
    if not Active then Exit;
    LogInfo(RecoveryID[Kind], Subject[Kind] + ' recovered.' +
      RepeatSummary(Suppressed));
    Active := False;
    Suppressed := 0;
  end;
end;

end.

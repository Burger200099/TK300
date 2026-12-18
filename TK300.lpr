program TK300;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  {$IFDEF HASAMIGA}
  athreads,
  {$ENDIF}
  Interfaces,
  Forms, SystemStats, TKBkg, SysUtils, frmMain, WinEvent, PanelIO, HIDDevice
  {$IFDEF WINDOWS}, Windows {$ENDIF};

{$R *.res}

{$IFDEF WINDOWS}
const
  MutexName = 'Global\TK300Monitor_3767_1616';
{$ENDIF}

var
  {$IFDEF WINDOWS}
  MutexHandle: THandle;
  MutexError: DWORD;
  {$ENDIF}

  ServiceMode: Boolean;
  SilentMode: Boolean;

begin
  ServiceMode := SameText(ParamStr(1), '-service');
  SilentMode := SameText(ParamStr(1), '-silent');

  {$IFDEF WINDOWS}
  // Prevent multiple instances across Windows sessions
  MutexHandle := CreateMutex(nil, False, PChar(MutexName));
  MutexError := GetLastError;

  if (MutexHandle = 0) or
     (MutexError = ERROR_ALREADY_EXISTS) then
  begin
    if MutexHandle <> 0 then
      CloseHandle(MutexHandle);

    if ServiceMode or SilentMode then
      LogError(EventFatal, 'Cannot start background monitor: ' + SysErrorMessage(MutexError))
    else
      Windows.MessageBox(
        0,
        'TK300 Monitor is already running or the mutex is inaccessible.',
        'TK300 Monitor',
        MB_OK or MB_ICONINFORMATION
      );

    ExitCode := 1;
    Exit;
  end;
  {$ENDIF}

  try
    // Background modes
    if ServiceMode or SilentMode then
    begin
      try
        {$IFDEF WINDOWS}
        RunBackground(ServiceMode);
        {$ELSE}
        RunBackground(False);
        {$ENDIF}
      except
        on E: Exception do
        begin
          LogError(EventFatal, 'Background monitor terminated: ' + E.Message);
          ExitCode := 1;
        end;
      end;

      Exit;
    end;

    // Normal GUI mode
    RequireDerivedFormResource := True;
  Application.Scaled:=True;

    {$PUSH}{$WARN 5044 OFF}
    Application.MainFormOnTaskbar := True;
    {$POP}

    Application.Initialize;
    Application.CreateForm(TFormMain, FormMain);
    Application.Run;

  finally
    {$IFDEF WINDOWS}
    CloseHandle(MutexHandle);
    {$ENDIF}
  end;
end.

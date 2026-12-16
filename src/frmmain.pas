unit frmMain;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Forms, Controls, Graphics, Dialogs, StdCtrls, ExtCtrls,
  Buttons, Interfaces, Clipbrd, PanelIO, SystemStats, amdtemp;

const
  Device =
    '\\?\hid#vid_3767&pid_1616#7&5c6094&0&0000#' +
    '{4d1e55b2-f16f-11cf-88cb-001111000030}';
  AddrMap: array[0..3] of Byte =
    ($04, $00, $20, $24);
  Names: array[0..3] of string =
    ('TEMP C', 'CPU %', 'RAM %', 'SSD %');

type
  TReport = PanelIO.TReport;

  { TFormMain }

  TFormMain = class(TForm)
    Button1: TButton;
    btnTestGPU: TButton;
    chkAuto: TCheckBox;
    Edit1: TEdit;
    Edit2: TEdit;
    Edit3: TEdit;
    Edit4: TEdit;
    Edit5: TEdit;
    Edit6: TEdit;
    ImageList1: TImageList;
    Label1: TLabel;
    Label2: TLabel;
    Label3: TLabel;
    Label4: TLabel;
    Label5: TLabel;
    Label6: TLabel;
    Panel1: TPanel;
    SpeedButton1: TSpeedButton;
    SpeedButton2: TSpeedButton;
    Timer1: TTimer;
    procedure btnTestGPUClick(Sender: TObject);
    procedure chkAutoChange(Sender: TObject);
    procedure CopyCommand(Sender: TObject);
    procedure DoSend(Sender: TObject);
    procedure FormCreate(Sender: TObject);
    procedure FormDestroy(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    E: array[0..3] of TEdit;
  public
    procedure SetAutomaticMode(FEnabled: Boolean);
    procedure SendAutomaticValues;

  end;

var
  FormMain: TFormMain;

  function Packet(A, V: Byte): TReport;

implementation

uses WinEvent;

{$R *.lfm}

function Packet(A, V: Byte): TReport;
var
  C: Word;
  I, J: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);

  // HID report ID
  Result[0] := $00;

  // Packet header
  Result[1] := $5A;
  Result[2] := $A5;

  // Payload length including CRC
  Result[3] := 13;

  // Proposed write command
  Result[4] := $10;

  // Register address
  Result[5] := $00;
  Result[6] := A;

  // Proposed big-endian 64-bit value.
  // Bytes 7 through 13 are already zero.
  Result[14] := V;

  // CRC-16/MODBUS
  C := $FFFF;

  for I := 4 to 14 do
  begin
    C := C xor Result[I];

    for J := 1 to 8 do
    begin
      if Odd(C) then
        C := (C shr 1) xor $A001
      else
        C := C shr 1;
    end;
  end;

  Result[15] := Lo(C);
  Result[16] := Hi(C);
end;

{ TFormMain }

procedure TFormMain.DoSend(Sender: TObject);
var
  R: array[0..3] of TReport;
  I, J, V: Integer;
  S: string;
  H: THandle;
begin
  S := 'Experimental writes to 3767:1616' +
       ' (padding omitted)' + LineEnding;

  // Validate all four edits before sending anything
  for I := 0 to 3 do
  begin
    if not TryStrToInt(E[I].Text, V)
       or (V < 0)
       or (V > 100) then
    begin
      ShowMessage(Names[I] +
        ' must be between 0 and 100');
      Exit;
    end;

    R[I] := Packet(AddrMap[I], V);

    S := S + LineEnding +
         Names[I] + LineEnding;

    for J := 0 to 16 do
      S := S + IntToHex(R[I, J], 2) + ' ';
  end;

  // Preview packets before writing
  if MessageDlg(
    S + LineEnding + 'Send once?',
    mtConfirmation,
    [mbYes, mbNo],
    0
  ) <> mrYes then
    Exit;

  // Open the Windows HID device
  H := OpenPanel(Device);

  try
    for I := 0 to 3 do
    begin
      WritePanel(H, R[I]);

      Sleep(50);
    end;
  finally
    ClosePanel(H);
  end;

  ShowMessage(
    'Four reports written. Check the display.'
  );
end;

procedure TFormMain.chkAutoChange(Sender: TObject);
begin
  try
    SetAutomaticMode(chkAuto.Checked);
  except
    on Ex: Exception do
    begin
      chkAuto.Checked := False;
      SetAutomaticMode(False);

      ShowMessage(
        'Unable to start monitoring:' +
        LineEnding + Ex.Message
      );
    end;
  end;
end;

procedure TFormMain.btnTestGPUClick(Sender: TObject);
var
  Temp: Double;
begin
  if not InitAMDTemperature then
  begin
    ShowMessage(
      'ADLX initialization failed.' +
      LineEnding + LineEnding +
      AMDTemperatureError
    );

    Exit;
  end;

  try
    Temp := GetGPUTemperature;

    if Temp < 0 then
      ShowMessage('Temperature reading failed.' + LineEnding + LineEnding +
        AMDTemperatureError)
    else
      ShowMessage(Format('Radeon 780M Temperature: %.1f °C',
        [Temp]));

  finally
    CloseAMDTemperature;
  end;
end;

procedure TFormMain.CopyCommand(Sender: TObject);
begin
  // Copy the entire field, regardless of the visible or selected range.
  if Sender = SpeedButton1 then
    Clipboard.AsText := Edit5.Text
  else if Sender = SpeedButton2 then
    Clipboard.AsText := Edit6.Text;
end;

procedure TFormMain.FormCreate(Sender: TObject);
var
  InstalledExe: string;
begin
  // Install first. Both startup methods refer to this exact executable.
  // Double quotes protect spaces in the Windows command line. QuotedStr
  // then escapes apostrophes for a single-quoted PowerShell argument.
  InstalledExe := '"' + ExtractFilePath(ParamStr(0)) +
    ExtractFileName(ParamStr(0)) + '"';
  Edit5.Text := RegisterSourceCommand +
    'New-ItemProperty -Path ''HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'' ' +
    '-Name ''TK300Monitor'' -PropertyType String -Value ' +
    QuotedStr(InstalledExe + ' -silent') + ' -Force';
  Edit6.Text := RegisterSourceCommand +
    'New-Service -Name ''TK300Monitor'' -BinaryPathName ' +
    QuotedStr(InstalledExe + ' -service') +
    ' -DisplayName ''TK300 Hardware Monitor'' -StartupType Automatic';
  Edit5.SelStart := 0;
  Edit6.SelStart := 0;
  E[0] := Edit1;  // Temperature
  E[1] := Edit2;  // CPU
  E[2] := Edit3;  // RAM
  E[3] := Edit4;  // SSD

  Timer1.Enabled := False;
  Timer1.Interval := 1500;

  chkAuto.Checked := False;

  Caption := 'TK300 Monitor - Manual';
  if not InitAMDTemperature then
    ShowMessage('ADLX initialization failed: ' +
      AMDTemperatureError);
end;

procedure TFormMain.FormDestroy(Sender: TObject);
begin
  Timer1.Enabled := False;
  CloseAMDTemperature;
end;

procedure TFormMain.Timer1Timer(Sender: TObject);
begin
  Timer1.Enabled := False;

  try
    try
      SendAutomaticValues;

      Caption :=
        'TK300 Monitor - Automatic - ' +
        FormatDateTime('hh:nn:ss', Now);

    except
      on Ex: Exception do
      begin
        chkAuto.Checked := False;
        SetAutomaticMode(False);

        ShowMessage(
          'Automatic monitoring stopped.' +
          LineEnding + LineEnding +
          Ex.Message
        );
      end;
    end;

  finally
    Timer1.Enabled := chkAuto.Checked;
  end;
end;

procedure TFormMain.SetAutomaticMode(FEnabled: Boolean);
begin
  Timer1.Enabled := False;

  if FEnabled then
    ResetCPUUsage;

  Edit1.ReadOnly := FEnabled;
  Edit2.ReadOnly := FEnabled;
  Edit3.ReadOnly := FEnabled;
  Edit4.ReadOnly := FEnabled;

  Button1.Enabled := not FEnabled;

  if FEnabled then
  begin
    Caption := 'TK300 Monitor - Automatic';
    Timer1.Enabled := True;
  end
  else
    Caption := 'TK300 Monitor - Manual';
end;

procedure TFormMain.SendAutomaticValues;
var
  H: THandle;
  R: TReport;
  Values: array[0..3] of Integer;
  I: Integer;
  Temp: Double;
begin
  // Collect live measurements
  Temp := GetGPUTemperature;

  if Temp >= 0 then
    Values[0] := Round(Temp)
  else
    Values[0] := -1;

  Values[1] := GetCPUUsage;
  Values[2] := GetRAMUsage;
  Values[3] := GetSSDUsage('C');

  // Update the four edits
  for I := 0 to 3 do
  begin
    if Values[I] >= 0 then
      E[I].Text := IntToStr(Values[I])
    else
      E[I].Text := 'N/A';
  end;

  // Open TK300 display
  H := OpenPanel(Device);

  try
    for I := 0 to 3 do
    begin
      // Skip unavailable sensor readings
      if Values[I] < 0 then
        Continue;

      R := Packet(AddrMap[I], Values[I]);

      WritePanel(H, R);

      if I < 3 then
        Sleep(50);
    end;
  finally
    ClosePanel(H);
  end;
end;

end.


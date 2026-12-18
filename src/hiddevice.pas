unit HIDDevice;

{$mode objfpc}{$H+}

interface

uses Windows, SysUtils;

const
  TK300_VID = $3767;
  TK300_PID = $1616;
  TK300_REPORT_SIZE = 65;

function FindTK300Device: UnicodeString;
function OpenTK300Device: THandle;

implementation

const
  PresentOnly = 0;
  CR_SUCCESS = 0;
  CR_BUFFER_SMALL = $1A;
  HIDP_STATUS_SUCCESS = $00110000;

type
  // Preserve the Windows HIDD_ATTRIBUTES and HIDP_CAPS field widths.
  // The unused words include the reserved area and capability counts.
  THidAttributes = packed record
    Size: DWORD;
    VendorID, ProductID, VersionNumber, Padding: Word;
  end;

  THidCaps = packed record
    Usage, UsagePage, InputReportByteLength, OutputReportByteLength: Word;
    FeatureReportByteLength: Word;
    Remaining: array[0..26] of Word;
  end;

var
  CachedPath: UnicodeString;  // Only the active panel writer uses this cache.

{ **********************************************************
  Windows HID and Configuration Manager imports
  Query present interfaces and read their descriptors without
  sending reports. HID routines return a one-byte BOOLEAN.
********************************************************** }
procedure HidD_GetHidGuid(out Guid: TGUID); stdcall; external 'hid.dll';
function HidD_GetAttributes(H: THandle; var Attr: THidAttributes): ByteBool; stdcall; external 'hid.dll';
function HidD_GetPreparsedData(H: THandle; out Data: Pointer): ByteBool; stdcall; external 'hid.dll';
function HidD_FreePreparsedData(Data: Pointer): ByteBool; stdcall; external 'hid.dll';
function HidP_GetCaps(Data: Pointer; out Caps: THidCaps): LongInt; stdcall; external 'hid.dll';
function CM_Get_Device_Interface_List_SizeW(out Count: DWORD; var Guid: TGUID;
  DeviceID: PWideChar; Flags: DWORD): DWORD; stdcall; external 'cfgmgr32.dll';
function CM_Get_Device_Interface_ListW(var Guid: TGUID; DeviceID, Buffer: PWideChar;
  Count, Flags: DWORD): DWORD; stdcall; external 'cfgmgr32.dll';

{ **********************************************************
  function MatchesPanel
  Check both USB IDs and the output length of this collection.
  A composite USB device can expose several HID interfaces.
********************************************************** }
function MatchesPanel(H: THandle): Boolean;
var
  Attr: THidAttributes;
  Caps: THidCaps;
  Data: Pointer;
begin
  Result := False;
  Attr.Size := SizeOf(Attr);
  if HidD_GetAttributes(H, Attr) and (Attr.VendorID = TK300_VID) and (Attr.ProductID = TK300_PID) then
    if HidD_GetPreparsedData(H, Data) then
    try
      if HidP_GetCaps(Data, Caps) = HIDP_STATUS_SUCCESS then
        Result := Caps.OutputReportByteLength = TK300_REPORT_SIZE;
    finally
      HidD_FreePreparsedData(Data);
    end;
end;

{ **********************************************************
  function FindTK300Device
  Enumerate connected HID collections and return the one matching
  panel path. Return an empty string if no match is accessible.
********************************************************** }
function FindTK300Device: UnicodeString;
var
  Guid: TGUID;
  Paths: array of WideChar;
  Path: PWideChar;
  Count, Status: DWORD;
  Attempt: Integer;
  H: THandle;
begin
  Result := '';
  HidD_GetHidGuid(Guid);
  for Attempt := 1 to 3 do
  begin
    Status := CM_Get_Device_Interface_List_SizeW(Count, Guid, nil, PresentOnly);
    if Status <> CR_SUCCESS then
      Break;
    SetLength(Paths, Count + 1);  // Extra terminator for an empty list.
    Paths[Count] := #0;
    Status := CM_Get_Device_Interface_ListW(Guid, nil, @Paths[0], Count, PresentOnly);
    if Status <> CR_BUFFER_SMALL then
      Break;  // Retry only when the list grew between the two calls.
  end;
  if Status <> CR_SUCCESS then
    raise Exception.CreateFmt('HID enumeration failed (CONFIGRET %d)', [Status]);

  Path := @Paths[0];
  while Path^ <> #0 do
  begin
    H := CreateFileW(Path, 0, FILE_SHARE_READ or FILE_SHARE_WRITE, nil, OPEN_EXISTING, 0, 0);
    if H <> INVALID_HANDLE_VALUE then
    try
      if MatchesPanel(H) then
      begin
        if Result <> '' then
          raise Exception.Create('Multiple TK300 displays match. Cannot select a unique panel.');
        Result := UnicodeString(Path);
      end;
    finally
      CloseHandle(H);
    end;
    Inc(Path, StrLen(Path) + 1);  // Skip the separator in the Windows MULTI_SZ list.
  end;
end;

{ **********************************************************
  function OpenTK300Device
  Cache the path between batches. Recheck the actual write handle
  before sending data and rediscover once if the cache is stale.
********************************************************** }
function OpenTK300Device: THandle;
var
  FromCache: Boolean;
  Err: DWORD;
begin
  repeat
    Err := ERROR_SUCCESS;
    FromCache := CachedPath <> '';
    if not FromCache then
      CachedPath := FindTK300Device;
    if CachedPath = '' then
      raise Exception.Create('No accessible TK300 HID display (3767:1616, 65-byte output report).');
    Result := CreateFileW(PWideChar(CachedPath), GENERIC_WRITE, FILE_SHARE_READ or FILE_SHARE_WRITE,
      nil, OPEN_EXISTING, FILE_FLAG_OVERLAPPED, 0);
    if Result = INVALID_HANDLE_VALUE then
      Err := GetLastError
    else if not MatchesPanel(Result) then
    begin
      CloseHandle(Result);
      Result := INVALID_HANDLE_VALUE;
      Err := ERROR_INVALID_DATA;
    end;
    if Result = INVALID_HANDLE_VALUE then
    begin
      CachedPath := '';
      if not FromCache then
        RaiseLastOSError(Err);
    end;
  until Result <> INVALID_HANDLE_VALUE;
end;

end.

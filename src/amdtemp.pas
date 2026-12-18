unit AMDTemp;

{$mode objfpc}{$H+}

// Read the integrated Radeon 780M GPU sensor through AMD's ADLX DLL.
// This is GPU temperature, not CPU package temperature. This unit does
// not open a WinRing0 device or read hardware registers directly.
//
// Call InitAMDTemperature before sampling. A successful call caches the
// adapter and performance service for subsequent reads. A failed init
// returns False. A failed read returns -1. See AMDTemperatureError for
// the diagnostic text. CloseAMDTemperature releases the cached session.
// All callers share this state. Serialize initialization, reads and close.
interface

function InitAMDTemperature: Boolean;
function GetGPUTemperature: Double;
procedure CloseAMDTemperature;

var
  AMDTemperatureError: string;

implementation

uses
  SysUtils, Dynlibs, Math;

type
  // These types describe the binary calling interface, not Pascal objects.
  // Start and Stop are DLL exports. The remaining types describe methods
  // with an explicit interface pointer P as the first argument. Dest points
  // to storage supplied by the caller, e.g. @GPU, @Yes or @C. Its actual
  // type and width must agree with the specific method being invoked.
  TInit = function(V: QWord; out S: Pointer): LongInt; cdecl;
  TDone = function: LongInt; cdecl;
  TOne = function(P: Pointer): LongInt; stdcall;
  TGet = function(P, Dest: Pointer): LongInt; stdcall;
  TAt = function(P: Pointer; Index: Cardinal; Dest: Pointer): LongInt; stdcall;
  TQuery = function(P, G, Dest: Pointer): LongInt; stdcall;

var
  // Track library loading and ADLX startup separately. A failed startup
  // may require unloading the DLL without calling its terminate routine.
  Lib: TLibHandle;
  Stop: TDone;
  Started: Boolean;
  GPU: Pointer;
  Perf: Pointer;

{ **********************************************************
  function Slot
  Look up an ADLX method by its zero-based table index.
********************************************************** }
function Slot(P: Pointer; N: Integer): Pointer;
begin
  if P = nil then
    raise Exception.Create('Missing ADLX interface');
  // The first pointer in the interface points to its method table.
  // N is a zero-based pointer index, not a byte offset. The cast at
  // each call site supplies the signature. A non-nil address cannot
  // prove the slot or signature is correct. Check both against the ADLX
  // headers if changing SDK versions or adding a metric.
  Result := PPointer(PPointer(P)^)[N];
  if Result = nil then
    raise Exception.Create('Missing ADLX method');
end;

{ **********************************************************
  procedure Drop
  Release a reference and clear the caller's pointer.
********************************************************** }
procedure Drop(var P: Pointer);
begin
  // Slot 1 here is Release on reference-counted objects. Slot numbers
  // are interface-specific. Do not apply this helper to the system root S.
  if P <> nil then
    TOne(Slot(P, 1))(P);
  P := nil;
end;

{ **********************************************************
  procedure Check
  Raise an exception with the failed operation and ADLX status.
********************************************************** }
procedure Check(Code: LongInt; const Step: string);
begin
  // This wrapper requires zero for the operations passed to Check.
  // Keep the operation name alongside the numeric code for diagnosis.
  if Code <> 0 then
    raise Exception.CreateFmt('%s failed (%d)', [Step, Code]);
end;

{ **********************************************************
  procedure CloseAMDTemperature
  Release the GPU and monitoring service before unloading ADLX.
********************************************************** }
procedure CloseAMDTemperature;
begin
  // Release interfaces while their method tables still reside in the DLL.
  // Terminate the session next, then unload the library. Clearing each
  // handle also makes a later finalization call safe after normal cleanup.
  Drop(GPU);
  Drop(Perf);
  if Started then
    Stop();
  Started := False;
  Stop := nil;
  if Lib <> NilHandle then
    UnloadLibrary(Lib);
  Lib := NilHandle;
end;

{ **********************************************************
  function InitAMDTemperature
  Reuse the active session or locate a Radeon 780M with temperature support.
********************************************************** }
function InitAMDTemperature: Boolean;
var
  Start: TInit;
  S, L, Support: Pointer;
  Name: PAnsiChar;
  I: Integer;
  Yes: Byte;
begin
  if Started then
    Exit(True);  // Reuse the current session on subsequent polls.
  Result := False;
  AMDTemperatureError := '';
  S := nil;
  L := nil;
  Support := nil;
  try
    if SizeOf(Pointer) <> 8 then
      raise Exception.Create('Build for Win64');
    // Resolve the 64-bit driver library at runtime. Missing AMD support
    // can then disable this reading without preventing the program loading.
    Lib := LoadLibrary('C:\Windows\System32\amdadlx64.dll');
    if Lib = NilHandle then
      raise Exception.Create('Cannot load amdadlx64.dll');
    Start := TInit(GetProcedureAddress(Lib, 'ADLXInitialize'));
    Stop := TDone(GetProcedureAddress(Lib, 'ADLXTerminate'));
    if not Assigned(Start) or not Assigned(Stop) then
      raise Exception.Create('Missing ADLX exports');
    Check(Start($000100050000007C, S), 'ADLXInitialize');     // ADLX SDK version 1.5.0.124
    // From this point even a failure during enumeration must call Stop.
    // S is the session root. L and Support are temporary references, while
    // the selected GPU and Perf survive a successful return.
    Started := True;
    try
      Check(TGet(Slot(S, 1))(S, @L), 'GetGPUs');  // IADLXSystem.GetGPUs
      // Enumerate AMD graphics adapters
      // List slot 3 gives the count. Slot 11 returns an adapter reference.
      // Keep the first name containing 780M and release each nonmatch.
      // Falling back to another GPU would silently change the sensor.
      for I := 0 to TOne(Slot(L, 3))(L) - 1 do
      begin
        Check(TAt(Slot(L, 11))(L, I, @GPU), 'At_GPUList');
        Name := nil;
        Check(TGet(Slot(GPU, 7))(GPU, @Name), 'GPU name');
        if Pos('780M', UpperCase(string(Name))) > 0 then  // Select the integrated Radeon 780M.
          Break;
        Drop(GPU);
      end;
      if GPU = nil then
        raise Exception.Create('Radeon 780M not found');
      Check(TGet(Slot(S, 9))(S, @Perf), 'Performance services');  // Get performance monitoring services
      Check(TQuery(Slot(Perf, 21))(Perf, GPU, @Support), 'Supported metrics');  // Query available GPU metrics
      // Support describes capabilities for this GPU, not current readings.
      // The method writes a flag into Yes. Check both status and flag.
      Yes := 0;
      Check(TGet(Slot(Support, 6))(Support, @Yes), 'Temperature support');  // IsSupportedGPUTemperature
      if Yes = 0 then
        raise Exception.Create('GPU temperature unsupported');
      Result := True;
    finally
      Drop(Support);  // Release before unloading ADLX.
      Drop(L);
    end;
  except
    on E: Exception do
    begin
      AMDTemperatureError := E.Message;
      CloseAMDTemperature;
      Result := False;
    end;
  end;
end;

{ **********************************************************
  function GetGPUTemperature
  Read GPU temperature in degrees Celsius, returning -1 on failure.
********************************************************** }
function GetGPUTemperature: Double;
var
  M: Pointer;
  C: Double;
begin
  Result := -1;
  if Started then
  begin
    M := nil;
    try
      try
        Check(TQuery(Slot(Perf, 18))(Perf, GPU, @M), 'Current GPU metrics');  // GetCurrentGPUMetrics
        // M is a fresh metrics snapshot. Initialize the output to a value
        // that validation will reject if the getter leaves it untouched.
        C := -1;
        Check(TGet(Slot(M, 7))(M, @C), 'GPU temperature');  // GPUTemperature
        // Accept finite values in (0, 125] degrees C. These are application
        // sanity limits. Reject invalid data before the caller rounds to Byte.
        if IsNan(C) or IsInfinite(C) or (C <= 0) or (C > 125) then
          raise Exception.Create('Invalid GPU temperature');
        AMDTemperatureError := '';
        Result := C;
      finally
        // Release the snapshot on success and on validation or getter errors.
        // The cached adapter and performance service belong to the session.
        Drop(M);
      end;
    except
      on E: Exception do
        AMDTemperatureError := E.Message;
    end;
  end;
end;

finalization

  CloseAMDTemperature;

end.

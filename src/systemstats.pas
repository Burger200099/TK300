unit SystemStats;

{$mode objfpc}{$H+}

// System-wide measurements for the TK300 panel, returned as whole
// percentages. CPU use needs two observations. RAM and volume usage
// are snapshots. Errors raise exceptions so the caller can retry instead
// of displaying a fabricated zero for an inaccessible resource.
interface

uses
  SysUtils;

procedure ResetCPUUsage;

function GetCPUUsage: Integer;
function GetRAMUsage: Integer;
function GetSSDUsage(Drive: Char = 'C'): Integer;

implementation

type
  // Local layout of the Windows MEMORYSTATUSEX buffer. Keep the two
  // 32-bit fields and all seven 64-bit fields in order even though the
  // panel needs only dwMemoryLoad. Windows checks the supplied size.
  TMemoryInfo = record
    dwLength: LongWord;
    dwMemoryLoad: LongWord;
    ullTotalPhys: QWord;
    ullAvailPhys: QWord;
    ullTotalPageFile: QWord;
    ullAvailPageFile: QWord;
    ullTotalVirtual: QWord;
    ullAvailVirtual: QWord;
    ullAvailExtendedVirtual: QWord;
  end;

// Windows fills three FILETIME-sized counters measured in 100 ns units.
// Int64 keeps each counter in one piece for subtraction. Only ratios
// are needed, so the conversion to seconds cancels out.
function WinGetSystemTimes(
  var IdleTime, KernelTime, UserTime: Int64
): LongBool; stdcall;
  external 'kernel32.dll' name 'GetSystemTimes';

function WinGlobalMemoryStatusEx(
  var Buffer: TMemoryInfo
): LongBool; stdcall;
  external 'kernel32.dll' name 'GlobalMemoryStatusEx';

var
  // One shared baseline for the entire unit. Each successful counter
  // read advances it. Independent polling loops would affect each
  // other's intervals, so sample from one loop at a time.
  LastIdle: Int64 = 0;
  LastKernel: Int64 = 0;
  LastUser: Int64 = 0;
  CPUInitialized: Boolean = False;

procedure ResetCPUUsage;
begin
  // Capture the starting totals without calculating a percentage.
  // Call before the first polling delay or to discard a previous interval.
  CPUInitialized := WinGetSystemTimes(
    LastIdle, LastKernel, LastUser
  );

  // Without an explicit reset, the first call seeds the baseline and
  // returns zero. That zero does not establish that the CPU was idle.
  if not CPUInitialized then
    RaiseLastOSError;
end;

function GetCPUUsage: Integer;
var
  IdleTime, KernelTime, UserTime: Int64;
  DeltaIdle, DeltaKernel, DeltaUser: Int64;
  TotalTime: Int64;
begin
  Result := 0;

  if not CPUInitialized then
  begin
    ResetCPUUsage;
    Exit;
  end;

  if not WinGetSystemTimes(
    IdleTime, KernelTime, UserTime
  ) then
    RaiseLastOSError;

  // Subtract consecutive snapshots to isolate the actual interval,
  // including any delays caused by retries. A failed API call above
  // leaves the previous baseline intact.
  DeltaIdle := IdleTime - LastIdle;
  DeltaKernel := KernelTime - LastKernel;
  DeltaUser := UserTime - LastUser;

  // Advance before checking the deltas so even an invalid interval
  // provides a fresh starting point for the next sample.
  LastIdle := IdleTime;
  LastKernel := KernelTime;
  LastUser := UserTime;

  // Windows kernel time includes idle time
  TotalTime := DeltaKernel + DeltaUser;

  // Idle is already part of kernel time. Adding idle again would count
  // it twice. Reject an empty interval or an impossible idle fraction
  // before dividing. Example: 250 idle ticks out of 1000 means 75% busy.
  if (TotalTime <= 0) or
     (DeltaIdle < 0) or
     (DeltaIdle > TotalTime) then
    raise Exception.Create('Invalid CPU sample');

  Result := Round(
    100.0 * (TotalTime - DeltaIdle) / TotalTime
  );
end;

function GetRAMUsage: Integer;
var
  Mem: TMemoryInfo;
begin
  FillChar(Mem, SizeOf(Mem), 0);

  // Supply the complete record size in bytes, including dwLength itself.
  Mem.dwLength := SizeOf(Mem);

  if not WinGlobalMemoryStatusEx(Mem) then
    RaiseLastOSError;

  // Windows already reports approximate physical RAM load as 0..100.
  // This is neither process memory nor page-file utilization.
  Result := Mem.dwMemoryLoad;
end;

function GetSSDUsage(Drive: Char): Integer;
var
  DriveNumber: Integer;
  TotalBytes, FreeBytes: Int64;
begin
  // The historical SSD label means occupied volume capacity. The code
  // does not test the drive technology or measure read/write throughput.
  Drive := UpCase(Drive);

  if not (Drive in ['A'..'Z']) then
    raise Exception.Create('Invalid drive letter');

  // SysUtils numbers A as 1, B as 2 and C as 3. Zero selects the
  // current drive, which may differ between service and interactive runs.
  DriveNumber := Ord(Drive) - Ord('A') + 1;

  TotalBytes := DiskSize(DriveNumber);
  FreeBytes := DiskFree(DriveNumber);

  // DiskSize and DiskFree can return -1 on error. Reject that sentinel,
  // a zero denominator and inconsistent readings before computing used
  // space. Multiplying by 100.0 keeps fractional precision until Round.
  if (TotalBytes <= 0) or
     (FreeBytes < 0) or
     (FreeBytes > TotalBytes) then
    raise Exception.Create('Unable to read disk capacity');

  Result := Round(
    100.0 * (TotalBytes - FreeBytes) / TotalBytes
  );
end;

end.

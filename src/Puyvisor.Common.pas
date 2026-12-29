// What the other units share: the exception, the directories and small file helpers
unit Puyvisor.Common;

interface

uses
  System.Classes,
  System.SysUtils;

const
  AppVersion = '0.1.0';
  OwnerOnlyFile: TFilePermissions = [TFilePermission.fpOwnerRead, TFilePermission.fpOwnerWrite];
  OwnerOnlyDirectory: TFilePermissions = [
    TFilePermission.fpOwnerRead,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpOwnerExecute
  ];

type
  // A failure to show to the user as it is, without a stack trace
  EPuyvisor = class(Exception);

function OnWindows: Boolean;
function OnMacOS: Boolean;

// The directory with everything puyvisor keeps
function DataDirectory: string;
function ImagesDirectory: string;
function LocksDirectory: string;
function VmsDirectory: string;

// A new file or directory that only this user can read. On Windows the directory of the user
// sees to that, as there are no permission bits
function CreatePrivateFile(const Path: string): TFileStream;
procedure CreatePrivateDirectory(const Path: string);

// Creates a directory with mode 0700, and its parents, unless it exists
procedure EnsurePrivateDirectory(const Path: string);

// Replaces a file in one step, so that a reader sees the old or the new contents. Mode 0600
procedure WriteFileAtomic(const Path, Contents: string);

// Deletes a file if it is there
procedure DeleteIfExists(const Path: string);

// One argument for a POSIX shell
function ShellQuote(const S: string): string;

// Text from a guest or another program, without what would control a terminal
function PlainText(const S: string): string;

// Progress and notes go to the standard error, results to the standard output
procedure Note(const S: string);
// From now on, notes go to the end of a file
procedure NoteTo(const Path: string);

implementation

uses
  Puy.Crypto,
  System.IOUtils,
  System.RegularExpressions;

function OnWindows: Boolean;
begin
  Result := TOSVersion.Platform = TOSVersion.TPlatform.pfWindows;
end;

function OnMacOS: Boolean;
begin
  Result := TOSVersion.Platform = TOSVersion.TPlatform.pfMacOS;
end;

function CreatePrivateFile(const Path: string): TFileStream;
begin
  if OnWindows then
    Result := TFileStream.Create(Path, fmCreate or fmExclusive)
  else
    Result := TFile.CreateNew(Path, OwnerOnlyFile);
end;

procedure CreatePrivateDirectory(const Path: string);
begin
  if OnWindows then
    TDirectory.CreateDirectory(Path)
  else
    TDirectory.CreateNew(Path, OwnerOnlyDirectory);
end;

function DataDirectory: string;
begin
  Result := GetEnvironmentVariable('PUYVISOR_HOME');
  if Result <> '' then
    Exit(TPath.GetFullPath(Result));
  var Base := GetEnvironmentVariable(IfThen(OnWindows, 'LOCALAPPDATA', 'XDG_DATA_HOME'));
  if not TPath.IsPathRooted(Base) then
  begin
    var Home := TPath.GetHomePath;
    if Home = '' then
      raise EPuyvisor.Create('no home directory: set PUYVISOR_HOME');
    Base := TPath.Combine(Home, '.local', 'share');
  end;
  Result := TPath.Combine(Base, 'puyvisor');
end;

function ImagesDirectory: string;
begin
  Result := TPath.Combine(DataDirectory, 'images');
end;

function LocksDirectory: string;
begin
  Result := TPath.Combine(DataDirectory, 'locks');
end;

function VmsDirectory: string;
begin
  Result := TPath.Combine(DataDirectory, 'vms');
end;

procedure EnsurePrivateDirectory(const Path: string);
begin
  if TDirectory.Exists(Path) then
    Exit;
  var Parent := TPath.GetDirectoryName(Path);
  if (Parent <> '') and (Parent <> Path) then
    EnsurePrivateDirectory(Parent);
  try
    CreatePrivateDirectory(Path);
  except
    // Another puyvisor was faster
    on E: EInOutError do
      if not TDirectory.Exists(Path) then
        raise;
  end;
end;

procedure WriteFileAtomic(const Path, Contents: string);
begin
  var Temporary := Path + '.' + TCryptoRandom.Token(6) + '.tmp';
  try
    var Stream := CreatePrivateFile(Temporary);
    Stream.WriteText(Contents);
    Stream.Close;
    if not RenameFile(Temporary, Path) then
      raise EPuyvisor.Create('cannot write ' + Path);
  except
    DeleteIfExists(Temporary);
    raise;
  end;
end;

procedure DeleteIfExists(const Path: string);
begin
  if TFile.Exists(Path, False) then
    TFile.Delete(Path);
end;

function ShellQuote(const S: string): string;
begin
  Result := '''' + S.Replace('''', '''\''''') + '''';
end;

function PlainText(const S: string): string;
begin
  // Whole sequences first, so that no `[0m` stays, and then every control character alone
  var Text := TRegEx.Replace(S, '\x1B\[[\x20-\x3F]*[\x40-\x7E]', '');
  Result := TRegEx.Replace(Text, '[\x00-\x08\x0B-\x1F\x7F-\x{9F}]', '');
end;

var
  NotePath: string = '';

procedure Note(const S: string);
begin
  if NotePath = '' then
    WriteLn(ErrOutput, S)
  else
    TFile.AppendAllText(NotePath, S + #10);
end;

procedure NoteTo(const Path: string);
begin
  NotePath := Path;
end;

end.

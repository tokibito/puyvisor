// The VMs in the data directory: making, finding, starting and deleting them
unit Puyvisor.Vms;

interface

uses
  Puy.Paths,
  Puyvisor.Images,
  Puyvisor.Platform;

type
  // `vm.json`
  TVmConfig = record
    Name: string;
    Image: string;
    ImageHash: string;
    Arch: string;
    Cpus: Integer;
    MemoryMiB: Integer;
    DiskGiB: Integer;
    // The port of the last start, 0 before the first
    SshPort: Integer;
    CreatedAt: string;
  end;

  TVmState = (Stopped, Running, Stopping, NotResponding);

  TVmStatus = record
    State: TVmState;
    Pid: Integer;
    Ssh: TSshEndpoint;
    StartedAt: string;
  end;

// Raises unless Name can be a host name and a part of a path
procedure CheckVmName(const Name: string);
function VmDirectory(const Name: string): string;
function VmFile(const Name, FileName: string): string;
function VmNames: TArray<string>;
function LoadVm(const Name: string): TVmConfig;
procedure SaveVm(const Vm: TVmConfig);

// Who has the lock may start, change and delete the VM; the holder has it as long as the VM
// runs. Raises when somebody has it for longer than a moment
function LockVm(const Name: string): TFileLock;

function VmStatus(const Name: string): TVmStatus;
function StateText(State: TVmState): string;

// ExtraKeys are more public keys that may log in
procedure CreateVm(
  const Vm: TVmConfig;
  const Source: TImageSource;
  const Platform: IPlatform;
  const ExtraKeys: TArray<string>
);

// Starts the holder on its own and returns when the VM runs
procedure StartHolder(const Name: string);
// Sends `stop` or `kill`
procedure TellHolder(const Name, Command: string);
// False when the time is over
function WaitUntilStopped(const Name: string; Seconds: Integer): Boolean;
procedure DeleteVm(const Name: string);

implementation

uses
  Puy.Crypto,
  Puy.Json,
  Puy.Net.Sockets,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.CloudInit,
  Puyvisor.Common,
  Puyvisor.Control,
  Puyvisor.Ssh,
  System.Generics.Collections,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

const
  LockWaitMs = 3000;
  HolderStartMs = 60000;

procedure CheckVmName(const Name: string);
begin
  if not TRegEx.IsMatch(Name, '^[a-z]([a-z0-9-]{0,30}[a-z0-9])?$') then
    raise EPuyvisor.Create(
      Format(
        '`%s` is not a name for a VM: use up to 32 of a-z, 0-9 and `-`, ' +
            'with a letter at the start and no `-` at the end',
        [Name]
      )
    );
end;

function VmDirectory(const Name: string): string;
begin
  Result := TPath.Combine(VmsDirectory, Name);
end;

function VmFile(const Name, FileName: string): string;
begin
  Result := TPath.Combine(VmDirectory(Name), FileName);
end;

function VmNames: TArray<string>;
begin
  var Names := TList<string>.Create;
  try
    if TDirectory.Exists(VmsDirectory) then
      for var Path in TDirectory.GetDirectories(VmsDirectory) do
        if TFile.Exists(TPath.Combine(Path, 'vm.json')) and
            not TPath.GetFileName(Path).StartsWith('.') then
          Names.Add(TPath.GetFileName(Path));
    Names.Sort;
    Result := Names.ToArray;
  finally
    Names.Free;
  end;
end;

function LoadVm(const Name: string): TVmConfig;
begin
  CheckVmName(Name);
  if not TFile.Exists(VmFile(Name, 'vm.json')) then
    raise EPuyvisor.Create('there is no VM `' + Name + '`');
  Result := TJson.Deserialize<TVmConfig>(TFile.ReadAllText(VmFile(Name, 'vm.json')));
end;

procedure SaveVm(const Vm: TVmConfig);
begin
  WriteFileAtomic(VmFile(Vm.Name, 'vm.json'), TJson.Serialize<TVmConfig>(Vm));
end;

function LockPath(const Name: string): string;
begin
  EnsurePrivateDirectory(LocksDirectory);
  Result := TPath.Combine(LocksDirectory, 'vm-' + Name + '.lock');
end;

function LockVm(const Name: string): TFileLock;
begin
  // VmStatus takes the lock for a moment, so one try is not enough
  var Path := LockPath(Name);
  var Deadline := TInstant.Now.AddMillis(LockWaitMs);
  while not TFileLock.TryAcquire(Path, Result) do
  begin
    if TInstant.Now > Deadline then
      raise EPuyvisor.Create('the VM `' + Name + '` runs, or another command works on it');
    Sleep(50);
  end;
end;

function IsLocked(const Name: string): Boolean;
begin
  var Lock: TFileLock;
  Result := not TFileLock.TryAcquireShared(LockPath(Name), Lock);
  if not Result then
    Lock.Release;
end;

function VmStatus(const Name: string): TVmStatus;
begin
  Result := Default(TVmStatus);
  if not IsLocked(Name) then
    Exit;
  Result.State := TVmState.NotResponding;
  try
    var Reply := AskHolder(VmFile(Name, 'control.sock'), 'status');
    if Reply.State = 'stopping' then
      Result.State := TVmState.Stopping
    else
      Result.State := TVmState.Running;
    Result.Pid := Reply.Pid;
    Result.Ssh.Host := Reply.SshHost;
    Result.Ssh.Port := Reply.SshPort;
    Result.StartedAt := Reply.StartedAt;
  except
    // It is starting or ending, or it hangs
    on E: EInOutError do
      Result.State := TVmState.NotResponding;
    on E: ETimeoutError do
      Result.State := TVmState.NotResponding;
  end;
end;

function StateText(State: TVmState): string;
begin
  case State of
    TVmState.Stopped: Result := 'stopped';
    TVmState.Running: Result := 'running';
    TVmState.Stopping: Result := 'stopping';
  else
    Result := 'busy';
  end;
end;

procedure WritePrivateBytes(const Path: string; const Data: TBytes);
begin
  var Stream := TFile.CreateNew(Path, OwnerOnlyFile);
  try
    Stream.WriteBuffer(Data, Length(Data));
  finally
    Stream.Close;
  end;
end;

procedure FillDirectory(
  const Directory: string;
  const Vm: TVmConfig;
  const Source: TImageSource;
  const Platform: IPlatform;
  const ExtraKeys: TArray<string>
);
begin
  var Setup := Default(TGuestSetup);
  Setup.HostName := Vm.Name;
  Setup.InstanceId := 'puyvisor-' + Vm.Name + '-' + TCryptoRandom.Token(8);

  var KeyPath := TPath.Combine(Directory, 'id_ed25519');
  GenerateKey(KeyPath, 'puyvisor');
  Setup.AuthorizedKeys := [TFile.ReadAllText(KeyPath + '.pub').Trim] + ExtraKeys;

  // Knowing the key of the guest beforehand, ssh can tell it from others at the first contact
  var HostKeyPath := TPath.Combine(Directory, 'host_key');
  GenerateKey(HostKeyPath, 'root@' + Vm.Name);
  Setup.HostKeyPrivate := TFile.ReadAllText(HostKeyPath);
  Setup.HostKeyPublic := TFile.ReadAllText(HostKeyPath + '.pub').Trim;
  TFile.Delete(HostKeyPath);
  TFile.Delete(HostKeyPath + '.pub');
  WriteFileAtomic(
    TPath.Combine(Directory, 'known_hosts'),
    HostAlias(Vm.Name) + ' ' + Setup.HostKeyPublic + #10
  );

  WritePrivateBytes(TPath.Combine(Directory, 'seed.iso'), SeedImage(Setup));

  var DiskPath := TPath.Combine(Directory, 'disk.img');
  CopyImageVerified(Source, DiskPath);
  Platform.PrepareDisk(DiskPath, Vm.DiskGiB);
  WriteFileAtomic(TPath.Combine(Directory, 'vm.json'), TJson.Serialize<TVmConfig>(Vm));
end;

procedure CreateVm(
  const Vm: TVmConfig;
  const Source: TImageSource;
  const Platform: IPlatform;
  const ExtraKeys: TArray<string>
);
begin
  CheckVmName(Vm.Name);
  var Lock := LockVm(Vm.Name);
  try
    if TDirectory.Exists(VmDirectory(Vm.Name), False) then
      raise EPuyvisor.Create('there is already a VM `' + Vm.Name + '`');
    EnsurePrivateDirectory(VmsDirectory);
    // The VM gets its name when it is complete
    var Draft := TPath.Combine(VmsDirectory, '.' + Vm.Name + '.new');
    if TDirectory.Exists(Draft) then
      TDirectory.Delete(Draft, True);
    TDirectory.CreateNew(Draft, OwnerOnlyDirectory);
    try
      FillDirectory(Draft, Vm, Source, Platform, ExtraKeys);
      TDirectory.Move(Draft, VmDirectory(Vm.Name));
    except
      if TDirectory.Exists(Draft) then
        TDirectory.Delete(Draft, True);
      raise;
    end;
  finally
    Lock.Release;
  end;
end;

procedure StartHolder(const Name: string);
begin
  var LogPath := VmFile(Name, 'holder.log');
  var Holder := TCommand.CreateSelf
      .Args(['run', Name])
      .Env('PUYVISOR_HOME', DataDirectory)
      .Dir('/')
      .Stdin(TStdio.Null)
      .Stdout(TStdio.FromFile(LogPath))
      .Stderr(TStdio.ToStdout)
      .NewProcessGroup
      .Spawn;
  var Deadline := TInstant.Now.AddMillis(HolderStartMs);
  while True do
  begin
    var Status: TExitStatus;
    if Holder.TryWait(Status) then
      raise EPuyvisor.Create(
        Format(
          'the VM did not start (%s): %s',
          [Status.ToString, TFile.ReadAllText(LogPath).Trim]
        )
      );
    if VmStatus(Name).State = TVmState.Running then
      Exit;
    if TInstant.Now > Deadline then
      raise EPuyvisor.Create('the VM does not start; see ' + LogPath);
    Sleep(100);
  end;
end;

procedure TellHolder(const Name, Command: string);
begin
  var Reply := AskHolder(VmFile(Name, 'control.sock'), Command);
  if not Reply.Ok then
    raise EPuyvisor.Create(Reply.Error);
end;

function WaitUntilStopped(const Name: string; Seconds: Integer): Boolean;
begin
  var Deadline := TInstant.Now.AddSeconds(Seconds);
  while IsLocked(Name) do
  begin
    if TInstant.Now > Deadline then
      Exit(False);
    Sleep(200);
  end;
  Result := True;
end;

procedure DeleteVm(const Name: string);
begin
  CheckVmName(Name);
  var Lock := LockVm(Name);
  try
    if not TDirectory.Exists(VmDirectory(Name), False) then
      raise EPuyvisor.Create('there is no VM `' + Name + '`');
    TDirectory.Delete(VmDirectory(Name), True);
  finally
    Lock.Release;
  end;
end;

end.

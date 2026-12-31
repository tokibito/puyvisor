// The VMs in the data directory: making, finding, starting and deleting them
unit Puyvisor.Vms;

interface

uses
  Puy.Paths,
  Puyvisor.Images,
  Puyvisor.Platform,
  Puyvisor.Ports;

const
  // For a VM that nobody says more about
  DefaultImage = 'debian-13';
  DefaultCpus = 2;
  DefaultMemoryMiB = 2048;
  DefaultDiskGiB = 20;

type
  // `vm.json`
  TVmConfig = record
    Name: string;
    Image: string;
    ImageHash: string;
    Arch: string;
    // What runs it. Empty in those from before there was a choice
    Backend: string;
    Cpus: Integer;
    MemoryMiB: Integer;
    DiskGiB: Integer;
    // The port of the last start, 0 before the first
    SshPort: Integer;
    Ports: TArray<TPublishedPort>;
    CreatedAt: string;
    // The directory of the `puyvisor.toml` it is from, empty for one of `create`
    Project: string;
    // A hash of what `provision` was when it last succeeded, empty before that
    Provisioned: string;
    // The boot ID of the guest in which `run` last succeeded
    RanInBoot: string;
  end;

  TVmChange = reference to procedure(var Vm: TVmConfig);

  TVmState = (Stopped, Starting, Running, Stopping, NotResponding);

  TVmStatus = record
    State: TVmState;
    Pid: Integer;
    Ssh: TEndpoint;
    // What the VM was started with
    Ports: TArray<TPublishedPort>;
    StartedAt: string;
  end;

// Raises unless Name can be a host name and a part of a path
procedure CheckVmName(const Name: string);
// Raises unless a new VM can get Name
procedure CheckNewVm(const Name: string);
function VmDirectory(const Name: string): string;
function VmFile(const Name, FileName: string): string;
function VmNames: TArray<string>;
function LoadVm(const Name: string): TVmConfig;
// These also work while the VM runs
procedure ChangeVm(const Name: string; const Change: TVmChange);
procedure SaveSshPort(const Name: string; Port: Integer);
// Removed are ports of the host. For the next start of the VM. Returns all the ports
function ChangePorts(
  const Name: string;
  const Added: TArray<TPublishedPort>;
  const Removed: TArray<Integer>
): TArray<TPublishedPort>;

// The configuration of ssh for the VMs that have been started once. It follows their changes
function SshConfigPath: string;
procedure UpdateSshConfig;

// Who has the lock may start, change and delete the VM; the holder has it as long as the VM
// runs. Raises when somebody has it for longer than a moment
function LockVm(const Name: string): TFileLock;

// Held while a command sets up the guest. Raises when another one does
function LockProvisioning(const Name: string): TFileLock;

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
// Sends `stop` or `kill`. It is no error when the VM ends meanwhile
procedure TellHolder(const Name, Command: string);
// Where the host reaches a TCP port of the guest of a running VM
function ForwardPort(const Name: string; GuestPort: Integer): TEndpoint;
// Cuts the power, even if the holder does not answer any more
procedure KillVm(const Name: string);
// For the holder, which has the lock: lets KillVm find it
procedure RecordHolder(const Name: string);
// False when the time is over
function WaitUntilStopped(const Name: string; Seconds: Integer): Boolean;
procedure DeleteVm(const Name: string; const Platform: IPlatform);

implementation

uses
  Puy.Crypto,
  Puy.Json,
  Puy.OS,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.CloudInit,
  Puyvisor.Common,
  Puyvisor.Control,
  Puyvisor.Ssh,
  Puyvisor.Windows,
  System.Generics.Collections,
  System.IOUtils,
  System.NetEncoding,
  System.RegularExpressions,
  System.SysUtils;

type
  // `holder.json`
  THolderRecord = record
    Pid: Integer;
    StartId: string;
  end;

  TSpawnedHolder = record
    Pid: Integer;
    Ended: TFunc<Boolean>;
  end;

const
  // sun_path has 108 bytes with the zero at its end, and 104 on macOS
  MaxSocketPath = 103;
  LockWaitMs = 3000;
  HolderStartMs = 120000;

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

function LockProvisioning(const Name: string): TFileLock;
begin
  if not TFileLock.TryAcquire(TPath.ChangeExtension(LockPath(Name), '.up.lock'), Result) then
    raise EPuyvisor.Create('another command sets up the VM `' + Name + '` right now');
end;

// The holder keeps the lock of the VM as long as it runs, so changes of `vm.json` have their own
procedure ChangeVm(const Name: string; const Change: TVmChange);
begin
  CheckVmName(Name);
  var Lock := TFileLock.Acquire(TPath.ChangeExtension(LockPath(Name), '.config.lock'));
  try
    var Vm := LoadVm(Name);
    Change(Vm);
    WriteFileAtomic(VmFile(Name, 'vm.json'), TJson.Serialize<TVmConfig>(Vm));
  finally
    Lock.Release;
  end;
end;

procedure SaveSshPort(const Name: string; Port: Integer);
begin
  ChangeVm(
    Name,
    procedure(var Vm: TVmConfig)
    begin
      Vm.SshPort := Port;
    end
  );
  UpdateSshConfig;
end;

function ChangePorts(
  const Name: string;
  const Added: TArray<TPublishedPort>;
  const Removed: TArray<Integer>
): TArray<TPublishedPort>;
begin
  var Ports: TArray<TPublishedPort> := nil;
  ChangeVm(
    Name,
    procedure(var Vm: TVmConfig)
    begin
      Vm.Ports := AddPorts(RemovePorts(Vm.Ports, Removed), Added);
      Ports := Vm.Ports;
    end
  );
  Result := Ports;
end;

function SshConfigPath: string;
begin
  Result := TPath.Combine(DataDirectory, 'ssh_config');
end;

procedure UpdateSshConfig;
begin
  EnsurePrivateDirectory(LocksDirectory);
  // So that the last one to write has seen the changes of all
  var Lock := TFileLock.Acquire(TPath.Combine(LocksDirectory, 'ssh_config.lock'));
  try
    var Text := '# puyvisor writes this file'#10;
    for var Name in VmNames do
      try
        var Vm := LoadVm(Name);
        if Vm.SshPort > 0 then
          Text := Text + #10 + SshConfigEntry(Name, VmDirectory(Name), Vm.SshPort);
      except
        on E: ECanceledError do
          raise;
        // A broken VM, or one that is gone by now, must not stop the others
        on E: Exception do
          Continue;
      end;
    WriteFileAtomic(SshConfigPath, Text);
  finally
    Lock.Release;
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
    case Reply.State of
      'starting': Result.State := TVmState.Starting;
      'stopping': Result.State := TVmState.Stopping;
    else
      Result.State := TVmState.Running;
    end;
    Result.Pid := Reply.Pid;
    Result.Ssh.Host := Reply.SshHost;
    Result.Ssh.Port := Reply.SshPort;
    Result.StartedAt := Reply.StartedAt;
    Result.Ports := Reply.Ports;
  except
    // It has just begun or is ending, or it hangs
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
    TVmState.Starting: Result := 'starting';
    TVmState.Running: Result := 'running';
    TVmState.Stopping: Result := 'stopping';
  else
    Result := 'busy';
  end;
end;

procedure WritePrivateBytes(const Path: string; const Data: TBytes);
begin
  var Stream := CreatePrivateFile(Path);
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
  Setup.IsFoundByMac := OnMacOS;
  Setup.HasVirtioConsole := OnMacOS;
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

// What a killed `create` or `delete` leaves. Names of VMs have no dot, so these are none
function DraftDirectory(const Name: string): string;
begin
  Result := TPath.Combine(VmsDirectory, '.' + Name + '.new');
end;

function TrashDirectory(const Name: string): string;
begin
  Result := TPath.Combine(VmsDirectory, '.' + Name + '.deleted');
end;

// Returns whether there was anything
function Sweep(const Name: string; const Platform: IPlatform): Boolean;
begin
  Result := False;
  for var Path in [DraftDirectory(Name), TrashDirectory(Name)] do
    if TDirectory.Exists(Path, False) then
    begin
      Platform.Forget(Path);
      TDirectory.Delete(Path, True);
      Result := True;
    end;
end;

procedure CheckNewVm(const Name: string);
begin
  CheckVmName(Name);
  // The longest of the sockets
  var Path := VmFile(Name, 'control.sock');
  if Length(TEncoding.UTF8.GetBytes(Path)) > MaxSocketPath then
    raise EPuyvisor.Create(
      'the path is too long for a socket: ' + Path + '; use a shorter name or PUYVISOR_HOME'
    );
  if TDirectory.Exists(VmDirectory(Name), False) then
    raise EPuyvisor.Create('there is already a VM `' + Name + '`');
end;

procedure CreateVm(
  const Vm: TVmConfig;
  const Source: TImageSource;
  const Platform: IPlatform;
  const ExtraKeys: TArray<string>
);
begin
  CheckNewVm(Vm.Name);
  var Lock := LockVm(Vm.Name);
  try
    // Again, now that nobody else can make it
    CheckNewVm(Vm.Name);
    EnsurePrivateDirectory(VmsDirectory);
    Sweep(Vm.Name, Platform);
    // The VM gets its name when it is complete
    var Draft := DraftDirectory(Vm.Name);
    CreatePrivateDirectory(Draft);
    try
      FillDirectory(Draft, Vm, Source, Platform, ExtraKeys);
      TDirectory.Move(Draft, VmDirectory(Vm.Name));
    except
      Sweep(Vm.Name, Platform);
      raise;
    end;
  finally
    Lock.Release;
  end;
end;

procedure RecordHolder(const Name: string);
begin
  var Holder := Default(THolderRecord);
  Holder.Pid := Integer(GetProcessId);
  Holder.StartId := TProcesses.Open(GetProcessId).StartId;
  WriteFileAtomic(VmFile(Name, 'holder.json'), TJson.Serialize<THolderRecord>(Holder));
end;

// Starts `puyvisor run` so that it goes on when the terminal closes
function SpawnHolder(const Name, LogPath: string): TSpawnedHolder;
begin
  Result := Default(TSpawnedHolder);
  if not OnWindows then
  begin
    var Child := TCommand.CreateSelf
        .Args(['run', Name])
        .Env('PUYVISOR_HOME', DataDirectory)
        .Dir('/')
        .Stdin(TStdio.Null)
        .Stdout(TStdio.FromFile(LogPath, True))
        .Stderr(TStdio.ToStdout)
        .NewProcessGroup
        .Spawn;
    Result.Pid := Integer(Child.Pid);
    Result.Ended := function: Boolean
    begin
      Result := Child.Exited.IsDone;
    end;
    Exit;
  end;
  var Script := Format(
    '$ErrorActionPreference = "Stop"; (%s).Id',
    [StartHidden(GetExecutablePath, Name, LogPath)]
  );
  var Output := TCommand.Create('powershell')
      .Args([
        '-NoProfile',
        '-NonInteractive',
        '-EncodedCommand',
        TNetEncoding.Base64.EncodeBytesToString(TEncoding.Unicode.GetBytes(Script))
            .Replace(#13#10, '')
            .Replace(#10, '')
      ])
      .Env('PUYVISOR_HOME', DataDirectory)
      .Stdin(TStdio.Null)
      .Output(False);
  if not TryStrToInt(Output.StdoutText.Trim, Result.Pid) then
    raise EPuyvisor.Create('cannot start the process of the VM: ' + Output.StderrText.Trim);
  var Process: TProcess;
  // One that has ended by now leaves nothing to open
  var Found := TProcesses.TryOpen(Result.Pid, Process);
  Result.Ended := function: Boolean
  begin
    Result := not Found or not Process.IsRunning;
  end;
end;

procedure StartHolder(const Name: string);
begin
  // It has the lines of the earlier runs, too: another holder may be writing to it right now
  var LogPath := VmFile(Name, 'holder.log');
  var LogStart: Int64 := 0;
  if TFile.Exists(LogPath) then
    LogStart := TFile.GetSize(LogPath);
  var Holder := SpawnHolder(Name, LogPath);
  var Deadline := TInstant.Now.AddMillis(HolderStartMs);
  while True do
  begin
    if Holder.Ended() then
    begin
      var Log: TBytes := nil;
      if TFile.Exists(LogPath) then
        Log := TFile.ReadAllBytes(LogPath)[LogStart..];
      raise EPuyvisor.Create(
        'the VM did not start: ' + PlainText(TEncoding.UTF8.GetString(Log)).Trim
      );
    end;
    // Of the holder that this started, not of one that is about to end
    var Vm := VmStatus(Name);
    if (Vm.State = TVmState.Running) and (Vm.Pid = Holder.Pid) then
      Exit;
    if TInstant.Now > Deadline then
      raise EPuyvisor.Create('the VM does not start; see ' + LogPath);
    Sleep(100);
  end;
end;

procedure TellHolder(const Name, Command: string);
begin
  try
    var Reply := AskHolder(VmFile(Name, 'control.sock'), Command);
    if not Reply.Ok then
      raise EPuyvisor.Create(Reply.Error);
  except
    on E: EInOutError do
      if not WaitUntilStopped(Name, 1) then
        raise EPuyvisor.Create(
          Format(
            'the VM `%s` does not answer (%s); try again, or `puyvisor kill %s`',
            [Name, E.Message, Name]
          )
        );
    on E: ETimeoutError do
      raise EPuyvisor.Create(
        Format('the VM `%s` does not answer; `puyvisor kill %s` ends it', [Name, Name])
      );
  end;
end;

function ForwardPort(const Name: string; GuestPort: Integer): TEndpoint;
begin
  var Reply := AskHolder(VmFile(Name, 'control.sock'), 'forward', GuestPort);
  // A VM goes on with the puyvisor that started it
  if Reply.Error.StartsWith('unknown command') then
    raise EPuyvisor.Create(
      Format('an older puyvisor started %s; stop it and start it again', [Name])
    );
  if not Reply.Ok then
    raise EPuyvisor.Create(Reply.Error);
  Result := Default(TEndpoint);
  Result.Host := Reply.ForwardHost;
  Result.Port := Reply.ForwardPort;
end;

procedure KillVm(const Name: string);
begin
  try
    if not AskHolder(VmFile(Name, 'control.sock'), 'kill').Ok then
      raise EPuyvisor.Create('the VM `' + Name + '` refused to end');
    Exit;
  except
    on E: EInOutError do
      if WaitUntilStopped(Name, 1) then
        Exit;
    on E: ETimeoutError do
      Note(Name + ' does not answer');
  end;
  // QEMU ends with the holder. Its start tells it from a later process with the same number
  var Path := VmFile(Name, 'holder.json');
  var Process: TProcess := nil;
  if TFile.Exists(Path) then
  begin
    var Holder := TJson.Deserialize<THolderRecord>(TFile.ReadAllText(Path));
    if TProcesses.TryOpen(Holder.Pid, Holder.StartId, Process) then
    begin
      Note('killing its process ' + Holder.Pid.ToString);
      Process.Kill;
    end;
  end;
end;

procedure DeleteVm(const Name: string; const Platform: IPlatform);
begin
  CheckVmName(Name);
  var Lock := LockVm(Name);
  try
    var Found := Sweep(Name, Platform);
    if TDirectory.Exists(VmDirectory(Name), False) then
    begin
      Platform.Forget(VmDirectory(Name));
      // From here on there is no such VM, even if deleting it is cut short
      TDirectory.Move(VmDirectory(Name), TrashDirectory(Name));
      Sweep(Name, Platform);
      Found := True;
    end;
    if not Found then
      raise EPuyvisor.Create('there is no VM `' + Name + '`');
  finally
    Lock.Release;
  end;
  UpdateSshConfig;
end;

end.

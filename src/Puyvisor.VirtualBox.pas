// VirtualBox, on Windows and Linux. `VBoxHeadless` runs the VM as a child process, so that it
// ends with its holder. Only the VMs that puyvisor made itself are touched, by their UUID
unit Puyvisor.VirtualBox;

interface

uses
  Puyvisor.Platform;

type
  TVirtualBoxPlatform = class(TRefObject, IPlatform)
  public
    function CheckHost: TArray<THostCheck>;
    procedure PrepareDisk(const Path: string; SizeGiB: Integer);
    function StartMachine(const Spec: TMachineSpec): IMachine;
    procedure Forget(const Directory: string);
    function Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
  end;

// The commands that make the VM, each the arguments of one VBoxManage
function SetupCommands(const Spec: TMachineSpec; const Id: string; SshPort: Integer): TArray<
  TArray<string>
>;
// Whether a program of VirtualBox failed because another session still has the VM
function IsLocked(const Log: string): Boolean;

implementation

uses
  Puy.Crypto,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Disk,
  Puyvisor.Forwards,
  Puyvisor.Ports,
  Puyvisor.Windows,
  System.IOUtils,
  System.SysUtils;

const
  // The UUID of the VM in VirtualBox. It is there as long as VirtualBox may know the VM
  IdFile = 'virtualbox.id';
  Controller = 'SATA';
  CommandTimeoutMs = 60000;
  StartTimeoutMs = 60000;
  LockTimeoutMs = 10000;

type
  TVirtualBoxMachine = class(TRefObject, IMachine)
  private
    FProcess: TChildProcess;
    FId: string;
    FLogPath: string;
    FSshPort: Integer;
    FForwards: TForwards;
    FKilled: Boolean;
    FExited: IFuture<string>;
  public
    constructor Create(
      const AProcess: TChildProcess;
      const AId, ALogPath: string;
      ASshPort: Integer;
      const APorts: TArray<TPublishedPort>
    );
    procedure RequestStop;
    procedure Kill;
    function Exited: IFuture<string>;
    function SshEndpoint: TEndpoint;
    function Forward(GuestPort: Integer): TEndpoint;
  end;

// The installer of Windows does not put the programs on PATH
function ProgramPath(const Name: string): string;
begin
  if OnWindows then
    for var Variable in ['VBOX_MSI_INSTALL_PATH', 'VBOX_INSTALL_PATH', 'ProgramFiles'] do
    begin
      var Directory := GetEnvironmentVariable(Variable);
      if Directory = '' then
        Continue;
      if Variable = 'ProgramFiles' then
        Directory := TPath.Combine(Directory, 'Oracle', 'VirtualBox');
      var Path := TPath.Combine(Directory, Name + '.exe');
      if TFile.Exists(Path) then
        Exit(Path);
    end;
  Result := Name;
end;

// Whether it succeeds is for the caller to see
function RunManage(const Args: TArray<string>): TProcessOutput;
begin
  var Command := TCommand.Create(ProgramPath('VBoxManage')).Args(Args).Stdin(TStdio.Null);
  Result := TTask.WithTimeout<TProcessOutput>(
    CommandTimeoutMs,
    function: TProcessOutput
    begin
      Result := Command.Output(False);
    end
  );
end;

function ErrorText(const Output: TProcessOutput): string;
begin
  // The lines after the first are about the source of VirtualBox
  Result := PlainText(Output.StderrText).Trim;
  for var Line in Result.Split([#10]) do
    if Line.Contains('error:') then
      Exit(Line.Trim);
end;

// The session of one VBoxManage may take a moment to close after the program has ended, and then
// the next program cannot have the VM. Nothing has changed yet when this fails
function IsLocked(const Log: string): Boolean;
begin
  Result := Log.Contains('VBOX_E_INVALID_OBJECT_STATE') and Log.Contains('LockMachine(');
end;

function Manage(const Args: TArray<string>): string;
begin
  var Deadline := TInstant.Now.AddMillis(LockTimeoutMs);
  var Output := RunManage(Args);
  while not Output.Status.Success and IsLocked(Output.StderrText) and (TInstant.Now < Deadline) do
  begin
    Sleep(500);
    Output := RunManage(Args);
  end;
  if not Output.Status.Success then
    raise EPuyvisor.Create(Format('VBoxManage %s failed: %s', [Args[0], ErrorText(Output)]));
  Result := Output.StdoutText;
end;

// `running`, `poweroff` and so on; empty when VirtualBox does not know the VM
function MachineState(const Id: string): string;
const
  Key = 'VMState="';
  Unclear = 'unclear';
begin
  Result := Unclear;
  var Output := RunManage(['showvminfo', Id, '--machinereadable']);
  if not Output.Status.Success then
  begin
    // It also fails for a moment while other programs ask about the VM
    if Output.StderrText.Contains('VBOX_E_OBJECT_NOT_FOUND') then
      Result := '';
    Exit;
  end;
  for var Line in Output.StdoutText.Split([#10]) do
    if Line.StartsWith(Key) then
      Exit(Line.Substring(Length(Key)).Trim.Replace('"', ''));
end;

function TVirtualBoxPlatform.CheckHost: TArray<THostCheck>;
begin
  var Version := '';
  try
    var Output := RunManage(['--version']);
    if Output.Status.Success then
      // Warnings may come before it
      for var Line in Output.StdoutText.Split([#10]) do
        if Line.Trim <> '' then
          Version := Line.Trim;
  except
    on E: EInOutError do
      Version := '';
  end;
  var Major := 0;
  if Version.Contains('.') then
    TryStrToInt(Version.Split(['.'])[0], Major);
  var Detail := Version;
  if Version = '' then
    Detail := 'not found: install VirtualBox 7 (https://www.virtualbox.org/)'
  else if Major < 7 then
    Detail := Version + ' is too old: version 7 or later is needed';
  Result := [THostCheck.Create('VirtualBox', Major >= 7, Detail)];
  var Ssh := '';
  try
    var Output := TCommand.Create('ssh').Arg('-V').Stdin(TStdio.Null).Output(False);
    Ssh := (Output.StdoutText + Output.StderrText).Split([#10])[0].Trim;
  except
    on E: EInOutError do
      Ssh := '';
  end;
  Result := Result +
      [
        THostCheck.Create('ssh', Ssh <> '', IfThen(Ssh <> '', Ssh, 'not found: install OpenSSH'))
      ];
end;

procedure TVirtualBoxPlatform.PrepareDisk(const Path: string; SizeGiB: Integer);
begin
  var Image := Path + '.image';
  if not RenameFile(Path, Image) then
    raise EPuyvisor.Create('cannot write ' + Path);
  try
    ConvertToVdi(Image, Path, SizeGiB);
  finally
    DeleteIfExists(Image);
  end;
end;

function NewId: string;
begin
  var Bytes := TCryptoRandom.Bytes(16);
  Bytes[6] := Bytes[6] and $0F or $40;
  Bytes[8] := Bytes[8] and $3F or $80;
  Result := '';
  for var I := 0 to 15 do
  begin
    if I in [4, 6, 8, 10] then
      Result := Result + '-';
    Result := Result + IntToHex(Bytes[I], 2).ToLower;
  end;
end;

function MachineName(const VmName: string): string;
begin
  Result := 'puyvisor-' + VmName;
end;

function ForwardRule(const Name: string; const Port: TPublishedPort): string;
begin
  Result := Format('%s,tcp,%s,%d,,%d', [Name, Port.HostAddress, Port.HostPort, Port.GuestPort]);
end;

function SetupCommands(const Spec: TMachineSpec; const Id: string; SshPort: Integer): TArray<
  TArray<string>
>;
begin
  var Ssh := Default(TPublishedPort);
  Ssh.HostAddress := '127.0.0.1';
  Ssh.HostPort := SshPort;
  Ssh.GuestPort := 22;
  var Settings: TArray<string> := [
    'modifyvm',
    Id,
    '--memory',
    Spec.MemoryMiB.ToString,
    '--cpus',
    Spec.Cpus.ToString,
    '--ioapic',
    'on',
    '--rtc-use-utc',
    'on',
    '--firmware',
    'bios',
    '--boot1',
    'disk',
    '--boot2',
    'none',
    '--boot3',
    'none',
    '--boot4',
    'none',
    // Nobody sees it, but the boot loader of Debian needs one
    '--graphicscontroller',
    'vmsvga',
    '--vram',
    '16',
    '--audio-enabled',
    'off',
    '--nic1',
    'nat',
    '--nic-type1',
    'virtio',
    // The guest sets up its network for the address of the first start, and VirtualBox would
    // take a new one each time. Every VM has a network of its own, so they can share it
    '--mac-address1',
    '080027707579',
    // The services that listen on 127.0.0.1 of the host are none of the guest's business
    '--nat-localhostreachable1',
    'off',
    '--uart1',
    '0x3F8',
    '4',
    '--uart-mode1',
    'file',
    Spec.ConsolePath,
    '--nat-pf1',
    ForwardRule('ssh', Ssh)
  ];
  for var Port in Spec.Ports do
    Settings := Settings +
        ['--nat-pf1', ForwardRule('publish-' + Port.HostPort.ToString, Port)];
  Result := [
    [
      'createvm',
      '--name',
      MachineName(Spec.Name),
      '--uuid',
      Id,
      '--ostype',
      'Linux_64',
      '--basefolder',
      Spec.Directory,
      '--register'
    ],
    Settings,
    ['storagectl', Id, '--name', Controller, '--add', 'sata', '--portcount', '2'],
    [
      'storageattach',
      Id,
      '--storagectl',
      Controller,
      '--port',
      '0',
      '--type',
      'hdd',
      '--medium',
      Spec.DiskPath,
      '--nonrotational',
      'on',
      '--discard',
      'on'
    ],
    [
      'storageattach',
      Id,
      '--storagectl',
      Controller,
      '--port',
      '1',
      '--type',
      'dvddrive',
      '--medium',
      Spec.SeedPath
    ]
  ];
end;

// Makes VirtualBox forget the VM. The disk stays, as it belongs to puyvisor
procedure TVirtualBoxPlatform.Forget(const Directory: string);
begin
  var Path := TPath.Combine(Directory, IdFile);
  if not TFile.Exists(Path) then
    Exit;
  var Id := TFile.ReadAllText(Path).Trim;
  var Deadline := TInstant.Now.AddMillis(CommandTimeoutMs);
  while True do
  begin
    var State := MachineState(Id);
    if State = '' then
      Break;
    // A holder that was killed may have left it. The disk is in use until it is off
    if State = 'running' then
      RunManage(['controlvm', Id, 'poweroff']);
    var Output := RunManage(['unregistervm', Id]);
    // The session of the last run may take a moment to close
    if not Output.Status.Success then
    begin
      if TInstant.Now > Deadline then
        raise EPuyvisor.Create('VirtualBox does not let go of the VM: ' + ErrorText(Output));
      Sleep(500);
    end;
  end;
  TFile.Delete(Path);
end;

function TVirtualBoxPlatform.StartMachine(const Spec: TMachineSpec): IMachine;
begin
  if Spec.Arch <> 'amd64' then
    raise EPuyvisor.Create('VMs for ' + Spec.Arch + ' are not supported with VirtualBox');
  // Anew each time, so that the settings are always those of `vm.json`
  Forget(Spec.Directory);
  var Folder := TPath.Combine(Spec.Directory, MachineName(Spec.Name));
  if TDirectory.Exists(Folder, False) then
    TDirectory.Delete(Folder, True);
  CheckPublishedPorts(Spec.Ports);
  var SshPort := ChooseSshPort(Spec.PreferredSshPort, Spec.Ports);
  var Id := NewId;
  WriteFileAtomic(TPath.Combine(Spec.Directory, IdFile), Id);
  for var Args in SetupCommands(Spec, Id, SshPort) do
    Manage(Args);
  var LogPath := TPath.Combine(Spec.Directory, 'virtualbox.log');
  var Command := TCommand.Create(ProgramPath('VBoxHeadless'))
      .Args(['--startvm', Id, '--vrde', 'off'])
      .Stdin(TStdio.Null)
      .Stdout(TStdio.FromFile(LogPath))
      .Stderr(TStdio.ToStdout)
      .NewProcessGroup
      .KillOnParentExit;
  var Deadline := TInstant.Now.AddMillis(StartTimeoutMs);
  var Status: TExitStatus;
  var Log := '';
  repeat
    if Log <> '' then
      Sleep(500);
    var Process := Command.Spawn;
    while not Process.TryWait(Status) do
    begin
      if MachineState(Id) = 'running' then
        Exit(TVirtualBoxMachine.Create(Process, Id, LogPath, SshPort, Spec.Ports));
      if TInstant.Now > Deadline then
      begin
        Process.Kill;
        raise EPuyvisor.Create('VirtualBox does not start the VM; see ' + LogPath);
      end;
      Sleep(200);
    end;
    Log := PlainText(TFile.ReadAllText(LogPath)).Trim;
  until not IsLocked(Log) or (TInstant.Now > Deadline);
  raise EPuyvisor.Create(Format('VirtualBox ended with %s: %s', [Status.ToString, Log]));
end;

function TVirtualBoxPlatform.Autostart(
  const VmName, ProgramPath, DataDirectory: string
): TAutostart;
begin
  if not OnWindows then
    raise EPuyvisor.Create('autostart does not work with VirtualBox on Linux yet');
  Result := TaskAutostart(VmName, ProgramPath, DataDirectory);
end;

constructor TVirtualBoxMachine.Create(
  const AProcess: TChildProcess;
  const AId, ALogPath: string;
  ASshPort: Integer;
  const APorts: TArray<TPublishedPort>
);
begin
  FProcess := AProcess;
  FId := AId;
  FLogPath := ALogPath;
  FSshPort := ASshPort;
  FForwards := TForwards.Create(
    APorts,
    function(const Port: TPublishedPort): string
    begin
      var Rule := ForwardRule('proxy-' + Port.GuestPort.ToString, Port);
      var Output := RunManage(['controlvm', AId, 'natpf1', Rule]);
      if Output.Status.Success then
        Result := ''
      else
        Result := ErrorText(Output);
    end,
    procedure(const Port: TPublishedPort)
    begin
      Manage(['controlvm', AId, 'natpf1', 'delete', 'proxy-' + Port.GuestPort.ToString]);
    end
  );
end;

procedure TVirtualBoxMachine.RequestStop;
begin
  Manage(['controlvm', FId, 'acpipowerbutton']);
end;

procedure TVirtualBoxMachine.Kill;
begin
  FKilled := True;
  // Not while the caller waits: the holder ends with the VM, and has to answer before that
  TTask.Detached(
    procedure
    begin
      // This lets VirtualBox close the disk. What hangs ends anyway
      try
        if RunManage(['controlvm', FId, 'poweroff']).Status.Success then
          Exit;
      except
        on E: ETimeoutError do
          Note('VirtualBox does not answer');
      end;
      FProcess.Kill;
    end
  );
end;

function TVirtualBoxMachine.Exited: IFuture<string>;
begin
  if FExited = nil then
    FExited := TTask.Detached<string>(
      function: string
      begin
        var Status := FProcess.Wait;
        if Status.Success or FKilled then
          Result := ''
        else
          Result := Format(
            'VirtualBox ended with %s: %s',
            [Status.ToString, PlainText(TFile.ReadAllText(FLogPath)).Trim]
          );
      end
    );
  Result := FExited;
end;

function TVirtualBoxMachine.SshEndpoint: TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  Result.Port := FSshPort;
end;

function TVirtualBoxMachine.Forward(GuestPort: Integer): TEndpoint;
begin
  Result := FForwards.Forward(GuestPort);
end;

end.

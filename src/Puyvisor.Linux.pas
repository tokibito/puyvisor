// Linux: QEMU with KVM as a child process
unit Puyvisor.Linux;

interface

uses
  Puyvisor.Platform;

type
  TLinuxPlatform = class(TRefObject, IPlatform)
  public
    function CheckHost: TArray<THostCheck>;
    procedure PrepareDisk(const Path: string; SizeGiB: Integer);
    function StartMachine(const Spec: TMachineSpec): IMachine;
    function Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
  end;

// The arguments of QEMU for a VM
function QemuArguments(const Spec: TMachineSpec; SshPort: Integer; const QmpPath: string): TArray<
  string
>;

implementation

uses
  Puy.Net.Sockets,
  Puy.OS,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Ports,
  Puyvisor.Qmp,
  System.Classes,
  System.IOUtils,
  System.SysUtils;

const
  KvmDevice = '/dev/kvm';
  StartTimeoutMs = 30000;
  // A web page can make a browser ask for any number of ports
  MaxForwards = 64;

type
  TQemuMachine = class(TRefObject, IMachine)
  private
    FProcess: TChildProcess;
    FQmpPath: string;
    FLogPath: string;
    FSshPort: Integer;
    FPorts: TArray<TPublishedPort>;
    // The oldest first
    FForwards: TArray<TPublishedPort>;
    FForwarding: TMutex;
    FKilled: Boolean;
    FExited: IFuture<string>;
  public
    constructor Create(
      const AProcess: TChildProcess;
      const AQmpPath, ALogPath: string;
      ASshPort: Integer;
      const APorts: TArray<TPublishedPort>
    );
    procedure RequestStop;
    procedure Kill;
    function Exited: IFuture<string>;
    function SshEndpoint: TEndpoint;
    function Forward(GuestPort: Integer): TEndpoint;
  end;

function QemuProgram(const Arch: string): string;
begin
  if Arch <> 'amd64' then
    raise EPuyvisor.Create('VMs for ' + Arch + ' are not supported yet');
  Result := 'qemu-system-x86_64';
end;

// Empty when KVM can be used, else why not
function KvmProblem: string;
begin
  if not TFile.Exists(KvmDevice) then
    Exit(
      KvmDevice +
          ' does not exist: turn on virtualization in the firmware, and load kvm_intel or kvm_amd'
    );
  try
    TFileStream.Create(KvmDevice, fmOpenReadWrite).Close;
    Result := '';
  except
    on E: EInOutError do
      Result := E.Message +
          ': add yourself to the group kvm (`sudo usermod -aG kvm $USER`) and log in again';
  end;
end;

function CheckProgram(const Name, Argument, Package: string): THostCheck;
begin
  try
    // `ssh -V` answers on the standard error
    var Output := TCommand.Create(Name).Arg(Argument).Stdin(TStdio.Null).Output(False);
    var Text := (Output.StdoutText + Output.StderrText).Split([#10])[0];
    Result := THostCheck.Create(Name, True, Text);
  except
    on E: EInOutError do
      Result := THostCheck.Create(Name, False, 'not found: install the package ' + Package);
  end;
end;

function TLinuxPlatform.CheckHost: TArray<THostCheck>;
begin
  var Problem := KvmProblem;
  Result := [
    THostCheck.Create(KvmDevice, Problem = '', IfThen(Problem = '', 'can be used', Problem)),
    CheckProgram('qemu-system-x86_64', '--version', 'qemu-system-x86'),
    CheckProgram('qemu-img', '--version', 'qemu-utils'),
    CheckProgram('ssh', '-V', 'openssh-client')
  ];
end;

procedure TLinuxPlatform.PrepareDisk(const Path: string; SizeGiB: Integer);
begin
  var Output := TCommand.Create('qemu-img')
      .Args(['resize', '-q', '-f', 'qcow2', Path, SizeGiB.ToString + 'G'])
      .Stdin(TStdio.Null)
      .Output(False);
  if not Output.Status.Success then
    raise EPuyvisor.Create(
      Format('cannot make a disk of %d GiB: %s', [SizeGiB, Output.StderrText.Trim])
    );
end;

// A comma ends a value in the options of QEMU, unless it is doubled
function Escape(const Path: string): string;
begin
  Result := Path.Replace(',', ',,');
end;

function QemuArguments(const Spec: TMachineSpec; SshPort: Integer; const QmpPath: string): TArray<
  string
>;
begin
  var Forwards := Format(',hostfwd=tcp:127.0.0.1:%d-:22', [SshPort]);
  for var Port in Spec.Ports do
    Forwards := Forwards +
        Format(',hostfwd=tcp:%s:%d-:%d', [Port.HostAddress, Port.HostPort, Port.GuestPort]);
  Result := [
    '-name',
    Escape(Spec.Name),
    '-no-user-config',
    '-nodefaults',
    '-machine',
    'q35',
    '-accel',
    'kvm',
    '-cpu',
    'host',
    '-smp',
    Spec.Cpus.ToString,
    '-m',
    Spec.MemoryMiB.ToString + 'M',
    '-display',
    'none',
    // Nobody sees it, but the boot loader of Debian resets the machine over and over without one
    '-vga',
    'std',
    '-sandbox',
    'on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny',
    '-drive',
    'if=none,id=disk,format=qcow2,discard=unmap,file=' + Escape(Spec.DiskPath),
    '-device',
    'virtio-blk-pci,drive=disk,bootindex=1',
    '-drive',
    'if=none,id=seed,format=raw,readonly=on,file=' + Escape(Spec.SeedPath),
    '-device',
    'virtio-blk-pci,drive=seed',
    // IPv6 would be another way to the services of the host
    '-netdev',
    'user,id=net,ipv6=off' + Forwards,
    '-device',
    'virtio-net-pci,netdev=net,romfile=',
    '-device',
    'virtio-rng-pci',
    // Gives the memory that the guest does not use back to the host
    '-device',
    'virtio-balloon-pci,free-page-reporting=on',
    '-chardev',
    'file,id=console,append=on,path=' + Escape(Spec.ConsolePath),
    '-serial',
    'chardev:console',
    '-qmp',
    'unix:' + Escape(QmpPath) + ',server=on,wait=off'
  ];
end;

// Empty when a program can listen there, else why not
function PortProblem(const Address: string; Port: Integer): string;
begin
  try
    TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Parse(Address), Word(Port))).Close;
    Result := '';
  except
    on E: ESocketError do
      Result := E.Message;
  end;
end;

// One that no published port needs
function AnyFreePort(const Ports: TArray<TPublishedPort>): Integer;
begin
  repeat
    var Listener := TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Loopback, 0));
    Result := Listener.LocalEndPoint.Port;
    Listener.Close;
  until not HasHostPort(Ports, Result);
end;

// False while QEMU does not listen yet, and when it has just ended
function QmpAnswers(const Path: string): Boolean;
begin
  Result := False;
  try
    QmpExecute(Path, 'query-status');
    Result := True;
  except
    on E: EInOutError do
      Result := False;
    on E: ETimeoutError do
      Result := False;
    on E: EPuyvisor do
      Result := False;
  end;
end;

function TLinuxPlatform.StartMachine(const Spec: TMachineSpec): IMachine;
begin
  var Problem := KvmProblem;
  if Problem <> '' then
    raise EPuyvisor.Create(Problem);
  var QmpPath := TPath.Combine(Spec.Directory, 'qmp.sock');
  var LogPath := TPath.Combine(Spec.Directory, 'qemu.log');
  // Another program can take the port between the check and the start
  for var Attempt := 1 to 5 do
  begin
    // SSH can move to another port, but these cannot
    for var Published in Spec.Ports do
    begin
      var Taken := PortProblem(Published.HostAddress, Published.HostPort);
      if Taken <> '' then
        raise EPuyvisor.Create(Format('cannot publish %s: %s', [Published.ToString, Taken]));
    end;
    var Port := Spec.PreferredSshPort;
    if (Attempt > 1) or (Port = 0) or HasHostPort(Spec.Ports, Port) or
        (PortProblem('127.0.0.1', Port) <> '') then
      Port := AnyFreePort(Spec.Ports);
    DeleteIfExists(QmpPath);
    var Process := TCommand.Create(QemuProgram(Spec.Arch))
        .Args(QemuArguments(Spec, Port, QmpPath))
        .Stdin(TStdio.Null)
        .Stdout(TStdio.FromFile(LogPath))
        .Stderr(TStdio.ToStdout)
        // Ctrl+C in the terminal of `puyvisor run` is a stop request, not the end of QEMU
        .NewProcessGroup
        .KillOnParentExit
        .Spawn;
    var Status: TExitStatus;
    var Deadline := TInstant.Now.AddMillis(StartTimeoutMs);
    while not Process.TryWait(Status) do
    begin
      // QEMU answers once all the devices are there
      if TFile.Exists(QmpPath) and QmpAnswers(QmpPath) then
        Exit(TQemuMachine.Create(Process, QmpPath, LogPath, Port, Spec.Ports));
      if TInstant.Now > Deadline then
      begin
        Process.Kill;
        raise EPuyvisor.Create('QEMU does not answer');
      end;
      Sleep(50);
    end;
    var Log := PlainText(TFile.ReadAllText(LogPath)).Trim;
    if not Log.Contains('host forwarding') then
      raise EPuyvisor.Create(Format('QEMU ended with %s: %s', [Status.ToString, Log]));
  end;
  raise EPuyvisor.Create('there is no free port for SSH');
end;

// A quoted value of a unit file. systemd replaces `%h` and the like
function UnitQuote(const S: string): string;
begin
  Result := '"' + S.Replace('\', '\\').Replace('"', '\"').Replace('%', '%%') + '"';
end;

function TLinuxPlatform.Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
const
  // The group: a user at the desktop may have /dev/kvm only while logged in.
  // `mixed`: the default would send SIGTERM to QEMU too, which cuts the power of the guest.
  // The holder gives the guest 90 seconds, so systemd has to wait for longer.
  // The condition and the limit end the restarts of a VM that is deleted or cannot start
  Template = '''
    [Unit]
    Description=puyvisor VM %0:s
    After=network.target
    RequiresMountsFor=%1:s
    ConditionPathExists=%5:s
    StartLimitIntervalSec=300
    StartLimitBurst=5

    [Service]
    Type=notify
    User=%2:s
    SupplementaryGroups=kvm
    Environment=%3:s
    ExecStart=%4:s run %0:s
    KillMode=mixed
    TimeoutStartSec=60
    TimeoutStopSec=120
    Restart=on-failure
    RestartSec=5

    [Install]
    WantedBy=multi-user.target
    ''';
begin
  // systemd refuses these in the path of a program, however they are written
  for var C in ProgramPath do
    if C in ['''', '"', '\'] then
      raise EPuyvisor.Create(
        'systemd cannot start a program with a quote or `\` in its path: ' + ProgramPath
      );
  Result := Default(TAutostart);
  var UnitName := 'puyvisor-' + VmName + '.service';
  Result.Path := '/etc/systemd/system/' + UnitName;
  Result.Contents := Format(
    Template,
    [
      VmName,
      UnitQuote(DataDirectory),
      GetUserName,
      UnitQuote('PUYVISOR_HOME=' + DataDirectory),
      UnitQuote(ProgramPath),
      // systemd takes this one as it is, without quotes
      (DataDirectory + '/vms/' + VmName + '/vm.json').Replace('%', '%%')
    ]
  ) + #10;
  Result.Instructions := Format(
    'sudo install -m 644 FILE %s'#10'sudo systemctl daemon-reload'#10 +
        'sudo systemctl enable --now %s',
    [Result.Path, UnitName]
  );
end;

constructor TQemuMachine.Create(
  const AProcess: TChildProcess;
  const AQmpPath, ALogPath: string;
  ASshPort: Integer;
  const APorts: TArray<TPublishedPort>
);
begin
  FProcess := AProcess;
  FQmpPath := AQmpPath;
  FLogPath := ALogPath;
  FSshPort := ASshPort;
  FPorts := APorts;
  FForwarding := TMutex.Create;
end;

procedure TQemuMachine.RequestStop;
begin
  QmpExecute(FQmpPath, 'system_powerdown');
end;

procedure TQemuMachine.Kill;
begin
  FKilled := True;
  FProcess.Kill;
end;

function TQemuMachine.Exited: IFuture<string>;
begin
  if FExited = nil then
    FExited := TTask.Detached<string>(
      function: string
      begin
        var Status := FProcess.Wait;
        DeleteIfExists(FQmpPath);
        if Status.Success or FKilled then
          Result := ''
        else
          Result := Format(
            'QEMU ended with %s: %s',
            [Status.ToString, PlainText(TFile.ReadAllText(FLogPath)).Trim]
          );
      end
    );
  Result := FExited;
end;

function TQemuMachine.SshEndpoint: TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  Result.Port := FSshPort;
end;

function TQemuMachine.Forward(GuestPort: Integer): TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  FForwarding.Acquire;
  try
    for var Known in FForwards do
      if Known.GuestPort = GuestPort then
      begin
        Result.Port := Known.HostPort;
        Exit;
      end;
    if Length(FForwards) >= MaxForwards then
    begin
      // Its connections go on
      QmpMonitor(
        FQmpPath,
        Format('hostfwd_remove net tcp:127.0.0.1:%d', [FForwards[0].HostPort])
      );
      FForwards := FForwards[1..];
    end;
    var Added := Default(TPublishedPort);
    Added.HostAddress := Result.Host;
    Added.GuestPort := GuestPort;
    var Problem := '';
    // Another program can take the port in between
    for var Attempt := 1 to 5 do
    begin
      Added.HostPort := AnyFreePort(FPorts);
      Problem := QmpMonitor(
        FQmpPath,
        Format('hostfwd_add net tcp:127.0.0.1:%d-:%d', [Added.HostPort, GuestPort])
      );
      if Problem = '' then
      begin
        FForwards := FForwards + [Added];
        Result.Port := Added.HostPort;
        Exit;
      end;
    end;
    raise EPuyvisor.Create('QEMU cannot forward a port: ' + PlainText(Problem));
  finally
    FForwarding.Release;
  end;
end;

end.

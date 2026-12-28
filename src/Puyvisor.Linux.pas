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
  end;

// The arguments of QEMU for a VM
function QemuArguments(const Spec: TMachineSpec; SshPort: Integer; const QmpPath: string): TArray<
  string
>;

implementation

uses
  Puy.Net.Sockets,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Qmp,
  System.Classes,
  System.IOUtils,
  System.SysUtils;

const
  KvmDevice = '/dev/kvm';
  StartTimeoutMs = 30000;
  // sun_path has 108 bytes with the zero at its end
  MaxSocketPath = 107;

type
  TQemuMachine = class(TRefObject, IMachine)
  private
    FProcess: TChildProcess;
    FQmpPath: string;
    FLogPath: string;
    FSshPort: Integer;
    FKilled: Boolean;
    FExited: IFuture<string>;
  public
    constructor Create(
      const AProcess: TChildProcess;
      const AQmpPath, ALogPath: string;
      ASshPort: Integer
    );
    procedure RequestStop;
    procedure Kill;
    function Exited: IFuture<string>;
    function SshEndpoint: TSshEndpoint;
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
    Format('user,id=net,ipv6=off,hostfwd=tcp:127.0.0.1:%d-:22', [SshPort]),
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

function IsPortFree(Port: Integer): Boolean;
begin
  try
    TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Loopback, Word(Port))).Close;
    Result := True;
  except
    on E: ESocketError do
      Result := False;
  end;
end;

function AnyFreePort: Integer;
begin
  var Listener := TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Loopback, 0));
  Result := Listener.LocalEndPoint.Port;
  Listener.Close;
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
  if Length(TEncoding.UTF8.GetBytes(QmpPath)) > MaxSocketPath then
    raise EPuyvisor.Create('the path is too long for a socket: ' + QmpPath);
  var LogPath := TPath.Combine(Spec.Directory, 'qemu.log');
  // Another program can take the port between the check and the start
  for var Attempt := 1 to 5 do
  begin
    var Port := Spec.PreferredSshPort;
    if (Attempt > 1) or (Port = 0) or not IsPortFree(Port) then
      Port := AnyFreePort;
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
        Exit(TQemuMachine.Create(Process, QmpPath, LogPath, Port));
      if TInstant.Now > Deadline then
      begin
        Process.Kill;
        raise EPuyvisor.Create('QEMU does not answer');
      end;
      Sleep(50);
    end;
    var Log := TFile.ReadAllText(LogPath).Trim;
    if not Log.Contains('host forwarding') then
      raise EPuyvisor.Create(Format('QEMU ended with %s: %s', [Status.ToString, Log]));
  end;
  raise EPuyvisor.Create('there is no free port for SSH');
end;

constructor TQemuMachine.Create(
  const AProcess: TChildProcess;
  const AQmpPath, ALogPath: string;
  ASshPort: Integer
);
begin
  FProcess := AProcess;
  FQmpPath := AQmpPath;
  FLogPath := ALogPath;
  FSshPort := ASshPort;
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
            [Status.ToString, TFile.ReadAllText(FLogPath).Trim]
          );
      end
    );
  Result := FExited;
end;

function TQemuMachine.SshEndpoint: TSshEndpoint;
begin
  Result := Default(TSshEndpoint);
  Result.Host := '127.0.0.1';
  Result.Port := FSshPort;
end;

end.

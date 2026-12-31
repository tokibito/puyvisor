// Windows with WSL2: QEMU and KVM in a small distribution of WSL that only puyvisor uses.
// `wsl.exe` is the child process that stands for a VM. Its standard input and output are the QMP
// of QEMU, and as long as it runs, WSL does not end the distribution
unit Puyvisor.Wsl;

interface

uses
  Puyvisor.Platform;

type
  TWslPlatform = class(TRefObject, IPlatform)
  public
    function CheckHost: TArray<THostCheck>;
    procedure PrepareDisk(const Path: string; SizeGiB: Integer);
    function StartMachine(const Spec: TMachineSpec): IMachine;
    procedure Forget(const Directory: string);
    function Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
  end;

implementation

uses
  Puy.Crypto,
  Puy.Net.Sockets,
  Puy.Paths,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Download,
  Puyvisor.Forwards,
  Puyvisor.Linux,
  Puyvisor.Ports,
  Puyvisor.Qmp,
  Puyvisor.Relay,
  Puyvisor.Windows,
  System.Hash,
  System.IOUtils,
  System.SysUtils;

const
  Distribution = 'puyvisor';
  LocalAddress = '127.0.0.1';
  // What the distribution begins as
  RootUrl = 'https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/x86_64/' +
      'alpine-minirootfs-3.25.1-x86_64.tar.gz';
  RootHash = 'b1382140c8e6c1b83d2aa7a1e2f1ea96d049110e9e75f79ea64af63ec0fa5a53';
  // Another one makes puyvisor set up the distribution again. The disks stay
  SetupVersion = '1';
  // The directory of the VM in the distribution, which has the disk
  IdFile = 'wsl.id';
  VmsRoot = '/var/lib/puyvisor/';
  ScriptsRoot = '/usr/local/lib/puyvisor/';
  StartTimeoutMs = 60000;
  // WSL looks for new ports about once a second
  PortTimeoutMs = 15000;

  // Neither Windows programs nor the drives of Windows are any business of the VMs
  SetupScript = '''
    set -e
    cat > /etc/wsl.conf <<END
    [automount]
    enabled=false
    mountFsTab=false
    [interop]
    enabled=false
    appendWindowsPath=false
    [network]
    hostname=puyvisor
    END
    apk add --no-cache qemu-system-x86_64 qemu-img
    mkdir -p /var/lib/puyvisor
    chmod 700 /var/lib/puyvisor

    ''';

  // Ends the QEMU of a VM, which a puyvisor that was killed may have left
  EndScript = '''
    case "$1" in ''|*[!0-9a-f]*) echo "wrong id" >&2; exit 2;; esac
    cd "/var/lib/puyvisor/$1" || exit 0
    if [ -f pid ]; then
      pid=$(cat pid)
      for try in $(seq 100); do
        grep -q qemu-system "/proc/$pid/cmdline" 2>/dev/null || break
        [ "$try" = 50 ] && kill -9 "$pid"
        [ "$try" = 1 ] && kill "$pid"
        sleep 0.1
      done
      rm -f pid
    fi
    [ "$2" != forget ] || rm -rf "/var/lib/puyvisor/$1"

    ''';

  // Runs QEMU until it ends, or until the standard input does, as when Windows ends puyvisor.
  // The console goes to the standard error, through a pipe that QEMU can open by its name
  RunScript = '''
    sh /usr/local/lib/puyvisor/end "$1" || exit
    cd "/var/lib/puyvisor/$1" || exit
    shift
    rm -f in console
    mkfifo in console
    exec 3<&0
    cat console >&2 &
    log=$!
    { cat <&3; echo '{"execute":"quit"}'; } > in 2>/dev/null &
    feed=$!
    qemu-system-x86_64 "$@" < in 3<&- &
    qemu=$!
    echo $qemu > pid
    wait $qemu
    code=$?
    pkill -P $feed
    kill $feed 2>/dev/null
    : 1<> console
    wait $log
    rm -f in console pid
    exit $code

    ''';

type
  TWslMachine = class(TRefObject, IMachine)
  private
    FProcess: TChildProcess;
    FQmp: TQmpSession;
    FConsolePath: string;
    FSshPort: Integer;
    FForwards: TForwards;
    FKilled: Boolean;
    FExited: IFuture<string>;
  public
    constructor Create(
      const AProcess: TChildProcess;
      const AQmp: TQmpSession;
      const AConsolePath: string;
      ASshPort: Integer
    );
    procedure RequestStop;
    procedure Kill;
    function Exited: IFuture<string>;
    function SshEndpoint: TEndpoint;
    function Forward(GuestPort: Integer): TEndpoint;
  end;

function WslCommand(const Args: TArray<string>): TCommand;
begin
  // Without it the messages of `wsl` itself are UTF-16
  Result := TCommand.Create('wsl').Args(Args).Env('WSL_UTF8', '1');
end;

function InDistribution(const Args: TArray<string>): TCommand;
begin
  // The working directory is one of Windows, which the distribution does not see
  Result := WslCommand(['-d', Distribution, '--cd', '/', '--exec'] + Args);
end;

function MessageOf(const Output: TProcessOutput): string;
begin
  // `wsl` writes its own errors to the standard output
  Result := PlainText(Output.StderrText + #10 + Output.StdoutText).Trim;
end;

function RunIn(const Args: TArray<string>; const Doing: string): string;
begin
  var Output := InDistribution(Args).Stdin(TStdio.Null).Output(False);
  if not Output.Status.Success then
    raise EPuyvisor.Create(Format('cannot %s in WSL: %s', [Doing, MessageOf(Output)]));
  Result := Output.StdoutText;
end;

// `dd` rather than a path of Windows: the distribution does not see the drives
procedure CopyIn(const Path, Target: string);
begin
  var Output := InDistribution(['dd', 'of=' + Target, 'bs=1M'])
      .Stdin(TStdio.FromFile(Path))
      .Output(False);
  if not Output.Status.Success then
    raise EPuyvisor.Create(Format('cannot copy %s to WSL: %s', [Path, MessageOf(Output)]));
end;

procedure WriteIn(const Target, Text: string);
begin
  var Output := InDistribution(['dd', 'of=' + Target]).Input(Text).Output(False);
  if not Output.Status.Success then
    raise EPuyvisor.Create(Format('cannot write %s in WSL: %s', [Target, MessageOf(Output)]));
end;

function HasDistribution: Boolean;
begin
  // It fails when there is none at all
  var Output := WslCommand(['--list', '--quiet']).Stdin(TStdio.Null).Output(False);
  for var Line in Output.StdoutText.Split([#10]) do
    if Line.Replace(#0, '').Trim = Distribution then
      Exit(True);
  Result := False;
end;

function IsSetUp: Boolean;
begin
  var Output := InDistribution(['cat', '/etc/puyvisor']).Stdin(TStdio.Null).Output(False);
  Result := Output.Status.Success and (Output.StdoutText.Trim = SetupVersion);
end;

function KvmProblem: string;
begin
  Result := '';
  // The kernel of WSL has KVM as a module that nothing loads by itself. Alpine has no link for
  // this program of busybox
  var Tries: TArray<TArray<string>> := [
    ['test', '-c', '/dev/kvm'],
    ['busybox', 'modprobe', 'kvm_intel'],
    ['busybox', 'modprobe', 'kvm_amd']
  ];
  var Reasons := '';
  for var Args in Tries do
  begin
    var Output := InDistribution(Args).Stdin(TStdio.Null).Output(False);
    if Output.Status.Success then
      Exit;
    Reasons := (Reasons + #10 + MessageOf(Output)).Trim;
  end;
  Result := 'KVM does not work in WSL: it needs Windows 11, virtualization turned on in the ' +
      'firmware, and no `nestedVirtualization=false` in .wslconfig'#10 + Reasons;
end;

procedure EnsureDistribution;
begin
  EnsurePrivateDirectory(LocksDirectory);
  var Lock := TFileLock.Acquire(TPath.Combine(LocksDirectory, 'wsl.lock'));
  try
    var IsNew := not HasDistribution;
    if IsNew then
    begin
      var Directory := TPath.Combine(DataDirectory, 'wsl');
      EnsurePrivateDirectory(Directory);
      var Archive := TPath.Combine(Directory, 'root.tar.gz');
      DownloadVerified(RootUrl, Archive, RootHash, TSHA2Version.SHA256);
      Note('Making the distribution `' + Distribution + '` of WSL');
      var Output := WslCommand([
        '--import',
        Distribution,
        TPath.Combine(Directory, 'disk'),
        Archive,
        '--version',
        '2'
      ])
          .Stdin(TStdio.Null)
          .Output(False);
      DeleteIfExists(Archive);
      if not Output.Status.Success then
        raise EPuyvisor.Create('WSL cannot make a distribution: ' + MessageOf(Output));
    end;
    if IsNew or not IsSetUp then
    begin
      Note('Installing QEMU in WSL');
      RunIn(['mkdir', '-p', ScriptsRoot], 'make a directory');
      WriteIn(ScriptsRoot + 'setup', SetupScript);
      WriteIn(ScriptsRoot + 'end', EndScript);
      WriteIn(ScriptsRoot + 'run', RunScript);
      RunIn(['sh', ScriptsRoot + 'setup'], 'install QEMU');
      // At the end, so that one that was cut short is done again
      WriteIn('/etc/puyvisor', SetupVersion + #10);
      // Its settings count from the next start on. Not later, as it would end other VMs
      if IsNew then
        WslCommand(['--terminate', Distribution]).Stdin(TStdio.Null).Output(False);
    end;
  finally
    Lock.Release;
  end;
  var Problem := KvmProblem;
  if Problem <> '' then
    raise EPuyvisor.Create(Problem);
end;

function TWslPlatform.CheckHost: TArray<THostCheck>;
begin
  var Version := '';
  try
    var Output := WslCommand(['--version']).Stdin(TStdio.Null).Output(False);
    // The one that comes with Windows knows no `--version`, and cannot do anything
    if Output.Status.Success then
      Version := Output.StdoutText.Replace(#0, '').Split([#10])[0].Trim;
  except
    on E: EInOutError do
      Version := '';
  end;
  Result := [
    THostCheck.Create(
      'WSL',
      Version <> '',
      IfThen(
        Version <> '',
        Version,
        'not found: run `wsl --install --no-distribution` as an administrator, and restart ' +
            'Windows. VirtualBox may be slower then; `puyvisor backend virtualbox` does without'
      )
    ),
    CheckProgram('ssh', '-V', 'openssh-client')
  ];
  if Version = '' then
    Exit;
  if not HasDistribution then
    Result := Result +
        [
          THostCheck.Create('QEMU', True, 'comes with the first VM, in a distribution of its own')
        ]
  else
  begin
    var Problem := KvmProblem;
    Result := Result +
        [
          THostCheck.Create('KVM', Problem = '', IfThen(Problem = '', 'can be used', Problem))
        ];
  end;
end;

function NewId: string;
begin
  Result := '';
  for var Value in TCryptoRandom.Bytes(8) do
    Result := Result + IntToHex(Value, 2).ToLower;
end;

procedure TWslPlatform.PrepareDisk(const Path: string; SizeGiB: Integer);
begin
  EnsureDistribution;
  var Id := NewId;
  WriteFileAtomic(TPath.Combine(TPath.GetDirectoryName(Path), IdFile), Id);
  var Disk := VmsRoot + Id + '/disk.img';
  RunIn(['mkdir', '-p', VmsRoot + Id], 'make a directory');
  CopyIn(Path, Disk);
  RunIn(
    ['qemu-img', 'resize', '-q', '-f', 'qcow2', Disk, SizeGiB.ToString + 'G'],
    Format('make a disk of %d GiB', [SizeGiB])
  );
  TFile.Delete(Path);
end;

procedure TWslPlatform.Forget(const Directory: string);
begin
  var Path := TPath.Combine(Directory, IdFile);
  if not TFile.Exists(Path) then
    Exit;
  // Without the distribution the disk is gone, too
  if HasDistribution then
    RunIn(
      ['sh', ScriptsRoot + 'end', TFile.ReadAllText(Path).Trim, 'forget'],
      'delete the disk'
    );
  TFile.Delete(Path);
end;

// WSL passes on only 127.0.0.1. For a port at another address QEMU gets a free one there, which the
// holder then relays to, in the same order
function ForQemu(const Ports: TArray<TPublishedPort>): TArray<TPublishedPort>;
begin
  Result := Copy(Ports);
  for var I := 0 to High(Ports) do
    if Ports[I].HostAddress <> LocalAddress then
    begin
      Result[I].HostAddress := LocalAddress;
      Result[I].HostPort := AnyFreePort(Ports + Result);
    end;
end;

procedure RelayPorts(const Published, Inner: TArray<TPublishedPort>);
begin
  for var I := 0 to High(Published) do
    if Published[I].HostAddress <> LocalAddress then
    begin
      var Target := Default(TEndpoint);
      Target.Host := LocalAddress;
      Target.Port := Inner[I].HostPort;
      try
        StartRelay(
          Published[I],
          function: TEndpoint
          begin
            Result := Target;
          end
        );
      except
        on E: ESocketError do
          raise EPuyvisor.Create(
            Format('cannot publish %s: %s', [Published[I].ToString, E.Message])
          );
      end;
    end;
end;

// WSL lets Windows reach a port of 127.0.0.1 only some time after a program listens there
procedure WaitForPort(Port: Integer);
begin
  var Deadline := TInstant.Now.AddMillis(PortTimeoutMs);
  while True do
    try
      TTcpClient.Connect(TIPEndPoint.Create(TIPAddress.Loopback, Word(Port)), 1000).Close;
      Exit;
    except
      on E: Exception do
      begin
        if E is ECanceledError then
          raise;
        if TInstant.Now > Deadline then
          raise EPuyvisor.Create(
            'WSL does not pass on port ' + Port.ToString +
                '; is there a `localhostForwarding=false` in .wslconfig?'
          );
        Sleep(100);
      end;
    end;
end;

function ReadEnd(const Path: string): string;
const
  Most = 2000;
begin
  Result := '';
  if TFile.Exists(Path) then
    Result := PlainText(TEncoding.UTF8.GetString(TFile.ReadAllBytes(Path))).Trim;
  if Length(Result) > Most then
    Result := Result.Substring(Length(Result) - Most);
end;

function TWslPlatform.StartMachine(const Spec: TMachineSpec): IMachine;
begin
  EnsureDistribution;
  var Id := TFile.ReadAllText(TPath.Combine(Spec.Directory, IdFile)).Trim;
  CopyIn(Spec.SeedPath, VmsRoot + Id + '/seed.iso');
  var Inner := Spec;
  Inner.DiskPath := 'disk.img';
  Inner.SeedPath := 'seed.iso';
  Inner.ConsolePath := 'console';
  // Another program can take the port between the check and the start
  for var Attempt := 1 to 5 do
  begin
    CheckPublishedPorts(Spec.Ports);
    Inner.Ports := ForQemu(Spec.Ports);
    var SshPort := ChooseSshPort(
      IfThen(Attempt = 1, Spec.PreferredSshPort, 0),
      Spec.Ports + Inner.Ports
    );
    var Process := InDistribution(
      ['sh', ScriptsRoot + 'run', Id] + QemuArguments(Inner, SshPort, 'stdio')
    )
        .Stdin(TStdio.Pipe)
        .Stdout(TStdio.Pipe)
        .Stderr(TStdio.FromFile(Spec.ConsolePath))
        .NewProcessGroup
        .KillOnParentExit
        .Spawn;
    var Qmp: TQmpSession := nil;
    try
      Qmp := TTask.WithTimeout<TQmpSession>(
        StartTimeoutMs,
        function: TQmpSession
        begin
          Result := TQmpSession.Create(Process.Stdout, Process.Stdin);
        end
      );
    except
      on E: ETimeoutError do
      begin
        Process.Kill;
        raise EPuyvisor.Create('QEMU does not answer: ' + ReadEnd(Spec.ConsolePath));
      end;
      // It ended before it said anything
      on E: Exception do
      begin
        if E is ECanceledError then
          raise;
        var Status := Process.Wait;
        var Log := ReadEnd(Spec.ConsolePath);
        if not Log.Contains('host forwarding') then
          raise EPuyvisor.Create(Format('QEMU ended with %s: %s', [Status.ToString, Log]));
        Continue;
      end;
    end;
    try
      RelayPorts(Spec.Ports, Inner.Ports);
    except
      Process.Kill;
      raise;
    end;
    Exit(TWslMachine.Create(Process, Qmp, Spec.ConsolePath, SshPort));
  end;
  raise EPuyvisor.Create('there is no free port for SSH');
end;

function TWslPlatform.Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
begin
  Result := TaskAutostart(VmName, ProgramPath, DataDirectory);
end;

constructor TWslMachine.Create(
  const AProcess: TChildProcess;
  const AQmp: TQmpSession;
  const AConsolePath: string;
  ASshPort: Integer
);
begin
  FProcess := AProcess;
  FQmp := AQmp;
  FConsolePath := AConsolePath;
  FSshPort := ASshPort;
  FForwards := TForwards.Create(
    nil,
    function(const Port: TPublishedPort): string
    begin
      Result := AQmp.AddForward(Port);
      if Result = '' then
        WaitForPort(Port.HostPort);
    end,
    procedure(const Port: TPublishedPort)
    begin
      AQmp.RemoveForward(Port);
    end
  );
end;

procedure TWslMachine.RequestStop;
begin
  FQmp.Execute('system_powerdown');
end;

procedure TWslMachine.Kill;
begin
  FKilled := True;
  // Not while the caller waits: the holder ends with the VM, and has to answer before that
  TTask.Detached(
    procedure
    begin
      // QEMU ends on its own side of WSL, which killing `wsl` may leave for later
      try
        FQmp.Execute('quit');
        Sleep(5000);
      except
        on E: ECanceledError do
          raise;
        on E: Exception do
          Note('QEMU does not answer: ' + E.Message);
      end;
      FProcess.Kill;
    end
  );
end;

function TWslMachine.Exited: IFuture<string>;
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
            'QEMU in WSL ended with %s: %s',
            [Status.ToString, ReadEnd(FConsolePath)]
          );
      end
    );
  Result := FExited;
end;

function TWslMachine.SshEndpoint: TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  Result.Port := FSshPort;
end;

function TWslMachine.Forward(GuestPort: Integer): TEndpoint;
begin
  Result := FForwards.Forward(GuestPort);
end;

end.

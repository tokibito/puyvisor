// macOS: Virtualization.framework, which only programs with an entitlement may use. That is
// `puyvisor-vz`, next to this program (macos/vz). It is the child process that stands for a VM
unit Puyvisor.Mac;

interface

uses
  Puyvisor.Platform;

type
  TMacPlatform = class(TRefObject, IPlatform)
  public
    function CheckHost: TArray<THostCheck>;
    procedure PrepareDisk(const Path: string; SizeGiB: Integer);
    function StartMachine(const Spec: TMachineSpec): IMachine;
    procedure Forget(const Directory: string);
    function Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
  end;

// The address that the DHCP server of macOS gave last to a card. Leases is its
// /var/db/dhcpd_leases. Empty when there is none
function FindLease(const Leases, Mac: string): string;
// The same from the output of `arp -an`
function FindArp(const Table, Mac: string): string;

implementation

uses
  Puy.Crypto,
  Puy.OS,
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Disk,
  Puyvisor.Forwards,
  Puyvisor.Linux,
  Puyvisor.Ports,
  Puyvisor.Relay,
  System.Classes,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

const
  LeasesPath = '/var/db/dhcpd_leases';
  // The address of the network card, the same at every start
  MacFile = 'vz.mac';
  StartTimeoutMs = 30000;

type
  TVzMachine = class(TRefObject, IMachine)
  private
    FProcess: TChildProcess;
    FMac: string;
    FLogPath: string;
    FSshPort: Integer;
    FKilled: Boolean;
    FExited: IFuture<string>;
    // Raises while the guest has none
    function Address: string;
    procedure Tell(const Command: string);
  public
    constructor Create(const AProcess: TChildProcess; const AMac, ALogPath: string);
    // Listens for the published ports and for SSH
    procedure Relay(const Spec: TMachineSpec);
    procedure RequestStop;
    procedure Kill;
    function Exited: IFuture<string>;
    function SshEndpoint: TEndpoint;
    function Forward(GuestPort: Integer): TEndpoint;
  end;

// macOS leaves out the zeros at the front: `2:a:0:1:2:3`
function PlainMac(const Mac: string): string;
begin
  Result := '';
  for var Part in Mac.ToLower.Split([':']) do
    Result := Result + ':' + IfThen(Length(Part) = 1, '0' + Part, Part);
end;

function FindLease(const Leases, Mac: string): string;
begin
  Result := '';
  var Latest: Int64 := -1;
  for var Match in TRegEx.Matches(Leases, '\{[^}]*\}') do
  begin
    var Card := TRegEx.Match(Match.Value, '\bhw_address=1,([0-9a-fA-F:]+)');
    var Address := TRegEx.Match(Match.Value, '\bip_address=([0-9.]+)');
    if not Card.Success or not Address.Success or
        (PlainMac(Card.Groups[1].Value) <> PlainMac(Mac)) then
      Continue;
    // When it ends. An older one can still be there
    var Ending: Int64 := 0;
    var Lease := TRegEx.Match(Match.Value, '\blease=0x([0-9a-fA-F]{1,15})\b');
    if Lease.Success then
      Ending := StrToInt64('$' + Lease.Groups[1].Value);
    if Ending > Latest then
    begin
      Latest := Ending;
      Result := Address.Groups[1].Value;
    end;
  end;
end;

function FindArp(const Table, Mac: string): string;
begin
  Result := '';
  for var Match in TRegEx.Matches(Table, '\(([0-9.]+)\) at ([0-9a-fA-F:]+) ') do
    if PlainMac(Match.Groups[2].Value) = PlainMac(Mac) then
      Result := Match.Groups[1].Value;
end;

function HelperPath: string;
begin
  Result := TPath.Combine(TPath.GetDirectoryName(GetExecutablePath), 'puyvisor-vz');
end;

function CheckHelper: THostCheck;
const
  Title = 'Virtualization.framework';
begin
  if not TFile.Exists(HelperPath) then
    Exit(THostCheck.Create(Title, False, HelperPath + ' is missing: it belongs to puyvisor'));
  try
    var Output := TCommand.Create(HelperPath).Arg('--check').Stdin(TStdio.Null).Output(False);
    Result := THostCheck.Create(
      Title,
      Output.Status.Success,
      IfThen(Output.Status.Success, 'can be used', Output.StderrText.Trim)
    );
  except
    on E: EInOutError do
      Result := THostCheck.Create(Title, False, E.Message);
  end;
end;

function TMacPlatform.CheckHost: TArray<THostCheck>;
begin
  Result := [
    THostCheck.Create(
      'macOS',
      TOSVersion.Check(13),
      TOSVersion.Major.ToString + '.' + TOSVersion.Minor.ToString +
          IfThen(TOSVersion.Check(13), '', ' is too old: version 13 or later is needed')
    ),
    CheckHelper,
    CheckProgram('ssh', '-V', 'openssh')
  ];
end;

procedure TMacPlatform.PrepareDisk(const Path: string; SizeGiB: Integer);
begin
  var Image := Path + '.image';
  if not RenameFile(Path, Image) then
    raise EPuyvisor.Create('cannot write ' + Path);
  try
    ConvertToRaw(Image, Path, SizeGiB);
  finally
    DeleteIfExists(Image);
  end;
end;

// macOS keeps nothing of a VM that does not run
procedure TMacPlatform.Forget(const Directory: string);
begin
end;

function EnsureMac(const Directory: string): string;
begin
  var Path := TPath.Combine(Directory, MacFile);
  if not TFile.Exists(Path) then
  begin
    // One that nobody else assigns
    var Text := '02';
    for var Value in TCryptoRandom.Bytes(5) do
      Text := Text + ':' + IntToHex(Value, 2).ToLower;
    WriteFileAtomic(Path, Text);
  end;
  Result := TFile.ReadAllText(Path).Trim;
end;

function TMacPlatform.StartMachine(const Spec: TMachineSpec): IMachine;
begin
  var Mac := EnsureMac(Spec.Directory);
  var LogPath := TPath.Combine(Spec.Directory, 'vz.log');
  var Process := TCommand.Create(HelperPath)
      .Args([
        Spec.Cpus.ToString,
        Spec.MemoryMiB.ToString,
        Spec.DiskPath,
        Spec.SeedPath,
        TPath.Combine(Spec.Directory, 'efi.vars'),
        Mac,
        Spec.ConsolePath
      ])
      // It ends with this pipe, also when this program is killed
      .Stdin(TStdio.Pipe)
      .Stdout(TStdio.Pipe)
      .Stderr(TStdio.FromFile(LogPath))
      .NewProcessGroup
      .KillOnParentExit
      .Spawn;
  var Said := '';
  try
    Said := TTask.WithTimeout<string>(
      StartTimeoutMs,
      function: string
      begin
        Result := TStreamReader.Create(Process.Stdout).ReadLine;
      end
    );
  except
    on E: ETimeoutError do
    begin
      Process.Kill;
      raise EPuyvisor.Create('Virtualization.framework does not answer');
    end;
  end;
  if Said <> 'running' then
  begin
    var Status := Process.Wait;
    raise EPuyvisor.Create(
      Format(
        'puyvisor-vz ended with %s: %s',
        [Status.ToString, PlainText(TFile.ReadAllText(LogPath)).Trim]
      )
    );
  end;
  var Machine := TVzMachine.Create(Process, Mac, LogPath);
  try
    Machine.Relay(Spec);
  except
    Process.Kill;
    raise;
  end;
  Result := Machine;
end;

function XmlText(const S: string): string;
begin
  Result := S.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;');
end;

function TMacPlatform.Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
const
  // The holder gives the guest 90 seconds. launchd would kill it after 20.
  // Only what fails starts again, not what was stopped
  Template = '''
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key><string>%0:s</string>
      <key>ProgramArguments</key>
      <array><string>%1:s</string><string>run</string><string>%2:s</string></array>
      <key>EnvironmentVariables</key>
      <dict><key>PUYVISOR_HOME</key><string>%3:s</string></dict>
      <key>RunAtLoad</key><true/>
      <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
      <key>ThrottleInterval</key><integer>30</integer>
      <key>ExitTimeOut</key><integer>120</integer>
      <key>StandardOutPath</key><string>%4:s</string>
      <key>StandardErrorPath</key><string>%4:s</string>
    </dict>
    </plist>
    ''';
begin
  Result := Default(TAutostart);
  var ServiceName := 'puyvisor.' + VmName;
  Result.Path := '~/Library/LaunchAgents/' + ServiceName + '.plist';
  Result.Contents := Format(
    Template,
    [
      ServiceName,
      XmlText(ProgramPath),
      VmName,
      XmlText(DataDirectory),
      XmlText(DataDirectory + '/vms/' + VmName + '/holder.log')
    ]
  ) + #10;
  Result.Instructions := Format(
    'mkdir -p ~/Library/LaunchAgents'#10'cp FILE %s'#10 +
        'launchctl bootstrap gui/$(id -u) %s',
    [Result.Path, Result.Path]
  );
end;

constructor TVzMachine.Create(const AProcess: TChildProcess; const AMac, ALogPath: string);
begin
  FProcess := AProcess;
  FMac := AMac;
  FLogPath := ALogPath;
end;

function TVzMachine.Address: string;
begin
  Result := '';
  if TFile.Exists(LeasesPath) then
    Result := FindLease(TFile.ReadAllText(LeasesPath), FMac);
  if Result = '' then
    Result := FindArp(
      TCommand.Create('arp').Arg('-an').Stdin(TStdio.Null).Output(False).StdoutText,
      FMac
    );
  if Result = '' then
    raise EPuyvisor.Create('the guest has no address yet');
end;

procedure TVzMachine.Relay(const Spec: TMachineSpec);
begin
  CheckPublishedPorts(Spec.Ports);
  FSshPort := ChooseSshPort(Spec.PreferredSshPort, Spec.Ports);
  var Ssh := Default(TPublishedPort);
  Ssh.HostAddress := '127.0.0.1';
  Ssh.HostPort := FSshPort;
  Ssh.GuestPort := 22;
  for var Port in [Ssh] + Spec.Ports do
    StartRelay(
      Port,
      function: TEndpoint
      begin
        Result := Forward(Port.GuestPort);
      end
    );
end;

procedure TVzMachine.Tell(const Command: string);
begin
  FProcess.Stdin.WriteText(Command + #10, TEncoding.UTF8);
end;

procedure TVzMachine.RequestStop;
begin
  Tell('stop');
end;

procedure TVzMachine.Kill;
begin
  FKilled := True;
  FProcess.Kill;
end;

function TVzMachine.Exited: IFuture<string>;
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
            'puyvisor-vz ended with %s: %s',
            [Status.ToString, PlainText(TFile.ReadAllText(FLogPath)).Trim]
          );
      end
    );
  Result := FExited;
end;

function TVzMachine.SshEndpoint: TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  Result.Port := FSshPort;
end;

// The host reaches every port of the guest without a forward
function TVzMachine.Forward(GuestPort: Integer): TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := Address;
  Result.Port := GuestPort;
end;

end.

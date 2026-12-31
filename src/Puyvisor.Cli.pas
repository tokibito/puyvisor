// The commands of the program. Each returns its exit code
unit Puyvisor.Cli;

interface

function RunCommandLine(const Args: TArray<string>): Integer;

implementation

uses
  Puy.CommandLine,
  Puy.Net.Sockets,
  Puy.OS,
  Puy.Process,
  Puy.Serialization,
  Puyvisor.Common,
  Puyvisor.Guest,
  Puyvisor.Holder,
  Puyvisor.Host,
  Puyvisor.Images,
  Puyvisor.Lifecycle,
  Puyvisor.Platform,
  Puyvisor.Ports,
  Puyvisor.Proxy,
  Puyvisor.Report,
  Puyvisor.Skill,
  Puyvisor.Ssh,
  Puyvisor.Up,
  Puyvisor.Vms,
  Puyvisor.Windows,
  System.IOUtils,
  System.JSON,
  System.RegularExpressions,
  System.SysUtils;

type
  // Ends the program with a text for the user: help, or what is wrong with the arguments
  EUsage = class(Exception)
  public
    ExitCode: Integer;
    constructor Create(const Text: string; AExitCode: Integer);
  end;

  TNoOptions = record
  end;

  TImageOptions = record
    [Positional]
    [Required]
    [Help('image, such as debian-13')]
    Id: string;
  end;

  TVmOptions = record
    [Positional]
    [Required]
    Name: string;
  end;

  TCreateOptions = record
    [Positional]
    [Required]
    Name: string;
    [Help('image, see `puyvisor image list`')]
    Image: string;
    [Range(1, 256)]
    [Help('virtual CPUs')]
    Cpus: Integer;
    [Range(512, 1048576)]
    [ValueName('MIB')]
    [Help('memory in MiB')]
    Memory: Integer;
    [Range(4, 65536)]
    [ValueName('GIB')]
    [Help('size of the disk in GiB')]
    Disk: Integer;
    [ValueName('FILE')]
    [Help('public key that may log in, too (repeatable)')]
    SshKey: TArray<string>;
    [ValueName('[ADDRESS:]HOST:GUEST')]
    [Help('reach a TCP port of the guest through one of the host (repeatable)')]
    Publish: TArray<string>;
    [Help('only make the VM')]
    NoStart: Boolean;
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for the guest')]
    Timeout: Integer;
  end;

  TStatusOptions = record
    [Positional]
    Name: string;
    [Help('for programs: also the proxy, and what listens in the guest; all VMs without a name')]
    Json: Boolean;
  end;

  TSkillOptions = record
    [Help('write it to ~/.claude/skills')]
    Install: Boolean;
  end;

  TStartOptions = record
    [Positional]
    [Required]
    Name: string;
    [Help('do not wait for the guest')]
    NoWait: Boolean;
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for the guest')]
    Timeout: Integer;
  end;

  TStopOptions = record
    [Positional]
    [Required]
    Name: string;
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for the end')]
    Timeout: Integer;
  end;

  TDeleteOptions = record
    [Positional]
    [Required]
    Name: string;
    [Help('kill the VM first if it runs')]
    Force: Boolean;
  end;

  TSshOptions = record
    [Positional]
    [Required]
    Name: string;
    [Short('A')]
    [Help('let the guest use the keys in your SSH agent while you are connected')]
    ForwardAgent: Boolean;
    [AfterDoubleDash]
    [Help('command for the shell of the guest; none for a login')]
    Command: TArray<string>;
  end;

  TPublishOptions = record
    [Positional]
    [Required]
    Name: string;
    [Positional]
    [Required]
    [Help('[ADDRESS:]HOST:GUEST; without an address only the host itself can connect')]
    Ports: TArray<string>;
  end;

  TUnpublishOptions = record
    [Positional]
    [Required]
    Name: string;
    [Positional]
    [Required]
    [Help('port of the host')]
    Ports: TArray<string>;
  end;

  TProxyOptions = record
    [Range(1, 65535)]
    [Help('port of the host to listen on')]
    Port: Integer;
    [Range(1, 65535)]
    [ValueName('PORT')]
    [Help('port of the guests for names without one')]
    GuestPort: Integer;
  end;

  TSshConfigOptions = record
    [Help('make ~/.ssh/config read it, for VS Code and other programs')]
    Install: Boolean;
  end;

  TBackendOptions = record
    [Positional]
    [Help('what runs new VMs from now on; without it, shows the choice')]
    Name: string;
  end;

  TRunOptions = record
    [Positional]
    [Required]
    Name: string;
    [ValueName('FILE')]
    [Help('write what happens to the end of a file')]
    Log: string;
  end;

  TLogsOptions = record
    [Positional]
    [Required]
    Name: string;
    [Help('show the log of the process that holds the VM instead')]
    Holder: Boolean;
  end;

  TAutostartOptions = record
    [Positional]
    [Required]
    Name: string;
    [Short('o')]
    [ValueName('FILE')]
    [Help('write a file instead of the standard output')]
    Output: string;
  end;

  TUpOptions = record
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for each guest')]
    Timeout: Integer;
  end;

  TProvisionOptions = record
    [Positional]
    [Help('only this VM')]
    Name: string;
  end;

  TDestroyOptions = record
    [Help('kill the VMs first if they run')]
    Force: Boolean;
  end;

const
  GeneralHelp = '''
    puyvisor runs Debian and Ubuntu VMs without a screen.

    Usage: puyvisor <command> [options]

    VMs:
      create NAME           Make a VM, start it and wait until it is set up
      list                  Show the VMs
      status NAME           Show one VM (--json: all, for programs)
      start NAME            Start a VM
      stop NAME             Press the power button and wait for the guest to end
      kill NAME             Cut the power
      delete NAME           Delete a VM with its disk
      ssh NAME [-- CMD]     Log in to the guest, or run a command there
      ssh-config            Show the configuration of ssh for the VMs, or install it
      publish NAME PORT...  Reach TCP ports of the guest through the host, as 8080:80
      unpublish NAME PORT...  Undo that for ports of the host
      logs NAME             Show the serial console of the guest
      autostart NAME        Print a service file or task that starts a VM with the host
      run NAME              Hold a VM in the foreground (for a service manager)

    VMs of the puyvisor.toml in this directory:
      up                    Make and start them, and set them up
      provision [NAME]      Copy the files and run `provision` again
      down                  Stop them
      destroy               Delete them with their disks

    Browser:
      proxy                 Serve http://NAME.localhost:8000/ until Ctrl+C

    Images:
      image list            Show the images that can be used
      image pull ID         Download the current image and verify its hash
      image remove ID       Delete a downloaded image

    Host:
      backend [NAME]        Show or choose what runs new VMs
      skill                 Show or install what Claude Code has to know about puyvisor
      doctor                Check what puyvisor needs

    Run `puyvisor <command> --help` for the options of a command.
    ''';

constructor EUsage.Create(const Text: string; AExitCode: Integer);
begin
  inherited Create(Text);
  ExitCode := AExitCode;
end;

function Parse<T>(const Command: string; const Args: TArray<string>; const Initial: T): T;
begin
  var Outcome: TCommandLineResult;
  // Puy writes the name of the executable, and knows no commands
  var Executable := TPath.GetFileNameWithoutExtension(ParamStr(0));
  if not TCommandLine.TryParse<T>(Args, Initial, Result, Outcome) then
    raise EUsage.Create(
      Outcome.Text.Replace('Usage: ' + Executable + ' ', 'Usage: puyvisor ' + Command + ' ')
          .Replace('''' + Executable + ' --help''', '''puyvisor ' + Command + ' --help'''),
      Outcome.ExitCode
    );
end;

function Backend(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TBackendOptions>('backend', Args, Default(TBackendOptions));
  if Options.Name <> '' then
    SetBackend(Options.Name);
  for var Name in Backends do
    WriteLn(IfThen(Name = CurrentBackend, '* ', '  ') + Name);
  Result := 0;
end;

function ImageList(const Args: TArray<string>): Integer;
begin
  Parse<TNoOptions>('image list', Args, Default(TNoOptions));
  WriteLn(Format('%-14s %-28s %s', ['ID', 'SYSTEM', 'DOWNLOADED']));
  for var Source in ImageCatalog(HostArch) do
  begin
    var Stored: TStoredImage;
    var When: string := '-';
    if TryGetStoredImage(Source.Id, Stored) then
      When := Stored.PulledAt;
    WriteLn(Format('%-14s %-28s %s', [Source.Id, Source.Title, When]));
  end;
  Result := 0;
end;

function ImagePull(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TImageOptions>('image pull', Args, Default(TImageOptions));
  var Stored := PullImage(FindImage(Options.Id, HostArch));
  WriteLn(Format('%s %s %s', [Stored.Id, Stored.Algorithm, Stored.Hash]));
  Result := 0;
end;

function ImageRemove(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TImageOptions>('image remove', Args, Default(TImageOptions));
  RemoveImage(FindImage(Options.Id, HostArch).Id);
  WriteLn('removed ' + Options.Id);
  Result := 0;
end;

function Doctor(const Args: TArray<string>): Integer;
begin
  Parse<TNoOptions>('doctor', Args, Default(TNoOptions));
  Result := 0;
  WriteLn('backend ' + CurrentBackend);
  for var Check in BackendPlatform(CurrentBackend).CheckHost do
  begin
    WriteLn(Format('%-7s %s: %s', [IfThen(Check.Ok, 'ok', 'MISSING'), Check.Title, Check.Detail]));
    if not Check.Ok then
      Result := 1;
  end;
end;

function ReadPublicKey(const Path: string): string;
begin
  Result := TFile.ReadAllText(Path).Trim;
  if not TRegEx.IsMatch(Result, '^(ssh|ecdsa|sk)-[a-zA-Z0-9@.-]+ [A-Za-z0-9+/=]+( [^\n]*)?$') then
    raise EPuyvisor.Create(Path + ' is not one public key of SSH');
end;

function Create(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TCreateOptions);
  Initial.Image := DefaultImage;
  Initial.Cpus := DefaultCpus;
  Initial.Memory := DefaultMemoryMiB;
  Initial.Disk := DefaultDiskGiB;
  Initial.Timeout := 600;
  var Options := Parse<TCreateOptions>('create', Args, Initial);
  var Vm := Default(TVmConfig);
  Vm.Name := Options.Name;
  Vm.Image := Options.Image;
  Vm.Cpus := Options.Cpus;
  Vm.MemoryMiB := Options.Memory;
  Vm.DiskGiB := Options.Disk;
  Vm.Ports := ParsePublishedPorts(Options.Publish);
  var Keys: TArray<string> := nil;
  for var Path in Options.SshKey do
    Keys := Keys + [ReadPublicKey(Path)];
  MakeVm(Vm, Keys);
  if Options.NoStart then
    WriteLn(Vm.Name + ' is made; start it with `puyvisor start ' + Vm.Name + '`')
  else
  begin
    StartAndWait(Vm.Name, True, Options.Timeout);
    WriteLn(Vm.Name + ' is ready; log in with `puyvisor ssh ' + Vm.Name + '`');
  end;
  Result := 0;
end;

function List(const Args: TArray<string>): Integer;
begin
  Parse<TNoOptions>('list', Args, Default(TNoOptions));
  WriteLn(
    Format(
      '%-32s %-9s %-13s %4s %8s %6s  %s',
      ['NAME', 'STATE', 'IMAGE', 'CPUS', 'MEMORY', 'DISK', 'SSH']
    )
  );
  for var Name in VmNames do
    try
      var Vm := LoadVm(Name);
      var Status := VmStatus(Name);
      var Ssh := IfThen(
        Status.Ssh.Port > 0,
        Format('%s:%d', [Status.Ssh.Host, Status.Ssh.Port]),
        '-'
      );
      WriteLn(
        Format(
          '%-32s %-9s %-13s %4d %5d MB %3d GB  %s',
          [
            Name,
            StateText(Status.State),
            Vm.Image,
            Vm.Cpus,
            Vm.MemoryMiB,
            Vm.DiskGiB,
            Ssh
          ]
        )
      );
    except
      on E: ECanceledError do
        raise;
      // One broken VM does not hide the others; one that is gone by now is no VM
      on E: Exception do
        if TDirectory.Exists(VmDirectory(Name)) then
          WriteLn(Format('%-32s %s', [Name, 'broken: ' + PlainText(E.Message)]));
    end;
  Result := 0;
end;

// For the commands that take only the name of a VM that exists
function VmArgument(const Command: string; const Args: TArray<string>): string;
begin
  Result := Parse<TVmOptions>(Command, Args, Default(TVmOptions)).Name;
  LoadVm(Result);
end;

procedure ShowStatus(const Name: string);
begin
  var Vm := LoadVm(Name);
  var Now := VmStatus(Vm.Name);
  WriteLn('name:    ' + Vm.Name);
  WriteLn('state:   ' + StateText(Now.State));
  WriteLn('image:   ' + Vm.Image);
  WriteLn('backend: ' + BackendOf(Vm));
  WriteLn(
    Format('size:    %d CPUs, %d MiB memory, %d GiB disk', [Vm.Cpus, Vm.MemoryMiB, Vm.DiskGiB])
  );
  WriteLn('created: ' + Vm.CreatedAt);
  if Vm.Project <> '' then
    WriteLn('project: ' + Vm.Project);
  if Now.Pid > 0 then
  begin
    WriteLn('started: ' + Now.StartedAt);
    WriteLn('holder:  process ' + Now.Pid.ToString);
    WriteLn(Format('ssh:     %s:%d', [Now.Ssh.Host, Now.Ssh.Port]));
    WriteLn('ports:   ' + PortsText(Now.Ports));
    if PortsText(Now.Ports) <> PortsText(Vm.Ports) then
      WriteLn('         after a restart: ' + PortsText(Vm.Ports));
  end
  else
    WriteLn('ports:   ' + PortsText(Vm.Ports));
  WriteLn('files:   ' + VmDirectory(Vm.Name));
end;

function Status(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TStatusOptions>('status', Args, Default(TStatusOptions));
  if Options.Name <> '' then
    LoadVm(Options.Name)
  else if not Options.Json then
    raise EPuyvisor.Create('status needs the name of a VM, or --json for all; see `puyvisor list`');
  Result := 0;
  if not Options.Json then
  begin
    ShowStatus(Options.Name);
    Exit;
  end;
  var Names := VmNames;
  if Options.Name <> '' then
    Names := [Options.Name];
  var Proxy := FindProxy;
  WriteLn(
    TJSONObject.Create
        .AddPair('version', AppVersion)
        .AddPair('proxy', ReportProxy(Proxy))
        .AddPair('vms', ReportVms(Names, Proxy))
        .Format(2)
  );
end;

function Skill(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TSkillOptions>('skill', Args, Default(TSkillOptions));
  Result := 0;
  if not Options.Install then
  begin
    Write(SkillText);
    Exit;
  end;
  var Directory := TPath.Combine(TPath.Combine(TPath.GetHomePath, '.claude'), 'skills', 'puyvisor');
  TDirectory.CreateDirectory(Directory);
  var Path := TPath.Combine(Directory, 'SKILL.md');
  TFile.WriteAllText(Path, SkillText);
  WriteLn('wrote ' + Path + '; Claude Code reads it from its next session on');
end;

function Start(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TStartOptions);
  Initial.Timeout := 600;
  var Options := Parse<TStartOptions>('start', Args, Initial);
  LoadVm(Options.Name);
  if VmStatus(Options.Name).State = TVmState.Running then
  begin
    WriteLn(Options.Name + ' runs already');
    Exit(0);
  end;
  StartAndWait(Options.Name, not Options.NoWait, Options.Timeout);
  WriteLn(Options.Name + IfThen(Options.NoWait, ' runs', ' is ready'));
  Result := 0;
end;

function Stop(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TStopOptions);
  Initial.Timeout := 120;
  var Options := Parse<TStopOptions>('stop', Args, Initial);
  LoadVm(Options.Name);
  AskToStop(Options.Name);
  WaitForStop(Options.Name, Options.Timeout);
  WriteLn(Options.Name + ' is stopped');
  Result := 0;
end;

function Kill(const Args: TArray<string>): Integer;
begin
  var Name := VmArgument('kill', Args);
  KillAndWait(Name);
  WriteLn(Name + ' is stopped');
  Result := 0;
end;

function Delete(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TDeleteOptions>('delete', Args, Default(TDeleteOptions));
  // Also for one whose `vm.json` is broken
  CheckVmName(Options.Name);
  if Options.Force then
    KillAndWait(Options.Name);
  // A broken one is still deleted, if need be without the help of its backend
  var Backend := CurrentBackend;
  if TFile.Exists(VmFile(Options.Name, 'vm.json')) then
    try
      Backend := BackendOf(LoadVm(Options.Name));
    except
      on E: ESerializationError do
        Note('the VM is broken: ' + PlainText(E.Message));
    end;
  DeleteVm(Options.Name, BackendPlatform(Backend));
  WriteLn(Options.Name + ' is deleted');
  Result := 0;
end;

function Ssh(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TSshOptions>('ssh', Args, Default(TSshOptions));
  if Options.ForwardAgent then
    CheckAgent;
  // As ssh does it: the words become one line for the shell of the guest
  var Command :=
      GuestCommand(Options.Name, string.Join(' ', Options.Command), True, Options.ForwardAgent);
  if OnWindows then
    Exit(Command.Status.Code);
  Command.Exec;
  Result := 1; // not reached
end;

function SshConfig(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TSshConfigOptions>('ssh-config', Args, Default(TSshConfigOptions));
  UpdateSshConfig;
  if Options.Install then
  begin
    var Path := TPath.Combine(TPath.GetHomePath, '.ssh', 'config');
    if IncludeInSshConfig(Path, SshConfigPath) then
      WriteLn(Path + ' now reads ' + SshConfigPath)
    else
      WriteLn(Path + ' reads ' + SshConfigPath + ' already');
    WriteLn('The VMs are ' + HostAlias('NAME') + ', as in `ssh ' + HostAlias('NAME') + '`');
  end
  else
    Write(TFile.ReadAllText(SshConfigPath));
  Result := 0;
end;

procedure ReportPorts(const Name: string; const Ports: TArray<TPublishedPort>);
begin
  WriteLn(Name + ' publishes ' + PortsText(Ports));
  if VmStatus(Name).State <> TVmState.Stopped then
    Note('The VM runs; this takes effect when it is stopped and started again');
end;

function Publish(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TPublishOptions>('publish', Args, Default(TPublishOptions));
  ReportPorts(Options.Name, ChangePorts(Options.Name, ParsePublishedPorts(Options.Ports), nil));
  Result := 0;
end;

function Unpublish(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TUnpublishOptions>('unpublish', Args, Default(TUnpublishOptions));
  var HostPorts: TArray<Integer> := nil;
  for var Text in Options.Ports do
    HostPorts := HostPorts + [ParsePortNumber(Text)];
  ReportPorts(Options.Name, ChangePorts(Options.Name, nil, HostPorts));
  Result := 0;
end;

function Logs(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TLogsOptions>('logs', Args, Default(TLogsOptions));
  LoadVm(Options.Name);
  var Path := VmFile(Options.Name, IfThen(Options.Holder, 'holder.log', 'console.log'));
  if not TFile.Exists(Path) then
    raise EPuyvisor.Create(Options.Name + ' has no log yet');
  // The guest writes the console, so it must not control the terminal of the reader
  WriteLn(PlainText(TEncoding.UTF8.GetString(TFile.ReadAllBytes(Path))).TrimRight);
  Result := 0;
end;

function Run(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TRunOptions>('run', Args, Default(TRunOptions));
  if Options.Log <> '' then
    NoteTo(Options.Log);
  try
    Result := HoldVm(Options.Name, PlatformOf(LoadVm(Options.Name)));
  except
    on E: Exception do
    begin
      // Nobody sees the standard error of a holder with a log
      if Options.Log = '' then
        raise;
      Note('error: ' + E.Message);
      Result := 1;
    end;
  end;
end;

function Proxy(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TProxyOptions);
  Initial.Port := 8000;
  Initial.GuestPort := 8080;
  var Options := Parse<TProxyOptions>('proxy', Args, Initial);
  var Other := FindProxy;
  if Other.Running then
    raise EPuyvisor.Create(
      Format('a proxy runs already, at http://localhost:%d/', [Other.Port])
    );
  var Listener := TTcpListener.Listen(
    TIPEndPoint.Create(TIPAddress.Loopback, Word(Options.Port))
  );
  Note(
    Format(
      'http://localhost:%d/                 the VMs'#10 +
          'http://NAME.localhost:%d/            port %d of a VM'#10 +
          'http://PORT.NAME.localhost:%d/       another port'#10 +
          'Ctrl+C ends the proxy',
      [Options.Port, Options.Port, Options.GuestPort, Options.Port]
    )
  );
  RunProxy(Listener, Options.GuestPort);
  Result := 0;
end;

function Autostart(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TAutostartOptions>('autostart', Args, Default(TAutostartOptions));
  var Platform := PlatformOf(LoadVm(Options.Name));
  var ProgramPath := GetExecutablePath;
  if TPath.GetFileNameWithoutExtension(ProgramPath) = 'puy' then
    raise EPuyvisor.Create('build puyvisor first: the unit needs the path of the executable');
  var Unit_ := Platform.Autostart(Options.Name, ProgramPath, DataDirectory);
  var FileName := 'FILE';
  if Options.Output = '' then
  begin
    Write(Unit_.Contents);
    if Unit_.IsUtf16 then
      Note('Use `-o FILE` to install it: the file has to be UTF-16');
  end
  else
  begin
    if Unit_.IsUtf16 then
      TFile.WriteAllText(Options.Output, Unit_.Contents, TEncoding.Unicode)
    else
      TFile.WriteAllText(Options.Output, Unit_.Contents);
    if OnWindows then
      FileName := PowerShellQuote(Options.Output)
    else
      FileName := ShellQuote(Options.Output);
  end;
  Note(
    'Nothing is installed. To install it, stop the VM and run:'#10 +
        Unit_.Instructions.Replace('FILE', FileName)
  );
  Result := 0;
end;

function Up(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TUpOptions);
  Initial.Timeout := 600;
  Result := UpProject(Parse<TUpOptions>('up', Args, Initial).Timeout);
end;

function Provision(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TProvisionOptions>('provision', Args, Default(TProvisionOptions));
  Result := ProvisionProject(Options.Name, 600);
end;

function Down(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TUpOptions);
  Initial.Timeout := 120;
  DownProject(Parse<TUpOptions>('down', Args, Initial).Timeout);
  Result := 0;
end;

function Destroy_(const Args: TArray<string>): Integer;
begin
  DestroyProject(Parse<TDestroyOptions>('destroy', Args, Default(TDestroyOptions)).Force);
  Result := 0;
end;

function Dispatch(const Args: TArray<string>): Integer;
begin
  if Length(Args) = 0 then
    raise EUsage.Create(GeneralHelp, 2);
  var Command := Args[0];
  var Rest := Args[1..];
  if Command = 'image' then
  begin
    if Length(Rest) = 0 then
      raise EUsage.Create(GeneralHelp, 2);
    if (Rest[0] = '--help') or (Rest[0] = '-h') then
      raise EUsage.Create(GeneralHelp, 0);
    Command := Command + ' ' + Rest[0];
    Rest := Rest[1..];
  end;
  case Command of
    'help', '--help', '-h': raise EUsage.Create(GeneralHelp, 0);
    'version', '--version', '-V':
    begin
      WriteLn('puyvisor ' + AppVersion);
      Result := 0;
    end;
    'create': Result := Create(Rest);
    'list': Result := List(Rest);
    'status': Result := Status(Rest);
    'start': Result := Start(Rest);
    'stop': Result := Stop(Rest);
    'kill': Result := Kill(Rest);
    'delete': Result := Delete(Rest);
    'up': Result := Up(Rest);
    'provision': Result := Provision(Rest);
    'down': Result := Down(Rest);
    'destroy': Result := Destroy_(Rest);
    'ssh': Result := Ssh(Rest);
    'ssh-config': Result := SshConfig(Rest);
    'publish': Result := Publish(Rest);
    'unpublish': Result := Unpublish(Rest);
    'logs': Result := Logs(Rest);
    'run': Result := Run(Rest);
    'proxy': Result := Proxy(Rest);
    'autostart': Result := Autostart(Rest);
    'backend': Result := Backend(Rest);
    'skill': Result := Skill(Rest);
    'doctor': Result := Doctor(Rest);
    'image list': Result := ImageList(Rest);
    'image pull': Result := ImagePull(Rest);
    'image remove': Result := ImageRemove(Rest);
  else
    raise EUsage.Create(
      Format('error: unknown command `%s`'#10'Try `puyvisor --help`.', [Command]),
      2
    );
  end;
end;

function RunCommandLine(const Args: TArray<string>): Integer;
begin
  try
    Result := Dispatch(Args);
  except
    on E: EUsage do
    begin
      if E.ExitCode = 0 then
        WriteLn(E.Message)
      else
        WriteLn(ErrOutput, E.Message);
      Result := E.ExitCode;
    end;
    // Failures of files, the network and other programs are explained by their message
    on E: Exception do
    begin
      WriteLn(ErrOutput, 'error: ' + E.Message);
      Result := 1;
    end;
  end;
end;

end.

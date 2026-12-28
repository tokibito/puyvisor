// The commands of the program. Each returns its exit code
unit Puyvisor.Cli;

interface

function RunCommandLine(const Args: TArray<string>): Integer;

implementation

uses
  Puy.CommandLine,
  Puy.Console,
  Puy.OS,
  Puy.Process,
  Puyvisor.Common,
  Puyvisor.Guest,
  Puyvisor.Holder,
  Puyvisor.Host,
  Puyvisor.Images,
  Puyvisor.Runner,
  Puyvisor.Vms,
  System.IOUtils,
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
    [Help('image, such as debian-13')]
    Id: string;
  end;

  TVmOptions = record
    [Positional]
    Name: string;
  end;

  TCreateOptions = record
    [Positional]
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
    [Help('only make the VM')]
    NoStart: Boolean;
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for the guest')]
    Timeout: Integer;
  end;

  TStartOptions = record
    [Positional]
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
    Name: string;
    [Range(1, 86400)]
    [ValueName('SECONDS')]
    [Help('how long to wait for the end')]
    Timeout: Integer;
  end;

  TDeleteOptions = record
    [Positional]
    Name: string;
    [Help('kill the VM first if it runs')]
    Force: Boolean;
  end;

  TSshOptions = record
    [Positional]
    Name: string;
    [AfterDoubleDash]
    [Help('command for the shell of the guest; none for a login')]
    Command: TArray<string>;
  end;

  TLogsOptions = record
    [Positional]
    Name: string;
    [Help('show the log of the process that holds the VM instead')]
    Holder: Boolean;
  end;

  TAutostartOptions = record
    [Positional]
    Name: string;
    [Short('o')]
    [ValueName('FILE')]
    [Help('write a file instead of the standard output')]
    Output: string;
  end;

  TRunnerInstallOptions = record
    [Positional]
    Name: string;
    [Help('version of the runner, such as 2.330.0 (none for the latest)')]
    RunnerVersion: string;
    [Help('let the jobs become root in the guest without a password')]
    Sudo: Boolean;
    [Help('replace a registered runner; it stays on the list of GitHub until you remove it there')]
    Force: Boolean;
  end;

  TRunnerRegisterOptions = record
    [Positional]
    Name: string;
    [Help('https://github.com/OWNER/REPOSITORY or https://github.com/ORGANIZATION')]
    Url: string;
    [Help('name of the runner (none for that of the VM)')]
    RunnerName: string;
    [Help('more labels, separated by commas')]
    Labels: string;
    [Help('take the place of a runner of the same name')]
    Replace: Boolean;
  end;

const
  GeneralHelp = '''
    puyvisor runs Debian and Ubuntu VMs without a screen.

    Usage: puyvisor <command> [options]

    VMs:
      create NAME           Make a VM, start it and wait until it is set up
      list                  Show the VMs
      status NAME           Show one VM
      start NAME            Start a VM
      stop NAME             Press the power button and wait for the guest to end
      kill NAME             Cut the power
      delete NAME           Delete a VM with its disk
      ssh NAME [-- CMD]     Log in to the guest, or run a command there
      logs NAME             Show the serial console of the guest
      autostart NAME        Print a unit of systemd that starts a VM with the host
      run NAME              Hold a VM in the foreground (for a service manager)

    Images:
      image list            Show the images that can be used
      image pull ID         Download the current image and verify its hash
      image remove ID       Delete a downloaded image

    GitHub Actions:
      runner install NAME   Install the runner in a guest
      runner register NAME --url URL
                            Register it with the token on the standard input, and run it

    Host:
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
  if not TCommandLine.TryParse<T>(Args, Initial, Result, Outcome) then
    raise EUsage.Create(
      Outcome.Text.Replace('Usage: puyvisor', 'Usage: puyvisor ' + Command)
          .Replace('''puyvisor --help''', '''puyvisor ' + Command + ' --help'''),
      Outcome.ExitCode
    );
end;

procedure Require(const Value, Command, What: string);
begin
  if Value = '' then
    raise EUsage.Create(
      Format('error: %s is missing'#10'Try `puyvisor %s --help`.', [What, Command]),
      2
    );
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
  Require(Options.Id, 'image pull', 'ID');
  var Stored := PullImage(FindImage(Options.Id, HostArch));
  WriteLn(Format('%s %s %s', [Stored.Id, Stored.Algorithm, Stored.Hash]));
  Result := 0;
end;

function ImageRemove(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TImageOptions>('image remove', Args, Default(TImageOptions));
  Require(Options.Id, 'image remove', 'ID');
  RemoveImage(FindImage(Options.Id, HostArch).Id);
  WriteLn('removed ' + Options.Id);
  Result := 0;
end;

function Doctor(const Args: TArray<string>): Integer;
begin
  Parse<TNoOptions>('doctor', Args, Default(TNoOptions));
  Result := 0;
  for var Check in HostPlatform.CheckHost do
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

procedure StartAndWait(const Name: string; Wait: Boolean; Timeout: Integer);
begin
  StartHolder(Name);
  if Wait then
  begin
    Note('Waiting for the guest');
    WaitUntilReady(Name, Timeout);
  end;
end;

function Create(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TCreateOptions);
  Initial.Image := 'debian-13';
  Initial.Cpus := 2;
  Initial.Memory := 2048;
  Initial.Disk := 20;
  Initial.Timeout := 600;
  var Options := Parse<TCreateOptions>('create', Args, Initial);
  Require(Options.Name, 'create', 'NAME');
  CheckNewVm(Options.Name);
  var Platform := HostPlatform;
  for var Check in Platform.CheckHost do
    if not Check.Ok then
      raise EPuyvisor.Create(Check.Title + ': ' + Check.Detail);
  var Source := FindImage(Options.Image, HostArch);
  var Keys: TArray<string> := nil;
  for var Path in Options.SshKey do
    Keys := Keys + [ReadPublicKey(Path)];

  var Vm := Default(TVmConfig);
  Vm.Name := Options.Name;
  Vm.Image := Source.Id;
  Vm.ImageHash := EnsureImage(Source).Hash;
  Vm.Arch := HostArch;
  Vm.Cpus := Options.Cpus;
  Vm.MemoryMiB := Options.Memory;
  Vm.DiskGiB := Options.Disk;
  Vm.CreatedAt := TInstant.FromUnixSeconds(TInstant.Now.ToUnixSeconds).ToString;
  Note('Making ' + Vm.Name + ' from ' + Source.Id);
  CreateVm(Vm, Source, Platform, Keys);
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
  Require(Result, Command, 'NAME');
  LoadVm(Result);
end;

function Status(const Args: TArray<string>): Integer;
begin
  var Vm := LoadVm(VmArgument('status', Args));
  var Now := VmStatus(Vm.Name);
  WriteLn('name:    ' + Vm.Name);
  WriteLn('state:   ' + StateText(Now.State));
  WriteLn('image:   ' + Vm.Image);
  WriteLn(
    Format('size:    %d CPUs, %d MiB memory, %d GiB disk', [Vm.Cpus, Vm.MemoryMiB, Vm.DiskGiB])
  );
  WriteLn('created: ' + Vm.CreatedAt);
  if Now.Pid > 0 then
  begin
    WriteLn('started: ' + Now.StartedAt);
    WriteLn('holder:  process ' + Now.Pid.ToString);
    WriteLn(Format('ssh:     %s:%d', [Now.Ssh.Host, Now.Ssh.Port]));
  end;
  WriteLn('files:   ' + VmDirectory(Vm.Name));
  Result := 0;
end;

function Start(const Args: TArray<string>): Integer;
begin
  var Initial := Default(TStartOptions);
  Initial.Timeout := 600;
  var Options := Parse<TStartOptions>('start', Args, Initial);
  Require(Options.Name, 'start', 'NAME');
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
  Require(Options.Name, 'stop', 'NAME');
  LoadVm(Options.Name);
  if VmStatus(Options.Name).State <> TVmState.Stopped then
  begin
    TellHolder(Options.Name, 'stop');
    if not WaitUntilStopped(Options.Name, Options.Timeout) then
      raise EPuyvisor.Create(
        Format(
          '%s still runs after %d seconds; `puyvisor kill %s` cuts the power',
          [Options.Name, Options.Timeout, Options.Name]
        )
      );
  end;
  WriteLn(Options.Name + ' is stopped');
  Result := 0;
end;

procedure KillAndWait(const Name: string);
begin
  if VmStatus(Name).State = TVmState.Stopped then
    Exit;
  KillVm(Name);
  // One that still starts ends when QEMU has answered
  if not WaitUntilStopped(Name, 60) then
    raise EPuyvisor.Create(Name + ' does not end');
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
  Require(Options.Name, 'delete', 'NAME');
  // Also for one whose `vm.json` is broken
  CheckVmName(Options.Name);
  if Options.Force then
    KillAndWait(Options.Name);
  DeleteVm(Options.Name);
  WriteLn(Options.Name + ' is deleted');
  Result := 0;
end;

function Ssh(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TSshOptions>('ssh', Args, Default(TSshOptions));
  Require(Options.Name, 'ssh', 'NAME');
  // As ssh does it: the words become one line for the shell of the guest
  GuestCommand(Options.Name, string.Join(' ', Options.Command), True).Exec;
  Result := 1; // not reached
end;

function Logs(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TLogsOptions>('logs', Args, Default(TLogsOptions));
  Require(Options.Name, 'logs', 'NAME');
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
  Result := HoldVm(VmArgument('run', Args), HostPlatform);
end;

function Autostart(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TAutostartOptions>('autostart', Args, Default(TAutostartOptions));
  Require(Options.Name, 'autostart', 'NAME');
  LoadVm(Options.Name);
  var ProgramPath := GetExecutablePath;
  if TPath.GetFileName(ProgramPath) = 'puy' then
    raise EPuyvisor.Create('build puyvisor first: the unit needs the path of the executable');
  var Unit_ := HostPlatform.Autostart(Options.Name, ProgramPath, DataDirectory);
  var FileName := 'FILE';
  if Options.Output = '' then
    Write(Unit_.Contents)
  else
  begin
    TFile.WriteAllText(Options.Output, Unit_.Contents);
    FileName := ShellQuote(Options.Output);
  end;
  Note(
    'Nothing is installed. To install it, stop the VM and run:'#10 +
        Unit_.Instructions.Replace('FILE', FileName)
  );
  Result := 0;
end;

function RunnerInstall(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TRunnerInstallOptions>(
    'runner install',
    Args,
    Default(TRunnerInstallOptions)
  );
  Require(Options.Name, 'runner install', 'NAME');
  InstallRunner(Options.Name, Options.RunnerVersion, Options.Sudo, Options.Force);
  WriteLn(
    Format(
      'the runner is installed; register it with `puyvisor runner register %s --url URL`',
      [Options.Name]
    )
  );
  Result := 0;
end;

// One line of the standard input, which a terminal does not show
function ReadSecret(const Prompt: string): string;
begin
  if not TConsole.IsTerminal(TStandardStream.Input) then
    Exit(TConsole.ReadLine.Trim);
  Write(ErrOutput, Prompt);
  Flush(ErrOutput);
  var Line := '';
  TConsole.WithRawMode(
    procedure
    begin
      var Buffer: TBytes := [0];
      while (TConsole.Input.Read(Buffer, 0, 1) = 1) and not (Buffer[0] in [4, 10, 13]) do
        if Buffer[0] in [8, 127] then
          Line := Line.Substring(0, Line.Length - 1)
        else
          Line := Line + Chr(Buffer[0]);
    end
  );
  WriteLn(ErrOutput);
  Result := Line.Trim;
end;

function RunnerRegister(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TRunnerRegisterOptions>(
    'runner register',
    Args,
    Default(TRunnerRegisterOptions)
  );
  Require(Options.Name, 'runner register', 'NAME');
  Require(Options.Url, 'runner register', '--url');
  var Registration := Default(TRegistration);
  Registration.Url := Options.Url;
  Registration.RunnerName := Options.RunnerName;
  Registration.Labels := Options.Labels;
  Registration.Replace := Options.Replace;
  CheckRegistration(Registration);
  // Before asking for the token. This also brings up one that an earlier try left behind
  if IsRegistered(Options.Name) then
  begin
    StartRunner(Options.Name);
    WriteLn(
      Format(
        'the runner of %s is registered already, and runs; `puyvisor runner install %s ' +
            '--force` makes room for another registration',
        [Options.Name, Options.Name]
      )
    );
    Exit(0);
  end;
  RegisterRunner(Options.Name, Registration, ReadSecret('Registration token (not shown): '));
  WriteLn('the runner of ' + Options.Name + ' is registered and runs');
  Result := 0;
end;

function Dispatch(const Args: TArray<string>): Integer;
begin
  if Length(Args) = 0 then
    raise EUsage.Create(GeneralHelp, 2);
  var Command := Args[0];
  var Rest := Args[1..];
  if (Command = 'image') or (Command = 'runner') then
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
    'ssh': Result := Ssh(Rest);
    'logs': Result := Logs(Rest);
    'run': Result := Run(Rest);
    'autostart': Result := Autostart(Rest);
    'doctor': Result := Doctor(Rest);
    'runner install': Result := RunnerInstall(Rest);
    'runner register': Result := RunnerRegister(Rest);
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

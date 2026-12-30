// OpenSSH as the way into a guest
unit Puyvisor.Ssh;

interface

uses
  Puy.Process,
  Puyvisor.Platform;

// A new key pair without a passphrase at Path and Path.pub
procedure GenerateKey(const Path, Comment: string);

// The name of a VM in its `known_hosts`, whatever its port is
function HostAlias(const VmName: string): string;

// `ssh` into the VM whose directory is Directory. RemoteCommand goes to a shell in the guest;
// empty for a login. Interactive leaves it to ssh whether there is a terminal. ForwardAgent lets
// the guest use the keys in the agent of the user
function SshCommand(
  const VmName, Directory: string;
  const Endpoint: TEndpoint;
  const RemoteCommand: string;
  Interactive: Boolean;
  ForwardAgent: Boolean = False
): TCommand;

// Raises when there is no agent with keys to forward
procedure CheckAgent;

// The entry of a VM in a configuration file of ssh, for VS Code and other programs
function SshConfigEntry(const VmName, Directory: string; Port: Integer): string;

// Makes the ssh configuration at ConfigPath read IncludedPath. False when it does already
function IncludeInSshConfig(const ConfigPath, IncludedPath: string): Boolean;

implementation

uses
  Puyvisor.CloudInit,
  Puyvisor.Common,
  System.IOUtils,
  System.SysUtils;

procedure GenerateKey(const Path, Comment: string);
begin
  TCommand.Create('ssh-keygen')
      .Args(['-q', '-t', 'ed25519', '-N', '', '-C', Comment, '-f', Path])
      .Stdin(TStdio.Null)
      .Output;
end;

function HostAlias(const VmName: string): string;
begin
  Result := 'puyvisor-' + VmName;
end;

// ssh replaces `%h` and the like in file names, and splits a list of them at spaces
function FileOption(const Path: string): string;
begin
  // In quotes a backslash is an escape; Windows takes `/`, too
  Result := '"' + IfThen(OnWindows, Path.Replace('\', '/'), Path).Replace('%', '%%') + '"';
end;

function SshCommand(
  const VmName, Directory: string;
  const Endpoint: TEndpoint;
  const RemoteCommand: string;
  Interactive: Boolean;
  ForwardAgent: Boolean = False
): TCommand;
begin
  // The configuration of the user has no say here, nor the agent unless it is forwarded. Even then
  // `IdentitiesOnly` keeps its keys out of the login
  Result := TCommand.Create('ssh').Args([
    '-F',
    'none',
    '-o',
    'IdentityFile=' + FileOption(TPath.Combine(Directory, 'id_ed25519')),
    '-o',
    'IdentitiesOnly=yes',
    '-o',
    IfThen(ForwardAgent, 'ForwardAgent=yes', 'IdentityAgent=none'),
    '-o',
    'UserKnownHostsFile=' + FileOption(TPath.Combine(Directory, 'known_hosts')),
    '-o',
    'GlobalKnownHostsFile=none',
    '-o',
    'StrictHostKeyChecking=yes',
    '-o',
    'HostKeyAlias=' + HostAlias(VmName),
    '-o',
    'BatchMode=yes',
    '-o',
    'ConnectTimeout=10',
    '-o',
    'ServerAliveInterval=15',
    '-o',
    'LogLevel=ERROR',
    '-p',
    Endpoint.Port.ToString
  ]);
  if not Interactive then
    Result.Arg('-T');
  Result.Arg(GuestUser + '@' + Endpoint.Host);
  if RemoteCommand <> '' then
    Result.Args(['--', RemoteCommand]);
end;

procedure CheckAgent;
const
  NoKeys = 1;
begin
  // From `PATH` like ssh, so that both are of the same kind: on Windows, the ssh of Git and the one
  // of Microsoft each have an agent of their own
  var Found := TCommand.Create('ssh-add').Arg('-l').Stdin(TStdio.Null).Output(False).Status;
  if Found.Success then
    Exit;
  if Found.Code = NoKeys then
    raise EPuyvisor.Create('the SSH agent has no keys; add one with `ssh-add`');
  var Start := 'run `eval "$(ssh-agent)"` and then `ssh-add`';
  if OnWindows then
    Start := 'in Git Bash, ' + Start + '; in PowerShell, run `Set-Service ssh-agent -StartupType ' +
        'Automatic; Start-Service ssh-agent` once as administrator, and then `ssh-add`';
  raise EPuyvisor.Create('cannot reach an SSH agent to forward; ' + Start);
end;

function SshConfigEntry(const VmName, Directory: string; Port: Integer): string;
begin
  Result := string.Join(
    #10,
    [
      'Host ' + HostAlias(VmName),
      '  HostName 127.0.0.1',
      '  Port ' + Port.ToString,
      '  User ' + GuestUser,
      '  IdentityFile ' + FileOption(TPath.Combine(Directory, 'id_ed25519')),
      '  IdentitiesOnly yes',
      '  UserKnownHostsFile ' + FileOption(TPath.Combine(Directory, 'known_hosts')),
      '  HostKeyAlias ' + HostAlias(VmName),
      '  StrictHostKeyChecking yes',
      '  ServerAliveInterval 15',
      ''
    ]
  );
end;

function IncludeInSshConfig(const ConfigPath, IncludedPath: string): Boolean;
begin
  var Line := 'Include "' + IfThen(OnWindows, IncludedPath.Replace('\', '/'), IncludedPath) + '"';
  // As bytes: the file is the user's, in whatever encoding
  var Old: TBytes := nil;
  if TFile.Exists(ConfigPath) then
    Old := TFile.ReadAllBytes(ConfigPath)
  else
  begin
    EnsurePrivateDirectory(TPath.GetDirectoryName(ConfigPath));
    CreatePrivateFile(ConfigPath).Close;
  end;
  for var Known in TEncoding.Latin1.GetString(Old).Split([#10]) do
    if Known.Trim = TEncoding.Latin1.GetString(TEncoding.UTF8.GetBytes(Line)) then
      Exit(False);
  // At the top: further down it would belong to the `Host` before it. Not by renaming a new
  // file, as this one may be a link
  TFile.WriteAllBytes(ConfigPath, TEncoding.UTF8.GetBytes(Line + #10#10) + Old);
  Result := True;
end;

end.

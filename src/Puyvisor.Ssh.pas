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
// empty for a login. Interactive leaves it to ssh whether there is a terminal
function SshCommand(
  const VmName, Directory: string;
  const Endpoint: TSshEndpoint;
  const RemoteCommand: string;
  Interactive: Boolean
): TCommand;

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
  Result := '"' + Path.Replace('%', '%%') + '"';
end;

function SshCommand(
  const VmName, Directory: string;
  const Endpoint: TSshEndpoint;
  const RemoteCommand: string;
  Interactive: Boolean
): TCommand;
begin
  // The configuration and the agent of the user have no say here
  Result := TCommand.Create('ssh').Args([
    '-F',
    '/dev/null',
    '-o',
    'IdentityFile=' + FileOption(TPath.Combine(Directory, 'id_ed25519')),
    '-o',
    'IdentitiesOnly=yes',
    '-o',
    'IdentityAgent=none',
    '-o',
    'UserKnownHostsFile=' + FileOption(TPath.Combine(Directory, 'known_hosts')),
    '-o',
    'GlobalKnownHostsFile=/dev/null',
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

end.

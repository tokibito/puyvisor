// What cloud-init does at the first start of a guest
unit Puyvisor.CloudInit;

interface

uses
  System.SysUtils;

const
  // The user of the guest that puyvisor logs in as
  GuestUser = 'puyvisor';

type
  TGuestSetup = record
    HostName: string;
    // A new one makes cloud-init start over
    InstanceId: string;
    AuthorizedKeys: TArray<string>;
    HostKeyPrivate: string;
    HostKeyPublic: string;
    // Whether the host looks for the address of the guest by its MAC address
    IsFoundByMac: Boolean;
    // Whether the console that the host records is `hvc0`, where the images write no messages
    HasVirtioConsole: Boolean;
  end;

function UserData(const Setup: TGuestSetup): string;
function MetaData(const Setup: TGuestSetup): string;
// Empty for the default of the image
function NetworkConfig(const Setup: TGuestSetup): string;
// The ISO image for the data source NoCloud
function SeedImage(const Setup: TGuestSetup): TBytes;

implementation

uses
  Puyvisor.Iso,
  System.JSON;

// JSON is YAML, too, and its strings need no thought about indentation and quotes
function UserData(const Setup: TGuestSetup): string;
begin
  var Keys := TJSONArray.Create;
  for var Key in Setup.AuthorizedKeys do
    Keys.Add(Key);
  var User := TJSONObject.Create
      .AddPair('name', GuestUser)
      .AddPair('gecos', 'puyvisor')
      .AddPair('shell', '/bin/bash')
      .AddPair('lock_passwd', True)
      .AddPair('sudo', 'ALL=(ALL) NOPASSWD:ALL')
      .AddPair('ssh_authorized_keys', Keys);
  var HostKeys := TJSONObject.Create
      .AddPair('ed25519_private', Setup.HostKeyPrivate)
      .AddPair('ed25519_public', Setup.HostKeyPublic);
  // The updates of the first start hold the lock of dpkg for a while
  var AptFile := TJSONObject.Create
      .AddPair('path', '/etc/apt/apt.conf.d/90puyvisor')
      .AddPair('content', 'DPkg::Lock::Timeout "300";'#10);
  var Root := TJSONObject.Create
      .AddPair('hostname', Setup.HostName)
      .AddPair('users', TJSONArray.Create(User))
      .AddPair('disable_root', True)
      .AddPair('ssh_pwauth', False)
      .AddPair('ssh_keys', HostKeys);
  var Files := TJSONArray.Create(AptFile);
  if Setup.HasVirtioConsole then
  begin
    // From the second start on. The last console also gets what systemd says
    Files.Add(
      TJSONObject.Create
          .AddPair('path', '/etc/default/grub.d/95-puyvisor.cfg')
          .AddPair(
            'content',
            'GRUB_CMDLINE_LINUX_DEFAULT="$GRUB_CMDLINE_LINUX_DEFAULT console=hvc0"'#10
          )
    );
    // A VM without these messages is still a good one
    Root.AddPair('runcmd', TJSONArray.Create.Add('update-grub || true'));
  end;
  Root.AddPair('write_files', Files);
  Result := '#cloud-config'#10 + Root.Format(2) + #10;
end;

function MetaData(const Setup: TGuestSetup): string;
begin
  Result := TJSONObject.Create
      .AddPair('instance-id', Setup.InstanceId)
      .AddPair('local-hostname', Setup.HostName)
      .ToJSON + #10;
end;

function NetworkConfig(const Setup: TGuestSetup): string;
begin
  if not Setup.IsFoundByMac then
    Exit('');
  // systemd tells a DHCP server its own identifier otherwise
  var Card := TJSONObject.Create
      .AddPair('match', TJSONObject.Create.AddPair('name', 'e*'))
      .AddPair('dhcp4', True)
      .AddPair('dhcp-identifier', 'mac');
  Result := TJSONObject.Create
      .AddPair('version', Int64(2))
      .AddPair('ethernets', TJSONObject.Create.AddPair('cards', Card))
      .Format(2) + #10;
end;

function SeedImage(const Setup: TGuestSetup): TBytes;
begin
  var Files: TArray<TIsoFile> := [
    TIsoFile.Create('user-data', UserData(Setup)),
    TIsoFile.Create('meta-data', MetaData(Setup))
  ];
  if NetworkConfig(Setup) <> '' then
    Files := Files + [TIsoFile.Create('network-config', NetworkConfig(Setup))];
  Result := BuildIso('cidata', Files);
end;

end.

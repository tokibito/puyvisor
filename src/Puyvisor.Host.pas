// Chooses what runs the VMs on this computer
unit Puyvisor.Host;

interface

uses
  Puyvisor.Platform;

// Those of this OS, the default first
function Backends: TArray<string>;
// The one for new VMs
function CurrentBackend: string;
procedure SetBackend(const Name: string);
function BackendPlatform(const Name: string): IPlatform;

implementation

uses
  Puy.Json,
  Puyvisor.Common,
  Puyvisor.Linux,
  Puyvisor.VirtualBox,
  System.IOUtils,
  System.SysUtils;

type
  // `settings.json`
  TSettings = record
    // Empty for the default
    Backend: string;
  end;

function SettingsPath: string;
begin
  Result := TPath.Combine(DataDirectory, 'settings.json');
end;

function Backends: TArray<string>;
begin
  case TOSVersion.Platform of
    TOSVersion.TPlatform.pfLinux: Result := ['qemu', 'virtualbox'];
    TOSVersion.TPlatform.pfWindows: Result := ['wsl2', 'virtualbox'];
  else
    raise EPuyvisor.Create('puyvisor runs only on Linux and Windows for now');
  end;
end;

procedure CheckBackend(const Name: string);
begin
  for var Known in Backends do
    if Known = Name then
      Exit;
  raise EPuyvisor.Create(
    Format('there is no backend `%s` here; use %s', [Name, string.Join(' or ', Backends)])
  );
end;

function CurrentBackend: string;
begin
  Result := '';
  if TFile.Exists(SettingsPath) then
    Result := TJson.Deserialize<TSettings>(TFile.ReadAllText(SettingsPath)).Backend;
  if Result = '' then
    Result := Backends[0]
  else
    CheckBackend(Result);
end;

procedure SetBackend(const Name: string);
begin
  CheckBackend(Name);
  EnsurePrivateDirectory(DataDirectory);
  var Settings := Default(TSettings);
  Settings.Backend := Name;
  WriteFileAtomic(SettingsPath, TJson.Serialize<TSettings>(Settings));
end;

function BackendPlatform(const Name: string): IPlatform;
begin
  CheckBackend(Name);
  case Name of
    'qemu': Result := TLinuxPlatform.Create;
    'virtualbox': Result := TVirtualBoxPlatform.Create;
  else
    raise EPuyvisor.Create(
      'the backend wsl2 is not there yet; `puyvisor backend virtualbox` chooses VirtualBox'
    );
  end;
end;

end.

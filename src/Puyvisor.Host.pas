// Chooses the platform of this computer
unit Puyvisor.Host;

interface

uses
  Puyvisor.Platform;

function HostPlatform: IPlatform;

implementation

uses
  Puyvisor.Common,
  Puyvisor.Linux,
  System.SysUtils;

function HostPlatform: IPlatform;
begin
  case TOSVersion.Platform of
    TOSVersion.TPlatform.pfLinux: Result := TLinuxPlatform.Create;
  else
    raise EPuyvisor.Create('puyvisor runs only on Linux for now');
  end;
end;

end.

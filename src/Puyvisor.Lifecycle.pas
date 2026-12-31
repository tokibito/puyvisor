// Making, starting and stopping a VM as the commands do it: with checks, and waiting for the guest
unit Puyvisor.Lifecycle;

interface

uses
  Puyvisor.Platform,
  Puyvisor.Vms;

function BackendOf(const Vm: TVmConfig): string;
function PlatformOf(const Vm: TVmConfig): IPlatform;
// Vm has what the user chose. Gets the image if need be
procedure MakeVm(Vm: TVmConfig; const ExtraKeys: TArray<string>);
procedure StartAndWait(const Name: string; Wait: Boolean; Timeout: Integer);
// Raises when the guest takes longer than Timeout, in seconds
procedure AskToStop(const Name: string);
procedure WaitForStop(const Name: string; Timeout: Integer);
procedure KillAndWait(const Name: string);

implementation

uses
  Puyvisor.Common,
  Puyvisor.Guest,
  Puyvisor.Host,
  Puyvisor.Images,
  System.SysUtils;

function BackendOf(const Vm: TVmConfig): string;
begin
  Result := IfThen(Vm.Backend = '', Backends[0], Vm.Backend);
end;

function PlatformOf(const Vm: TVmConfig): IPlatform;
begin
  Result := BackendPlatform(BackendOf(Vm));
end;

procedure MakeVm(Vm: TVmConfig; const ExtraKeys: TArray<string>);
begin
  CheckNewVm(Vm.Name);
  Vm.Backend := CurrentBackend;
  var Platform := BackendPlatform(Vm.Backend);
  for var Check in Platform.CheckHost do
    if not Check.Ok then
      raise EPuyvisor.Create(Check.Title + ': ' + Check.Detail);
  var Source := FindImage(Vm.Image, HostArch);
  Vm.Image := Source.Id;
  Vm.ImageHash := EnsureImage(Source).Hash;
  Vm.Arch := HostArch;
  Vm.CreatedAt := TInstant.FromUnixSeconds(TInstant.Now.ToUnixSeconds).ToString;
  Note('Making ' + Vm.Name + ' from ' + Source.Id);
  CreateVm(Vm, Source, Platform, ExtraKeys);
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

procedure AskToStop(const Name: string);
begin
  if VmStatus(Name).State <> TVmState.Stopped then
    TellHolder(Name, 'stop');
end;

procedure WaitForStop(const Name: string; Timeout: Integer);
begin
  if not WaitUntilStopped(Name, Timeout) then
    raise EPuyvisor.Create(
      Format(
        '%s still runs after %d seconds; `puyvisor kill %s` cuts the power',
        [Name, Timeout, Name]
      )
    );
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

end.

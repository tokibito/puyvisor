// What the commands for a project do: `up`, `provision`, `down` and `destroy`
unit Puyvisor.Up;

interface

// These return the exit code: that of the command in the guest that failed, if one did
function UpProject(Timeout: Integer): Integer;
// Name is empty for all VMs
function ProvisionProject(const Name: string; Timeout: Integer): Integer;
procedure DownProject(Timeout: Integer);
procedure DestroyProject(Force: Boolean);

implementation

uses
  Puy.Paths,
  Puy.Process,
  Puyvisor.Common,
  Puyvisor.Copies,
  Puyvisor.Guest,
  Puyvisor.Lifecycle,
  Puyvisor.Ports,
  Puyvisor.Project,
  Puyvisor.Vms,
  System.Hash,
  System.IOUtils,
  System.SysUtils;

function IsSameDirectory(const Left, Right: string): Boolean;
begin
  Result := (Left = Right) or (OnWindows and SameText(Left, Right));
end;

// Raises when the VM is somebody else's: the names are those of all VMs of this computer
procedure CheckOwner(const Name, Directory: string);
begin
  var Owner := LoadVm(Name).Project;
  if IsSameDirectory(Owner, Directory) then
    Exit;
  if Owner = '' then
    raise EPuyvisor.Create(
      Format(
        'there is already a VM `%s`, which no %s made; use another name in %s, or ' +
            '`puyvisor delete %s`',
        [Name, ProjectFile, ProjectFile, Name]
      )
    );
  if TFile.Exists(TPath.Combine(Owner, ProjectFile)) then
    raise EPuyvisor.Create(
      Format(
        'the VM `%s` belongs to the project in %s; use another name in %s, or ' +
            '`puyvisor destroy` there',
        [Name, Owner, ProjectFile]
      )
    );
  // The directory has moved
  ChangeVm(
    Name,
    procedure(var Vm: TVmConfig)
    begin
      Vm.Project := Directory;
    end
  );
end;

procedure MakeProjectVm(const Wanted: TProjectVm; const Directory: string);
begin
  var Vm := Default(TVmConfig);
  Vm.Name := Wanted.Name;
  Vm.Image := Wanted.Image;
  Vm.Cpus := Wanted.Cpus;
  Vm.MemoryMiB := Wanted.MemoryMiB;
  Vm.DiskGiB := Wanted.DiskGiB;
  Vm.Ports := Wanted.Ports;
  Vm.Project := Directory;
  MakeVm(Vm, nil);
end;

// Brings a VM that exists in line with the file
procedure ChangeProjectVm(const Wanted: TProjectVm);
begin
  var Old := LoadVm(Wanted.Name);
  if (Old.Image <> Wanted.Image) or (Old.DiskGiB <> Wanted.DiskGiB) then
    Note(
      Format(
        '%s keeps its image %s and its disk of %d GiB; for those of %s, delete it with ' +
            '`puyvisor delete %s` and run `puyvisor up` again',
        [Wanted.Name, Old.Image, Old.DiskGiB, ProjectFile, Wanted.Name]
      )
    );
  if (Old.Cpus = Wanted.Cpus) and (Old.MemoryMiB = Wanted.MemoryMiB) and
      (PortsText(Old.Ports) = PortsText(Wanted.Ports)) then
    Exit;
  ChangeVm(
    Wanted.Name,
    procedure(var Vm: TVmConfig)
    begin
      Vm.Cpus := Wanted.Cpus;
      Vm.MemoryMiB := Wanted.MemoryMiB;
      Vm.Ports := Wanted.Ports;
    end
  );
  if VmStatus(Wanted.Name).State <> TVmState.Stopped then
    Note(
      Format(
        '%s runs; its new CPUs, memory and ports take effect after `puyvisor down` and ' +
            '`puyvisor up`',
        [Wanted.Name]
      )
    );
end;

procedure EnsureRunning(const Name: string; Timeout: Integer);
begin
  if VmStatus(Name).State = TVmState.Stopping then
    WaitForStop(Name, Timeout);
  if VmStatus(Name).State = TVmState.Stopped then
    StartAndWait(Name, True, Timeout)
  else
    WaitUntilReady(Name, Timeout);
end;

// The guest writes to the streams of this program itself. Returns its exit code
function RunCommand(const Name, What, Command: string): Integer;
begin
  Note(Format('%s: %s', [Name, What]));
  var Status := GuestCommand(Name, Command).Stdin(TStdio.Null).Status;
  if Status.Success then
    Exit(0);
  Note(Format('error: `%s` of %s ended with %s', [What, Name, Status.ToString]));
  Result := 1;
  if Status.Kind = TExitKind.Exited then
    Result := Integer(Status.Code);
end;

function HasProvisioning(const Wanted: TProjectVm): Boolean;
begin
  Result := (Wanted.Provision <> '') or (Wanted.Copies <> nil);
end;

function ProvisionDigest(const Wanted: TProjectVm; const Directory: string): string;
begin
  Result := THashSHA2.GetHashString(
    CopiesDigest(Directory, Wanted.Copies) + #10 + Wanted.Provision
  );
end;

procedure SetProvisioned(const Name, Digest: string);
begin
  ChangeVm(
    Name,
    procedure(var Vm: TVmConfig)
    begin
      Vm.Provisioned := Digest;
    end
  );
end;

function Provision(const Wanted: TProjectVm; const Directory: string): Integer;
begin
  // From before the copy, so that a file that changes meanwhile counts as changed
  var Digest := ProvisionDigest(Wanted, Directory);
  // One that is cut short, or fails, is to be done again
  SetProvisioned(Wanted.Name, '');
  SendCopies(Wanted.Name, Directory, Wanted.Copies);
  Result := 0;
  if Wanted.Provision <> '' then
    Result := RunCommand(Wanted.Name, 'provision', Wanted.Provision);
  if Result = 0 then
    SetProvisioned(Wanted.Name, Digest);
end;

// Once for each start of the guest, also when that started again by itself
function RunOnce(const Wanted: TProjectVm): Integer;
begin
  Result := 0;
  if Wanted.Run = '' then
    Exit;
  var Boot := GuestCommand(Wanted.Name, 'cat /proc/sys/kernel/random/boot_id')
      .Stdin(TStdio.Null)
      .Output
      .StdoutText
      .Trim;
  if LoadVm(Wanted.Name).RanInBoot = Boot then
    Exit;
  Result := RunCommand(Wanted.Name, 'run', Wanted.Run);
  if Result = 0 then
    ChangeVm(
      Wanted.Name,
      procedure(var Vm: TVmConfig)
      begin
        Vm.RanInBoot := Boot;
      end
    );
end;

function UpVm(const Wanted: TProjectVm; const Directory: string; Timeout: Integer): Integer;
begin
  Result := 0;
  var Lock := LockProvisioning(Wanted.Name);
  try
    if TFile.Exists(VmFile(Wanted.Name, 'vm.json')) then
    begin
      CheckOwner(Wanted.Name, Directory);
      ChangeProjectVm(Wanted);
    end
    else
      MakeProjectVm(Wanted, Directory);
    EnsureRunning(Wanted.Name, Timeout);
    if HasProvisioning(Wanted) then
    begin
      var Done := LoadVm(Wanted.Name).Provisioned;
      if Done = '' then
        Result := Provision(Wanted, Directory)
      else if Done <> ProvisionDigest(Wanted, Directory) then
        Note(
          Format(
            '%s: `provision` or a copied file has changed since it was run; ' +
                '`puyvisor provision %s` runs it again',
            [Wanted.Name, Wanted.Name]
          )
        );
    end;
    if Result = 0 then
      Result := RunOnce(Wanted);
  finally
    Lock.Release;
  end;
  if Result = 0 then
    WriteLn(Wanted.Name + ' is ready; log in with `puyvisor ssh ' + Wanted.Name + '`');
end;

function UpProject(Timeout: Integer): Integer;
begin
  Result := 0;
  var Directory := ProjectDirectory;
  for var Wanted in LoadProject do
  begin
    Result := UpVm(Wanted, Directory, Timeout);
    if Result <> 0 then
      Exit;
  end;
end;

function ProvisionProject(const Name: string; Timeout: Integer): Integer;
begin
  Result := 0;
  var Directory := ProjectDirectory;
  var Found := False;
  for var Wanted in LoadProject do
  begin
    if (Name <> '') and (Wanted.Name <> Name) then
      Continue;
    Found := True;
    if not HasProvisioning(Wanted) then
    begin
      WriteLn(Wanted.Name + ' has no `provision` and no `copy`');
      Continue;
    end;
    if not TFile.Exists(VmFile(Wanted.Name, 'vm.json')) or
        (VmStatus(Wanted.Name).State = TVmState.Stopped) then
      raise EPuyvisor.Create(Wanted.Name + ' does not run; start it with `puyvisor up`');
    var Lock := LockProvisioning(Wanted.Name);
    try
      CheckOwner(Wanted.Name, Directory);
      WaitUntilReady(Wanted.Name, Timeout);
      Result := Provision(Wanted, Directory);
    finally
      Lock.Release;
    end;
    if Result <> 0 then
      Exit;
    WriteLn(Wanted.Name + ' is provisioned');
  end;
  if not Found then
    raise EPuyvisor.Create(Format('there is no VM `%s` in %s', [Name, ProjectFile]));
end;

// By what the VMs remember and not by the file, which may have lost some since
function VmsOfProject: TArray<string>;
begin
  Result := nil;
  var Directory := ProjectDirectory;
  for var Name in VmNames do
    try
      if IsSameDirectory(LoadVm(Name).Project, Directory) then
        Result := Result + [Name];
    except
      on E: ECanceledError do
        raise;
      // A broken VM must not stop the others
      on E: Exception do
        Note(Name + ' is broken: ' + PlainText(E.Message));
    end;
  if Result = nil then
    WriteLn('there is no VM of this project');
end;

procedure DownProject(Timeout: Integer);
begin
  var Names := VmsOfProject;
  // All at the same time
  for var Name in Names do
    AskToStop(Name);
  for var Name in Names do
  begin
    WaitForStop(Name, Timeout);
    WriteLn(Name + ' is stopped');
  end;
end;

procedure DestroyProject(Force: Boolean);
begin
  var Names := VmsOfProject;
  // Before the first one is gone
  if not Force then
    for var Name in Names do
      if VmStatus(Name).State <> TVmState.Stopped then
        raise EPuyvisor.Create(
          Name + ' runs; use `puyvisor down` first, or --force to cut the power'
        );
  for var Name in Names do
  begin
    KillAndWait(Name);
    DeleteVm(Name, PlatformOf(LoadVm(Name)));
    WriteLn(Name + ' is deleted');
  end;
end;

end.

// The files that describe the VMs of a project: puyvisor.toml, and puyvisor.local.toml for what one
// person has different
unit Puyvisor.Project;

interface

uses
  Puyvisor.Ports;

const
  ProjectFile = 'puyvisor.toml';
  LocalFile = 'puyvisor.local.toml';

type
  TCopyItem = record
    // On the host, relative to the directory of the project
    Source: string;
    // In the guest, relative to the home of the user
    Target: string;
  end;

  TProjectVm = record
    Name: string;
    Image: string;
    Cpus: Integer;
    MemoryMiB: Integer;
    DiskGiB: Integer;
    Ports: TArray<TPublishedPort>;
    Copies: TArray<TCopyItem>;
    // Commands for the shell of the guest, empty for none
    Provision: string;
    Run: string;
  end;

// The directory with the files is the current one. Raises when there is no project
function ProjectDirectory: string;
// In the order of the file
function LoadProject: TArray<TProjectVm>;
// Shared and Local are the contents of the files. What Local has takes the place of the same item
function ReadProject(const Shared, Local: string): TArray<TProjectVm>;

implementation

uses
  Puy.Toml,
  Puyvisor.Common,
  Puyvisor.Vms,
  System.IOUtils,
  System.SysUtils;

function ProjectDirectory: string;
begin
  Result := GetCurrentDir;
  if not TFile.Exists(TPath.Combine(Result, ProjectFile)) then
    raise EPuyvisor.Create(
      'there is no ' + ProjectFile + ' here; change to the directory of the project'
    );
end;

function LoadProject: TArray<TProjectVm>;
begin
  var Directory := ProjectDirectory;
  var Local := '';
  if TFile.Exists(TPath.Combine(Directory, LocalFile)) then
    Local := TFile.ReadAllText(TPath.Combine(Directory, LocalFile));
  Result := ReadProject(TFile.ReadAllText(TPath.Combine(Directory, ProjectFile)), Local);
end;

function ReadNumber(const Value: TTomlValue; Least, Most: Int64): Integer;
begin
  var Number := Value.AsInt64;
  if (Number < Least) or (Number > Most) then
    raise EPuyvisor.Create(Format('use %d to %d', [Least, Most]));
  Result := Integer(Number);
end;

function ReadStrings(const Value: TTomlValue): TArray<string>;
begin
  Result := nil;
  for var Item in Value.AsArray do
    Result := Result + [Item.AsString];
end;

function ReadCopy(const Text: string): TCopyItem;
begin
  Result := Default(TCopyItem);
  // The last one, as a path of Windows can have another
  var Colon := Text.LastIndexOf(':');
  if (Colon < 1) or (Colon = Length(Text) - 1) then
    raise EPuyvisor.Create('`' + Text + '` is not a copy: use HOST_PATH:GUEST_PATH');
  Result.Source := Text.Substring(0, Colon);
  Result.Target := Text.Substring(Colon + 1);
  if Result.Target.StartsWith('~') then
    raise EPuyvisor.Create(
      '`' + Text + '`: a path in the guest starts at the home directory already; leave out `~/`'
    );
end;

procedure ReadItem(var Vm: TProjectVm; const Key: string; const Value: TTomlValue);
begin
  case Key of
    'image': Vm.Image := Value.AsString;
    'cpus': Vm.Cpus := ReadNumber(Value, 1, 256);
    'memory': Vm.MemoryMiB := ReadNumber(Value, 512, 1048576);
    'disk': Vm.DiskGiB := ReadNumber(Value, 4, 65536);
    'ports': Vm.Ports := ParsePublishedPorts(ReadStrings(Value));
    'copy':
    begin
      Vm.Copies := nil;
      for var Text in ReadStrings(Value) do
        Vm.Copies := Vm.Copies + [ReadCopy(Text)];
    end;
    'provision': Vm.Provision := Value.AsString.Trim;
    'run': Vm.Run := Value.AsString.Trim;
  else
    raise EPuyvisor.Create(
      'there is no such item; use image, cpus, memory, disk, ports, copy, provision or run'
    );
  end;
end;

// Changes Vms, and adds new ones if MayAdd
procedure ReadFile_(
  const FileName, Text: string;
  MayAdd: Boolean;
  var Vms: TArray<TProjectVm>
);
begin
  var Place := '';
  try
    for var Pair in TToml.Parse(Text) do
    begin
      Place := Pair.Key + ': ';
      if Pair.Key <> 'vms' then
        raise EPuyvisor.Create('there is no such item; write a VM as [vms.NAME]');
      for var Table in Pair.Value.AsTable do
      begin
        Place := 'vms.' + Table.Key + ': ';
        var Index := -1;
        for var I := 0 to High(Vms) do
          if Vms[I].Name = Table.Key then
            Index := I;
        if Index < 0 then
        begin
          if not MayAdd then
            raise EPuyvisor.Create('there is no such VM in ' + ProjectFile);
          CheckVmName(Table.Key);
          var Vm := Default(TProjectVm);
          Vm.Name := Table.Key;
          Vm.Image := DefaultImage;
          Vm.Cpus := DefaultCpus;
          Vm.MemoryMiB := DefaultMemoryMiB;
          Vm.DiskGiB := DefaultDiskGiB;
          Index := Length(Vms);
          Vms := Vms + [Vm];
        end;
        for var Item in Table.Value.AsTable do
        begin
          Place := 'vms.' + Table.Key + '.' + Item.Key + ': ';
          ReadItem(Vms[Index], Item.Key, Item.Value);
        end;
      end;
    end;
  except
    // Says the line itself
    on E: ETomlParseError do
      raise EPuyvisor.Create(FileName + ': ' + E.Message);
    on E: ETomlError do
      raise EPuyvisor.Create(FileName + ': ' + Place + E.Message);
    on E: EPuyvisor do
      raise EPuyvisor.Create(FileName + ': ' + Place + E.Message);
  end;
end;

function ReadProject(const Shared, Local: string): TArray<TProjectVm>;
begin
  Result := nil;
  ReadFile_(ProjectFile, Shared, True, Result);
  if Result = nil then
    raise EPuyvisor.Create(ProjectFile + ' has no VM; write one as [vms.NAME]');
  ReadFile_(LocalFile, Local, False, Result);
end;

end.

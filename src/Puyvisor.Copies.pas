// Files of the host for a guest
unit Puyvisor.Copies;

interface

uses
  Puyvisor.Project;

// A hash of the files and of where they go. Directory is that of the project
function CopiesDigest(const Directory: string; const Copies: TArray<TCopyItem>): string;
// Puts the files into the running guest of VmName. What is there already and not in Copies stays
procedure SendCopies(const VmName, Directory: string; const Copies: TArray<TCopyItem>);

implementation

uses
  Puy.Process,
  Puy.Tar,
  Puyvisor.Common,
  Puyvisor.Guest,
  Puyvisor.Vms,
  System.Classes,
  System.Hash,
  System.IOUtils,
  System.SysUtils;

type
  TSource = record
    Path: string;
    // What the archive says about it. Empty name for the copied directory itself
    Entry: TTarEntry;
  end;

const
  PlainFile: TFilePermissions = [
    TFilePermission.fpOwnerRead,
    TFilePermission.fpOwnerWrite,
    TFilePermission.fpGroupRead,
    TFilePermission.fpOtherRead
  ];
  Executable: TFilePermissions = [
    TFilePermission.fpOwnerExecute,
    TFilePermission.fpGroupExecute,
    TFilePermission.fpOtherExecute
  ];

// Windows has no permissions to copy, but `./setup.sh` has to work from there, too
function IsScript(const Path: string): Boolean;
begin
  var Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    var Start: TBytes;
    SetLength(Start, 2);
    Result := (Stream.Read(Start, 0, 2) = 2) and (Start[0] = Ord('#')) and (Start[1] = Ord('!'));
  finally
    Stream.Close;
  end;
end;

procedure AddSource(var Sources: TArray<TSource>; const Path, Name: string; FollowLink: Boolean);
begin
  var Info := TFile.GetInfo(Path, FollowLink);
  var Source := Default(TSource);
  Source.Path := Path;
  Source.Entry.Name := Name;
  Source.Entry.Modified := TInstant.FromUnixSeconds(Info.Modified div 1000000000);
  Source.Entry.Permissions := PlainFile;
  if Info.HasPermissions then
    Source.Entry.Permissions := Info.Permissions;
  case Info.Kind of
    TFileKind.fkFile:
    begin
      Source.Entry.Kind := TTarEntryKind.RegularFile;
      Source.Entry.Size := Info.Size;
      if not Info.HasPermissions and IsScript(Path) then
        Source.Entry.Permissions := PlainFile + Executable;
      Sources := Sources + [Source];
    end;
    TFileKind.fkSymLink:
    begin
      Source.Entry.Kind := TTarEntryKind.SymLink;
      Source.Entry.LinkTarget := TFile.GetSymLinkTarget(Path);
      Sources := Sources + [Source];
    end;
    TFileKind.fkDirectory:
    begin
      Source.Entry.Kind := TTarEntryKind.Directory;
      if not Info.HasPermissions then
        Source.Entry.Permissions := PlainFile + Executable;
      if Name <> '' then
        Sources := Sources + [Source];
      for var Item in TDirectory.GetFileSystemEntries(Path) do
        AddSource(
          Sources,
          Item,
          IfThen(Name = '', '', Name + '/') + TPath.GetFileName(Item),
          False
        );
    end;
  else
    raise EPuyvisor.Create('cannot copy ' + Path + ': it is neither a file nor a directory');
  end;
end;

function IsDirectoryOf(const Copy_: TCopyItem; const Path: string): Boolean;
begin
  Result := TDirectory.Exists(Path);
  if not Result and not TFile.Exists(Path) then
    raise EPuyvisor.Create('cannot copy ' + Copy_.Source + ': it does not exist');
end;

// Target is the directory of the guest that the names start at
function SourcesOf(
  const Directory: string;
  const Copy_: TCopyItem;
  out Target: string
): TArray<TSource>;
begin
  Result := nil;
  var Path := TPath.GetFullPath(TPath.Combine(Directory, Copy_.Source));
  Target := Copy_.Target;
  if IsDirectoryOf(Copy_, Path) then
  begin
    AddSource(Result, Path, '', True);
    Exit;
  end;
  // As `cp` does: into a directory only when it is written as one
  var Slash := Target.LastIndexOf('/');
  var Name := Target.Substring(Slash + 1);
  Target := Target.Substring(0, Slash + 1);
  AddSource(Result, Path, IfThen(Name = '', TPath.GetFileName(Path), Name), True);
end;

function CopiesDigest(const Directory: string; const Copies: TArray<TCopyItem>): string;
begin
  var Hash := THashSHA2.Create;
  for var Copy_ in Copies do
  begin
    var Target := '';
    var Sources := SourcesOf(Directory, Copy_, Target);
    Hash.Update(TEncoding.UTF8.GetBytes(Target + #0));
    for var Source in Sources do
    begin
      // Not the times, which differ after each `git clone`
      var Content := Source.Entry.LinkTarget;
      if Source.Entry.Kind = TTarEntryKind.RegularFile then
        Content := THashSHA2.GetHashStringFromFile(Source.Path);
      var IsExecutable := TFilePermission.fpOwnerExecute in Source.Entry.Permissions;
      Hash.Update(
        TEncoding.UTF8.GetBytes(
          Format(
            '%d %s %s'#0'%s'#0,
            [
              Ord(Source.Entry.Kind),
              IfThen(IsExecutable, 'x', '-'),
              Source.Entry.Name,
              Content
            ]
          )
        )
      );
    end;
  end;
  Result := Hash.HashAsString;
end;

procedure WriteArchive(const Path: string; const Sources: TArray<TSource>);
begin
  var Stream := CreatePrivateFile(Path);
  try
    var Writer := TTarWriter.Create(Stream);
    for var Source in Sources do
      if Source.Entry.Kind = TTarEntryKind.RegularFile then
      begin
        var Content := TFileStream.Create(Source.Path, fmOpenRead or fmShareDenyNone);
        try
          Writer.AddEntry(Source.Entry, Content);
        finally
          Content.Close;
        end;
      end
      else
        Writer.AddEntry(Source.Entry);
    Writer.Close;
  finally
    Stream.Close;
  end;
end;

procedure SendCopies(const VmName, Directory: string; const Copies: TArray<TCopyItem>);
begin
  var Archive := VmFile(VmName, 'copy.tar');
  for var Copy_ in Copies do
  begin
    var Target := '';
    var Sources := SourcesOf(Directory, Copy_, Target);
    Note(Format('%s: copying %s to %s', [VmName, Copy_.Source, Copy_.Target]));
    // One that was cut short may have left it
    DeleteIfExists(Archive);
    try
      WriteArchive(Archive, Sources);
      var Place := ShellQuote(IfThen(Target = '', '.', Target));
      var Output := GuestCommand(
        VmName,
        Format('mkdir -p -- %s && tar -x --no-same-owner -C %s', [Place, Place])
      )
          .Stdin(TStdio.FromFile(Archive))
          .Output(False);
      if not Output.Status.Success then
        raise EPuyvisor.Create(
          Format('cannot copy %s: %s', [Copy_.Source, PlainText(Output.StderrText).Trim])
        );
    finally
      DeleteIfExists(Archive);
    end;
  end;
end;

end.

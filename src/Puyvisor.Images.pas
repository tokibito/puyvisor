// The cloud images of Debian and Ubuntu, and the copies of them in the data directory
unit Puyvisor.Images;

interface

uses
  System.Hash;

type
  TImageSource = record
    Id: string;
    Title: string;
    // The directory with the image and the list of hashes, with the `/` at its end
    BaseUrl: string;
    FileName: string;
    SumsName: string;
    HashVersion: TSHA2Version;
  end;

  // What `ID.json` keeps of a verified image
  TStoredImage = record
    Id: string;
    Url: string;
    Algorithm: string;
    Hash: string;
    PulledAt: string;
  end;

// Arch is `amd64` or `arm64`
function ImageCatalog(const Arch: string): TArray<TImageSource>;
function FindImage(const Id, Arch: string): TImageSource;
function HostArch: string;

// The hash of FileName in the text of `SHA256SUMS` or `SHA512SUMS`
function FindHash(const Sums, FileName: string; Version: TSHA2Version): string;

function ImagePath(const Id: string): string;
function TryGetStoredImage(const Id: string; out Stored: TStoredImage): Boolean;

// Downloads the current image unless the stored one already is it
function PullImage(const Source: TImageSource): TStoredImage;
// The stored image; downloads it if there is none. An older one is good enough
function EnsureImage(const Source: TImageSource): TStoredImage;
procedure RemoveImage(const Id: string);

// Copies a stored image to a new file, and raises if the copy does not have the hash of the
// verified download
procedure CopyImageVerified(const Source: TImageSource; const TargetPath: string);

implementation

uses
  Puy.Json,
  Puy.Paths,
  Puy.Serialization,
  Puyvisor.Common,
  Puyvisor.Download,
  System.Classes,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

function HostArch: string;
begin
  case TOSVersion.Architecture of
    TOSVersion.TArchitecture.arIntelX64: Result := 'amd64';
    TOSVersion.TArchitecture.arARM64: Result := 'arm64';
  else
    raise EPuyvisor.Create('there are no images for the CPU of this computer');
  end;
end;

function Debian(const Version, Codename, Arch: string): TImageSource;
begin
  Result := Default(TImageSource);
  Result.Id := 'debian-' + Version;
  Result.Title := Format('Debian %s (%s)', [Version, Codename]);
  Result.BaseUrl := 'https://cloud.debian.org/images/cloud/' + Codename + '/latest/';
  Result.FileName := Format('debian-%s-genericcloud-%s.qcow2', [Version, Arch]);
  Result.SumsName := 'SHA512SUMS';
  Result.HashVersion := TSHA2Version.SHA512;
end;

function Ubuntu(const Version, Codename, Arch: string): TImageSource;
begin
  Result := Default(TImageSource);
  Result.Id := 'ubuntu-' + Version;
  Result.Title := Format('Ubuntu %s LTS (%s)', [Version, Codename]);
  Result.BaseUrl := 'https://cloud-images.ubuntu.com/releases/' + Codename + '/release/';
  Result.FileName := Format('ubuntu-%s-server-cloudimg-%s.img', [Version, Arch]);
  Result.SumsName := 'SHA256SUMS';
  Result.HashVersion := TSHA2Version.SHA256;
end;

function ImageCatalog(const Arch: string): TArray<TImageSource>;
begin
  Result := [
    Debian('13', 'trixie', Arch),
    Debian('12', 'bookworm', Arch),
    Ubuntu('26.04', 'resolute', Arch),
    Ubuntu('24.04', 'noble', Arch)
  ];
end;

function FindImage(const Id, Arch: string): TImageSource;
begin
  var Known := '';
  for var Source in ImageCatalog(Arch) do
  begin
    if Source.Id = Id then
      Exit(Source);
    Known := Known + ' ' + Source.Id;
  end;
  raise EPuyvisor.Create(Format('there is no image `%s`; known:%s', [Id, Known]));
end;

function FindHash(const Sums, FileName: string; Version: TSHA2Version): string;
begin
  var HexLength := 64;
  if Version = TSHA2Version.SHA512 then
    HexLength := 128;
  for var Line in Sums.Split([#10]) do
  begin
    // `HASH  NAME`, or `HASH *NAME` for a binary file
    var M := TRegEx.Match(Line.TrimRight, '^([0-9a-fA-F]+) [ *](.+)$');
    if not M.Success or (M.Groups[2].Value <> FileName) then
      Continue;
    if M.Groups[1].Value.Length <> HexLength then
      raise EPuyvisor.Create('the hash of ' + FileName + ' has a wrong length');
    Exit(M.Groups[1].Value.ToLower);
  end;
  raise EPuyvisor.Create('the list of hashes does not have ' + FileName);
end;

function ImagePath(const Id: string): string;
begin
  Result := TPath.Combine(ImagesDirectory, Id + '.img');
end;

function RecordPath(const Id: string): string;
begin
  Result := TPath.Combine(ImagesDirectory, Id + '.json');
end;

function LockImage(const Id: string): TFileLock;
begin
  EnsurePrivateDirectory(LocksDirectory);
  EnsurePrivateDirectory(ImagesDirectory);
  Result := TFileLock.Acquire(TPath.Combine(LocksDirectory, 'image-' + Id + '.lock'));
end;

function TryGetStoredImage(const Id: string; out Stored: TStoredImage): Boolean;
begin
  Stored := Default(TStoredImage);
  if not TFile.Exists(RecordPath(Id)) or not TFile.Exists(ImagePath(Id)) then
    Exit(False);
  try
    Stored := TJson.Deserialize<TStoredImage>(TFile.ReadAllText(RecordPath(Id)));
    Result := True;
  except
    // A broken record is as good as none: the next pull writes a new one
    on E: ESerializationError do
      Result := False;
  end;
end;

function AlgorithmName(Version: TSHA2Version): string;
begin
  if Version = TSHA2Version.SHA512 then
    Result := 'SHA-512'
  else
    Result := 'SHA-256';
end;

function PullLocked(const Source: TImageSource): TStoredImage;
begin
  Note('Reading ' + Source.BaseUrl + Source.SumsName);
  var Expected := FindHash(
    FetchText(Source.BaseUrl + Source.SumsName),
    Source.FileName,
    Source.HashVersion
  );
  var Stored: TStoredImage;
  if TryGetStoredImage(Source.Id, Stored) and (Stored.Hash = Expected) and
      SameText(
        THashSHA2.GetHashStringFromFile(ImagePath(Source.Id), Source.HashVersion),
        Expected
      ) then
  begin
    Note(Source.Id + ' is up to date');
    Exit(Stored);
  end;
  Result := Default(TStoredImage);
  Result.Id := Source.Id;
  Result.Url := Source.BaseUrl + Source.FileName;
  Result.Algorithm := AlgorithmName(Source.HashVersion);
  Result.Hash := Expected;
  Note('Downloading ' + Result.Url);
  // A failure keeps the old image and its record. If the end comes between the two writes, the
  // hash of the record does not match, which CopyImageVerified and the next pull notice
  DownloadVerified(Result.Url, ImagePath(Source.Id), Expected, Source.HashVersion);
  Result.PulledAt := TInstant.FromUnixSeconds(TInstant.Now.ToUnixSeconds).ToString;
  WriteFileAtomic(RecordPath(Source.Id), TJson.Serialize<TStoredImage>(Result));
  Note(Result.Algorithm + ' verified: ' + Expected);
end;

function PullImage(const Source: TImageSource): TStoredImage;
begin
  var Lock := LockImage(Source.Id);
  try
    Result := PullLocked(Source);
  finally
    Lock.Release;
  end;
end;

function EnsureImage(const Source: TImageSource): TStoredImage;
begin
  var Lock := LockImage(Source.Id);
  try
    if not TryGetStoredImage(Source.Id, Result) then
      Result := PullLocked(Source);
  finally
    Lock.Release;
  end;
end;

procedure RemoveImage(const Id: string);
begin
  var Lock := LockImage(Id);
  try
    var Found := False;
    // The last is what a killed download leaves
    for var Path in [RecordPath(Id), ImagePath(Id), PartPath(ImagePath(Id))] do
      if TFile.Exists(Path) then
      begin
        Found := True;
        TFile.Delete(Path);
      end;
    if not Found then
      raise EPuyvisor.Create('image ' + Id + ' is not stored');
  finally
    Lock.Release;
  end;
end;

procedure CopyImageVerified(const Source: TImageSource; const TargetPath: string);
begin
  var Lock := LockImage(Source.Id);
  try
    var Stored: TStoredImage;
    if not TryGetStoredImage(Source.Id, Stored) then
      raise EPuyvisor.Create('image ' + Source.Id + ' is not stored');
    if TFile.Exists(TargetPath, False) then
      raise EPuyvisor.Create(TargetPath + ' already exists');
    try
      TFile.Copy(ImagePath(Source.Id), TargetPath);
      if not SameText(
        THashSHA2.GetHashStringFromFile(TargetPath, Source.HashVersion),
        Stored.Hash
      ) then
        raise EPuyvisor.Create(
          Format(
            'the stored image %s has changed since it was verified: ' +
                'run `puyvisor image pull %s`',
            [Source.Id, Source.Id]
          )
        );
    except
      DeleteIfExists(TargetPath);
      raise;
    end;
  finally
    Lock.Release;
  end;
end;

end.

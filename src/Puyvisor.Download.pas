// Downloads over HTTPS that are checked against a hash before they get their name
unit Puyvisor.Download;

interface

uses
  System.Classes,
  System.Hash;

// The body of a small text
function FetchText(const Url: string): string;

// Downloads Url to Path and compares the hash (in hex) on the way. The file appears at Path,
// replacing an older one, only when the hash is right. The caller keeps others from Path
procedure DownloadVerified(const Url, Path, ExpectedHash: string; Version: TSHA2Version);

// The same for a body that is already there. Total is its size, or -1; Url is for the messages
procedure StoreVerified(
  const Source: TStream;
  const Path, ExpectedHash: string;
  Version: TSHA2Version;
  Total: Int64;
  const Url: string
);

// Where a download is until it is verified
function PartPath(const Path: string): string;

implementation

uses
  Puy.Console,
  Puy.Net.Http,
  Puy.Net.HttpClient,
  Puyvisor.Common,
  System.SysUtils;

function NewClient: THTTPClient;
begin
  Result := THTTPClient.Create;
  Result.UserAgent := 'puyvisor/' + AppVersion;
end;

function PartPath(const Path: string): string;
begin
  Result := Path + '.part';
end;

procedure RequireHttps(const Url: string);
begin
  if not Url.StartsWith('https://') then
    raise EPuyvisor.Create('refusing to download without HTTPS: ' + Url);
end;

procedure RequireOk(const Response: IHTTPResponse; const Url: string);
begin
  if Response.StatusCode <> 200 then
    raise EPuyvisor.Create(
      Format('%s answered %d %s', [Url, Response.StatusCode, Response.StatusText])
    );
end;

function FetchText(const Url: string): string;
begin
  RequireHttps(Url);
  var Response := NewClient.Get(Url);
  RequireOk(Response, Url);
  Result := Response.ContentAsString;
end;

procedure StoreVerified(
  const Source: TStream;
  const Path, ExpectedHash: string;
  Version: TSHA2Version;
  Total: Int64;
  const Url: string
);
const
  BlockSize = 256 * 1024;
begin
  var ShowProgress := TConsole.IsTerminal(TStandardStream.Error) and (Total > 0);
  var Hash := THashSHA2.Create(Version);
  var Part := PartPath(Path);
  try
    var Target := TFileStream.Create(Part, fmCreate);
    try
      var Buffer: TBytes := nil;
      SetLength(Buffer, BlockSize);
      var Done: Int64 := 0;
      var LastPercent: Int64 := -1;
      while True do
      begin
        var Count := Source.Read(Buffer, 0, BlockSize);
        if Count = 0 then
          Break;
        Hash.Update(Buffer, Count);
        Target.WriteBuffer(Buffer, Count);
        Inc(Done, Count);
        if ShowProgress and (Done * 100 div Total <> LastPercent) then
        begin
          LastPercent := Done * 100 div Total;
          Write(ErrOutput, Format(#13'  %d%% of %d MB', [LastPercent, Total div 1000000]));
        end;
      end;
      if ShowProgress then
        WriteLn(ErrOutput);
    finally
      Target.Close;
    end;
    var Actual := Hash.HashAsString;
    if not SameText(Actual, ExpectedHash) then
      raise EPuyvisor.Create(
        Format(
          'the hash of %s is wrong'#10'  expected %s'#10'  got      %s',
          [Url, ExpectedHash.ToLower, Actual]
        )
      );
    if not RenameFile(Part, Path) then
      raise EPuyvisor.Create('cannot write ' + Path);
  except
    DeleteIfExists(Part);
    raise;
  end;
end;

procedure DownloadVerified(const Url, Path, ExpectedHash: string; Version: TSHA2Version);
begin
  RequireHttps(Url);
  // The client has to live as long as the body
  var Client := NewClient;
  var Response := Client.OpenStream('GET', Url);
  RequireOk(Response, Url);
  StoreVerified(Response.ContentStream, Path, ExpectedHash, Version, Response.ContentLength, Url);
end;

end.

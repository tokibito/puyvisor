unit Puyvisor.Download_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Download,
  System.Classes,
  System.Hash,
  System.IOUtils;

[Test]
procedure RefusesPlainHttp;
begin
  AssertRaises<EPuyvisor>(
    procedure
    begin
      FetchText('http://127.0.0.1:1/');
    end
  );
  AssertRaises<EPuyvisor>(
    procedure
    begin
      DownloadVerified('http://127.0.0.1:1/', 'x', '00', TSHA2Version.SHA256);
    end
  );
end;

[Test]
procedure StoresOnlyWhatHasTheHash;
begin
  var Path := TPath.Combine(TPath.GetTempPath, 'puyvisor-test-' + TCryptoRandom.Token(8));
  var Good := THashSHA2.GetHashString('body');
  StoreVerified(TStringStream.Create('body'), Path, Good, TSHA2Version.SHA256, -1, 'x');
  Assert(TFile.ReadAllText(Path) = 'body');
  // A wrong body leaves the old file, and nothing beside it
  AssertRaises<EPuyvisor>(
    procedure
    begin
      StoreVerified(TStringStream.Create('evil'), Path, Good, TSHA2Version.SHA256, -1, 'x');
    end
  );
  Assert(TFile.ReadAllText(Path) = 'body');
  Assert(not TFile.Exists(Path + '.part'));
  TFile.Delete(Path);
end;

end.

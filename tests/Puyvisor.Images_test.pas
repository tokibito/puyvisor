unit Puyvisor.Images_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.OS,
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Images,
  System.Hash,
  System.IOUtils,
  System.SysUtils;

const
  Hash256 = '3deac6366b7ab3a2f0c60e96292362ec707ea245c8a5d3cbdff02f5afaa6f1c0';

[Test]
procedure FindsTheHashOfBothForms;
begin
  Assert(
    FindHash('00  other.img'#10 + Hash256 + ' *a.img'#10, 'a.img', TSHA2Version.SHA256) = Hash256
  );
  Assert(FindHash(Hash256 + '  a.img'#13#10, 'a.img', TSHA2Version.SHA256) = Hash256);
end;

[Test]
procedure RefusesAMissingName;
begin
  AssertRaises<EPuyvisor>(
    procedure
    begin
      FindHash(Hash256 + '  a.img.zst', 'a.img', TSHA2Version.SHA256);
    end
  );
end;

[Test]
procedure RefusesAHashOfAnotherLength;
begin
  AssertRaises<EPuyvisor>(
    procedure
    begin
      FindHash(Hash256 + '  a.img', 'a.img', TSHA2Version.SHA512);
    end
  );
end;

[Test]
procedure UsesTheHashOfTheDistribution;
begin
  Assert(FindImage('debian-13', 'amd64').HashVersion = TSHA2Version.SHA512);
  Assert(FindImage('ubuntu-24.04', 'amd64').HashVersion = TSHA2Version.SHA256);
  Assert(FindImage('debian-13', 'arm64').FileName = 'debian-13-genericcloud-arm64.qcow2');
  AssertRaises<EPuyvisor>(
    procedure
    begin
      FindImage('../x', 'amd64');
    end
  );
end;

// One test, as the environment belongs to all the tests of a worker
[Test]
procedure KeepsTheStoreRight;
begin
  var Directory := TPath.Combine(TPath.GetTempPath, 'puyvisor-test-' + TCryptoRandom.Token(8));
  SetEnvironmentVariable('PUYVISOR_HOME', Directory);
  EnsurePrivateDirectory(ImagesDirectory);
  try
    var Source := FindImage('ubuntu-24.04', 'amd64');
    var RecordFile := TPath.Combine(ImagesDirectory, Source.Id + '.json');
    var Target := TPath.Combine(DataDirectory, 'copy');
    TFile.WriteAllText(ImagePath(Source.Id), 'image');
    TFile.WriteAllText(
      RecordFile,
      '{"Id":"ubuntu-24.04","Hash":"' + THashSHA2.GetHashString('image') + '"}'
    );
    CopyImageVerified(Source, Target);
    Assert(TFile.ReadAllText(Target) = 'image');

    // A copy that is there stays
    AssertRaises<EPuyvisor>(
      procedure
      begin
        CopyImageVerified(Source, Target);
      end
    );
    Assert(TFile.Exists(Target));
    TFile.Delete(Target);

    TFile.WriteAllText(ImagePath(Source.Id), 'changed');
    AssertRaises<EPuyvisor>(
      procedure
      begin
        CopyImageVerified(Source, Target);
      end
    );
    Assert(not TFile.Exists(Target));

    // A broken record is none
    TFile.WriteAllText(RecordFile, '');
    var Stored: TStoredImage;
    Assert(not TryGetStoredImage(Source.Id, Stored) and (Stored.Hash = ''));

    TFile.WriteAllText(ImagePath(Source.Id) + '.part', 'x');
    RemoveImage(Source.Id);
    Assert(Length(TDirectory.GetFiles(ImagesDirectory)) = 0);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

end.

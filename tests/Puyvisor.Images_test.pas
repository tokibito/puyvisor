unit Puyvisor.Images_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Images,
  System.Hash;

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

end.

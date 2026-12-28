unit Puyvisor.Common_test;

interface

implementation

uses
  Puy.OS,
  Puy.Testing,
  Puyvisor.Common,
  System.IOUtils,
  System.SysUtils;

[Test]
procedure QuotesForTheShell;
begin
  Assert(ShellQuote('a b') = '''a b''');
  Assert(ShellQuote('it''s') = '''it''\''''s''');
end;

[Test]
procedure WritesAPrivateFileAndReplacesIt;
begin
  var Directory := TPath.Combine(
    TPath.GetTempPath,
    'puyvisor-test-' + GetProcessId.ToString + '-common'
  );
  EnsurePrivateDirectory(Directory);
  try
    var Path := TPath.Combine(Directory, 'f');
    WriteFileAtomic(Path, 'one');
    WriteFileAtomic(Path, 'two');
    Assert(TFile.ReadAllText(Path) = 'two');
    Assert(TFile.GetPermissions(Path) = OwnerOnlyFile);
    Assert(TFile.GetPermissions(Directory) = OwnerOnlyDirectory);
    Assert(Length(TDirectory.GetFiles(Directory)) = 1);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

end.

unit Puyvisor.Common_test;

interface

implementation

uses
  Puy.Crypto,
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
    'puyvisor-test-' + TCryptoRandom.Token(8)
  );
  EnsurePrivateDirectory(Directory);
  try
    var Path := TPath.Combine(Directory, 'f');
    WriteFileAtomic(Path, 'one');
    WriteFileAtomic(Path, 'two');
    Assert(TFile.ReadAllText(Path) = 'two');
    if not OnWindows then
    begin
      Assert(TFile.GetPermissions(Path) = OwnerOnlyFile);
      Assert(TFile.GetPermissions(Directory) = OwnerOnlyDirectory);
    end;
    Assert(Length(TDirectory.GetFiles(Directory)) = 1);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

[Test]
procedure RemovesWhatControlsATerminal;
begin
  Assert(PlainText('a'#27'[1;32mb'#27'[0m'#9'c'#13#10'日本') = 'ab'#9'c'#10'日本');
  Assert(PlainText(#27']0;title'#7'x') = ']0;titlex');
  // One removal must not make a new control character
  Assert(PlainText(#$9B'2J'#0#$9B'x') = '2Jx');
end;

end.

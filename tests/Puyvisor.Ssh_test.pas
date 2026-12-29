unit Puyvisor.Ssh_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.Testing,
  Puyvisor.Ssh,
  System.IOUtils,
  System.SysUtils;

[Test]
procedure WritesAnEntry;
begin
  var Text := SshConfigEntry('web', '/a b/100%', 2222);
  Assert(Text.StartsWith('Host puyvisor-web'#10));
  Assert(Text.Contains(#10'  Port 2222'#10));
  Assert(Text.Contains(#10'  IdentityFile "/a b/100%%/id_ed25519"'#10));
  Assert(Text.EndsWith(#10));
end;

[Test]
procedure IncludesItselfOnce;
begin
  var Directory := TPath.Combine(TPath.GetTempPath, 'puyvisor-' + TCryptoRandom.Token(8));
  try
    var Path := TPath.Combine(Directory, '.ssh', 'config');
    Assert(IncludeInSshConfig(Path, '/data/ssh_config'));
    Assert(not IncludeInSshConfig(Path, '/data/ssh_config'));
    Assert(TFile.ReadAllText(Path) = 'Include "/data/ssh_config"'#10#10);
    // What is there stays, also what is no UTF-8
    var Old: TBytes := [Ord('#'), $E9, 10];
    TFile.WriteAllBytes(Path, Old);
    Assert(IncludeInSshConfig(Path, '/data/ssh_config'));
    var New := TFile.ReadAllBytes(Path);
    Assert(New[Length(New) - 3] = Ord('#'));
    Assert(New[Length(New) - 2] = $E9);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

end.

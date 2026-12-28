unit Puyvisor.Runner_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Runner,
  System.SysUtils;

const
  Hash = '54f810059f43463d2caf9d57fec2fc04fab8f57fd207c6d77be57ff7f07ba11f';
  Release = '{"tag_name":"v2.339.1","assets":[' +
      '{"name":"actions-runner-linux-arm64-2.339.1.tar.gz","digest":null},' +
      '{"name":"actions-runner-linux-x64-2.339.1.tar.gz","digest":"sha256:' + Hash + '"}]}';

[Test]
procedure FindsTheArchive;
begin
  var Archive := ParseRelease(Release, 'amd64');
  Assert(Archive.Version = '2.339.1');
  Assert(Archive.Sha256 = Hash);
  Assert(Archive.Url.EndsWith('/v2.339.1/actions-runner-linux-x64-2.339.1.tar.gz'));
end;

[Test]
procedure RefusesAnArchiveWithoutAHash;
begin
  AssertRaises<EPuyvisor>(
    procedure
    begin
      ParseRelease(Release, 'arm64');
    end
  );
end;

[Test]
procedure ChecksTheRegistration;
begin
  var Registration := Default(TRegistration);
  var Good: TArray<string> := [
    'https://github.com/o/r',
    'https://github.com/org',
    'https://ghe.example/enterprises/x'
  ];
  for var Url in Good do
  begin
    Registration.Url := Url;
    CheckRegistration(Registration);
  end;
  var Bad: TArray<string> := [
    'http://github.com/o/r',
    'https://github.com/',
    'https://u:p@h/o/r',
    'https://github.com/o/r''; id',
    'https://github.com/a/b/c'
  ];
  for var Url in Bad do
  begin
    Registration.Url := Url;
    AssertRaises<EPuyvisor>(
      procedure
      begin
        CheckRegistration(Registration);
      end
    );
  end;
end;

[Test]
procedure DoesNotRepeatABadToken;
begin
  CheckToken('AABBCCDDEEFFGG');
  var E := AssertRaises<EPuyvisor>(
    procedure
    begin
      CheckToken('secret token');
    end
  );
  Assert(not E.Message.Contains('secret'));
end;

[Test]
procedure QuotesTheArguments;
begin
  var Registration := Default(TRegistration);
  Registration.Url := 'https://github.com/o/r';
  Registration.Labels := 'a,b';
  Registration.Replace := True;
  Assert(
    RegistrationArguments(Registration) =
        '--url ''https://github.com/o/r'' --labels ''a,b'' --replace'
  );
end;

end.

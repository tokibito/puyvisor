unit Puyvisor.Report_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Report,
  System.SysUtils;

[Test]
procedure ReadsWhatListens;
const
  Text = '''
    LISTEN 0      4096   127.0.0.53%lo:53        0.0.0.0:*    users:(("systemd-resolve",pid=1,fd=17))
    LISTEN 0      4096         0.0.0.0:22        0.0.0.0:*    users:(("sshd",pid=2,fd=3),("systemd",pid=1,fd=9))
    LISTEN 0      511        127.0.0.1:9000      0.0.0.0:*    users:(("node",pid=3,fd=20))
    LISTEN 0      1024         0.0.0.0:8080      0.0.0.0:*    users:(("puybox",pid=4,fd=12))
    LISTEN 0      1024            [::]:8080         [::]:*    users:(("puybox",pid=4,fd=13))
    LISTEN 0      4096           [::1]:631          [::]:*
    LISTEN 0      4096               *:3000            *:*    users:(("grafana",pid=5,fd=9))
    nonsense
    ''';
begin
  var Line := '';
  for var Found in ParseListeners(Text) do
    Line := Line +
        Format(
          '%d %s %s; ',
          [Found.Port, Found.ProgramName, IfThen(Found.Reachable, 'yes', 'no')]
        );
  Assert(Line = '631  no; 3000 grafana yes; 8080 puybox yes; 9000 node no; ', Line);
end;

[Test]
procedure MakesUrls;
begin
  var Proxy := Default(TProxyState);
  Proxy.Port := 8000;
  Proxy.GuestPort := 8080;
  Assert(ProxyUrl('web', 8080, Proxy) = 'http://web.localhost:8000/');
  Assert(ProxyUrl('web', 3000, Proxy) = 'http://3000.web.localhost:8000/');
end;

end.

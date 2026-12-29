unit Puyvisor.Proxy_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Proxy,
  System.SysUtils;

function RouteText(const Host: string): string;
begin
  var Route: TProxyRoute;
  if TryParseRoute(Host, 8080, Route) then
    Result := Format('%s %d', [Route.VmName, Route.GuestPort])
  else
    Result := 'none';
end;

[Test]
procedure FindsTheVmOfAHost;
begin
  Assert(RouteText('web.localhost:8000') = 'web 8080');
  Assert(RouteText('WEB-1.localhost.') = 'web-1 8080');
  Assert(RouteText('3000.web.localhost:8000') = 'web 3000');
  Assert(RouteText('localhost:8000') = ' 0');
  Assert(RouteText('127.0.0.1:8000') = ' 0');
end;

[Test]
procedure RefusesOtherHosts;
var
  Bad: TArray<string> = [
    '',
    'example.com',
    'web.localhost.example.com',
    'a.web.localhost',
    '0.web.localhost',
    '65536.web.localhost',
    '..localhost',
    '../web.localhost',
    '.localhost'
  ];
begin
  for var Host in Bad do
    Assert(RouteText(Host) = 'none', Host);
end;

[Test]
procedure ReadsTheHostOfARequest;
begin
  Assert(
    HostOfRequest('GET / HTTP/1.1'#13#10'Accept: */*'#13#10'hOST:  a.localhost ') = 'a.localhost'
  );
  Assert(HostOfRequest('GET / HTTP/1.0'#13#10'X-Host: a') = '');
end;

end.

unit Puyvisor.Ports_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Ports;

[Test]
procedure ReadsPorts;
begin
  Assert(ParsePublishedPort('8080:80').ToString = '127.0.0.1:8080:80');
  Assert(ParsePublishedPort('0.0.0.0:1:65535').ToString = '0.0.0.0:1:65535');
end;

[Test]
procedure RefusesWhatIsNoPort;
var
  Bad: TArray<string> = [
    '',
    '80',
    ':80',
    '80:',
    '0:80',
    '80:65536',
    '-1:80',
    '$50:80',
    ' 80:80',
    '80:80'#10,
    '80:80/udp',
    'localhost:80:80',
    ':80:80',
    '[::1]:80:80',
    '1.2.3.4:80:80:80',
    '1.2.3.4,x=y:80:80'
  ];
begin
  for var Text in Bad do
    AssertRaises<EPuyvisor>(
      procedure
      begin
        ParsePublishedPort(Text);
      end
    );
end;

[Test]
procedure AddsAndRemovesPorts;
begin
  var Ports := ParsePublishedPorts(['8080:80', '8443:443']);
  Assert(PortsText(Ports) = '127.0.0.1:8080:80, 127.0.0.1:8443:443');
  Assert(PortsText(RemovePorts(Ports, [8080])) = '127.0.0.1:8443:443');
  Assert(PortsText(RemovePorts(Ports, [8443, 8080])) = '-');
  AssertRaises<EPuyvisor>(
    procedure
    begin
      AddPorts(Ports, [ParsePublishedPort('0.0.0.0:8080:81')]);
    end
  );
  AssertRaises<EPuyvisor>(
    procedure
    begin
      RemovePorts(Ports, [80]);
    end
  );
end;

end.

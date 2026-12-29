// The ports of a guest that can be reached through a port of the host
unit Puyvisor.Ports;

interface

type
  TPublishedPort = record
    // An IPv4 address of the host, never empty
    HostAddress: string;
    HostPort: Integer;
    GuestPort: Integer;
    function ToString: string;
  end;

// Reads `[ADDRESS:]HOST:GUEST`. Without an address only the host itself can connect
function ParsePublishedPort(const Text: string): TPublishedPort;
function ParsePublishedPorts(const Texts: TArray<string>): TArray<TPublishedPort>;
function ParsePortNumber(const Text: string): Integer;

// Raises when Added has a port of the host that is taken already
function AddPorts(const Ports, Added: TArray<TPublishedPort>): TArray<TPublishedPort>;
// Raises when a port of the host is not in Ports
function RemovePorts(
  const Ports: TArray<TPublishedPort>;
  const HostPorts: TArray<Integer>
): TArray<TPublishedPort>;
function HasHostPort(const Ports: TArray<TPublishedPort>; HostPort: Integer): Boolean;
// `-` for none
function PortsText(const Ports: TArray<TPublishedPort>): string;

implementation

uses
  Puy.Net.Sockets,
  Puyvisor.Common,
  System.RegularExpressions,
  System.SysUtils;

function TPublishedPort.ToString: string;
begin
  Result := Format('%s:%d:%d', [HostAddress, HostPort, GuestPort]);
end;

function ParsePortNumber(const Text: string): Integer;
begin
  // TryStrToInt takes `$50` and ` 80`, too
  if not TRegEx.IsMatch(Text, '^[0-9]{1,5}\z') or not TryStrToInt(Text, Result) or (Result < 1) or
      (Result > 65535) then
    raise EPuyvisor.Create('`' + Text + '` is not a port: use 1 to 65535');
end;

function ParsePublishedPort(const Text: string): TPublishedPort;
begin
  Result := Default(TPublishedPort);
  var Parts := Text.Split([':']);
  var Address := TIPAddress.Loopback;
  if Length(Parts) = 3 then
  begin
    // The network of the guest has no IPv6
    if not TIPAddress.TryParse(Parts[0], Address) or (Length(Address.GetBytes) <> 4) then
      raise EPuyvisor.Create('`' + Parts[0] + '` is not an IPv4 address');
  end
  else if Length(Parts) <> 2 then
    raise EPuyvisor.Create('`' + Text + '` is not a port to publish: use [ADDRESS:]HOST:GUEST');
  Result.HostAddress := Address.ToString;
  Result.HostPort := ParsePortNumber(Parts[High(Parts) - 1]);
  Result.GuestPort := ParsePortNumber(Parts[High(Parts)]);
end;

function ParsePublishedPorts(const Texts: TArray<string>): TArray<TPublishedPort>;
begin
  Result := nil;
  for var Text in Texts do
    Result := AddPorts(Result, [ParsePublishedPort(Text)]);
end;

function HasHostPort(const Ports: TArray<TPublishedPort>; HostPort: Integer): Boolean;
begin
  for var Port in Ports do
    if Port.HostPort = HostPort then
      Exit(True);
  Result := False;
end;

function AddPorts(const Ports, Added: TArray<TPublishedPort>): TArray<TPublishedPort>;
begin
  Result := Ports;
  for var Port in Added do
  begin
    if HasHostPort(Result, Port.HostPort) then
      raise EPuyvisor.Create(Format('port %d of the host is published twice', [Port.HostPort]));
    Result := Result + [Port];
  end;
end;

function RemovePorts(
  const Ports: TArray<TPublishedPort>;
  const HostPorts: TArray<Integer>
): TArray<TPublishedPort>;
begin
  Result := Ports;
  for var HostPort in HostPorts do
  begin
    if not HasHostPort(Result, HostPort) then
      raise EPuyvisor.Create(Format('port %d of the host is not published', [HostPort]));
    var Rest: TArray<TPublishedPort> := nil;
    for var Port in Result do
      if Port.HostPort <> HostPort then
        Rest := Rest + [Port];
    Result := Rest;
  end;
end;

function PortsText(const Ports: TArray<TPublishedPort>): string;
begin
  Result := '';
  for var Port in Ports do
    Result := Result + IfThen(Result = '', '', ', ') + Port.ToString;
  if Result = '' then
    Result := '-';
end;

end.

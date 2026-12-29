// The ports of the host that lead to those of a guest
unit Puyvisor.Forwards;

interface

uses
  Puy.Tasks,
  Puyvisor.Platform,
  Puyvisor.Ports;

type
  // Makes the hypervisor forward a port. Empty when it does, else what it says
  TAddForward = reference to function(const Port: TPublishedPort): string;
  TRemoveForward = reference to procedure(const Port: TPublishedPort);

  // The forwards that a running VM gets on demand
  TForwards = class(TRefObject)
  private
    FPublished: TArray<TPublishedPort>;
    FAdd: TAddForward;
    FRemove: TRemoveForward;
    // The oldest first
    FForwards: TArray<TPublishedPort>;
    FMutex: TMutex;
  public
    constructor Create(
      const APublished: TArray<TPublishedPort>;
      const AAdd: TAddForward;
      const ARemove: TRemoveForward
    );
    // As IMachine.Forward
    function Forward(GuestPort: Integer): TEndpoint;
  end;

// Empty when a program can listen there, else why not
function PortProblem(const Address: string; Port: Integer): string;
// One of 127.0.0.1 that no published port needs
function AnyFreePort(const Ports: TArray<TPublishedPort>): Integer;
// Raises when a port to publish is taken
procedure CheckPublishedPorts(const Ports: TArray<TPublishedPort>);
// Preferred if it is free
function ChooseSshPort(Preferred: Integer; const Ports: TArray<TPublishedPort>): Integer;

implementation

uses
  Puy.Net.Sockets,
  Puyvisor.Common,
  System.SysUtils;

const
  // A web page can make a browser ask for any number of ports
  MaxForwards = 64;

function PortProblem(const Address: string; Port: Integer): string;
begin
  try
    TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Parse(Address), Word(Port))).Close;
    Result := '';
  except
    on E: ESocketError do
      Result := E.Message;
  end;
end;

function AnyFreePort(const Ports: TArray<TPublishedPort>): Integer;
begin
  repeat
    var Listener := TTcpListener.Listen(TIPEndPoint.Create(TIPAddress.Loopback, 0));
    Result := Listener.LocalEndPoint.Port;
    Listener.Close;
  until not HasHostPort(Ports, Result);
end;

procedure CheckPublishedPorts(const Ports: TArray<TPublishedPort>);
begin
  for var Port in Ports do
  begin
    var Problem := PortProblem(Port.HostAddress, Port.HostPort);
    if Problem <> '' then
      raise EPuyvisor.Create(Format('cannot publish %s: %s', [Port.ToString, Problem]));
  end;
end;

function ChooseSshPort(Preferred: Integer; const Ports: TArray<TPublishedPort>): Integer;
begin
  if (Preferred > 0) and not HasHostPort(Ports, Preferred) and
      (PortProblem('127.0.0.1', Preferred) = '') then
    Result := Preferred
  else
    Result := AnyFreePort(Ports);
end;

constructor TForwards.Create(
  const APublished: TArray<TPublishedPort>;
  const AAdd: TAddForward;
  const ARemove: TRemoveForward
);
begin
  FPublished := APublished;
  FAdd := AAdd;
  FRemove := ARemove;
  FMutex := TMutex.Create;
end;

function TForwards.Forward(GuestPort: Integer): TEndpoint;
begin
  Result := Default(TEndpoint);
  Result.Host := '127.0.0.1';
  FMutex.Acquire;
  try
    for var Known in FForwards do
      if Known.GuestPort = GuestPort then
      begin
        Result.Port := Known.HostPort;
        Exit;
      end;
    if Length(FForwards) >= MaxForwards then
    begin
      // Its connections go on
      FRemove(FForwards[0]);
      FForwards := FForwards[1..];
    end;
    var Added := Default(TPublishedPort);
    Added.HostAddress := Result.Host;
    Added.GuestPort := GuestPort;
    var Problem := '';
    // Another program can take the port in between
    for var Attempt := 1 to 5 do
    begin
      Added.HostPort := AnyFreePort(FPublished);
      Problem := FAdd(Added);
      if Problem = '' then
      begin
        FForwards := FForwards + [Added];
        Result.Port := Added.HostPort;
        Exit;
      end;
    end;
    raise EPuyvisor.Create('cannot forward a port: ' + PlainText(Problem));
  finally
    FMutex.Release;
  end;
end;

end.

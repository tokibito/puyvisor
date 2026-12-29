// Passes TCP connections on
unit Puyvisor.Relay;

interface

uses
  Puy.Net.Sockets,
  Puyvisor.Platform,
  Puyvisor.Ports;

type
  // Where connections go. Raises while that is not known
  TRelayTarget = reference to function: TEndpoint;

function ConnectTo(const Endpoint: TEndpoint): TTcpClient;

// Passes on everything in both directions, until the server has said all. Returns whether it
// said anything
function Tunnel(const Client, Server: TTcpClient): Boolean;

// Listens at the port of the host from now on, for as long as the program runs. Raises
// ESocketError when it is taken. The port of the guest in Port does not count
procedure StartRelay(const Port: TPublishedPort; const Target: TRelayTarget);

implementation

uses
  Puy.Tasks,
  Puyvisor.Common,
  System.SysUtils;

const
  ConnectTimeoutMs = 10000;

function ConnectTo(const Endpoint: TEndpoint): TTcpClient;
begin
  Result := TTcpClient.Connect(
    TIPEndPoint.Create(TIPAddress.Parse(Endpoint.Host), Word(Endpoint.Port)),
    ConnectTimeoutMs
  );
  Result.NoDelay := True;
end;

// Up to the end of what Source sends
procedure Copy(const Source, Target: TTcpClient; const Each: TProc);
begin
  var Buffer: TBytes;
  SetLength(Buffer, 65536);
  while True do
  begin
    var Count := Source.Read(Buffer, 0, Length(Buffer));
    if Count = 0 then
      Exit;
    Each();
    Target.WriteBuffer(Buffer, Count);
  end;
end;

function Tunnel(const Client, Server: TTcpClient): Boolean;
begin
  var Answered := False;
  TTask.Group(
    procedure(Group: TTaskGroup)
    begin
      Group.Future(
        procedure
        begin
          try
            Copy(
              Client,
              Server,
              procedure
              begin
              end
            );
            Server.ShutdownWrite;
          except
            // Ends the other direction, too
            on E: EInOutError do
              Server.Close;
          end;
        end
      );
      try
        Copy(
          Server,
          Client,
          procedure
          begin
            Answered := True;
          end
        );
      except
        on E: EInOutError do
        begin
        end;
      end;
      // Without a server there is nobody to read what the client still sends
      Group.Cancel;
    end
  );
  Result := Answered;
end;

var
  LastProblem: string = '';

procedure Serve(const Client: TTcpClient; const Target: TRelayTarget);
begin
  try
    try
      Client.NoDelay := True;
      var Server := ConnectTo(Target());
      try
        Tunnel(Client, Server);
        Client.ShutdownWrite;
      finally
        Server.Close;
      end;
    finally
      Client.Close;
    end;
  except
    on E: ECanceledError do
      raise;
    // The client sees only that the connection ends. The guest may just not be up yet, so that
    // the same happens again and again
    on E: Exception do
      if E.Message <> LastProblem then
      begin
        LastProblem := E.Message;
        Note('cannot pass on a connection: ' + PlainText(E.Message));
      end;
  end;
end;

procedure StartRelay(const Port: TPublishedPort; const Target: TRelayTarget);
begin
  var Listener := TTcpListener.Listen(
    TIPEndPoint.Create(TIPAddress.Parse(Port.HostAddress), Word(Port.HostPort))
  );
  TTask.Detached(
    procedure
    begin
      while True do
      begin
        var Client := Listener.Accept;
        TTask.Detached(
          procedure
          begin
            Serve(Client, Target);
          end
        );
      end;
    end
  );
end;

end.

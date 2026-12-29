// Passes TCP connections on
unit Puyvisor.Relay;

interface

uses
  Puy.IO,
  Puy.Net.Sockets,
  Puy.Process,
  Puyvisor.Platform,
  Puyvisor.Ports;

type
  // Where connections go. Raises while that is not known
  TRelayTarget = reference to function: TEndpoint;

  // A connection to a server in a guest
  TServerConnection = class(TRefObject)
  private
    // One of them is nil
    FSocket: TTcpClient;
    FProcess: TChildProcess;
    function GetSource: TIOStream;
    function GetTarget: TIOStream;
  public
    constructor Create(const Endpoint: TEndpoint);
    // The server sees that nothing more comes
    procedure EndTarget;
    procedure Close;
    property Source: TIOStream read GetSource;
    property Target: TIOStream read GetTarget;
  end;

// Passes on everything in both directions, until the server has said all. Returns whether it
// said anything
function Tunnel(const Client: TTcpClient; const Server: TServerConnection): Boolean;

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

constructor TServerConnection.Create(const Endpoint: TEndpoint);
begin
  try
    FSocket := TTcpClient.Connect(
      TIPEndPoint.Create(TIPAddress.Parse(Endpoint.Host), Word(Endpoint.Port)),
      ConnectTimeoutMs
    );
    FSocket.NoDelay := True;
  except
    on E: ESocketError do
    begin
      // macOS 15 lets a program reach the VMs only when the user has allowed it, and tells it
      // that the host is unreachable. Its own programs always may
      if not OnMacOS or not E.Message.Contains('unreachable') then
        raise;
      FProcess := TCommand.Create('/usr/bin/nc')
          .Args(['-n', '-G', '10', Endpoint.Host, Endpoint.Port.ToString])
          .Stdin(TStdio.Pipe)
          .Stdout(TStdio.Pipe)
          .Stderr(TStdio.Null)
          .KillOnParentExit
          .Spawn;
    end;
  end;
end;

function TServerConnection.GetSource: TIOStream;
begin
  if FSocket <> nil then
    Result := FSocket
  else
    Result := FProcess.Stdout;
end;

function TServerConnection.GetTarget: TIOStream;
begin
  if FSocket <> nil then
    Result := FSocket
  else
    Result := FProcess.Stdin;
end;

procedure TServerConnection.EndTarget;
begin
  if FSocket <> nil then
    FSocket.ShutdownWrite
  else
    FProcess.Stdin.Close;
end;

procedure TServerConnection.Close;
begin
  if FSocket <> nil then
    FSocket.Close
  else
    FProcess.Kill;
end;

// Up to the end of what Source sends
procedure Copy(const Source, Target: TIOStream; const Each: TProc);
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

function Tunnel(const Client: TTcpClient; const Server: TServerConnection): Boolean;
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
              Server.Target,
              procedure
              begin
              end
            );
            Server.EndTarget;
          except
            // Ends the other direction, too
            on E: EInOutError do
              Server.Close;
          end;
        end
      );
      try
        Copy(
          Server.Source,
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
      var Server := TServerConnection.Create(Target());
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

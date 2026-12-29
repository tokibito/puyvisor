// The way from a browser to the web servers in the guests: `http://NAME.localhost:8000/`.
// Browsers take every name that ends in `.localhost` for this computer
unit Puyvisor.Proxy;

interface

uses
  Puy.Net.Sockets,
  Puyvisor.Report;

type
  // What a host name means
  TProxyRoute = record
    // Empty for the page about the proxy itself
    VmName: string;
    GuestPort: Integer;
  end;

// Host is the header of a request, such as `3000.web.localhost:8000`. DefaultPort is for a name
// without a port of the guest. False for the names of others
function TryParseRoute(const Host: string; DefaultPort: Integer; out Route: TProxyRoute): Boolean;

// The value of `Host` in the head of a request, empty when there is none
function HostOfRequest(const Head: string): string;

// Serves one connection after the other, and lets FindProxy know. Raises when another proxy runs
procedure RunProxy(const Listener: TTcpListener; DefaultPort: Integer);
function FindProxy: TProxyState;

implementation

uses
  Puy.Json,
  Puy.Paths,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Platform,
  Puyvisor.Vms,
  System.IOUtils,
  System.RegularExpressions,
  System.SysUtils;

const
  MaxHead = 65536;
  HeadTimeoutMs = 30000;
  ConnectTimeoutMs = 10000;

function TryParseRoute(const Host: string; DefaultPort: Integer; out Route: TProxyRoute): Boolean;
begin
  Route := Default(TProxyRoute);
  var Name := TRegEx.Replace(Host.ToLower, '\.?(:[0-9]*)?\z', '');
  if (Name = 'localhost') or (Name = '127.0.0.1') then
    Exit(True);
  var Match := TRegEx.Match(Name, '^(?:([0-9]{1,5})\.)?([a-z][a-z0-9-]*)\.localhost\z');
  if not Match.Success then
    Exit(False);
  Route.VmName := Match.Groups[2].Value;
  Route.GuestPort := DefaultPort;
  if Match.Groups[1].Value <> '' then
    Route.GuestPort := StrToInt(Match.Groups[1].Value);
  Result := (Route.GuestPort >= 1) and (Route.GuestPort <= 65535);
end;

function HostOfRequest(const Head: string): string;
begin
  Result := '';
  for var Line in Head.Split([#13#10]) do
    if Line.ToLower.StartsWith('host:') then
      Exit(Line.Substring(5).Trim);
end;

procedure Respond(const Client: TTcpClient; const Status, Kind, Body: string);
begin
  Client.WriteText(
    Format(
      'HTTP/1.1 %s'#13#10'Content-Type: %s; charset=utf-8'#13#10'Content-Length: %d'#13#10 +
          'Cache-Control: no-store'#13#10'Connection: close'#13#10#13#10'%s',
      [Status, Kind, Length(TEncoding.UTF8.GetBytes(Body)), Body]
    ),
    TEncoding.UTF8
  );
  Client.ShutdownWrite;
end;

procedure RespondText(const Client: TTcpClient; const Status, Text: string);
begin
  Respond(Client, Status, 'text/plain', 'puyvisor: ' + Text + #10);
end;

// The VMs with links. Their names need no escapes
procedure RespondIndex(const Client: TTcpClient; ProxyPort: Integer);
begin
  var Rows := '';
  for var Name in VmNames do
  begin
    var State := VmStatus(Name).State;
    var Text := Name;
    if State = TVmState.Running then
      Text := Format('<a href="http://%s.localhost:%d/">%s</a>', [Name, ProxyPort, Name]);
    Rows := Rows + Format('<li>%s (%s)</li>'#10, [Text, StateText(State)]);
  end;
  if Rows = '' then
    Rows := '<li>none</li>'#10;
  Respond(
    Client,
    '200 OK',
    'text/html',
    '<!DOCTYPE html>'#10'<title>puyvisor</title>'#10'<h1>puyvisor</h1>'#10'<ul>'#10 +
        Rows +
        '</ul>'#10 +
        Format(
          '<p>Another port of a guest: <code>http://PORT.NAME.localhost:%d/</code></p>'#10,
          [ProxyPort]
        )
  );
end;

// Reads up to the end of the head. What follows it already is in Data, too. False when the
// client goes before that or sends too much
function ReadHead(const Client: TTcpClient; out Data: TBytes; out Head: string): Boolean;
begin
  Data := nil;
  Head := '';
  var Buffer: TBytes;
  SetLength(Buffer, 8192);
  while Length(Data) < MaxHead do
  begin
    var Count := Client.Read(Buffer, 0, Length(Buffer));
    if Count = 0 then
      Exit(False);
    Data := Data + Buffer[0..Count - 1];
    // Any byte is a character in Latin-1, so nothing in the body can disturb this
    var Text := TEncoding.Latin1.GetString(Data);
    var Ending := Text.IndexOf(#13#10#13#10);
    if Ending >= 0 then
    begin
      Head := Text.Substring(0, Ending);
      Exit(True);
    end;
  end;
  Result := False;
end;

// Passes on everything in both directions, so that WebSockets work, too. Returns whether the
// server sent anything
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
            var Buffer: TBytes;
            SetLength(Buffer, 65536);
            while True do
            begin
              var Count := Client.Read(Buffer, 0, Length(Buffer));
              if Count = 0 then
                Break;
              Server.WriteBuffer(Buffer, Count);
            end;
            Server.ShutdownWrite;
          except
            // Ends the other direction, too
            on E: EInOutError do
              Server.Close;
          end;
        end
      );
      try
        var Buffer: TBytes;
        SetLength(Buffer, 65536);
        while True do
        begin
          var Count := Server.Read(Buffer, 0, Length(Buffer));
          if Count = 0 then
            Break;
          Answered := True;
          Client.WriteBuffer(Buffer, Count);
        end;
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

procedure ServeVm(
  const Client: TTcpClient;
  const Route: TProxyRoute;
  const Received: TBytes
);
begin
  var Endpoint: TEndpoint;
  try
    LoadVm(Route.VmName);
  except
    on E: EPuyvisor do
    begin
      RespondText(Client, '404 Not Found', E.Message);
      Exit;
    end;
  end;
  var State := VmStatus(Route.VmName).State;
  if State = TVmState.Stopped then
  begin
    RespondText(
      Client,
      '503 Service Unavailable',
      Format('%s is stopped; start it with `puyvisor start %s`', [Route.VmName, Route.VmName])
    );
    Exit;
  end;
  try
    Endpoint := ForwardPort(Route.VmName, Route.GuestPort);
  except
    on E: Exception do
    begin
      if E is ECanceledError then
        raise;
      RespondText(Client, '503 Service Unavailable', E.Message);
      Exit;
    end;
  end;
  var Answered := False;
  try
    var Server := TTcpClient.Connect(
      TIPEndPoint.Create(TIPAddress.Parse(Endpoint.Host), Endpoint.Port),
      ConnectTimeoutMs
    );
    try
      Client.NoDelay := True;
      Server.NoDelay := True;
      Server.WriteBuffer(Received, Length(Received));
      Answered := Tunnel(Client, Server);
    finally
      Server.Close;
    end;
  except
    on E: EInOutError do
      Answered := False;
    on E: ETimeoutError do
      Answered := False;
  end;
  if Answered then
    Client.ShutdownWrite
  else
    RespondText(
      Client,
      '502 Bad Gateway',
      Format(
        'nothing answers at port %d of %s; a server there has to listen on 0.0.0.0, ' +
            'not only on 127.0.0.1',
        [Route.GuestPort, Route.VmName]
      )
    );
end;

procedure ServeClient(const Client: TTcpClient; ProxyPort, DefaultPort: Integer);
begin
  var Received: TBytes;
  var Head: string;
  Client.ReadTimeout := HeadTimeoutMs;
  if not ReadHead(Client, Received, Head) then
    Exit;
  // A WebSocket may be silent for long
  Client.ReadTimeout := -1;
  var Route: TProxyRoute;
  // A browser uses a connection for one host only, so the first request decides for all
  if not TryParseRoute(HostOfRequest(Head), DefaultPort, Route) then
    RespondText(
      Client,
      '404 Not Found',
      'use http://NAME.localhost/ or http://PORT.NAME.localhost/ with the port of this proxy'
    )
  else if Route.VmName = '' then
    RespondIndex(Client, ProxyPort)
  else
    ServeVm(Client, Route, Received);
end;

procedure ServeProxy(const Listener: TTcpListener; DefaultPort: Integer);
begin
  var ProxyPort: Integer := Listener.LocalEndPoint.Port;
  while True do
  begin
    var Client := Listener.Accept;
    TTask.Detached(
      procedure
      begin
        try
          try
            ServeClient(Client, ProxyPort, DefaultPort);
          finally
            Client.Close;
          end;
        except
          on E: ECanceledError do
            raise;
          on E: EInOutError do
          begin
            // The client is gone
          end;
          on E: ETimeoutError do
          begin
          end;
          // One request must not end the proxy
          on E: Exception do
            Note('proxy: ' + PlainText(E.Message));
        end;
      end
    );
  end;
end;

function ProxyLockPath: string;
begin
  EnsurePrivateDirectory(LocksDirectory);
  Result := TPath.Combine(LocksDirectory, 'proxy.lock');
end;

// It stays after the end of the proxy; the lock tells whether it counts
function ProxyStatePath: string;
begin
  Result := TPath.Combine(DataDirectory, 'proxy.json');
end;

function FindProxy: TProxyState;
begin
  Result := Default(TProxyState);
  var Lock: TFileLock;
  if TFileLock.TryAcquireShared(ProxyLockPath, Lock) then
    Lock.Release
  else if TFile.Exists(ProxyStatePath) then
    Result := TJson.Deserialize<TProxyState>(TFile.ReadAllText(ProxyStatePath));
end;

procedure RunProxy(const Listener: TTcpListener; DefaultPort: Integer);
begin
  // FindProxy takes it for a moment, so one try is not enough
  var Lock: TFileLock;
  var Tries := 0;
  while not TFileLock.TryAcquire(ProxyLockPath, Lock) do
  begin
    Inc(Tries);
    if Tries > 20 then
      raise EPuyvisor.Create('another proxy runs already');
    Sleep(50);
  end;
  try
    var State := Default(TProxyState);
    State.Running := True;
    State.Port := Listener.LocalEndPoint.Port;
    State.GuestPort := DefaultPort;
    WriteFileAtomic(ProxyStatePath, TJson.Serialize<TProxyState>(State));
    ServeProxy(Listener, DefaultPort);
  finally
    Lock.Release;
  end;
end;

end.

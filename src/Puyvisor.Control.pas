// The conversation between the commands and the process that holds a VM: one JSON object on a
// line each way, over a UNIX socket in the directory of the VM
unit Puyvisor.Control;

interface

uses
  Puy.Net.Sockets,
  Puyvisor.Ports,
  System.SysUtils;

type
  TControlRequest = record
    // `status`, `stop`, `kill` or `forward`
    Command: string;
    // For `forward`: the port of the guest
    Port: Integer;
  end;

  TControlReply = record
    Ok: Boolean;
    Error: string;
    // `running` or `stopping`
    State: string;
    Pid: Integer;
    SshHost: string;
    SshPort: Integer;
    Ports: TArray<TPublishedPort>;
    // For `forward`
    ForwardHost: string;
    ForwardPort: Integer;
    StartedAt: string;
  end;

  TControlHandler = reference to function(const Request: TControlRequest): TControlReply;

// Raises ESocketError when nobody listens
function AskHolder(const SocketPath, Command: string; Port: Integer = 0): TControlReply;

// Answers one connection after the other until the listener is closed
procedure ServeControl(const Listener: TUnixListener; const Handler: TControlHandler);

implementation

uses
  Puy.Json,
  Puy.Tasks,
  Puyvisor.Common,
  System.Classes;

const
  TimeoutMs = 10000;

procedure SendLine(const Client: TUnixClient; const Line: string);
begin
  Client.WriteText(Line + #10, TEncoding.UTF8);
end;

function AskHolder(const SocketPath, Command: string; Port: Integer): TControlReply;
begin
  var Client := TUnixClient.Connect(SocketPath, TimeoutMs);
  try
    Client.ReadTimeout := TimeoutMs;
    Client.WriteTimeout := TimeoutMs;
    var Request := Default(TControlRequest);
    Request.Command := Command;
    Request.Port := Port;
    SendLine(Client, TJson.Serialize<TControlRequest>(Request));
    var Line := TStreamReader.Create(Client).ReadLine;
    // It ended between the connection and the answer
    if Line = '' then
      raise ESocketError.Create('the VM has just ended');
    Result := TJson.Deserialize<TControlReply>(Line);
  finally
    Client.Close;
  end;
end;

procedure Answer(const Client: TUnixClient; const Handler: TControlHandler);
begin
  try
    Client.ReadTimeout := TimeoutMs;
    Client.WriteTimeout := TimeoutMs;
    var Line := TStreamReader.Create(Client).ReadLine;
    if Line = '' then
      Exit;
    var Reply := Default(TControlReply);
    try
      Reply := Handler(TJson.Deserialize<TControlRequest>(Line));
    except
      on E: Exception do
        Reply.Error := E.Message;
    end;
    SendLine(Client, TJson.Serialize<TControlReply>(Reply));
  finally
    Client.Close;
  end;
end;

procedure ServeControl(const Listener: TUnixListener; const Handler: TControlHandler);
begin
  while True do
  begin
    var Client := Listener.Accept;
    // A client that sends nothing must not keep the others waiting
    TTask.Detached(
      procedure
      begin
        try
          Answer(Client, Handler);
        except
          on E: EInOutError do
            Note('control connection: ' + E.Message);
          on E: ETimeoutError do
            Note('control connection: ' + E.Message);
        end;
      end
    );
  end;
end;

end.

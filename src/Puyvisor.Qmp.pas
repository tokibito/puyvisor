// Commands to a running QEMU
unit Puyvisor.Qmp;

interface

// Sends one command, on a connection of its own, and waits for the answer
procedure QmpExecute(const SocketPath, Command: string);
// The same for a command of the human monitor, which some things need. Returns its text
function QmpMonitor(const SocketPath, CommandLine: string): string;

implementation

uses
  Puy.Net.Sockets,
  Puyvisor.Common,
  System.Classes,
  System.JSON,
  System.SysUtils;

const
  TimeoutMs = 5000;

// Events come between the answers
function WaitForReturn(const Reader: TStreamReader; const Command: string): TJSONValue;
begin
  Result := nil;
  while True do
  begin
    var Line := Reader.ReadLine;
    if Line = '' then
      raise EPuyvisor.Create('QEMU closed the connection during ' + Command);
    var Answer := TJSONValue.Parse(Line);
    Result := Answer.FindValue('return');
    if Result <> nil then
      Exit;
    var Description: string;
    if Answer.TryGetValue<string>('error.desc', Description) then
      raise EPuyvisor.Create(Format('QEMU refused %s: %s', [Command, Description]));
  end;
end;

function Send(const SocketPath: string; const Request: TJSONObject): TJSONValue;
begin
  var Client := TUnixClient.Connect(SocketPath, TimeoutMs);
  try
    Client.ReadTimeout := TimeoutMs;
    Client.WriteTimeout := TimeoutMs;
    var Reader := TStreamReader.Create(Client);
    var Greeting := Reader.ReadLine;
    if (Greeting = '') or (TJSONValue.Parse(Greeting).FindValue('QMP') = nil) then
      raise EPuyvisor.Create('this is not QMP: ' + SocketPath);
    Result := nil;
    for var Item in [TJSONObject.Create.AddPair('execute', 'qmp_capabilities'), Request] do
    begin
      Client.WriteText(Item.ToJSON + #10, TEncoding.UTF8);
      Result := WaitForReturn(Reader, Item.GetValue<string>('execute'));
    end;
  finally
    Client.Close;
  end;
end;

procedure QmpExecute(const SocketPath, Command: string);
begin
  Send(SocketPath, TJSONObject.Create.AddPair('execute', Command));
end;

function QmpMonitor(const SocketPath, CommandLine: string): string;
begin
  var Arguments := TJSONObject.Create.AddPair('command-line', CommandLine);
  Result := Send(
    SocketPath,
    TJSONObject.Create
        .AddPair('execute', 'human-monitor-command')
        .AddPair('arguments', Arguments)
  ).Value.Trim;
end;

end.

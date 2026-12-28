// Commands to a running QEMU
unit Puyvisor.Qmp;

interface

// Sends one command, on a connection of its own, and waits for the answer
procedure QmpExecute(const SocketPath, Command: string);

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
procedure WaitForReturn(const Reader: TStreamReader; const Command: string);
begin
  while True do
  begin
    var Line := Reader.ReadLine;
    if Line = '' then
      raise EPuyvisor.Create('QEMU closed the connection during ' + Command);
    var Answer := TJSONValue.Parse(Line);
    if Answer.FindValue('return') <> nil then
      Exit;
    var Description: string;
    if Answer.TryGetValue<string>('error.desc', Description) then
      raise EPuyvisor.Create(Format('QEMU refused %s: %s', [Command, Description]));
  end;
end;

procedure QmpExecute(const SocketPath, Command: string);
begin
  var Client := TUnixClient.Connect(SocketPath, TimeoutMs);
  try
    Client.ReadTimeout := TimeoutMs;
    Client.WriteTimeout := TimeoutMs;
    var Reader := TStreamReader.Create(Client);
    var Greeting := Reader.ReadLine;
    if (Greeting = '') or (TJSONValue.Parse(Greeting).FindValue('QMP') = nil) then
      raise EPuyvisor.Create('this is not QMP: ' + SocketPath);
    for var Name in ['qmp_capabilities', Command] do
    begin
      Client.WriteText(TJSONObject.Create.AddPair('execute', Name).ToJSON + #10, TEncoding.UTF8);
      WaitForReturn(Reader, Name);
    end;
  finally
    Client.Close;
  end;
end;

end.

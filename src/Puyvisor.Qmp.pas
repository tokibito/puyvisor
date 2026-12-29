// Commands to a running QEMU
unit Puyvisor.Qmp;

interface

uses
  Puy.IO,
  Puy.Tasks,
  Puyvisor.Ports,
  System.Classes,
  System.JSON;

type
  // A conversation with one QEMU. Its commands may come from several tasks
  TQmpSession = class(TRefObject)
  private
    FReader: TStreamReader;
    FWriter: TIOStream;
    FMutex: TMutex;
    function Send(const Request: TJSONObject): TJSONValue;
  public
    // Waits for the greeting of QEMU
    constructor Create(const Source, Target: TIOStream);
    procedure Execute(const Command: string);
    // A command of the human monitor, which some things need. Returns its text
    function Monitor(const CommandLine: string): string;
    // On 127.0.0.1, for the network `net`. Empty when it works, else what QEMU says
    function AddForward(const Port: TPublishedPort): string;
    procedure RemoveForward(const Port: TPublishedPort);
  end;

  TQmpWork = reference to procedure(const Session: TQmpSession);

// Connects for as long as Work takes
procedure WithQmp(const SocketPath: string; const Work: TQmpWork);

implementation

uses
  Puy.Net.Sockets,
  Puyvisor.Common,
  System.SysUtils;

const
  TimeoutMs = 5000;

constructor TQmpSession.Create(const Source, Target: TIOStream);
begin
  FReader := TStreamReader.Create(Source);
  FWriter := Target;
  FMutex := TMutex.Create;
  var Greeting := FReader.ReadLine;
  if (Greeting = '') or (TJSONValue.Parse(Greeting).FindValue('QMP') = nil) then
    raise EPuyvisor.Create('this is not QMP');
  Execute('qmp_capabilities');
end;

function TQmpSession.Send(const Request: TJSONObject): TJSONValue;
begin
  var Command := Request.GetValue<string>('execute');
  FMutex.Acquire;
  try
    Result := TTask.WithTimeout<TJSONValue>(
      TimeoutMs,
      function: TJSONValue
      begin
        FWriter.WriteText(Request.ToJSON + #10, TEncoding.UTF8);
        Result := nil;
        // Events come between the answers
        while Result = nil do
        begin
          var Line := FReader.ReadLine;
          if Line = '' then
            raise EPuyvisor.Create('QEMU closed the connection during ' + Command);
          var Answer := TJSONValue.Parse(Line);
          Result := Answer.FindValue('return');
          var Description: string;
          if (Result = nil) and Answer.TryGetValue<string>('error.desc', Description) then
            raise EPuyvisor.Create(Format('QEMU refused %s: %s', [Command, Description]));
        end;
      end
    );
  finally
    FMutex.Release;
  end;
end;

procedure TQmpSession.Execute(const Command: string);
begin
  Send(TJSONObject.Create.AddPair('execute', Command));
end;

function TQmpSession.Monitor(const CommandLine: string): string;
begin
  Result := Send(
    TJSONObject.Create
        .AddPair('execute', 'human-monitor-command')
        .AddPair('arguments', TJSONObject.Create.AddPair('command-line', CommandLine))
  ).Value.Trim;
end;

function TQmpSession.AddForward(const Port: TPublishedPort): string;
begin
  Result := Monitor(
    Format('hostfwd_add net tcp:127.0.0.1:%d-:%d', [Port.HostPort, Port.GuestPort])
  );
end;

procedure TQmpSession.RemoveForward(const Port: TPublishedPort);
begin
  Monitor(Format('hostfwd_remove net tcp:127.0.0.1:%d', [Port.HostPort]));
end;

procedure WithQmp(const SocketPath: string; const Work: TQmpWork);
begin
  var Client := TUnixClient.Connect(SocketPath, TimeoutMs);
  try
    Client.ReadTimeout := TimeoutMs;
    Client.WriteTimeout := TimeoutMs;
    Work(TQmpSession.Create(Client, Client));
  finally
    Client.Close;
  end;
end;

end.

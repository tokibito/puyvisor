// The state of everything for a program or an AI to read: `puyvisor status --json`
unit Puyvisor.Report;

interface

uses
  System.JSON;

type
  // A TCP port that a program in a guest listens on
  TListener = record
    Port: Integer;
    // Empty when it is not known
    ProgramName: string;
    // Whether anything outside the guest can get there
    Reachable: Boolean;
  end;

  TProxyState = record
    Running: Boolean;
    Port: Integer;
    // The port of the guests for names without one
    GuestPort: Integer;
  end;

// Reads the output of `ss -Hltnp`, without SSH and the resolver of systemd. Sorted by the port
function ParseListeners(const Text: string): TArray<TListener>;
// Where a browser finds a port of a guest through the proxy
function ProxyUrl(const VmName: string; GuestPort: Integer; const Proxy: TProxyState): string;
function ReportVms(const Names: TArray<string>; const Proxy: TProxyState): TJSONArray;
function ReportProxy(const Proxy: TProxyState): TJSONObject;

implementation

uses
  Puy.Process,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Guest,
  Puyvisor.Ssh,
  Puyvisor.Vms,
  System.RegularExpressions,
  System.SysUtils;

const
  AskTimeoutMs = 15000;

function ParseListeners(const Text: string): TArray<TListener>;
begin
  Result := nil;
  for var Line in Text.Split([#10]) do
  begin
    // LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:* users:(("puybox",pid=1,fd=3))
    var Match := TRegEx.Match(
      Line,
      '^LISTEN\s+\d+\s+\d+\s+(\S+):(\d+)\s+\S+(?:\s+users:\(\("([^"]*)")?'
    );
    if not Match.Success then
      Continue;
    var Address := Match.Groups[1].Value;
    var Found := Default(TListener);
    Found.Port := StrToInt(Match.Groups[2].Value);
    Found.ProgramName := PlainText(Match.Groups[3].Value);
    Found.Reachable := not Address.StartsWith('127.') and (Address <> '[::1]');
    if (Found.Port = 22) or Address.StartsWith('127.0.0.5') then
      Continue;
    // One line for IPv4 and one for IPv6 are one port. The ports before this one are sorted
    var Place := 0;
    while (Place < Length(Result)) and (Result[Place].Port < Found.Port) do
      Inc(Place);
    if (Place < Length(Result)) and (Result[Place].Port = Found.Port) then
      Result[Place].Reachable := Result[Place].Reachable or Found.Reachable
    else
      Result := Result[0..Place - 1] + [Found] + Result[Place..];
  end;
end;

function ProxyUrl(const VmName: string; GuestPort: Integer; const Proxy: TProxyState): string;
begin
  Result := Format('%s.localhost:%d/', [VmName, Proxy.Port]);
  if GuestPort <> Proxy.GuestPort then
    Result := GuestPort.ToString + '.' + Result;
  Result := 'http://' + Result;
end;

function ReportProxy(const Proxy: TProxyState): TJSONObject;
begin
  Result := TJSONObject.Create.AddPair('running', Proxy.Running);
  if Proxy.Running then
    Result
        .AddPair('port', Int64(Proxy.Port))
        .AddPair('url', Format('http://localhost:%d/', [Proxy.Port]));
end;

// Raises when the guest does not answer
function AskListeners(const Name: string): TArray<TListener>;
begin
  // Only root sees the programs of others
  var Command := GuestCommand(Name, 'sudo -n ss -Hltnp').Stdin(TStdio.Null);
  var Output := TTask.WithTimeout<TProcessOutput>(
    AskTimeoutMs,
    function: TProcessOutput
    begin
      Result := Command.Output(False);
    end
  );
  if not Output.Status.Success then
    raise EPuyvisor.Create(PlainText(Output.StderrText).Trim);
  Result := ParseListeners(Output.StdoutText);
end;

procedure AddListeners(const Vm: TJSONObject; const Name: string; const Proxy: TProxyState);
begin
  try
    var Items := TJSONArray.Create;
    for var Listener in AskListeners(Name) do
    begin
      var Item := TJSONObject.Create
          .AddPair('port', Int64(Listener.Port))
          .AddPair('program', Listener.ProgramName)
          .AddPair('reachable', Listener.Reachable);
      if Proxy.Running and Listener.Reachable then
        Item.AddPair('url', ProxyUrl(Name, Listener.Port, Proxy));
      Items.Add(Item);
    end;
    Vm.AddPair('listening', Items);
  except
    on E: ECanceledError do
      raise;
    on E: ETimeoutError do
      Vm.AddPair('guestProblem', 'the guest does not answer');
    on E: Exception do
      Vm.AddPair('guestProblem', PlainText(E.Message));
  end;
end;

function ReportVm(const Name: string; const Proxy: TProxyState): TJSONObject;
begin
  Result := TJSONObject.Create.AddPair('name', Name);
  try
    var Vm := LoadVm(Name);
    var Status := VmStatus(Name);
    Result
        .AddPair('state', StateText(Status.State))
        .AddPair('image', Vm.Image)
        .AddPair('cpus', Int64(Vm.Cpus))
        .AddPair('memoryMiB', Int64(Vm.MemoryMiB))
        .AddPair('diskGiB', Int64(Vm.DiskGiB))
        .AddPair('sshHost', HostAlias(Name));
    var Ports := TJSONArray.Create;
    for var Port in Vm.Ports do
      Ports.Add(
        TJSONObject.Create
            .AddPair('hostAddress', Port.HostAddress)
            .AddPair('hostPort', Int64(Port.HostPort))
            .AddPair('guestPort', Int64(Port.GuestPort))
      );
    Result.AddPair('published', Ports);
    if Status.State = TVmState.Running then
      AddListeners(Result, Name, Proxy);
  except
    on E: ECanceledError do
      raise;
    on E: Exception do
      Result.AddPair('problem', PlainText(E.Message));
  end;
end;

function ReportVms(const Names: TArray<string>; const Proxy: TProxyState): TJSONArray;
begin
  Result := TJSONArray.Create;
  for var Name in Names do
    Result.Add(ReportVm(Name, Proxy));
end;

end.

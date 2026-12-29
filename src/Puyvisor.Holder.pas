// The process that holds one VM: `puyvisor run`. The VM and this process end together
unit Puyvisor.Holder;

interface

uses
  Puy.Signals,
  Puyvisor.Platform;

// What makes the holder stop its VM, and the end of its terminal
function StopSignals: TSignalSet;
// Runs the VM until it ends. Returns the exit code
function HoldVm(const Name: string; const Platform: IPlatform): Integer;

implementation

uses
  Puy.Net.Sockets,
  Puy.OS,
  Puy.Service,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Control,
  Puyvisor.Ports,
  Puyvisor.Vms,
  System.IOUtils,
  System.SysUtils;

const
  // How often the power button is pressed: a guest that still boots does not hear it
  PressIntervalMs = 5000;
  // After this a guest that ignores the button counts as running again
  PressLimit = 24;
  // For a signal, which also comes when the host shuts down
  SignalGraceMs = 90000;

type
  THolder = class(TRefObject)
  private
    // nil while the VM starts
    FMachine: IMachine;
    FStopping: Boolean;
    FKilling: Boolean;
    FStartedAt: string;
    FPorts: TArray<TPublishedPort>;
    procedure PressButton;
  public
    constructor Create(const APorts: TArray<TPublishedPort>);
    // The VM runs. Does what was asked for in the meantime
    procedure Attach(const AMachine: IMachine);
    procedure BeginStop;
    procedure Kill;
    function Handle(const Request: TControlRequest): TControlReply;
  end;

constructor THolder.Create(const APorts: TArray<TPublishedPort>);
begin
  FPorts := APorts;
  FStartedAt := TInstant.FromUnixSeconds(TInstant.Now.ToUnixSeconds).ToString;
end;

procedure THolder.Attach(const AMachine: IMachine);
begin
  FMachine := AMachine;
  if FKilling then
    FMachine.Kill
  else if FStopping then
    PressButton;
end;

procedure THolder.Kill;
begin
  if FKilling then
    Exit;
  Note('killing');
  FKilling := True;
  if FMachine <> nil then
    FMachine.Kill;
end;

procedure THolder.BeginStop;
begin
  if FStopping then
    Exit;
  Note('stopping');
  FStopping := True;
  if FMachine <> nil then
    PressButton;
end;

procedure THolder.PressButton;
begin
  TTask.Detached(
    procedure
    begin
      for var I := 1 to PressLimit do
      begin
        if FMachine.Exited.IsDone then
          Exit;
        try
          FMachine.RequestStop;
        except
          // The VM may be ending right now
          on E: Exception do
            Note('stop request: ' + E.Message);
        end;
        Sleep(PressIntervalMs);
      end;
      Note('the guest does not stop');
      FStopping := False;
    end
  );
end;

function THolder.Handle(const Request: TControlRequest): TControlReply;
begin
  Result := Default(TControlReply);
  case Request.Command of
    'status':
    begin
    end;
    'stop': BeginStop;
    'kill': Kill;
    'forward':
    begin
      if (FMachine = nil) or FStopping or FKilling then
        raise EPuyvisor.Create('the VM is starting or stopping');
      if (Request.Port < 1) or (Request.Port > 65535) then
        raise EPuyvisor.Create('there is no such port');
      var Endpoint := FMachine.Forward(Request.Port);
      Result.ForwardHost := Endpoint.Host;
      Result.ForwardPort := Endpoint.Port;
    end;
  else
    Result.Error := 'unknown command `' + Request.Command + '`';
    Exit;
  end;
  Result.Ok := True;
  Result.Pid := Integer(GetProcessId);
  Result.StartedAt := FStartedAt;
  Result.Ports := FPorts;
  if FMachine <> nil then
  begin
    Result.SshHost := FMachine.SshEndpoint.Host;
    Result.SshPort := FMachine.SshEndpoint.Port;
  end;
  if FStopping or FKilling then
    Result.State := 'stopping'
  else if FMachine = nil then
    Result.State := 'starting'
  else
    Result.State := 'running';
end;

// The console of the last run stays beside that of this one
procedure RotateConsole(const Path: string);
begin
  if TFile.Exists(Path) then
    RenameFile(Path, Path + '.1');
  CreatePrivateFile(Path).Close;
end;

function MakeSpec(const Vm: TVmConfig): TMachineSpec;
begin
  Result := Default(TMachineSpec);
  Result.Name := Vm.Name;
  Result.Arch := Vm.Arch;
  Result.Cpus := Vm.Cpus;
  Result.MemoryMiB := Vm.MemoryMiB;
  Result.Directory := VmDirectory(Vm.Name);
  Result.DiskPath := VmFile(Vm.Name, 'disk.img');
  Result.SeedPath := VmFile(Vm.Name, 'seed.iso');
  Result.ConsolePath := VmFile(Vm.Name, 'console.log');
  Result.PreferredSshPort := Vm.SshPort;
  Result.Ports := Vm.Ports;
end;

function StopSignals: TSignalSet;
begin
  Result := [TSignal.sigHup, TSignal.sigInt, TSignal.sigTerm];
end;

function HoldVm(const Name: string; const Platform: IPlatform): Integer;
begin
  // The terminal that started the VM may close
  var Signals := TSignals.Watch(StopSignals);
  var Vm := LoadVm(Name);
  var Lock := LockVm(Name);
  try
    // Again, as somebody may have deleted it before
    Vm := LoadVm(Name);
    RecordHolder(Name);
    var SocketPath := VmFile(Name, 'control.sock');
    DeleteIfExists(SocketPath);
    var Holder := THolder.Create(Vm.Ports);
    // Before the VM, so that one that hangs at its start can be stopped, too
    var Listener := TUnixListener.Listen(SocketPath);
    if not OnWindows then
      TFile.SetPermissions(SocketPath, OwnerOnlyFile);
    var Server := TTask.Detached(
      procedure
      begin
        ServeControl(Listener, Holder.Handle);
      end
    );
    var Signaled := TTask.Detached(
      procedure
      begin
        while Signals.Receive = TSignal.sigHup do
          Note('the terminal is gone; the VM goes on');
        Holder.BeginStop;
        TService.Stopping;
        Sleep(SignalGraceMs);
        Note('the guest took too long to stop');
        Holder.Kill;
      end
    );
    RotateConsole(VmFile(Name, 'console.log'));
    var Machine := Platform.StartMachine(MakeSpec(Vm));
    if Vm.SshPort <> Machine.SshEndpoint.Port then
      SaveSshPort(Name, Machine.SshEndpoint.Port);
    Holder.Attach(Machine);
    Note(
      Format('%s runs, SSH at %s:%d', [Name, Machine.SshEndpoint.Host, Machine.SshEndpoint.Port])
    );
    TService.Ready;
    var Problem := Machine.Exited.Value;
    Signaled.Cancel;
    Server.Cancel;
    Listener.Close;
    if Problem <> '' then
      raise EPuyvisor.Create(Problem);
    Note(Name + ' ended');
    Result := 0;
  finally
    Lock.Release;
  end;
end;

end.

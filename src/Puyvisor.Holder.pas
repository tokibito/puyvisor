// The process that holds one VM: `puyvisor run`. The VM and this process end together
unit Puyvisor.Holder;

interface

uses
  Puyvisor.Platform;

// Runs the VM until it ends. Returns the exit code
function HoldVm(const Name: string; const Platform: IPlatform): Integer;

implementation

uses
  Puy.Net.Sockets,
  Puy.OS,
  Puy.Service,
  Puy.Signals,
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Control,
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
    FMachine: IMachine;
    FStopping: Boolean;
    FStartedAt: string;
  public
    constructor Create(const AMachine: IMachine);
    procedure BeginStop;
    function Handle(const Request: TControlRequest): TControlReply;
  end;

constructor THolder.Create(const AMachine: IMachine);
begin
  FMachine := AMachine;
  FStartedAt := TInstant.FromUnixSeconds(TInstant.Now.ToUnixSeconds).ToString;
end;

procedure THolder.BeginStop;
begin
  if FStopping then
    Exit;
  FStopping := True;
  Note('stopping');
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
    'kill':
    begin
      Note('killing');
      FMachine.Kill;
    end;
  else
    Result.Error := 'unknown command `' + Request.Command + '`';
    Exit;
  end;
  Result.Ok := True;
  Result.State := IfThen(FStopping, 'stopping', 'running');
  Result.Pid := Integer(GetProcessId);
  Result.SshHost := FMachine.SshEndpoint.Host;
  Result.SshPort := FMachine.SshEndpoint.Port;
  Result.StartedAt := FStartedAt;
end;

// The console of the last run stays beside that of this one
procedure RotateConsole(const Path: string);
begin
  if TFile.Exists(Path) then
    RenameFile(Path, Path + '.1');
  TFile.CreateNew(Path, OwnerOnlyFile).Close;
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
end;

function HoldVm(const Name: string; const Platform: IPlatform): Integer;
begin
  // The terminal that started the VM may close
  var Signals := TSignals.Watch([TSignal.sigHup, TSignal.sigInt, TSignal.sigTerm]);
  var Vm := LoadVm(Name);
  var Lock := LockVm(Name);
  try
    // Again, as somebody may have deleted it before
    Vm := LoadVm(Name);
    var SocketPath := VmFile(Name, 'control.sock');
    DeleteIfExists(SocketPath);
    RotateConsole(VmFile(Name, 'console.log'));
    var Machine := Platform.StartMachine(MakeSpec(Vm));
    if Vm.SshPort <> Machine.SshEndpoint.Port then
    begin
      Vm.SshPort := Machine.SshEndpoint.Port;
      SaveVm(Vm);
    end;
    var Holder := THolder.Create(Machine);
    var Listener := TUnixListener.Listen(SocketPath);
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
        Note('the guest took too long to stop; killing it');
        Machine.Kill;
      end
    );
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

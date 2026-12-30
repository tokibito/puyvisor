// Work in a running guest, over SSH
unit Puyvisor.Guest;

interface

uses
  Puy.Process;

// Commands in the guest; raises when the VM does not run
function GuestCommand(
  const Name, RemoteCommand: string;
  Interactive: Boolean = False;
  ForwardAgent: Boolean = False
): TCommand;

// Waits until the guest can be reached and cloud-init is done. Raises when it failed, or when
// the time is over
procedure WaitUntilReady(const Name: string; Seconds: Integer);

implementation

uses
  Puy.Tasks,
  Puyvisor.Common,
  Puyvisor.Ssh,
  Puyvisor.Vms,
  System.SysUtils;

const
  // ssh itself failed, not the command in the guest
  SshFailed = 255;
  // `cloud-init status`: it is done, but had to pass over something
  CloudInitDegraded = 2;

function GuestCommand(
  const Name, RemoteCommand: string;
  Interactive: Boolean = False;
  ForwardAgent: Boolean = False
): TCommand;
begin
  LoadVm(Name);
  var Status := VmStatus(Name);
  if not (Status.State in [TVmState.Running, TVmState.Stopping]) then
    raise EPuyvisor.Create(Format('the VM `%s` is %s', [Name, StateText(Status.State)]));
  Result := SshCommand(
    Name,
    VmDirectory(Name),
    Status.Ssh,
    RemoteCommand,
    Interactive,
    ForwardAgent
  );
end;

procedure WaitUntilReady(const Name: string; Seconds: Integer);
const
  Check = 'cloud-init status --wait >/dev/null 2>&1; code=$?; ' +
      '[ $code = 0 ] || cloud-init status --long; exit $code';
begin
  var Deadline := TInstant.Now.AddSeconds(Seconds);
  var LastError := '';
  while True do
  begin
    var Left := Deadline.ToUnixMillis - TInstant.Now.ToUnixMillis;
    if Left <= 0 then
      raise EPuyvisor.Create(
        Format(
          'the guest is not ready after %d seconds (%s); the VM goes on, ' +
              'see `puyvisor logs %s`',
          [Seconds, LastError, Name]
        )
      );
    var State := VmStatus(Name).State;
    if State = TVmState.Stopped then
      raise EPuyvisor.Create(
        Format('the VM ended before the guest was ready; see `puyvisor logs %s`', [Name])
      );
    if not (State in [TVmState.Running, TVmState.Stopping]) then
    begin
      LastError := 'the VM is ' + StateText(State);
      Sleep(500);
      Continue;
    end;
    try
      var Command := GuestCommand(Name, Check).Stdin(TStdio.Null);
      var Output := TTask.WithTimeout<TProcessOutput>(
        Cardinal(Left),
        function: TProcessOutput
        begin
          Result := Command.Output(False);
        end
      );
      var Text := PlainText(Output.StdoutText).Trim;
      if Output.Status.Success then
        Exit;
      if Output.Status.Code = CloudInitDegraded then
      begin
        Note('cloud-init is done, with warnings:'#10 + Text);
        Exit;
      end;
      if (Output.Status.Kind = TExitKind.Exited) and (Output.Status.Code <> SshFailed) then
        raise EPuyvisor.Create('cloud-init failed in the guest:'#10 + Text);
      LastError := PlainText(Output.StderrText).Trim;
    except
      on E: ETimeoutError do
        // What an earlier try said tells more than that the time is over
        if LastError = '' then
          LastError := 'cloud-init still runs';
    end;
    Sleep(500);
  end;
end;

end.

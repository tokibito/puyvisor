program check;

uses
  Puyvisor.Vz, Puy.Tasks, System.SysUtils;

procedure Log(const S: string);
begin
  WriteLn(S);
  Flush(Output);
end;

procedure Follow(const M: TVzMachine);
begin
  while True do
  begin
    var E := M.WaitEvent;
    if E = '' then
      Exit;
    Log('  event: ' + E);
    if (E = 'guest stopped') or E.StartsWith('error') then
      Exit;
  end;
end;

procedure Refused;
begin
  try
    var M := TVzMachine.Create('', '', '', 'efi-bad.vars', 0, 1);
    Log('no exception for 0 CPUs');
  except
    on E: EVzError do
      Log('raised ' + E.ClassName + ': ' + E.Message);
  end;
end;

// The firmware finds nothing to boot and powers the machine off by itself
procedure Efi;
begin
  Log('-- EFI, empty disk');
  var M := TVzMachine.Create('', '', 'disk.img', 'efi.vars', 2, 1024);
  M.Start;
  TTask.WithTimeout(60000, procedure begin Follow(M); end);
  Log('state ' + M.State.ToString);
end;

procedure StopGuest;
begin
  Log('-- Linux guest: start, request to stop, force stop');
  var M := TVzMachine.Create('linux-kernel', 'guest/initrd', '', '', 2, 1024);
  Log('created, state ' + M.State.ToString);
  var Ticks := 0;
  var Ticker := TTask.Detached(procedure
    begin
      while True do
      begin
        Sleep(10);
        Inc(Ticks);
      end;
    end);
  try
    TTask.WithTimeout(300, procedure begin Log('unexpected ' + M.WaitEvent); end);
  except
    on E: ETimeoutError do
      Log('giving up WaitEvent: ' + E.ClassName);
  end;
  var Before := Ticks;
  M.Start;
  Log('started, state ' + M.State.ToString + ', other tasks ran: ' + BoolToStr(Ticks > Before, True));
  Log('  event: ' + M.WaitEvent);
  Log('  event: ' + M.WaitEvent);
  try
    M.Start;
  except
    on E: EVzError do
      Log('second Start raised: ' + E.Message);
  end;
  var First := TTask.Detached(procedure
    begin
      try
        Log('unexpected ' + M.WaitEvent);
      except
        on E: EVzError do
          Log('first of two WaitEvent raised: ' + E.Message);
      end;
    end);
  Sleep(100);
  try
    TTask.WithTimeout(100, procedure begin Log('unexpected ' + M.WaitEvent); end);
  except
    on E: ETimeoutError do
      Log('second of two WaitEvent waited');
  end;
  First.Wait;
  Sleep(300);
  M.RequestStop;
  Log('RequestStop accepted, state ' + M.State.ToString);
  Sleep(200);
  M.Stop;
  Log('stopped, state ' + M.State.ToString);
  try
    M.Stop;
  except
    on E: EVzError do
      Log('second Stop raised: ' + E.Message);
  end;
  Ticker.Cancel;
end;

procedure DropRunning;
begin
  Log('-- let go of a running machine');
  var M := TVzMachine.Create('linux-kernel', 'guest/initrd', '', '', 1, 1024);
  M.Start;
  Log('state ' + M.State.ToString + ', machines: ' + VzLiveMachines.ToString);
end;

// The guest sleeps for 3 seconds and powers itself off
procedure LinuxGuest;
begin
  Log('-- Linux guest that powers itself off');
  var M := TVzMachine.Create('linux-kernel', 'guest/initrd', '', '', 1, 1024);
  M.Start;
  TTask.WithTimeout(60000, procedure begin Follow(M); end);
  Log('state ' + M.State.ToString);
end;

begin
  Log('supported: ' + BoolToStr(VzSupported, True));
  Refused;
  if ParamStr(1) = 'quick' then
  begin
    // Creating a machine validates it, which takes the entitlement
    try
      var M := TVzMachine.Create('', '', 'disk.img', 'quick.vars', 1, 512);
      M.Start;
      Log('quick: started, state ' + M.State.ToString);
      M.Stop;
    except
      on E: EVzError do
        Log('quick: raised ' + E.Message);
    end;
    Exit;
  end;
  try
    Efi;
    Efi; // again, with the variables of the first
    StopGuest;
    DropRunning;
    Sleep(1000);
    Log('machines after letting go: ' + VzLiveMachines.ToString);
    LinuxGuest;
  except
    on E: EVzError do
    begin
      Log('FAILED ' + E.Message);
      ExitCode := 1;
    end;
  end;
  Sleep(2000);
  Log('machines not freed: ' + VzLiveMachines.ToString);
end.

// What the platforms of Windows share: a holder that nobody sees, and the task that starts it
unit Puyvisor.Windows;

interface

uses
  Puyvisor.Platform;

// A literal of PowerShell
function PowerShellQuote(const S: string): string;
// The command of PowerShell that starts `puyvisor run` with a console of its own that nobody sees. A
// child would share the console of its parent, and end when that window closes
function StartHidden(const ProgramPath, VmName, LogPath: string): string;
// A task of the Task Scheduler that starts the VM when the user signs in
function TaskAutostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;

implementation

uses
  System.SysUtils;

function PowerShellQuote(const S: string): string;
begin
  Result := #39 + S.Replace(#39, #39#39) + #39;
end;

function StartHidden(const ProgramPath, VmName, LogPath: string): string;
begin
  Result := Format(
    'Start-Process -PassThru -WindowStyle Hidden -FilePath %s -ArgumentList %s',
    [
      PowerShellQuote(ProgramPath),
      PowerShellQuote(Format('run %s --log "%s"', [VmName, LogPath]))
    ]
  );
end;

function XmlText(const S: string): string;
begin
  Result := S.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;');
end;

function TaskAutostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
const
  // Without the user in the trigger, only an administrator may register it. By default a task does
  // not start on battery, and ends when the power is unplugged. The task itself ends at once; the
  // holder goes on
  Template = '''
    <?xml version="1.0" encoding="UTF-16"?>
    <Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
      <RegistrationInfo>
        <Description>puyvisor VM %0:s</Description>
      </RegistrationInfo>
      <Triggers>
        <LogonTrigger>
          <UserId>%1:s</UserId>
        </LogonTrigger>
      </Triggers>
      <Principals>
        <Principal id="Author">
          <UserId>%1:s</UserId>
          <LogonType>InteractiveToken</LogonType>
          <RunLevel>LeastPrivilege</RunLevel>
        </Principal>
      </Principals>
      <Settings>
        <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
        <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
        <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
        <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
      </Settings>
      <Actions Context="Author">
        <Exec>
          <Command>powershell.exe</Command>
          <Arguments>%2:s</Arguments>
        </Exec>
      </Actions>
    </Task>
    ''';
begin
  Result := Default(TAutostart);
  Result.Path := 'puyvisor-' + VmName;
  // What `schtasks` reads, and Windows writes, whatever the letters in the paths are
  Result.IsUtf16 := True;
  var LogPath := DataDirectory + '\vms\' + VmName + '\holder.log';
  var Script := Format(
    '$env:PUYVISOR_HOME = %s; %s',
    [PowerShellQuote(DataDirectory), StartHidden(ProgramPath, VmName, LogPath)]
  );
  var User := GetEnvironmentVariable('USERDOMAIN') + '\' + GetEnvironmentVariable('USERNAME');
  Result.Contents := Format(
    Template,
    [
      VmName,
      XmlText(User),
      XmlText(
        Format(
          '-NoProfile -NonInteractive -WindowStyle Hidden -Command "%s"',
          [Script.Replace('"', '\"')]
        )
      )
    ]
  ) + #10;
  Result.Instructions := Format(
    'schtasks /create /tn %s /xml FILE'#10'schtasks /run /tn %s',
    [Result.Path, Result.Path]
  );
end;

end.

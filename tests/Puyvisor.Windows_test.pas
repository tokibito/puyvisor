unit Puyvisor.Windows_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Windows,
  System.SysUtils;

[Test]
procedure WritesTheTask;
begin
  var Task := TaskAutostart('web', 'C:\a & b\it''s\puyvisor.exe', 'D:\my data');
  Assert(Task.IsUtf16);
  Assert(Task.Contents.StartsWith('<?xml version="1.0" encoding="UTF-16"?>'#10));
  Assert(
    Task.Contents.Contains(
      '-Command "$env:PUYVISOR_HOME = ''D:\my data''; Start-Process -PassThru -WindowStyle Hidden ' +
          '-FilePath ''C:\a &amp; b\it''''s\puyvisor.exe'' ' +
          '-ArgumentList ''run web --log \"D:\my data\vms\web\holder.log\"''"</Arguments>'
    ),
    Task.Contents
  );
  Assert(Task.Instructions.StartsWith('schtasks /create /tn puyvisor-web /xml FILE'#10));
end;

end.

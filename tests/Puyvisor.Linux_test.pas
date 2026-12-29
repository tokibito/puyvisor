unit Puyvisor.Linux_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Linux,
  Puyvisor.Platform,
  Puyvisor.Ports,
  System.SysUtils;

[Test]
procedure BuildsTheArgumentsOfQemu;
begin
  var Spec := Default(TMachineSpec);
  Spec.Name := 'web';
  Spec.Cpus := 3;
  Spec.MemoryMiB := 1024;
  Spec.DiskPath := '/a,b/disk.img';
  Spec.Ports := ParsePublishedPorts(['8080:80', '0.0.0.0:8443:443']);
  var Line := string.Join(' ', QemuArguments(Spec, 2222, '/a,b/qmp.sock'));
  Assert(Line.Contains('-accel kvm '));
  Assert(not Line.Contains('tcg'));
  Assert(Line.Contains('-smp 3 -m 1024M '));
  Assert(Line.Contains('hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:8080-:80,'));
  Assert(Line.Contains(',hostfwd=tcp:0.0.0.0:8443-:443 '));
  Assert(Line.Contains('file=/a,,b/disk.img'));
  Assert(Line.Contains('-qmp unix:/a,,b/qmp.sock,server=on,wait=off'));
end;

[Test]
procedure WritesTheUnitOfSystemd;
begin
  var Platform: IPlatform := TLinuxPlatform.Create;
  var Text := Platform.Autostart('web', '/opt/a b/$x/puyvisor', '/data/100%').Contents;
  Assert(Text.StartsWith('[Unit]'#10));
  Assert(Text.Contains(#10'ExecStart="/opt/a b/$x/puyvisor" run web'#10));
  Assert(Text.Contains(#10'Environment="PUYVISOR_HOME=/data/100%%"'#10));
  Assert(Text.Contains(#10'ConditionPathExists=/data/100%%/vms/web/vm.json'#10));
  Assert(Text.Contains(#10'KillMode=mixed'#10));
  Assert(Text.EndsWith('WantedBy=multi-user.target'#10));
end;

end.

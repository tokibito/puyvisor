unit Puyvisor.Linux_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Linux,
  Puyvisor.Platform,
  System.SysUtils;

[Test]
procedure BuildsTheArgumentsOfQemu;
begin
  var Spec := Default(TMachineSpec);
  Spec.Name := 'web';
  Spec.Cpus := 3;
  Spec.MemoryMiB := 1024;
  Spec.DiskPath := '/a,b/disk.img';
  var Line := string.Join(' ', QemuArguments(Spec, 2222, '/a,b/qmp.sock'));
  Assert(Line.Contains('-accel kvm '));
  Assert(not Line.Contains('tcg'));
  Assert(Line.Contains('-smp 3 -m 1024M '));
  Assert(Line.Contains('hostfwd=tcp:127.0.0.1:2222-:22'));
  Assert(Line.Contains('file=/a,,b/disk.img'));
  Assert(Line.Contains('-qmp unix:/a,,b/qmp.sock,server=on,wait=off'));
end;

end.

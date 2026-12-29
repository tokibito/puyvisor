unit Puyvisor.VirtualBox_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Platform,
  Puyvisor.Ports,
  Puyvisor.VirtualBox,
  System.SysUtils;

[Test]
procedure MakesTheCommandsOfVirtualBox;
begin
  var Spec := Default(TMachineSpec);
  Spec.Name := 'web';
  Spec.Cpus := 3;
  Spec.MemoryMiB := 1024;
  Spec.Directory := '/d';
  Spec.DiskPath := '/d/disk.img';
  Spec.ConsolePath := '/d/console.log';
  Spec.Ports := ParsePublishedPorts(['8080:80', '0.0.0.0:8443:443']);
  var Commands := SetupCommands(Spec, 'ID', 2222);
  Assert(string.Join(' ', Commands[0]).StartsWith('createvm --name puyvisor-web --uuid ID '));
  var Settings := string.Join(' ', Commands[1]);
  Assert(Settings.StartsWith('modifyvm ID --memory 1024 --cpus 3 '));
  // Another one would cut the guest off after its first start
  Assert(Settings.Contains(' --mac-address1 080027707579 '));
  Assert(Settings.Contains(' --nat-localhostreachable1 off '));
  Assert(Settings.Contains(' --uart-mode1 file /d/console.log '));
  Assert(Settings.Contains(' --nat-pf1 ssh,tcp,127.0.0.1,2222,,22 '));
  Assert(Settings.Contains(' --nat-pf1 publish-8080,tcp,127.0.0.1,8080,,80 '));
  Assert(Settings.EndsWith(' --nat-pf1 publish-8443,tcp,0.0.0.0,8443,,443'));
end;

[Test]
procedure TellsALockFromOtherErrors;
const
  Locked =
      'VBoxHeadless.exe: error: The machine ''puyvisor-web'' is already locked for a session (or being unlocked)'#10 +
      'VBoxHeadless.exe: error: Details: code VBOX_E_INVALID_OBJECT_STATE (0x80bb0007), component MachineWrap'#10 +
      'VBoxHeadless.exe: error: Context: "LockMachine(session, LockType_VM)" at line 1286 of file VBoxHeadless.cpp';
begin
  Assert(IsLocked(Locked));
  Assert(not IsLocked('VBoxHeadless: error: Details: code NS_ERROR_FAILURE (0x80004005)'));
  Assert(not IsLocked(''));
end;

end.

unit Puyvisor.CloudInit_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.CloudInit,
  System.JSON,
  System.SysUtils;

[Test]
procedure WritesTheUserData;
begin
  var Setup := Default(TGuestSetup);
  Setup.HostName := 'web';
  Setup.AuthorizedKeys := ['ssh-ed25519 AAA "a: #b"'];
  Setup.HostKeyPrivate := 'line one'#10'line two'#10;
  var Text := UserData(Setup);
  Assert(Text.StartsWith('#cloud-config'#10));
  var Root := TJSONValue.Parse(Text.Substring(Text.IndexOf(#10) + 1));
  Assert(Root.GetValue<string>('hostname') = 'web');
  Assert(Root.GetValue<string>('users[0].ssh_authorized_keys[0]') = Setup.AuthorizedKeys[0]);
  Assert(Root.GetValue<string>('ssh_keys.ed25519_private') = Setup.HostKeyPrivate);
  Assert(not Root.GetValue<Boolean>('ssh_pwauth'));
  Assert(Root.GetValue<Boolean>('users[0].lock_passwd'));
end;

end.

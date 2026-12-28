unit Puyvisor.Vms_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Vms;

[Test]
procedure TakesHostNamesOnly;
var
  Good: TArray<string> = ['a', 'web-1', 'abcdefghijklmnopqrstuvwxyz012345'];
  Bad: TArray<string> = [
    '',
    '-a',
    'a-',
    'A',
    '1a',
    'a.b',
    'a/b',
    '..',
    'a b',
    'a'#10,
    'abcdefghijklmnopqrstuvwxyz0123456'
  ];
begin
  for var Name in Good do
    CheckVmName(Name);
  for var Name in Bad do
    AssertRaises<EPuyvisor>(
      procedure
      begin
        CheckVmName(Name);
      end
    );
end;

end.

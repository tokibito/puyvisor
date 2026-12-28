unit Puyvisor.Vms_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Vms,
  System.SysUtils;

[Test]
procedure TakesHostNamesOnly;
begin
  for var Good in ['a', 'web-1', StringOfChar('a', 32)] do
    CheckVmName(Good);
  for var Bad in [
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
    StringOfChar('a', 33)
  ] do
    AssertRaises<EPuyvisor>(
      procedure
      begin
        CheckVmName(Bad);
      end
    );
end;

end.

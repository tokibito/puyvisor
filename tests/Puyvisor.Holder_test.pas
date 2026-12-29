unit Puyvisor.Holder_test;

interface

implementation

uses
  Puy.Signals,
  Puy.Testing,
  Puyvisor.Holder;

// Not every OS has them all
[Test]
procedure CanWatchItsSignals;
begin
  TSignals.Watch(StopSignals).Close;
end;

end.

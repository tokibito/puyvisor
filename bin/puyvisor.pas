program Main;

uses
  Puy.CommandLine,
  Puyvisor.Cli;

begin
  ExitCode := RunCommandLine(TCommandLine.Arguments);
end.

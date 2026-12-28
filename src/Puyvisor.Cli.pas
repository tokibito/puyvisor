// The commands of the program. Each returns its exit code
unit Puyvisor.Cli;

interface

function RunCommandLine(const Args: TArray<string>): Integer;

implementation

uses
  Puy.CommandLine,
  Puyvisor.Common,
  Puyvisor.Images,
  System.SysUtils;

type
  // Ends the program with a text for the user: help, or what is wrong with the arguments
  EUsage = class(Exception)
  public
    ExitCode: Integer;
    constructor Create(const Text: string; AExitCode: Integer);
  end;

  TNoOptions = record
  end;

  TImageOptions = record
    [Positional]
    [Help('image, such as debian-13')]
    Id: string;
  end;

const
  GeneralHelp = '''
    puyvisor runs Debian and Ubuntu VMs without a screen.

    Usage: puyvisor <command> [options]

    Images:
      image list            Show the images that can be used
      image pull ID         Download the current image and verify its hash
      image remove ID       Delete a downloaded image

    Run `puyvisor <command> --help` for the options of a command.
    ''';

constructor EUsage.Create(const Text: string; AExitCode: Integer);
begin
  inherited Create(Text);
  ExitCode := AExitCode;
end;

function Parse<T>(const Command: string; const Args: TArray<string>; const Initial: T): T;
begin
  var Outcome: TCommandLineResult;
  if not TCommandLine.TryParse<T>(Args, Initial, Result, Outcome) then
    raise EUsage.Create(Outcome.Text.Replace('puyvisor', 'puyvisor ' + Command), Outcome.ExitCode);
end;

procedure Require(const Value, Command, What: string);
begin
  if Value = '' then
    raise EUsage.Create(
      Format('error: %s is missing'#10'Try `puyvisor %s --help`.', [What, Command]),
      2
    );
end;

function ImageList(const Args: TArray<string>): Integer;
begin
  Parse<TNoOptions>('image list', Args, Default(TNoOptions));
  WriteLn(Format('%-14s %-28s %s', ['ID', 'SYSTEM', 'DOWNLOADED']));
  for var Source in ImageCatalog(HostArch) do
  begin
    var Stored: TStoredImage;
    var When: string := '-';
    if TryGetStoredImage(Source.Id, Stored) then
      When := Stored.PulledAt;
    WriteLn(Format('%-14s %-28s %s', [Source.Id, Source.Title, When]));
  end;
  Result := 0;
end;

function ImagePull(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TImageOptions>('image pull', Args, Default(TImageOptions));
  Require(Options.Id, 'image pull', 'ID');
  var Stored := PullImage(FindImage(Options.Id, HostArch));
  WriteLn(Format('%s %s %s', [Stored.Id, Stored.Algorithm, Stored.Hash]));
  Result := 0;
end;

function ImageRemove(const Args: TArray<string>): Integer;
begin
  var Options := Parse<TImageOptions>('image remove', Args, Default(TImageOptions));
  Require(Options.Id, 'image remove', 'ID');
  RemoveImage(FindImage(Options.Id, HostArch).Id);
  WriteLn('removed ' + Options.Id);
  Result := 0;
end;

function Dispatch(const Args: TArray<string>): Integer;
begin
  if Length(Args) = 0 then
    raise EUsage.Create(GeneralHelp, 2);
  var Command := Args[0];
  var Rest := Args[1..];
  if Command = 'image' then
  begin
    if Length(Rest) = 0 then
      raise EUsage.Create(GeneralHelp, 2);
    if (Rest[0] = '--help') or (Rest[0] = '-h') then
      raise EUsage.Create(GeneralHelp, 0);
    Command := Command + ' ' + Rest[0];
    Rest := Rest[1..];
  end;
  case Command of
    'help', '--help', '-h': raise EUsage.Create(GeneralHelp, 0);
    'version', '--version', '-V':
    begin
      WriteLn('puyvisor ' + AppVersion);
      Result := 0;
    end;
    'image list': Result := ImageList(Rest);
    'image pull': Result := ImagePull(Rest);
    'image remove': Result := ImageRemove(Rest);
  else
    raise EUsage.Create(
      Format('error: unknown command `%s`'#10'Try `puyvisor --help`.', [Command]),
      2
    );
  end;
end;

function RunCommandLine(const Args: TArray<string>): Integer;
begin
  try
    Result := Dispatch(Args);
  except
    on E: EUsage do
    begin
      if E.ExitCode = 0 then
        WriteLn(E.Message)
      else
        WriteLn(ErrOutput, E.Message);
      Result := E.ExitCode;
    end;
    // Failures of files, the network and other programs are explained by their message
    on E: Exception do
    begin
      WriteLn(ErrOutput, 'error: ' + E.Message);
      Result := 1;
    end;
  end;
end;

end.

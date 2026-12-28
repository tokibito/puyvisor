unit Puyvisor.Control_test;

interface

implementation

uses
  Puy.Crypto,
  Puy.Net.Sockets,
  Puy.Tasks,
  Puy.Testing,
  Puyvisor.Control,
  System.IOUtils,
  System.SysUtils;

[Test]
procedure AnswersOverTheSocket;
begin
  var Path := TPath.Combine(TPath.GetTempPath, 'puyvisor-test-' + TCryptoRandom.Token(8));
  var Listener := TUnixListener.Listen(Path);
  var Server := TTask.Detached(
    procedure
    begin
      ServeControl(
        Listener,
        function(const Request: TControlRequest): TControlReply
        begin
          if Request.Command = 'fail' then
            raise EArgumentException.Create('no');
          Result := Default(TControlReply);
          Result.Ok := True;
          Result.State := Request.Command;
        end
      );
    end
  );
  try
    // One that says nothing does not block the others
    var Silent := TUnixClient.Connect(Path, 1000);
    Assert(AskHolder(Path, 'status').State = 'status');
    var Failed := AskHolder(Path, 'fail');
    Assert(not Failed.Ok and (Failed.Error = 'no'));
    Silent.Close;
  finally
    Server.Cancel;
    Listener.Close;
  end;
  AssertRaises<ESocketError>(
    procedure
    begin
      AskHolder(Path, 'status');
    end
  );
end;

end.

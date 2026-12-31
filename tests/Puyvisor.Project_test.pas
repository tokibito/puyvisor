unit Puyvisor.Project_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Copies,
  Puyvisor.Ports,
  Puyvisor.Project,
  System.IOUtils,
  System.SysUtils;

[Test]
procedure ReadsTheVms;
begin
  var Vms := ReadProject(
    '''
    [vms.web]
    image = "ubuntu-24.04"
    ports = ["5432:5432", "0.0.0.0:8443:443"]
    copy = ["./provision:provision", "C:\\x\\y.conf:/tmp/y.conf"]
    provision = """
    cd provision
    sudo ./setup.sh
    """
    run = "true"

    [vms.a]
    ''',
    '''
    [vms.web]
    memory = 4096
    ports = ["15432:5432"]
    '''
  );
  Assert((Length(Vms) = 2) and (Vms[0].Name = 'web') and (Vms[1].Name = 'a'));
  Assert((Vms[0].Image = 'ubuntu-24.04') and (Vms[0].Cpus = 2) and (Vms[0].MemoryMiB = 4096));
  // A list takes the place of the other as a whole
  Assert(PortsText(Vms[0].Ports) = '127.0.0.1:15432:5432');
  Assert((Vms[0].Copies[0].Source = './provision') and (Vms[0].Copies[0].Target = 'provision'));
  Assert((Vms[0].Copies[1].Source = 'C:\x\y.conf') and (Vms[0].Copies[1].Target = '/tmp/y.conf'));
  Assert(Vms[0].Provision = 'cd provision'#10'sudo ./setup.sh');
  Assert((Vms[1].Image = 'debian-13') and (Vms[1].DiskGiB = 20) and (Vms[1].Run = ''));
end;

procedure Refuse(const Shared, Local, Message: string);
begin
  var E := AssertRaises<EPuyvisor>(
    procedure
    begin
      ReadProject(Shared, Local);
    end
  );
  Assert(E.Message.Contains(Message), E.Message);
end;

[Test]
procedure NamesWhatIsWrong;
begin
  Refuse('', '', 'puyvisor.toml has no VM');
  Refuse('[vm.a]', '', 'puyvisor.toml: vm: there is no such item');
  Refuse('[vms.A]', '', 'puyvisor.toml: vms.A: `A` is not a name');
  Refuse('[vms.a]'#10'cpu = 1', '', 'vms.a.cpu: there is no such item');
  Refuse('[vms.a]'#10'cpus = 0', '', 'vms.a.cpus: use 1 to 256');
  Refuse('[vms.a]'#10'memory = "2g"', '', 'puyvisor.toml: vms.a.memory: ');
  Refuse('[vms.a]'#10'ports = ["80"]', '', 'vms.a.ports: `80` is not a port');
  Refuse('[vms.a]'#10'copy = ["x"]', '', 'vms.a.copy: `x` is not a copy');
  Refuse('[vms.a]'#10'copy = ["x:~/x"]', '', 'leave out `~/`');
  Refuse('[vms.a]', '[vms.b]', 'puyvisor.local.toml: vms.b: there is no such VM');
  Refuse('[vms.a]'#10'x', '', 'puyvisor.toml: ');
end;

[Test]
procedure SeesWhichFilesHaveChanged;
begin
  var Directory := TPath.Combine(TPath.GetTempPath, 'puyvisor-test-' + TGUID.NewGuid.ToString);
  TDirectory.CreateDirectory(TPath.Combine(Directory, 'in', 'deep'));
  try
    var Path := TPath.Combine(Directory, 'in/deep/a.txt');
    TFile.WriteAllText(Path, 'one');
    var Item := Default(TCopyItem);
    Item.Source := './in';
    Item.Target := 'out';
    var First := CopiesDigest(Directory, [Item]);
    // The same contents, written later
    Sleep(20);
    TFile.WriteAllText(Path, 'one');
    Assert(CopiesDigest(Directory, [Item]) = First);
    TFile.WriteAllText(Path, 'two');
    Assert(CopiesDigest(Directory, [Item]) <> First);
    TFile.WriteAllText(Path, 'one');
    Item.Target := 'other';
    Assert(CopiesDigest(Directory, [Item]) <> First);
    Item.Source := 'nothing';
    var E := AssertRaises<EPuyvisor>(
      procedure
      begin
        CopiesDigest(Directory, [Item]);
      end
    );
    Assert(E.Message = 'cannot copy nothing: it does not exist', E.Message);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

end.

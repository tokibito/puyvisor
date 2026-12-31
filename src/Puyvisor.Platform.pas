// What differs from one host OS to the next. Everything outside the implementations of these
// interfaces works the same everywhere
unit Puyvisor.Platform;

interface

uses
  Puy.Tasks,
  Puyvisor.Ports;

type
  TMachineSpec = record
    Name: string;
    Arch: string;
    Cpus: Integer;
    MemoryMiB: Integer;
    // The directory of the VM: disk, logs and sockets
    Directory: string;
    DiskPath: string;
    // The ISO image for cloud-init
    SeedPath: string;
    ConsolePath: string;
    // The port of the last time, 0 for none. A platform with ports of its own ignores it
    PreferredSshPort: Integer;
    Ports: TArray<TPublishedPort>;
  end;

  TEndpoint = record
    Host: string;
    Port: Integer;
  end;

  // A running VM. It ends with the process that started it
  IMachine = interface
    // Presses the power button. The guest may ignore it
    procedure RequestStop;
    // Cuts the power
    procedure Kill;
    // Waits for the end: empty when the guest or `Kill` ended the VM, else what went wrong
    function Exited: IFuture<string>;
    function SshEndpoint: TEndpoint;
    // Where the host reaches a TCP port of the guest, from now on. The same port gets the same
    // answer, unless many others came in between
    function Forward(GuestPort: Integer): TEndpoint;
  end;

  THostCheck = record
    Title: string;
    Ok: Boolean;
    // What was found, or how to repair it
    Detail: string;
    constructor Create(const ATitle: string; AOk: Boolean; const ADetail: string);
  end;

  // What starts a VM with the host
  TAutostart = record
    // Where the file belongs, or the name it is registered under, and what is in it
    Path: string;
    Contents: string;
    // How the file has to be written; UTF-8 otherwise
    IsUtf16: Boolean;
    // How to install it, for the user to do. FILE stands for the file
    Instructions: string;
  end;

  IPlatform = interface
    function CheckHost: TArray<THostCheck>;
    // Makes the disk of a VM from the copy of a cloud image at Path, in place
    procedure PrepareDisk(const Path: string; SizeGiB: Integer);
    // Returns once the VM runs, not when the guest is up
    function StartMachine(const Spec: TMachineSpec): IMachine;
    // Before Directory, that of a stopped VM or of one that is half made, is deleted: removes
    // what there is of the VM elsewhere
    procedure Forget(const Directory: string);
    // Only makes the text. ProgramPath and DataDirectory are absolute
    function Autostart(const VmName, ProgramPath, DataDirectory: string): TAutostart;
  end;

implementation

constructor THostCheck.Create(const ATitle: string; AOk: Boolean; const ADetail: string);
begin
  Title := ATitle;
  Ok := AOk;
  Detail := ADetail;
end;

end.

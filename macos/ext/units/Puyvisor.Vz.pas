unit Puyvisor.Vz;

interface

uses
  System.SysUtils;

type
  EVzError = class(Exception);
  // State numbers are those of VZVirtualMachineState
  TVzMachine = class sealed(TRefObject)
  public
    // An empty Kernel boots by EFI from Disk
    constructor Create(const Kernel, Initrd, Disk, Nvram: string; Cpus, MemoryMiB: Integer); native;
    procedure Start; native;
    procedure RequestStop; native;
    procedure Stop; native;
    function State: Integer; native;
    // `state N`, `guest stopped` or `error ...`; '' once the machine is gone. One task at a
    // time: a second call makes the first raise EVzError
    function WaitEvent: string; native;
  end;

function VzSupported: Boolean; native;
function VzLiveMachines: Integer; native;

implementation

end.

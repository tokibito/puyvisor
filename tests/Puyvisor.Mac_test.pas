unit Puyvisor.Mac_test;

interface

implementation

uses
  Puy.Testing,
  Puyvisor.Mac;

[Test]
procedure FindsTheLatestLease;
const
  Leases = '''
    {
    	name=other
    	ip_address=192.168.64.9
    	hw_address=1,2:0:0:0:0:1
    	identifier=1,2:0:0:0:0:1
    	lease=0x77777777
    }
    {
    	name=web
    	ip_address=192.168.64.5
    	hw_address=1,2:a:0:ff:1:2
    	lease=0x65a0b0c0
    }
    {
    	name=web
    	ip_address=192.168.64.4
    	hw_address=1,2:a:0:ff:1:2
    	lease=0x65a00000
    }
    {
    	name=duid
    	ip_address=192.168.64.7
    	hw_address=ff,f1:f5:dd:7f:0:2
    	lease=0x7fffffff
    }
    ''';
begin
  Assert(FindLease(Leases, '02:0a:00:ff:01:02') = '192.168.64.5');
  Assert(FindLease(Leases, '02:0a:00:ff:01:03') = '');
  Assert(FindLease('', '02:0a:00:ff:01:02') = '');
end;

[Test]
procedure FindsAnAddressByArp;
const
  Table = '''
    ? (192.168.1.1) at 0:11:22:33:44:55 on en0 ifscope [ethernet]
    ? (192.168.64.6) at 2:a:0:ff:1:2 on bridge100 ifscope [bridge]
    ? (192.168.64.7) at (incomplete) on bridge100 ifscope [bridge]
    ''';
begin
  Assert(FindArp(Table, '02:0a:00:ff:01:02') = '192.168.64.6');
  Assert(FindArp(Table, '02:0a:00:ff:01:09') = '');
end;

end.

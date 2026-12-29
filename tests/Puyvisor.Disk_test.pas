unit Puyvisor.Disk_test;

interface

implementation

uses
  Puy.Bytes,
  Puy.Crypto,
  Puy.Testing,
  Puyvisor.Common,
  Puyvisor.Disk,
  System.Classes,
  System.IOUtils,
  System.SysUtils,
  System.ZLib;

const
  Cluster = 65536;
  MiB = 1048576;

type
  TInDirectory = reference to procedure(const Directory: string);

// Clusters: 0 plain, 1 compressed, 2 zero by its flag, 20 plain, and no others. 2 MiB in all
function SmallImage: TBytes;
begin
  SetLength(Result, 6 * Cluster);
  WriteCardinal(Result, 0, $514649FB, TByteOrder.BigEndian);
  WriteCardinal(Result, 4, 3, TByteOrder.BigEndian);
  WriteCardinal(Result, 20, 16, TByteOrder.BigEndian);
  WriteInt64(Result, 24, 2 * MiB, TByteOrder.BigEndian);
  WriteCardinal(Result, 36, 1, TByteOrder.BigEndian);
  WriteInt64(Result, 40, Cluster, TByteOrder.BigEndian);
  WriteCardinal(Result, 100, 104, TByteOrder.BigEndian);
  WriteInt64(Result, Cluster, 2 * Cluster, TByteOrder.BigEndian);
  var Table := 2 * Cluster;
  WriteInt64(Result, Table, 3 * Cluster, TByteOrder.BigEndian);
  WriteInt64(Result, Table + 2 * 8, 3 * Cluster + 1, TByteOrder.BigEndian);
  WriteInt64(Result, Table + 20 * 8, 4 * Cluster, TByteOrder.BigEndian);
  for var I := 0 to Cluster - 1 do
  begin
    Result[3 * Cluster + I] := 1;
    Result[4 * Cluster + I] := 20;
  end;
  var Plain: TBytes;
  SetLength(Plain, Cluster);
  for var I := 0 to Cluster - 1 do
    Plain[I] := Byte(I mod 251);
  var Deflated := TMemoryStream.Create;
  var Stream := TZCompressionStream.Create(Deflated, TZCompressionLevel.zcDefault, -15);
  Stream.WriteBuffer(Plain, Cluster);
  Stream.Close;
  // It starts within a sector
  var Offset := 5 * Cluster + 100;
  Deflated.Position := 0;
  var Count := Integer(Deflated.Size);
  Deflated.ReadBuffer(Result, Offset, Count);
  var Sectors := (Offset + Count - 1) div 512 - Offset div 512;
  WriteInt64(
    Result,
    Table + 8,
    Int64($4000000000000000) or (Int64(Sectors) shl 54) or Offset,
    TByteOrder.BigEndian
  );
end;

function ReadPart(const Path: string; Offset: Int64; Count: Integer): TBytes;
begin
  var Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Result, Count);
    Stream.Position := Offset;
    Stream.ReadBuffer(Result, 0, Count);
  finally
    Stream.Close;
  end;
end;

procedure InDirectory(const Work: TInDirectory);
begin
  var Directory := TPath.Combine(TPath.GetTempPath, 'puyvisor-' + TCryptoRandom.Token(8));
  TDirectory.CreateDirectory(Directory);
  try
    Work(Directory);
  finally
    TDirectory.Delete(Directory, True);
  end;
end;

// Data holds the first 21 clusters of the disk
procedure CheckContents(const Data: TBytes);
begin
  Assert((Data[0] = 1) and (Data[Cluster - 1] = 1));
  Assert((Data[Cluster] = 0) and (Data[Cluster + 1] = 1) and (Data[Cluster + 250] = 250));
  Assert(Data[2 * Cluster - 1] = Byte((Cluster - 1) mod 251));
  for var I := 2 * Cluster to 20 * Cluster - 1 do
    if Data[I] <> 0 then
      Assert(False, 'a cluster of zeros has something else');
  Assert((Data[20 * Cluster] = 20) and (Data[21 * Cluster - 1] = 20));
end;

[Test]
procedure MakesARawDisk;
begin
  InDirectory(
    procedure(const Directory: string)
    begin
      var Source := TPath.Combine(Directory, 'image');
      var Target := TPath.Combine(Directory, 'raw');
      TFile.WriteAllBytes(Source, SmallImage);
      ConvertToRaw(Source, Target, 1);
      Assert(TFile.GetSize(Target) = 1024 * MiB);
      CheckContents(ReadPart(Target, 0, 21 * Cluster));
    end
  );
end;

[Test]
procedure MakesADiskOfVirtualBox;
begin
  InDirectory(
    procedure(const Directory: string)
    begin
      var Source := TPath.Combine(Directory, 'image');
      var Target := TPath.Combine(Directory, 'vdi');
      TFile.WriteAllBytes(Source, SmallImage);
      ConvertToVdi(Source, Target, 1);
      // The header, the map and only the two blocks with contents
      Assert(TFile.GetSize(Target) = 4 * MiB);
      var Header := ReadPart(Target, 0, 512);
      Assert(ReadCardinal(Header, 64) = $BEDA107F);
      Assert(ReadInt64(Header, 368) = 1024 * MiB);
      Assert(ReadCardinal(Header, 384) = 1024);
      Assert(ReadCardinal(Header, 388) = 2);
      // Without it VirtualBox refuses the disk, while QEMU reads it
      Assert(ReadCardinal(Header, 468) = 512);
      var Map := BytesToCardinals(ReadPart(Target, MiB, 12));
      Assert((Map[0] = 0) and (Map[1] = 1) and (Map[2] = $FFFFFFFF));
      CheckContents(ReadPart(Target, 2 * MiB, 21 * Cluster));
    end
  );
end;

procedure CheckRefused(const Image: TBytes);
begin
  InDirectory(
    procedure(const Directory: string)
    begin
      var Source := TPath.Combine(Directory, 'image');
      var Target := TPath.Combine(Directory, 'raw');
      TFile.WriteAllBytes(Source, Image);
      AssertRaises<EPuyvisor>(
        procedure
        begin
          ConvertToRaw(Source, Target, 1);
        end
      );
      Assert(not TFile.Exists(Target));
    end
  );
end;

[Test]
procedure RefusesWhatItCannotRead;
begin
  CheckRefused([1, 2, 3]);
  // Cut off within the last plain cluster
  CheckRefused(Copy(SmallImage, 0, 4 * Cluster + 5));
  // A backing file
  var Image := SmallImage;
  WriteInt64(Image, 8, 4096, TByteOrder.BigEndian);
  CheckRefused(Image);
  // Another compression
  Image := SmallImage;
  WriteInt64(Image, 72, 8, TByteOrder.BigEndian);
  CheckRefused(Image);
  // Larger than the disk
  Image := SmallImage;
  WriteInt64(Image, 24, Int64(2048) * MiB, TByteOrder.BigEndian);
  WriteCardinal(Image, 36, 4, TByteOrder.BigEndian);
  CheckRefused(Image);
end;

end.

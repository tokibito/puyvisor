// Cloud images are qcow2, the format of QEMU. Turns them into the disks of other hypervisors
unit Puyvisor.Disk;

interface

// Each makes a disk of SizeGiB at TargetPath, where nothing may be yet. The disk takes no more
// room than its contents, where the file system allows it

// The contents as they are, for Virtualization.framework
procedure ConvertToRaw(const Qcow2Path, TargetPath: string; SizeGiB: Integer);
// A growing disk of VirtualBox
procedure ConvertToVdi(const Qcow2Path, TargetPath: string; SizeGiB: Integer);

implementation

uses
  Puy.Bytes,
  Puy.Crypto,
  Puyvisor.Common,
  System.Classes,
  System.Generics.Collections,
  System.IOUtils,
  System.Math,
  System.SysUtils,
  System.ZLib;

const
  MiB = 1048576;
  OffsetMask: UInt64 = $00FFFFFFFFFFFE00;
  CompressedFlag: UInt64 = $4000000000000000;
  ZeroFlag: UInt64 = 1;

type
  // The clusters of an image without a backing file, encryption and later extensions
  TQcow2Reader = class(TRefObject)
  private
    FFile: TFileStream;
    FClusterBits: Integer;
    FClusterSize: Integer;
    FSize: Int64;
    FTables: TArray<UInt64>;
    // The table of the last cluster, as they come in order
    FTableIndex: Integer;
    FTable: TArray<UInt64>;
    function ReadAt(Offset: Int64; Count: Integer): TBytes;
    function ReadCompressed(Entry: UInt64): TBytes;
  public
    constructor Create(const Path: string);
    procedure Close;
    // nil for a cluster of zeros
    function ReadCluster(Index: Int64): TBytes;
    property ClusterSize: Integer read FClusterSize;
    property Size: Int64 read FSize;
  end;

procedure Refuse(const Reason: string);
begin
  raise EPuyvisor.Create('cannot read the image: ' + Reason);
end;

constructor TQcow2Reader.Create(const Path: string);
begin
  FTableIndex := -1;
  FFile := TFileStream.Create(Path, fmOpenRead);
  try
    var Header := ReadAt(0, 104);
    if ReadCardinal(Header, 0, TByteOrder.BigEndian) <> $514649FB then
      Refuse('it is not qcow2');
    var Version := ReadCardinal(Header, 4, TByteOrder.BigEndian);
    if (Version <> 2) and (Version <> 3) then
      Refuse(Format('version %d of qcow2 is unknown', [Version]));
    if ReadUInt64(Header, 8, TByteOrder.BigEndian) <> 0 then
      Refuse('it needs another image');
    if ReadCardinal(Header, 32, TByteOrder.BigEndian) <> 0 then
      Refuse('it is encrypted');
    // Another compression, a file of its own for the data, or not closed properly
    if (Version = 3) and (ReadUInt64(Header, 72, TByteOrder.BigEndian) <> 0) then
      Refuse('it uses unknown features of qcow2');
    FClusterBits := Integer(ReadCardinal(Header, 20, TByteOrder.BigEndian));
    if (FClusterBits < 9) or (FClusterBits > 21) then
      Refuse('the size of its clusters is wrong');
    FClusterSize := 1 shl FClusterBits;
    FSize := ReadInt64(Header, 24, TByteOrder.BigEndian);
    var Needed := (FSize + Int64(FClusterSize) * (FClusterSize div 8) - 1) div
        (Int64(FClusterSize) * (FClusterSize div 8));
    var Count := ReadCardinal(Header, 36, TByteOrder.BigEndian);
    if (FSize < 0) or (Count < Needed) or (Count > 4194304) then
      Refuse('its size is wrong');
    FTables := BytesToUInt64s(
      ReadAt(ReadInt64(Header, 40, TByteOrder.BigEndian), Integer(Count) * 8),
      TByteOrder.BigEndian
    );
  except
    FFile.Close;
    raise;
  end;
end;

procedure TQcow2Reader.Close;
begin
  FFile.Close;
end;

function TQcow2Reader.ReadAt(Offset: Int64; Count: Integer): TBytes;
begin
  if (Offset < 0) or (Offset > FFile.Size - Count) then
    Refuse('it is cut off');
  SetLength(Result, Count);
  FFile.Position := Offset;
  FFile.ReadBuffer(Result, 0, Count);
end;

function TQcow2Reader.ReadCompressed(Entry: UInt64): TBytes;
begin
  var OffsetBits := 62 - (FClusterBits - 8);
  var Offset := Int64(Entry and ((UInt64(1) shl OffsetBits) - 1));
  var Sectors := Int64((Entry and (CompressedFlag - 1)) shr OffsetBits) + 1;
  // The last one may end within a sector
  var Count := Min(Sectors * 512 - (Offset and 511), FFile.Size - Offset);
  if Count <= 0 then
    Refuse('it is cut off');
  // Without the header of zlib
  var Stream := TZDecompressionStream.Create(
    TBytesStream.Create(ReadAt(Offset, Integer(Count))),
    -15
  );
  SetLength(Result, FClusterSize);
  Stream.ReadBuffer(Result, 0, FClusterSize);
end;

function TQcow2Reader.ReadCluster(Index: Int64): TBytes;
begin
  var PerTable := FClusterSize div 8;
  var TableIndex := Integer(Index div PerTable);
  if TableIndex <> FTableIndex then
  begin
    var Offset := Int64(FTables[TableIndex] and OffsetMask);
    FTable := nil;
    if Offset <> 0 then
      FTable := BytesToUInt64s(ReadAt(Offset, FClusterSize), TByteOrder.BigEndian);
    FTableIndex := TableIndex;
  end;
  if FTable = nil then
    Exit(nil);
  var Entry := FTable[Integer(Index mod PerTable)];
  if (Entry and CompressedFlag) <> 0 then
    Exit(ReadCompressed(Entry));
  if ((Entry and ZeroFlag) <> 0) or ((Entry and OffsetMask) = 0) then
    Exit(nil);
  Result := ReadAt(Int64(Entry and OffsetMask), FClusterSize);
end;

type
  TDiskWriter = reference to procedure(const Reader: TQcow2Reader; const Target: TFileStream);

procedure Convert(
  const Qcow2Path, TargetPath: string;
  DiskSize: Int64;
  const Write: TDiskWriter
);
begin
  var Reader := TQcow2Reader.Create(Qcow2Path);
  try
    if Reader.Size > DiskSize then
      raise EPuyvisor.Create(
        Format(
          'a disk of %d GiB is too small: the image has %d',
          [DiskSize div (1024 * MiB), (Reader.Size + 1024 * MiB - 1) div (1024 * MiB)]
        )
      );
    var Target := TFile.CreateNew(TargetPath, OwnerOnlyFile);
    try
      try
        Write(Reader, Target);
      finally
        Target.Close;
      end;
    except
      DeleteIfExists(TargetPath);
      raise;
    end;
  finally
    Reader.Close;
  end;
end;

procedure ConvertToRaw(const Qcow2Path, TargetPath: string; SizeGiB: Integer);
begin
  var DiskSize := Int64(SizeGiB) * 1024 * MiB;
  Convert(
    Qcow2Path,
    TargetPath,
    DiskSize,
    procedure(const Reader: TQcow2Reader; const Target: TFileStream)
    begin
      Target.Size := DiskSize;
      var Index: Int64 := 0;
      while Index * Reader.ClusterSize < Reader.Size do
      begin
        var Data := Reader.ReadCluster(Index);
        if Data <> nil then
        begin
          Target.Position := Index * Reader.ClusterSize;
          // The last cluster may reach beyond the end
          Target.WriteBuffer(
            Data,
            Integer(Min(Int64(Reader.ClusterSize), Reader.Size - Index * Reader.ClusterSize))
          );
        end;
        Inc(Index);
      end;
    end
  );
end;

// The header, a map from the blocks of the disk to those of the file, and the blocks
procedure ConvertToVdi(const Qcow2Path, TargetPath: string; SizeGiB: Integer);
const
  // The size of a block, and what VirtualBox aligns the parts of the file to
  BlockSize = MiB;
  MapOffset = MiB;
  Unused: Cardinal = $FFFFFFFF;
begin
  var DiskSize := Int64(SizeGiB) * 1024 * MiB;
  Convert(
    Qcow2Path,
    TargetPath,
    DiskSize,
    procedure(const Reader: TQcow2Reader; const Target: TFileStream)
    begin
      if Reader.ClusterSize > BlockSize then
        Refuse('its clusters are too large');
      var Blocks := Integer(DiskSize div BlockSize);
      var Map: TArray<Cardinal>;
      SetLength(Map, Blocks);
      var DataOffset := MapOffset + (Int64(Blocks) * 4 + MiB - 1) div MiB * MiB;
      var PerBlock := BlockSize div Reader.ClusterSize;
      var Used := 0;
      for var Block := 0 to Blocks - 1 do
      begin
        Map[Block] := Unused;
        var Buffer: TBytes := nil;
        for var I := 0 to PerBlock - 1 do
        begin
          var Index := Int64(Block) * PerBlock + I;
          if Index * Reader.ClusterSize >= Reader.Size then
            Break;
          var Data := Reader.ReadCluster(Index);
          if Data = nil then
            Continue;
          if Buffer = nil then
            SetLength(Buffer, BlockSize);
          TArray.Copy<Byte>(Data, Buffer, 0, I * Reader.ClusterSize, Reader.ClusterSize);
        end;
        if Buffer = nil then
          Continue;
        Target.Position := DataOffset + Int64(Used) * BlockSize;
        Target.WriteBuffer(Buffer, BlockSize);
        Map[Block] := Cardinal(Used);
        Inc(Used);
      end;
      Target.Position := MapOffset;
      var MapBytes := ArrayToBytes(Map);
      Target.WriteBuffer(MapBytes, Length(MapBytes));

      var Header: TBytes;
      SetLength(Header, 512);
      var Title := TEncoding.UTF8.GetBytes('<<< Oracle VM VirtualBox Disk Image >>>'#10);
      TArray.Copy<Byte>(Title, Header, 0, 0, Length(Title));
      WriteCardinal(Header, 64, $BEDA107F);
      WriteCardinal(Header, 68, $00010001);
      // The size of the header from here on, and the type: one that grows
      WriteCardinal(Header, 72, 400);
      WriteCardinal(Header, 76, 1);
      WriteCardinal(Header, 340, MapOffset);
      WriteCardinal(Header, 344, Cardinal(DataOffset));
      WriteCardinal(Header, 360, 512);
      WriteInt64(Header, 368, DiskSize);
      WriteCardinal(Header, 376, BlockSize);
      WriteCardinal(Header, 384, Cardinal(Blocks));
      WriteCardinal(Header, 388, Cardinal(Used));
      // VirtualBox checks this one, too, though it works out the geometry by itself
      WriteCardinal(Header, 468, 512);
      // VirtualBox tells disks apart by the first UUID, and changes of them by the second.
      // Both are random ones of version 4
      for var Offset in [392, 408] do
      begin
        var Id := TCryptoRandom.Bytes(16);
        Id[7] := Id[7] and $0F or $40;
        Id[8] := Id[8] and $3F or $80;
        TArray.Copy<Byte>(Id, Header, 0, Offset, 16);
      end;
      Target.Position := 0;
      Target.WriteBuffer(Header, Length(Header));
    end
  );
end;

end.

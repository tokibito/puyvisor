// Writes the small ISO 9660 images that cloud-init reads (NoCloud)
unit Puyvisor.Iso;

interface

uses
  System.SysUtils;

type
  TIsoFile = record
    // Lower case, as Linux shows it
    Name: string;
    Data: TBytes;
    constructor Create(const AName, AText: string);
  end;

// An image with the files in its root directory
function BuildIso(const VolumeId: string; const Files: TArray<TIsoFile>): TBytes;

implementation

uses
  Puy.Bytes,
  Puyvisor.Common,
  System.Generics.Collections,
  System.Generics.Defaults;

const
  SectorSize = 2048;
  // 0..15 are free, 16 the volume, 17 the end of the descriptors, 18 and 19 the path tables,
  // 20 the root directory, and then the files
  LittlePathTable = 18;
  BigPathTable = 19;
  RootSector = 20;
  FirstFileSector = 21;

constructor TIsoFile.Create(const AName, AText: string);
begin
  Name := AName;
  Data := TEncoding.UTF8.GetBytes(AText);
end;

function SectorsFor(Size: Integer): Integer;
begin
  Result := (Size + SectorSize - 1) div SectorSize;
end;

procedure PutBytes(var Image: TBytes; Offset: Integer; const Data: TBytes);
begin
  for var I := 0 to High(Data) do
    Image[Offset + I] := Data[I];
end;

// Text in a field that is filled up with spaces
procedure PutText(var Image: TBytes; Offset, Width: Integer; const Text: string);
begin
  for var I := 0 to Width - 1 do
    Image[Offset + I] := 32;
  PutBytes(Image, Offset, TEncoding.UTF8.GetBytes(Text[1..Width]));
end;

procedure PutBothWord(var Image: TBytes; Offset: Integer; Value: Word);
begin
  WriteWord(Image, Offset, Value, TByteOrder.LittleEndian);
  WriteWord(Image, Offset + 2, Value, TByteOrder.BigEndian);
end;

procedure PutBothCardinal(var Image: TBytes; Offset: Integer; Value: Cardinal);
begin
  WriteCardinal(Image, Offset, Value, TByteOrder.LittleEndian);
  WriteCardinal(Image, Offset + 4, Value, TByteOrder.BigEndian);
end;

// Returns the length of the record. The dates stay zero, which means "not given"
function PutDirectoryRecord(
  var Image: TBytes;
  Offset: Integer;
  const Id: TBytes;
  Sector, Size: Integer;
  IsDirectory: Boolean
): Integer;
begin
  Result := 33 + Length(Id);
  if Odd(Result) then
    Inc(Result);
  Image[Offset] := Byte(Result);
  PutBothCardinal(Image, Offset + 2, Cardinal(Sector));
  PutBothCardinal(Image, Offset + 10, Cardinal(Size));
  if IsDirectory then
    Image[Offset + 25] := 2;
  PutBothWord(Image, Offset + 28, 1);
  Image[Offset + 32] := Byte(Length(Id));
  PutBytes(Image, Offset + 33, Id);
end;

// Linux shows `USER-DATA.;1` as `user-data`
function IsoName(const Name: string): TBytes;
begin
  if (Name = '') or (Name.Length > 28) or (Name <> Name.ToLower) then
    raise EPuyvisor.Create('not a name for an ISO image: ' + Name);
  var Text := Name.ToUpper;
  if not Text.Contains('.') then
    Text := Text + '.';
  Result := TEncoding.UTF8.GetBytes(Text + ';1');
end;

function BuildIso(const VolumeId: string; const Files: TArray<TIsoFile>): TBytes;
const
  ZeroDate = '0000000000000000';
begin
  // The records of a directory are in the order of the names
  var Sorted := TList<TIsoFile>.Create;
  try
    Sorted.AddRange(Files);
    Sorted.Sort(
      TComparer<TIsoFile>.Construct(
        function(const A, B: TIsoFile): Integer
        begin
          Result := CompareStr(A.Name.ToUpper, B.Name.ToUpper);
        end
      )
    );
    var Sectors := FirstFileSector;
    var DirectorySize := 2 * 34;
    for var F in Sorted do
    begin
      Inc(Sectors, SectorsFor(Length(F.Data)));
      Inc(DirectorySize, 34 + Length(IsoName(F.Name)));
    end;
    if DirectorySize > SectorSize then
      raise EPuyvisor.Create('too many files for an ISO image');
    Result := nil;
    SetLength(Result, Sectors * SectorSize);

    var Volume := 16 * SectorSize;
    Result[Volume] := 1;
    PutText(Result, Volume + 1, 5, 'CD001');
    Result[Volume + 6] := 1;
    PutText(Result, Volume + 8, 32, '');
    PutText(Result, Volume + 40, 32, VolumeId);
    PutBothCardinal(Result, Volume + 80, Cardinal(Sectors));
    PutBothWord(Result, Volume + 120, 1);
    PutBothWord(Result, Volume + 124, 1);
    PutBothWord(Result, Volume + 128, SectorSize);
    PutBothCardinal(Result, Volume + 132, 10);
    WriteCardinal(Result, Volume + 140, LittlePathTable, TByteOrder.LittleEndian);
    WriteCardinal(Result, Volume + 148, BigPathTable, TByteOrder.BigEndian);
    PutDirectoryRecord(Result, Volume + 156, [0], RootSector, SectorSize, True);
    PutText(Result, Volume + 190, 623, '');
    for var I := 0 to 3 do
      PutText(Result, Volume + 813 + I * 17, 16, ZeroDate);
    Result[Volume + 881] := 1;

    var Terminator := 17 * SectorSize;
    Result[Terminator] := 255;
    PutText(Result, Terminator + 1, 5, 'CD001');
    Result[Terminator + 6] := 1;

    // One entry, for the root
    Result[LittlePathTable * SectorSize] := 1;
    WriteCardinal(Result, LittlePathTable * SectorSize + 2, RootSector, TByteOrder.LittleEndian);
    WriteWord(Result, LittlePathTable * SectorSize + 6, 1, TByteOrder.LittleEndian);
    Result[BigPathTable * SectorSize] := 1;
    WriteCardinal(Result, BigPathTable * SectorSize + 2, RootSector, TByteOrder.BigEndian);
    WriteWord(Result, BigPathTable * SectorSize + 6, 1, TByteOrder.BigEndian);

    var Position := RootSector * SectorSize;
    Inc(Position, PutDirectoryRecord(Result, Position, [0], RootSector, SectorSize, True));
    Inc(Position, PutDirectoryRecord(Result, Position, [1], RootSector, SectorSize, True));
    var Sector := FirstFileSector;
    for var F in Sorted do
    begin
      Inc(
        Position,
        PutDirectoryRecord(Result, Position, IsoName(F.Name), Sector, Length(F.Data), False)
      );
      PutBytes(Result, Sector * SectorSize, F.Data);
      Inc(Sector, SectorsFor(Length(F.Data)));
    end;
  finally
    Sorted.Free;
  end;
end;

end.

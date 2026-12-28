unit Puyvisor.Iso_test;

interface

implementation

uses
  Puy.Bytes,
  Puy.Testing,
  Puyvisor.Iso,
  System.SysUtils;

function TextAt(const Image: TBytes; Offset, Count: Integer): string;
begin
  Result := TEncoding.UTF8.GetString(Image, Offset, Count);
end;

[Test]
procedure WritesTheVolume;
begin
  var Image := BuildIso('cidata', [TIsoFile.Create('user-data', 'hello')]);
  Assert(Length(Image) = 22 * 2048);
  Assert(TextAt(Image, 16 * 2048 + 1, 5) = 'CD001');
  Assert(TextAt(Image, 16 * 2048 + 40, 8) = 'cidata  ');
  Assert(ReadCardinal(Image, 16 * 2048 + 80) = 22);
  Assert(ReadCardinal(Image, 16 * 2048 + 84, TByteOrder.BigEndian) = 22);
end;

[Test]
procedure SortsTheFilesAndKeepsTheirBytes;
begin
  var Image := BuildIso(
    'cidata',
    [
      TIsoFile.Create('user-data', 'second'),
      TIsoFile.Create('meta-data', 'first')
    ]
  );
  // After `.` and `..`
  var First := 20 * 2048 + 68;
  Assert(TextAt(Image, First + 33, 12) = 'META-DATA.;1');
  var Sector := Integer(ReadCardinal(Image, First + 2));
  Assert(ReadCardinal(Image, First + 10) = 5);
  Assert(TextAt(Image, Sector * 2048, 5) = 'first');
  var Second := First + Image[First];
  Assert(TextAt(Image, Second + 33, 12) = 'USER-DATA.;1');
  Assert(TextAt(Image, Integer(ReadCardinal(Image, Second + 2)) * 2048, 6) = 'second');
end;

[Test]
procedure SpansSectors;
begin
  var Image := BuildIso(
    'cidata',
    [TIsoFile.Create('a', StringOfChar('x', 2049)), TIsoFile.Create('b', 'y')]
  );
  Assert(Length(Image) = 24 * 2048);
  Assert(TextAt(Image, 23 * 2048, 1) = 'y');
end;

end.

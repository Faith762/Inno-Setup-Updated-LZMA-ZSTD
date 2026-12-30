unit Compression.FastLZMA2;

{
  Inno Setup
  Copyright (C) 1997-2026 Jordan Russell
  Portions by Martijn Laan
  For conditions of distribution and use, see LICENSE.TXT.

  Compressor using Fast-LZMA2 (https://github.com/conor42/fast-lzma2). Writes a
  standard LZMA2 stream, including the property byte, so TLZMA2Decompressor
  reads it unchanged. Not part of the official Inno Setup.
}

interface

uses
  Windows, SysUtils, Compression.Base;

function FastLZMA2InitCompressFunctions(Module: HMODULE): Boolean;

type
  TFL2Buffer = record
    ptr: Pointer;
    size: NativeUInt;
    pos: NativeUInt;
  end;

  TFastLZMA2Compressor = class(TCustomCompressor)
  private
    FStrm: Pointer;
    FStarted: Boolean;
    FOut: TFL2Buffer;
    FOutBuffer: array[0..$FFFF] of Byte;
    procedure FlushOutBuffer;
    procedure StartIfNeeded;
  protected
    procedure DoCompress(const Buffer; Count: Cardinal); override;
    procedure DoFinish; override;
  public
    constructor Create(AWriteProc: TCompressorWriteProc;
      AProgressProc: TCompressorProgressProc; CompressionLevel: Integer;
      ACompressorProps: TCompressorProps); override;
    destructor Destroy; override;
  end;

implementation

uses
  Compression.LZMACompressor;

const
  { FL2_cParameter }
  FL2_p_compressionLevel = 0;
  FL2_p_dictionarySize = 3;
  FL2_p_doXXHash = 14;

  SFastLZMA2Error = 'flzma2: %s';

var
  FL2_createCStreamMt: function(nbThreads: Cardinal; dualBuffer: Integer): Pointer; cdecl;
  FL2_freeCStream: procedure(fcs: Pointer); cdecl;
  FL2_initCStream: function(fcs: Pointer; compressionLevel: Integer): NativeUInt; cdecl;
  FL2_setCStreamTimeout: function(fcs: Pointer; timeout: Cardinal): NativeUInt; cdecl;
  FL2_CStream_setParameter: function(fcs: Pointer; param: Integer; value: NativeUInt): NativeUInt; cdecl;
  FL2_compressStream: function(fcs: Pointer; var output, input: TFL2Buffer): NativeUInt; cdecl;
  FL2_endStream: function(fcs: Pointer; var output: TFL2Buffer): NativeUInt; cdecl;
  FL2_cancelCStream: procedure(fcs: Pointer); cdecl;
  FL2_isError: function(code: NativeUInt): Cardinal; cdecl;
  FL2_isTimedOut: function(code: NativeUInt): Cardinal; cdecl;
  FL2_getErrorName: function(code: NativeUInt): PAnsiChar; cdecl;

function FastLZMA2InitCompressFunctions(Module: HMODULE): Boolean;
begin
  FL2_createCStreamMt := GetProcAddress(Module, 'FL2_createCStreamMt');
  FL2_freeCStream := GetProcAddress(Module, 'FL2_freeCStream');
  FL2_initCStream := GetProcAddress(Module, 'FL2_initCStream');
  FL2_setCStreamTimeout := GetProcAddress(Module, 'FL2_setCStreamTimeout');
  FL2_CStream_setParameter := GetProcAddress(Module, 'FL2_CStream_setParameter');
  FL2_compressStream := GetProcAddress(Module, 'FL2_compressStream');
  FL2_endStream := GetProcAddress(Module, 'FL2_endStream');
  FL2_cancelCStream := GetProcAddress(Module, 'FL2_cancelCStream');
  FL2_isError := GetProcAddress(Module, 'FL2_isError');
  FL2_isTimedOut := GetProcAddress(Module, 'FL2_isTimedOut');
  FL2_getErrorName := GetProcAddress(Module, 'FL2_getErrorName');
  Result :=
    Assigned(FL2_createCStreamMt) and Assigned(FL2_freeCStream) and
    Assigned(FL2_initCStream) and Assigned(FL2_setCStreamTimeout) and
    Assigned(FL2_CStream_setParameter) and Assigned(FL2_compressStream) and
    Assigned(FL2_endStream) and Assigned(FL2_cancelCStream) and
    Assigned(FL2_isError) and Assigned(FL2_isTimedOut) and
    Assigned(FL2_getErrorName);
end;

{ Returns False if the call timed out and needs to be repeated }
function Check(const Code: NativeUInt): Boolean;
begin
  if FL2_isError(Code) = 0 then
    Exit(True);
  if FL2_isTimedOut(Code) <> 0 then
    Exit(False);
  raise ECompressInternalError.CreateFmt(SFastLZMA2Error,
    [String(AnsiString(FL2_getErrorName(Code)))]);
end;

{ TFastLZMA2Compressor }

constructor TFastLZMA2Compressor.Create(AWriteProc: TCompressorWriteProc;
  AProgressProc: TCompressorProgressProc; CompressionLevel: Integer;
  ACompressorProps: TCompressorProps);
const
  { Indexed by clLZMAFast..clLZMAUltra64 }
  Levels: array[1..5] of Integer = (1, 4, 7, 9, 10);
  DictSizes: array[1..5] of Cardinal = (1 shl 20, 2 shl 20, 8 shl 20, 32 shl 20, 64 shl 20);
  MinDictSize = 1 shl 20;
  MaxDictSize = {$IFDEF WIN64} 1 shl 30 {$ELSE} 128 shl 20 {$ENDIF};
begin
  inherited;
  if (CompressionLevel < Low(Levels)) or (CompressionLevel > High(Levels)) then
    raise ECompressInternalError.CreateFmt(SFastLZMA2Error, ['invalid level']);

  var DictSize := DictSizes[CompressionLevel];
  var NumThreads: Cardinal := 0; { 0 = one per logical processor }
  if ACompressorProps is TLZMACompressorProps then begin
    const Props = (ACompressorProps as TLZMACompressorProps);
    if Props.DictionarySize <> 0 then
      DictSize := Props.DictionarySize;
    if Props.NumThreads = 1 then
      NumThreads := 1;
  end;
  if DictSize < MinDictSize then
    DictSize := MinDictSize
  else if DictSize > MaxDictSize then
    DictSize := MaxDictSize;

  FOut.ptr := @FOutBuffer;
  FOut.size := SizeOf(FOutBuffer);
  FStrm := FL2_createCStreamMt(NumThreads, 0);
  if FStrm = nil then
    OutOfMemoryError;
  { Level first, since it also sets a dictionary size }
  Check(FL2_CStream_setParameter(FStrm, FL2_p_compressionLevel, Levels[CompressionLevel]));
  Check(FL2_CStream_setParameter(FStrm, FL2_p_dictionarySize, DictSize));
  Check(FL2_CStream_setParameter(FStrm, FL2_p_doXXHash, 0));
  { Makes calls return periodically so progress and aborting stay responsive }
  Check(FL2_setCStreamTimeout(FStrm, 100));
end;

destructor TFastLZMA2Compressor.Destroy;
begin
  if FStrm <> nil then begin
    FL2_cancelCStream(FStrm);
    FL2_freeCStream(FStrm);
  end;
  inherited;
end;

procedure TFastLZMA2Compressor.FlushOutBuffer;
begin
  if FOut.pos > 0 then begin
    WriteProc(FOutBuffer, Cardinal(FOut.pos));
    FOut.pos := 0;
  end;
end;

procedure TFastLZMA2Compressor.StartIfNeeded;
begin
  if not FStarted then begin
    Check(FL2_initCStream(FStrm, 0)); { 0 = keep the parameters }
    FStarted := True;
  end;
end;

procedure TFastLZMA2Compressor.DoCompress(const Buffer; Count: Cardinal);
begin
  StartIfNeeded;
  var LIn := Default(TFL2Buffer);
  LIn.ptr := @Buffer;
  LIn.size := Count;
  while LIn.pos < LIn.size do begin
    const OldPos = LIn.pos;
    Check(FL2_compressStream(FStrm, FOut, LIn));
    FlushOutBuffer;
    if Assigned(ProgressProc) then
      ProgressProc(Int64(LIn.pos - OldPos));
  end;
end;

procedure TFastLZMA2Compressor.DoFinish;
begin
  StartIfNeeded;
  while True do begin
    const Code = FL2_endStream(FStrm, FOut);
    const Completed = Check(Code);
    FlushOutBuffer;
    if Assigned(ProgressProc) then
      ProgressProc(0);
    if Completed and (Code = 0) then
      Break;
  end;
  FStarted := False;
end;

end.

unit ULocalHTTP;

{$MODE Delphi}
{$H+}

interface

uses Dynlibs;

type
  TLocalHTTPHandler = procedure(User, Request, Response: Pointer); cdecl;
  TLocalHTTPStart = function(Address: PAnsiChar; Port: Word; Certificate, PrivateKey: PAnsiChar;
    Handler: TLocalHTTPHandler; User: Pointer): Pointer; cdecl;
  TLocalHTTPStop = procedure(Server: Pointer); cdecl;
  TLocalHTTPPort = function(Server: Pointer): Word; cdecl;
  TLocalHTTPRunning = function(Server: Pointer): LongInt; cdecl;
  TLocalHTTPString = function(Request: Pointer): PAnsiChar; cdecl;
  TLocalHTTPHeader = function(Request: Pointer; Name: PAnsiChar): PAnsiChar; cdecl;
  TLocalHTTPBody = function(Request: Pointer; out Length: Cardinal): PAnsiChar; cdecl;
  TLocalHTTPReply = function(Response: Pointer; Status: LongInt; ContentType, Body: PAnsiChar;
    Length: Cardinal): LongInt; cdecl;
  TLocalHTTPRandom = function(Buffer: Pointer; Length: Cardinal): LongInt; cdecl;
  TLocalHTTPCreateIdentity = function(Pem: PAnsiChar; Capacity: Cardinal): Cardinal; cdecl;
  TLocalHTTPFingerprint = function(Pem, Fingerprint: PAnsiChar; Capacity: Cardinal): LongInt; cdecl;
  TLocalHTTPQR = function(Text: PAnsiChar; Modules: Pointer; Capacity: Cardinal): LongInt; cdecl;

  TLocalHTTP = class
  private
    FLibrary: TLibHandle;
  public
    Start: TLocalHTTPStart;
    Stop: TLocalHTTPStop;
    Port: TLocalHTTPPort;
    Running: TLocalHTTPRunning;
    Method, Path: TLocalHTTPString;
    Header: TLocalHTTPHeader;
    Body: TLocalHTTPBody;
    Reply: TLocalHTTPReply;
    Random: TLocalHTTPRandom;
    CreateIdentity: TLocalHTTPCreateIdentity;
    Fingerprint: TLocalHTTPFingerprint;
    QR: TLocalHTTPQR;
    destructor Destroy; override;
    function Load(const LibraryPath: string): Boolean;
    function RandomToken(Bytes: Integer): string;
  end;

implementation

uses SysUtils;

function TLocalHTTP.Load(const LibraryPath: string): Boolean;
begin
  if FLibrary <> NilHandle then Exit(True);
  FLibrary := LoadLibrary(LibraryPath);
  if FLibrary = NilHandle then Exit(False);
  Start := TLocalHTTPStart(GetProcedureAddress(FLibrary, 'usce_http_start'));
  Stop := TLocalHTTPStop(GetProcedureAddress(FLibrary, 'usce_http_stop'));
  Port := TLocalHTTPPort(GetProcedureAddress(FLibrary, 'usce_http_port'));
  Running := TLocalHTTPRunning(GetProcedureAddress(FLibrary, 'usce_http_running'));
  Method := TLocalHTTPString(GetProcedureAddress(FLibrary, 'usce_http_method'));
  Path := TLocalHTTPString(GetProcedureAddress(FLibrary, 'usce_http_path'));
  Header := TLocalHTTPHeader(GetProcedureAddress(FLibrary, 'usce_http_header'));
  Body := TLocalHTTPBody(GetProcedureAddress(FLibrary, 'usce_http_body'));
  Reply := TLocalHTTPReply(GetProcedureAddress(FLibrary, 'usce_http_reply'));
  Random := TLocalHTTPRandom(GetProcedureAddress(FLibrary, 'usce_http_random'));
  CreateIdentity := TLocalHTTPCreateIdentity(GetProcedureAddress(FLibrary, 'usce_http_create_identity'));
  Fingerprint := TLocalHTTPFingerprint(GetProcedureAddress(FLibrary, 'usce_http_identity_fingerprint'));
  QR := TLocalHTTPQR(GetProcedureAddress(FLibrary, 'usce_http_qr'));
  Result := Assigned(Start) and Assigned(Stop) and Assigned(Port) and Assigned(Running) and
    Assigned(Method) and Assigned(Path) and Assigned(Header) and Assigned(Body) and
    Assigned(Reply) and Assigned(Random) and Assigned(CreateIdentity) and Assigned(Fingerprint) and Assigned(QR);
  if not Result then
  begin
    UnloadLibrary(FLibrary);
    FLibrary := NilHandle;
  end;
end;

destructor TLocalHTTP.Destroy;
begin
  if FLibrary <> NilHandle then UnloadLibrary(FLibrary);
  inherited;
end;

function TLocalHTTP.RandomToken(Bytes: Integer): string;
var
  Buffer: array[0..31] of Byte;
  I: Integer;
begin
  Result := '';
  if (Bytes < 1) or (Bytes > Length(Buffer)) or (Random(@Buffer[0], Bytes) <> 1) then Exit;
  SetLength(Result, Bytes * 2);
  for I := 0 to Bytes - 1 do
    Move(PAnsiChar(IntToHex(Buffer[I], 2))^, Result[I * 2 + 1], 2);
end;

end.

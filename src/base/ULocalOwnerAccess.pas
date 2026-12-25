unit ULocalOwnerAccess;

{$MODE Delphi}
{$H+}

interface

uses ULocalHTTP;

type
  // All methods are serialized by the local room's lock. Only its background
  // worker and HTTPS handlers call methods that access the state file.
  TLocalOwnerAccess = class
  private
    FHTTP: TLocalHTTP;
    FPath, FPem, FFingerprint, FOwnerHash: string;
    FCode, FClaim: string;
    FDeadline: QWord;
    FPrompted, FApproved: Boolean;
    function Save(const OwnerHash: string): Boolean;
    procedure ClearPairing;
    function PairingOpen: Boolean;
  public
    constructor Create(HTTP: TLocalHTTP; const StatePath: string);
    function Load: Boolean;
    function BeginPairing: string;
    function Claim(const Code: string): string;
    function TakePrompt: Boolean;
    procedure Confirm(Approved: Boolean);
    function Complete(const ClaimToken: string; out Token: string): string;
    function Authorized(const Token: string): Boolean;
    function Revoke: Boolean;
    property Pem: string read FPem;
    property Fingerprint: string read FFingerprint;
  end;

implementation

uses Classes, SysUtils, fpjson, jsonparser, sha1
  {$IFDEF MSWINDOWS}, Windows{$ENDIF};

const
  PairingDurationMs = 120000;

function EqualSecret(const A, B: string): Boolean;
var
  I, Difference: Integer;
begin
  if Length(A) <> Length(B) then Exit(False);
  Difference := 0;
  for I := 1 to Length(A) do Difference := Difference or (Ord(A[I]) xor Ord(B[I]));
  Result := Difference = 0;
end;

function TokenHash(const Token: string): string;
begin
  // The preimage is a uniformly random 256-bit bearer token. This digest is
  // used only to avoid storing the bearer itself, not for signatures.
  Result := SHA1Print(SHA1String(Token));
end;

constructor TLocalOwnerAccess.Create(HTTP: TLocalHTTP; const StatePath: string);
begin
  inherited Create;
  FHTTP := HTTP;
  FPath := StatePath;
end;

function TLocalOwnerAccess.Save(const OwnerHash: string): Boolean;
var
  Temp, Suffix, Text: string;
  Handle: THandle;
  Data: TJSONObject;
begin
  Result := False;
  if not ForceDirectories(ExtractFileDir(FPath)) then Exit;
  Suffix := FHTTP.RandomToken(12);
  if Suffix = '' then Exit;
  Temp := FPath + '.' + Suffix + '.tmp';
  Data := TJSONObject.Create(['pem', FPem, 'ownerHash', OwnerHash]);
  try
    Text := Data.AsJSON;
  finally
    Data.Free;
  end;
  Handle := FileCreate(Temp, fmShareExclusive, &600);
  if Handle = feInvalidHandle then Exit;
  try
    try
      if FileWrite(Handle, Text[1], Length(Text)) <> Length(Text) then Exit;
    finally
      FileClose(Handle);
    end;
    {$IFDEF MSWINDOWS}
    Result := MoveFileExW(PWideChar(UTF8Decode(Temp)), PWideChar(UTF8Decode(FPath)),
      MOVEFILE_REPLACE_EXISTING or MOVEFILE_WRITE_THROUGH);
    {$ELSE}
    Result := RenameFile(Temp, FPath);
    {$ENDIF}
  finally
    if not Result then DeleteFile(Temp);
  end;
end;

function TLocalOwnerAccess.Load: Boolean;
var
  Stream: TFileStream;
  Data: TJSONData;
  Text: string;
  Buffer: array[0..4095] of AnsiChar;
  FingerprintBuffer: array[0..64] of AnsiChar;
  Count: Cardinal;
begin
  Result := False;
  if FileExists(FPath) then
  begin
    Stream := TFileStream.Create(FPath, fmOpenRead or fmShareDenyWrite);
    try
      if (Stream.Size < 1) or (Stream.Size > 8192) then Exit;
      SetLength(Text, Stream.Size);
      Stream.ReadBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
    Data := GetJSON(Text);
    try
      if not (Data is TJSONObject) then Exit;
      FPem := TJSONObject(Data).Get('pem', '');
      FOwnerHash := TJSONObject(Data).Get('ownerHash', '');
    finally
      Data.Free;
    end;
    if Length(FOwnerHash) = 64 then
    begin
      // Preserve the certificate pin when upgrading a development build.
      FOwnerHash := '';
      if not Save('') then Exit;
    end;
    if (FOwnerHash <> '') and (Length(FOwnerHash) <> 40) then Exit;
  end
  else
  begin
    Count := FHTTP.CreateIdentity(@Buffer[0], SizeOf(Buffer));
    if Count = 0 then Exit;
    SetString(FPem, @Buffer[0], Count);
    if not Save('') then Exit;
  end;
  if FHTTP.Fingerprint(PAnsiChar(FPem), @FingerprintBuffer[0], SizeOf(FingerprintBuffer)) <> 1 then Exit;
  FFingerprint := PAnsiChar(@FingerprintBuffer[0]);
  Result := True;
end;

procedure TLocalOwnerAccess.ClearPairing;
begin
  FDeadline := 0;
  FCode := '';
  FClaim := '';
  FPrompted := False;
  FApproved := False;
end;

function TLocalOwnerAccess.PairingOpen: Boolean;
begin
  Result := (FDeadline <> 0) and (GetTickCount64 < FDeadline);
  if not Result then ClearPairing;
end;

function TLocalOwnerAccess.BeginPairing: string;
begin
  ClearPairing;
  FCode := FHTTP.RandomToken(8);
  if FCode <> '' then FDeadline := GetTickCount64 + PairingDurationMs;
  Result := FCode;
end;

function TLocalOwnerAccess.Claim(const Code: string): string;
begin
  Result := '';
  if not PairingOpen or (FClaim <> '') or not EqualSecret(FCode, Code) then Exit;
  FClaim := FHTTP.RandomToken(24);
  Result := FClaim;
end;

function TLocalOwnerAccess.TakePrompt: Boolean;
begin
  Result := PairingOpen and (FClaim <> '') and not FPrompted;
  if Result then FPrompted := True;
end;

procedure TLocalOwnerAccess.Confirm(Approved: Boolean);
begin
  if not PairingOpen or not FPrompted or (FClaim = '') then Exit;
  if Approved then FApproved := True else ClearPairing;
end;

function TLocalOwnerAccess.Complete(const ClaimToken: string; out Token: string): string;
var
  Hash: string;
begin
  Token := '';
  if not PairingOpen or (FClaim = '') or not EqualSecret(FClaim, ClaimToken) then Exit('claim_invalid');
  if not FApproved then Exit('awaiting_confirmation');
  Token := FHTTP.RandomToken(32);
  if Token = '' then Exit('random_unavailable');
  Hash := TokenHash(Token);
  if not Save(Hash) then
  begin
    Token := '';
    Exit('owner_state_unavailable');
  end;
  FOwnerHash := Hash;
  ClearPairing;
  Result := '';
end;

function TLocalOwnerAccess.Authorized(const Token: string): Boolean;
begin
  Result := (Length(Token) = 64) and (FOwnerHash <> '') and EqualSecret(TokenHash(Token), FOwnerHash);
end;

function TLocalOwnerAccess.Revoke: Boolean;
begin
  Result := Save('');
  if Result then
  begin
    FOwnerHash := '';
    ClearPairing;
  end;
end;

end.

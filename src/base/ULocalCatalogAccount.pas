unit ULocalCatalogAccount;

{$IFDEF FPC}{$MODE Delphi}{$ENDIF}
{$H+}

interface

uses Classes, SysUtils, Process, fpjson;

type
  TLocalCatalogAccount = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FHelper, FPending, FState, FCatalog: string;
    FBusy: Boolean;
    FChild: TProcess;
    function RunHelper(const Payload: string; out Catalog: string): string;
  protected
    procedure Execute; override;
  public
    constructor Create(const Helper: string);
    destructor Destroy; override;
    function Enqueue(const Payload: string): Boolean;
    function State: string;
    function Songs: TJSONArray;
  end;

implementation

uses jsonparser{$IFDEF DARWIN}, BaseUnix{$ENDIF};

constructor TLocalCatalogAccount.Create(const Helper: string);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FHelper := Helper;
  FState := 'unknown';
  Start;
end;

destructor TLocalCatalogAccount.Destroy;
begin
  Terminate;
  RTLEventSetEvent(FWake);
  WaitFor;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited;
end;

function TLocalCatalogAccount.Enqueue(const Payload: string): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := not FBusy and not Terminated;
    if not Result then Exit;
    FPending := Payload;
    FBusy := True;
    FState := 'working';
    RTLEventSetEvent(FWake);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalCatalogAccount.State: string;
begin
  EnterCriticalSection(FLock);
  try
    Result := FState;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalCatalogAccount.Songs: TJSONArray;
var
  Snapshot: string;
  Data, Row: TJSONData;
  Title, Artist: string;
  I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Snapshot := FCatalog;
  finally
    LeaveCriticalSection(FLock);
  end;
  Result := TJSONArray.Create;
  if Snapshot = '' then Exit;
  try
    Data := GetJSON(Snapshot);
  except
    Exit;
  end;
  try
    if not (Data is TJSONArray) then Exit;
    for I := 0 to TJSONArray(Data).Count - 1 do
    begin
      if Result.Count >= 30 then Break;
      Row := TJSONArray(Data).Items[I];
      if not (Row is TJSONObject) then Continue;
      Title := TJSONObject(Row).Get('title', '');
      Artist := TJSONObject(Row).Get('artist', '');
      if (Title <> '') and (Artist <> '') then
        Result.Add(TJSONObject.Create(['title', Title, 'artist', Artist]));
    end;
  finally
    Data.Free;
  end;
end;

function TLocalCatalogAccount.RunHelper(const Payload: string; out Catalog: string): string;
var
  Deadline: QWord;
  Request, Output, Reply: string;
  Buffer: array[0..255] of AnsiChar;
  Count, Available, LineEnd: Integer;
begin
  Result := 'site_unavailable';
  Catalog := '';
  if Assigned(FChild) and not FChild.Running then FreeAndNil(FChild);
  try
    if not Assigned(FChild) then
    begin
      FChild := TProcess.Create(nil);
      FChild.Executable := FHelper;
      FChild.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
      FChild.Execute;
    end;
    Request := Payload + #10;
    FChild.Input.WriteBuffer(Request[1], Length(Request));
    Request := '';
    Output := '';
    Deadline := GetTickCount64 + 125000;
    repeat
      Available := FChild.Output.NumBytesAvailable;
      if Available > SizeOf(Buffer) then Available := SizeOf(Buffer);
      if Available > 0 then
      begin
        Count := FChild.Output.Read(Buffer, Available);
        if Count > 0 then
        begin
          SetLength(Reply, Count);
          Move(Buffer, Reply[1], Count);
          Output := Output + Reply;
          repeat
            LineEnd := Pos(#10, Output);
            if LineEnd = 0 then Break;
            Reply := Trim(Copy(Output, 1, LineEnd - 1));
            Delete(Output, 1, LineEnd);
            if (Copy(Reply, 1, 8) = 'catalog:') and (Length(Reply) <= 32776) then
              Catalog := Copy(Reply, 9, MaxInt);
            // WKWebView may emit OS diagnostics as well as our result line.
            if (Reply = 'signed_in') or (Reply = 'signed_out') or (Reply = 'verification_required') or
              (Reply = 'login_failed') or (Reply = 'login_form_invalid') or
              (Reply = 'password_rejected') or
              (Reply = 'logout_failed') or (Reply = 'unexpected_page') or
              (Reply = 'site_unavailable') then Exit(Reply);
          until False;
          if Length(Output) > 33024 then Output := '';
        end;
      end
      else if not FChild.Running then Break
      else Sleep(25);
    until Terminated or (GetTickCount64 >= Deadline);
  except
    Result := 'site_unavailable';
  end;
  if FChild.Running then FChild.Terminate(1);
  FreeAndNil(FChild);
end;

procedure TLocalCatalogAccount.Execute;
var
  Payload, Outcome, Catalog: string;
  {$IFDEF DARWIN}BlockedSignals: TSigSet;{$ENDIF}
begin
  {$IFDEF DARWIN}
  // A helper may exit between checking Running and writing to its pipe.
  // Let this worker see a write error instead of terminating the game.
  fpSigEmptySet(BlockedSignals);
  fpSigAddSet(BlockedSignals, SIGPIPE);
  fpSigProcMask(SIG_BLOCK, @BlockedSignals, nil);
  {$ENDIF}
  while not Terminated do
  begin
    RTLEventWaitFor(FWake);
    if Terminated then Break;
    EnterCriticalSection(FLock);
    try
      Payload := FPending;
      FPending := '';
    finally
      LeaveCriticalSection(FLock);
    end;
    if Payload = '' then Continue;
    Outcome := RunHelper(Payload, Catalog);
    Payload := '';
    EnterCriticalSection(FLock);
    try
      FState := Outcome;
      if Outcome = 'signed_in' then FCatalog := Catalog
      else if Outcome = 'signed_out' then FCatalog := '';
      FBusy := False;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;
  if Assigned(FChild) and FChild.Running then FChild.Terminate(1);
  FChild.Free;
end;

end.

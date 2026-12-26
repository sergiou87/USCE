unit ULocalCatalogAccount;

{$IFDEF FPC}{$MODE Delphi}{$ENDIF}
{$H+}

interface

uses Classes, SysUtils, Process, fpjson, ULocalSongJobs;

type
  TLocalCatalogAccount = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FHelper, FPending, FState, FCatalog: string;
    FBusy: Boolean;
    FChild: TProcess;
    FJobs: TLocalSongJobs;
    function RunHelper(const Payload: string; out Catalog, Torrent: string): string;
  protected
    procedure Execute; override;
  public
    constructor Create(const Helper: string; Jobs: TLocalSongJobs);
    destructor Destroy; override;
    function Enqueue(const Payload: string): Boolean;
    function State: string;
    function Catalog: TJSONObject;
  end;

implementation

uses jsonparser, base64{$IFDEF DARWIN}, BaseUnix{$ENDIF};

const MaxTorrentBytes = 2 * 1024 * 1024;
      MaxTorrentEncoding = ((MaxTorrentBytes + 2) div 3) * 4;

constructor TLocalCatalogAccount.Create(const Helper: string; Jobs: TLocalSongJobs);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FHelper := Helper;
  FJobs := Jobs;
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

function TLocalCatalogAccount.Catalog: TJSONObject;
var
  Snapshot: string;
  Data, Rows, Row: TJSONData;
  Songs: TJSONArray;
  Title, Artist, Id, Cover: string;
  Page: TJSONObject;
  I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Snapshot := FCatalog;
  finally
    LeaveCriticalSection(FLock);
  end;
  Songs := TJSONArray.Create;
  Result := TJSONObject.Create(['songs', Songs]);
  if Snapshot = '' then Exit;
  try
    Data := GetJSON(Snapshot);
  except
    Exit;
  end;
  try
    if not (Data is TJSONObject) then Exit;
    Page := TJSONObject(Data);
    Rows := Page.Find('songs');
    if not (Rows is TJSONArray) then Exit;
    Result.Add('page', Page.Get('page', 1));
    Result.Add('next', Page.Get('next', False));
    for I := 0 to TJSONArray(Rows).Count - 1 do
    begin
      if Songs.Count >= 30 then Break;
      Row := TJSONArray(Rows).Items[I];
      if not (Row is TJSONObject) then Continue;
      Title := TJSONObject(Row).Get('title', '');
      Artist := TJSONObject(Row).Get('artist', '');
      Id := TJSONObject(Row).Get('id', '');
      Cover := TJSONObject(Row).Get('cover', '');
      if (Title <> '') and (Artist <> '') then
      begin
        Row := TJSONObject.Create(['title', Title, 'artist', Artist, 'id', Id]);
        if (Cover <> '') and (Length(Cover) <= 43692) then TJSONObject(Row).Add('cover', Cover);
        Songs.Add(Row);
      end;
    end;
  finally
    Data.Free;
  end;
end;

function TLocalCatalogAccount.RunHelper(const Payload: string; out Catalog, Torrent: string): string;
var
  Deadline: QWord;
  Request, Output, Reply: string;
  Buffer: array[0..8191] of AnsiChar;
  Count, Available, LineEnd: Integer;
begin
  Result := 'site_unavailable';
  Catalog := '';
  Torrent := '';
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
            if (Copy(Reply, 1, 8) = 'catalog:') and (Length(Reply) <= 1536 * 1024 + 8) then
              Catalog := Copy(Reply, 9, MaxInt);
            if (Copy(Reply, 1, 8) = 'torrent:') and (Length(Reply) <= MaxTorrentEncoding + 8) then
              Torrent := Copy(Reply, 9, MaxInt);
            // WKWebView may emit OS diagnostics as well as our result line.
            if (Reply = 'signed_in') or (Reply = 'signed_out') or (Reply = 'verification_required') or
              (Reply = 'login_failed') or (Reply = 'login_form_invalid') or
              (Reply = 'password_rejected') or
              (Reply = 'catalog_login_required') or (Reply = 'catalog_song_unavailable') or
              (Reply = 'torrent_ready') or (Reply = 'catalog_download_failed') or
              (Reply = 'logout_failed') or (Reply = 'unexpected_page') or
              (Reply = 'site_unavailable') then Exit(Reply);
          until False;
          if Length(Output) > MaxTorrentEncoding + SizeOf(Buffer) then Output := '';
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
  Payload, Outcome, Snapshot, Torrent, Error: string;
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
    Outcome := RunHelper(Payload, Snapshot, Torrent);
    Payload := '';
    if Outcome = 'torrent_ready' then
    begin
      Outcome := 'catalog_download_failed';
      try
        Torrent := DecodeStringBase64(Torrent, True);
        if not Terminated and (Length(Torrent) > 0) and (Length(Torrent) <= MaxTorrentBytes) and
          (Torrent[1] = 'd') and Assigned(FJobs) then
        begin
          if FJobs.Enqueue(Torrent, Error) then Outcome := 'install_queued'
          else Outcome := Error;
        end;
      except
        Outcome := 'catalog_download_failed';
      end;
    end;
    Torrent := '';
    EnterCriticalSection(FLock);
    try
      FState := Outcome;
      if Outcome = 'signed_in' then FCatalog := Snapshot
      else if (Outcome = 'signed_out') or (Outcome = 'catalog_login_required') then FCatalog := '';
      FBusy := False;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;
  if Assigned(FChild) and FChild.Running then FChild.Terminate(1);
  FChild.Free;
end;

end.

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
    FPendingGuest: string;
    FGuestStates, FGuestCatalogs: TStringList;
    FPendingRequest, FPendingTitle, FPendingCover: string;
    FRequests: TJSONArray;
    FBusy: Boolean;
    FChild: TProcess;
    FJobs: TLocalSongJobs;
    function RunHelper(const Payload: string; out Catalog, Torrent: string): string;
  protected
    procedure Execute; override;
  public
    constructor Create(const Helper: string; Jobs: TLocalSongJobs);
    destructor Destroy; override;
    function Enqueue(const Payload: string; const Guest: string = ''): Boolean;
    function State: string;
    function Catalog(const Guest: string = ''): TJSONObject;
    function RequestDownload(const Guest, Id: string): Boolean;
    function DownloadRequests: TJSONArray;
    function DismissDownload(const Id: string): Boolean;
    function Install(const Id: string; Requested: Boolean): string;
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
  FRequests := TJSONArray.Create;
  FGuestStates := TStringList.Create;
  FGuestCatalogs := TStringList.Create;
  FGuestStates.CaseSensitive := True;
  FGuestCatalogs.CaseSensitive := True;
  Start;
end;

destructor TLocalCatalogAccount.Destroy;
begin
  Terminate;
  RTLEventSetEvent(FWake);
  WaitFor;
  FRequests.Free;
  FGuestStates.Free;
  FGuestCatalogs.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited;
end;

function TLocalCatalogAccount.Enqueue(const Payload, Guest: string): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := not FBusy and not Terminated;
    if not Result then Exit;
    FPending := Payload;
    FPendingGuest := Guest;
    FPendingRequest := '';
    FBusy := True;
    if Guest = '' then FState := 'working'
    else
    begin
      if (FGuestStates.IndexOfName(Guest) < 0) and (FGuestStates.Count >= 8) then
      begin
        FGuestCatalogs.Values[FGuestStates.Names[0]] := '';
        FGuestStates.Delete(0);
      end;
      FGuestCatalogs.Values[Guest] := '';
      FGuestStates.Values[Guest] := 'working';
    end;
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

function TLocalCatalogAccount.Catalog(const Guest: string): TJSONObject;
var
  Snapshot: string;
  Data, Rows, Row: TJSONData;
  Songs: TJSONArray;
  Title, Artist, Id, Cover, GuestState: string;
  Page: TJSONObject;
  I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    GuestState := '';
    if Guest = '' then Snapshot := FCatalog
    else
    begin
      Snapshot := FGuestCatalogs.Values[Guest];
      GuestState := FGuestStates.Values[Guest];
      if GuestState = '' then GuestState := 'expired';
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
  Songs := TJSONArray.Create;
  Result := TJSONObject.Create(['songs', Songs]);
  if GuestState <> '' then Result.Add('state', GuestState);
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

function FindCatalogSong(const Snapshot, Id: string): TJSONObject;
var Data, Rows, Row: TJSONData; I: Integer;
begin
  Result := nil;
  if (Snapshot = '') or (Id = '') then Exit;
  Data := GetJSON(Snapshot);
  try
    if not (Data is TJSONObject) then Exit;
    Rows := TJSONObject(Data).Find('songs');
    if not (Rows is TJSONArray) then Exit;
    for I := 0 to TJSONArray(Rows).Count - 1 do
    begin
      Row := TJSONArray(Rows).Items[I];
      if (Row is TJSONObject) and (TJSONObject(Row).Get('id', '') = Id) then
        Exit(TJSONObject(Row.Clone));
    end;
  finally
    Data.Free;
  end;
end;

function TLocalCatalogAccount.RequestDownload(const Guest, Id: string): Boolean;
var Song: TJSONObject; I: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if FGuestStates.Values[Guest] <> 'signed_in' then Exit;
    Song := FindCatalogSong(FGuestCatalogs.Values[Guest], Id);
    if Song = nil then Exit;
    if Song.Get('download', '') = '' then
    begin
      Song.Free;
      Exit;
    end;
    for I := 0 to FRequests.Count - 1 do
      if FRequests.Objects[I].Get('id', '') = Id then
      begin
        Song.Free;
        Exit(True);
      end;
    if FRequests.Count >= 24 then
    begin
      Song.Free;
      Exit;
    end;
    FRequests.Add(Song);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalCatalogAccount.DownloadRequests: TJSONArray;
var I: Integer; Song: TJSONObject;
begin
  Result := TJSONArray.Create;
  EnterCriticalSection(FLock);
  try
    for I := 0 to FRequests.Count - 1 do
    begin
      Song := TJSONObject(FRequests.Objects[I].Clone);
      Song.Delete('download');
      Result.Add(Song);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalCatalogAccount.DismissDownload(const Id: string): Boolean;
var I: Integer;
begin
  Result := False;
  EnterCriticalSection(FLock);
  try
    if FBusy and (FPendingRequest = Id) then Exit;
    for I := 0 to FRequests.Count - 1 do
      if FRequests.Objects[I].Get('id', '') = Id then
      begin
        FRequests.Delete(I);
        Exit(True);
      end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalCatalogAccount.Install(const Id: string; Requested: Boolean): string;
var Song, Payload: TJSONObject; I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    if FBusy or Terminated then Exit('catalog_account_busy');
    if not Assigned(FJobs) or not FJobs.Available then Exit('download_helper_unavailable');
    Song := nil;
    if Requested then
    begin
      for I := 0 to FRequests.Count - 1 do
        if FRequests.Objects[I].Get('id', '') = Id then
        begin
          Song := TJSONObject(FRequests.Objects[I].Clone);
          Break;
        end;
    end
    else Song := FindCatalogSong(FCatalog, Id);
    if Song = nil then Exit('catalog_song_unavailable');
    try
      Payload := TJSONObject.Create(['action', 'install', 'id', Id, 'download', Song.Get('download', '')]);
      try
        FPending := Payload.AsJSON;
      finally
        Payload.Free;
      end;
      FPendingGuest := '';
      FPendingTitle := Song.Get('title', '');
      FPendingCover := Song.Get('cover', '');
      if Requested then FPendingRequest := Id else FPendingRequest := '';
      FBusy := True;
      FState := 'working';
      RTLEventSetEvent(FWake);
      Result := '';
    finally
      Song.Free;
    end;
  finally
    LeaveCriticalSection(FLock);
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
  if Assigned(FChild) and FChild.Running then FChild.Terminate(1);
  FreeAndNil(FChild);
end;

procedure TLocalCatalogAccount.Execute;
var
  Payload, Outcome, Snapshot, Torrent, Error, Guest, Cover, Title: string;
  I: Integer;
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
      Guest := FPendingGuest;
      Title := FPendingTitle;
      Cover := FPendingCover;
      FPendingTitle := '';
      FPendingCover := '';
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
          if FJobs.Enqueue(Torrent, Error, Title, Cover) then Outcome := 'install_queued'
          else Outcome := Error;
        end;
      except
        Outcome := 'catalog_download_failed';
      end;
    end;
    Torrent := '';
    EnterCriticalSection(FLock);
    try
      if Guest = '' then
      begin
        FState := Outcome;
        if Outcome = 'signed_in' then FCatalog := Snapshot;
      end
      else
      begin
        FGuestStates.Values[Guest] := Outcome;
        if Outcome = 'signed_in' then FGuestCatalogs.Values[Guest] := Snapshot;
      end;
      if (Outcome = 'signed_out') or (Outcome = 'catalog_login_required') then
      begin
        FCatalog := '';
        FGuestCatalogs.Clear;
        FGuestStates.Clear;
        if Guest <> '' then FGuestStates.Values[Guest] := Outcome;
        if (Guest <> '') and (FState = 'signed_in') then FState := 'signed_out';
      end;
      if (Outcome = 'install_queued') and (FPendingRequest <> '') then
        for I := FRequests.Count - 1 downto 0 do
          if FRequests.Objects[I].Get('id', '') = FPendingRequest then FRequests.Delete(I);
      FPendingRequest := '';
      FBusy := False;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;
  if Assigned(FChild) and FChild.Running then FChild.Terminate(1);
  FChild.Free;
end;

end.

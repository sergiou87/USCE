unit ULocalSongJobs;

{$MODE Delphi}
{$H+}

interface

uses Classes, SysUtils, fpjson;

type
  TLocalSongJobs = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FHelper, FDestination, FState, FName, FMessage, FId, FKind: string;
    FChart, FRevision, FCover: string;
    FRoots: TStringArray;
    FTorrent: RawByteString;
    FProgress: Integer;
    FCancel: Boolean;
    FRefreshPending: Boolean;
    FLibraryMutation: Boolean;
    FJobStarted, FHelperAvailable: Boolean;
    function ReserveJob(const Name: string; out Error: string): Boolean;
    procedure RunJob(const Torrent: RawByteString; const Chart, Revision: string);
    procedure SetState(const State, Name, Message: string; Progress: Integer);
  protected
    procedure Execute; override;
  public
    constructor Create(const Helper, Destination: string; const Roots: TStringArray = nil);
    destructor Destroy; override;
    procedure RequestStop;
    function Enqueue(const Torrent: RawByteString; out Error: string; const Name: string = 'Song torrent';
      const Cover: string = ''): Boolean;
    function EnqueueTrash(const Chart, Revision: string; out Error: string): Boolean;
    procedure StartTrash;
    function Cancel(const Id: string): Boolean;
    function Snapshot: TJSONArray;
    function NeedsRefresh: Boolean;
    function LibraryMutationActive: Boolean;
    procedure CatalogRefreshed;
    procedure CatalogRefreshFailed;
    function Available: Boolean;
    function TrashAvailable: Boolean;
  end;

implementation

uses Process, jsonparser{$IFDEF UNIX}, BaseUnix{$ENDIF};

constructor TLocalSongJobs.Create(const Helper, Destination: string; const Roots: TStringArray);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FHelper := Helper;
  FHelperAvailable := (FHelper <> '') and FileExists(FHelper);
  FDestination := Destination;
  FRoots := Copy(Roots);
  Start;
end;

destructor TLocalSongJobs.Destroy;
begin
  RequestStop;
  WaitFor;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited;
end;

procedure TLocalSongJobs.RequestStop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

function TLocalSongJobs.Available: Boolean;
begin
  Result := (FDestination <> '') and FHelperAvailable;
end;

function TLocalSongJobs.TrashAvailable: Boolean;
begin
  Result := (Length(FRoots) <> 0) and FHelperAvailable;
end;

function TLocalSongJobs.ReserveJob(const Name: string; out Error: string): Boolean;
var
  Id: TGUID;
begin
  Result := False;
  if Terminated or (FState = 'queued') or (FState = 'connecting') or
    (FState = 'downloading') or (FState = 'installing') or (FState = 'cancelling') or
    (FState = 'refreshing') then
  begin
    Error := 'download_busy';
    Exit;
  end;
  if CreateGUID(Id) <> 0 then
  begin
    Error := 'download_id_unavailable';
    Exit;
  end;
  FId := Copy(GUIDToString(Id), 2, 36);
  FState := 'queued';
  FName := Name;
  FCover := '';
  FMessage := '';
  FProgress := 0;
  FCancel := False;
  FLibraryMutation := False;
  FJobStarted := False;
  Error := '';
  Result := True;
end;

function TLocalSongJobs.Enqueue(const Torrent: RawByteString; out Error: string; const Name, Cover: string): Boolean;
begin
  Result := False;
  if not Available then
  begin
    Error := 'download_helper_unavailable';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    if not ReserveJob(Name, Error) then Exit;
    FCover := Cover;
    FTorrent := Torrent;
    FChart := '';
    FKind := 'download';
    FJobStarted := True;
    Result := True;
    RTLEventSetEvent(FWake);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.EnqueueTrash(const Chart, Revision: string; out Error: string): Boolean;
begin
  Result := False;
  if not TrashAvailable then
  begin
    Error := 'download_helper_unavailable';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    if not ReserveJob('Remove ' + ExtractFileName(Chart), Error) then Exit;
    FChart := Chart;
    FRevision := Revision;
    FTorrent := '';
    FKind := 'trash';
    FLibraryMutation := True;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.StartTrash;
begin
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    if Terminated or not FLibraryMutation or FJobStarted or (FChart = '') then Exit;
    FJobStarted := True;
    RTLEventSetEvent(FWake);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.Cancel(const Id: string): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := (Id = FId) and (FId <> '') and ((FState = 'queued') or (FState = 'connecting') or
      (FState = 'downloading') or (FState = 'installing') or (FState = 'cancelling'));
    if Result then
    begin
      FCancel := True;
      FState := 'cancelling';
      if not FJobStarted then
      begin
        FChart := '';
        FState := 'cancelled';
        FLibraryMutation := False;
      end;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.Snapshot: TJSONArray;
begin
  Result := TJSONArray.Create;
  EnterCriticalSection(FLock);
  try
    if FId <> '' then
      Result.Add(TJSONObject.Create(['id', FId, 'state', FState, 'name', FName,
        'message', FMessage, 'progress', FProgress, 'kind', FKind, 'cover', FCover]));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.NeedsRefresh: Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    Result := FRefreshPending;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.LibraryMutationActive: Boolean;
begin
  Result := True;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    Result := FLibraryMutation;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.CatalogRefreshed;
begin
  EnterCriticalSection(FLock);
  try
    if FRefreshPending then
    begin
      FRefreshPending := False;
      FLibraryMutation := False;
      if FState = 'refreshing' then
      begin
        FState := 'done';
        FMessage := '';
      end;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.CatalogRefreshFailed;
begin
  EnterCriticalSection(FLock);
  try
    if not FRefreshPending then Exit;
    FRefreshPending := False;
    FLibraryMutation := False;
    FState := 'error';
    FMessage := 'The file change succeeded, but the library refresh failed. Check the song folders and reload the library.';
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.SetState(const State, Name, Message: string; Progress: Integer);
begin
  EnterCriticalSection(FLock);
  try
    if Name <> '' then FName := Name;
    FProgress := Progress;
    FMessage := Message;
    if State = 'done' then
    begin
      FRefreshPending := True;
      FState := 'refreshing';
      if FKind = 'trash' then FMessage := 'Moved to trash. Waiting for the game to refresh its library.'
      else FMessage := 'Files installed. Waiting for the game to refresh its library.';
    end
    else if FCancel and (State <> 'cancelled') and (State <> 'error') then FState := 'cancelling'
    else
    begin
      FState := State;
      if (State = 'error') or (State = 'cancelled') then FLibraryMutation := False;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.RunJob(const Torrent: RawByteString; const Chart, Revision: string);
var
  Directory, Upload, CancelPath, Buffer, Chunk, FinalState, FinalName, FinalMessage: string;
  Child: TProcess;
  FileStream: TFileStream;
  AvailableBytes, Count, LineEndAt, FinalProgress: Integer;
  CancelTick: QWord;
  Cancelling: Boolean;
  Folder: string;

  procedure HandleLine(const Line: string);
  var
    Data: TJSONData;
    ObjectData: TJSONObject;
    State: string;
  begin
    try
      Data := GetJSON(Line);
    except
      Exit;
    end;
    try
      if not (Data is TJSONObject) then Exit;
      ObjectData := TJSONObject(Data);
      State := ObjectData.Get('state', '');
      if (State = 'done') or (State = 'error') or (State = 'cancelled') then
      begin
        FinalState := State;
        FinalName := ObjectData.Get('name', '');
        FinalMessage := ObjectData.Get('message', '');
        FinalProgress := ObjectData.Get('progress', 0);
      end
      else if (State = 'connecting') or (State = 'downloading') or (State = 'installing') then
        SetState(State, ObjectData.Get('name', ''), ObjectData.Get('message', ''), ObjectData.Get('progress', 0));
    finally
      Data.Free;
    end;
  end;

begin
  Buffer := '';
  Directory := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'usce-song-' + FId;
  {$IFDEF UNIX}
  if fpMkdir(PAnsiChar(Directory), &700) <> 0 then
  {$ELSE}
  if not CreateDir(Directory) then
  {$ENDIF}
    raise EInOutError.Create('Cannot create the download workspace');
  Upload := IncludeTrailingPathDelimiter(Directory) + 'song.torrent';
  CancelPath := IncludeTrailingPathDelimiter(Directory) + 'cancel';
  try
    if Chart = '' then
    begin
      FileStream := TFileStream.Create(Upload, fmCreate);
      try
        FileStream.WriteBuffer(Torrent[1], Length(Torrent));
      finally
        FileStream.Free;
      end;
    end;
    Child := TProcess.Create(nil);
    try
      Child.Executable := FHelper;
      if Chart = '' then
      begin
        Child.Parameters.Add('--folder');
        Child.Parameters.Add(FDestination);
        Child.Parameters.Add('--torrent');
        Child.Parameters.Add(Upload);
      end
      else
      begin
        Child.Parameters.Add('--trash');
        Child.Parameters.Add(Chart);
        Child.Parameters.Add('--revision');
        Child.Parameters.Add(Revision);
        for Folder in FRoots do
        begin
          Child.Parameters.Add('--root');
          Child.Parameters.Add(Folder);
        end;
      end;
      Child.Parameters.Add('--cancel');
      Child.Parameters.Add(CancelPath);
      Child.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
      Child.Execute;
      CancelTick := 0;
      FinalProgress := 0;
      repeat
        EnterCriticalSection(FLock);
        try
          Cancelling := FCancel or Terminated;
        finally
          LeaveCriticalSection(FLock);
        end;
        if Cancelling and Child.Running then
        begin
          if CancelTick = 0 then
          begin
            CancelTick := GetTickCount64;
            TFileStream.Create(CancelPath, fmCreate).Free;
          end
          else if GetTickCount64 - CancelTick > 2000 then Child.Terminate(1);
        end;
        AvailableBytes := Child.Output.NumBytesAvailable;
        while AvailableBytes > 0 do
        begin
          if AvailableBytes > 8192 then AvailableBytes := 8192;
          SetLength(Chunk, AvailableBytes);
          Count := Child.Output.Read(Chunk[1], AvailableBytes);
          if Count <= 0 then Break;
          SetLength(Chunk, Count);
          Buffer := Buffer + Chunk;
          repeat
            LineEndAt := Pos(#10, Buffer);
            if LineEndAt = 0 then Break;
            HandleLine(Copy(Buffer, 1, LineEndAt - 1));
            Delete(Buffer, 1, LineEndAt);
          until False;
          if Length(Buffer) > 8192 then Buffer := '';
          AvailableBytes := Child.Output.NumBytesAvailable;
        end;
        if not Child.Running and (Child.Output.NumBytesAvailable = 0) then Break;
        Sleep(50);
      until False;
      if FinalState = '' then
      begin
        if Cancelling then FinalState := 'cancelled'
        else
        begin
          FinalState := 'error';
          FinalMessage := 'The song helper stopped without reporting a result.';
        end;
      end;
    finally
      if Child.Running then Child.Terminate(1);
      Child.Free;
    end;
  finally
    DeleteFile(CancelPath);
    DeleteFile(Upload);
    RemoveDir(Directory);
  end;
  SetState(FinalState, FinalName, FinalMessage, FinalProgress);
end;

procedure TLocalSongJobs.Execute;
var
  Torrent: RawByteString;
  Chart, Revision: string;
begin
  while not Terminated do
  begin
    RTLEventWaitFor(FWake);
    if Terminated then Break;
    EnterCriticalSection(FLock);
    try
      Torrent := FTorrent;
      FTorrent := '';
      Chart := FChart;
      Revision := FRevision;
      FChart := '';
      if FCancel then
      begin
        Torrent := '';
        Chart := '';
        FState := 'cancelled';
        FLibraryMutation := False;
      end
      else if (Torrent <> '') or (Chart <> '') then FState := 'connecting';
    finally
      LeaveCriticalSection(FLock);
    end;
    if (Torrent = '') and (Chart = '') then Continue;
    try
      RunJob(Torrent, Chart, Revision);
    except
      SetState('error', '', 'Could not run the song helper.', 0);
    end;
  end;
end;

end.

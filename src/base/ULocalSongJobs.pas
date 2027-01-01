unit ULocalSongJobs;

{$MODE Delphi}
{$H+}

interface

uses Classes, SysUtils, Contnrs, fpjson;

type
  TLocalSongJobs = class(TThread)
  private
    type TJob = class
      Id, Name, Cover, State, Kind, Chart, Revision, Message: string;
      Torrent: RawByteString;
      Progress: Integer;
      CancelRequested, WorkerDone: Boolean;
      Worker: TThread;
      function Snapshot: TJSONObject;
    end;
    TJobThread = class(TThread)
      Owner: TLocalSongJobs;
      Job: TJob;
      procedure Execute; override;
    end;
  private
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FHelper, FDestination: string;
    FRoots: TStringArray;
    FHelperAvailable: Boolean;
    FWaiting, FActive: TObjectList;
    FMutation: TJob;
    FRecent: TJSONArray;
    procedure StartWorker(Job: TJob);
    function NewJob(const Name, Kind: string; out Error: string): TJob;
    procedure FinishRefresh(const Error: string);
    procedure RunJob(Job: TJob);
    procedure SetState(Job: TJob; const State, Name, Message: string; Progress: Integer);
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

const MaxDownloads = 5;

constructor TLocalSongJobs.Create(const Helper, Destination: string; const Roots: TStringArray);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FWaiting := TObjectList.Create;
  FActive := TObjectList.Create;
  FRecent := TJSONArray.Create;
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
  FWaiting.Free;
  FActive.Free;
  FRecent.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited;
end;

procedure TLocalSongJobs.RequestStop;
begin
  EnterCriticalSection(FLock);
  try
    Terminate;
    RTLEventSetEvent(FWake);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.Available: Boolean;
begin
  Result := (FDestination <> '') and FHelperAvailable;
end;

function TLocalSongJobs.TrashAvailable: Boolean;
begin
  Result := (Length(FRoots) <> 0) and FHelperAvailable;
end;

function TLocalSongJobs.TJob.Snapshot: TJSONObject;
begin
  Result := TJSONObject.Create(['id', Id, 'state', State, 'name', Name,
    'message', Message, 'progress', Progress, 'kind', Kind, 'cover', Cover]);
end;

procedure TLocalSongJobs.TJobThread.Execute;
begin
  try
    Owner.RunJob(Job);
  except
    Owner.SetState(Job, 'error', '', 'Could not run the song helper.', 0);
  end;
  EnterCriticalSection(Owner.FLock);
  try
    Job.WorkerDone := True;
    RTLEventSetEvent(Owner.FWake);
  finally
    LeaveCriticalSection(Owner.FLock);
  end;
end;

procedure TLocalSongJobs.StartWorker(Job: TJob);
var Worker: TJobThread;
begin
  // Caller owns FLock. The job stays owned by FActive until its worker exits.
  try
    Worker := TJobThread.Create(True);
    Job.Worker := Worker;
    Worker.Owner := Self;
    Worker.Job := Job;
    Job.State := 'connecting';
    Worker.Start;
  except
    Job.WorkerDone := True;
    SetState(Job, 'error', '', 'Could not start the song helper worker.', 0);
    RTLEventSetEvent(FWake);
  end;
end;

function TLocalSongJobs.NewJob(const Name, Kind: string; out Error: string): TJob;
var
  Id: TGUID;
begin
  Result := nil;
  if CreateGUID(Id) <> 0 then
  begin
    Error := 'download_id_unavailable';
    Exit;
  end;
  Result := TJob.Create;
  Result.Id := Copy(GUIDToString(Id), 2, 36);
  Result.State := 'queued';
  Result.Name := Name;
  Result.Kind := Kind;
  Error := '';
end;

function TLocalSongJobs.Enqueue(const Torrent: RawByteString; out Error: string; const Name, Cover: string): Boolean;
var Job: TJob;
begin
  Result := False;
  if not Available then
  begin
    Error := 'download_helper_unavailable';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    if Terminated then
    begin
      Error := 'download_busy';
      Exit;
    end;
    Job := NewJob(Name, 'download', Error);
    if Job = nil then Exit;
    Job.Cover := Cover;
    Job.Torrent := Torrent;
    FWaiting.Add(Job);
    RTLEventSetEvent(FWake);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.EnqueueTrash(const Chart, Revision: string; out Error: string): Boolean;
var Job: TJob;
begin
  Result := False;
  if not TrashAvailable then
  begin
    Error := 'download_helper_unavailable';
    Exit;
  end;
  EnterCriticalSection(FLock);
  try
    if Terminated or Assigned(FMutation) then
    begin
      Error := 'download_busy';
      Exit;
    end;
    Job := NewJob('Remove ' + ExtractFileName(Chart), 'trash', Error);
    if Job = nil then Exit;
    Job.Chart := Chart;
    Job.Revision := Revision;
    FActive.Add(Job);
    FMutation := Job;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.StartTrash;
begin
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    if Terminated or not Assigned(FMutation) or (FMutation.Kind <> 'trash') or
      (FMutation.State <> 'queued') then Exit;
    StartWorker(FMutation);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.Cancel(const Id: string): Boolean;
var I: Integer; Job: TJob;
begin
  EnterCriticalSection(FLock);
  try
    for I := 0 to FWaiting.Count - 1 do
      if TJob(FWaiting[I]).Id = Id then
      begin
        FWaiting.Delete(I);
        Exit(True);
      end;
    for I := 0 to FActive.Count - 1 do
    begin
      Job := TJob(FActive[I]);
      if (Job.Id <> Id) or (Job.State = 'refreshing') or Job.WorkerDone or
        (Job.State = 'error') or (Job.State = 'cancelled') or (Job.State = 'done') then Continue;
      Job.CancelRequested := True;
      Job.State := 'cancelling';
      if Job.Worker = nil then
      begin
        SetState(Job, 'cancelled', '', '', 0);
        Job.WorkerDone := True;
        RTLEventSetEvent(FWake);
      end;
      Exit(True);
    end;
    Result := False;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.Snapshot: TJSONArray;
var I: Integer;
begin
  Result := TJSONArray.Create;
  EnterCriticalSection(FLock);
  try
    for I := 0 to FActive.Count - 1 do Result.Add(TJob(FActive[I]).Snapshot);
    for I := 0 to FWaiting.Count - 1 do Result.Add(TJob(FWaiting[I]).Snapshot);
    for I := 0 to FRecent.Count - 1 do Result.Add(FRecent[I].Clone);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.NeedsRefresh: Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    Result := Assigned(FMutation) and (FMutation.State = 'refreshing');
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalSongJobs.LibraryMutationActive: Boolean;
begin
  Result := True;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    Result := Assigned(FMutation) and (FMutation.Kind = 'trash');
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.CatalogRefreshed;
begin
  FinishRefresh('');
end;

procedure TLocalSongJobs.CatalogRefreshFailed;
begin
  FinishRefresh('The file change succeeded, but the library refresh failed. Check the song folders and reload the library.');
end;

procedure TLocalSongJobs.FinishRefresh(const Error: string);
begin
  EnterCriticalSection(FLock);
  try
    if not Assigned(FMutation) or (FMutation.State <> 'refreshing') then Exit;
    if Error = '' then FMutation.State := 'done'
    else FMutation.State := 'error';
    FMutation.Message := Error;
    FMutation := nil;
    RTLEventSetEvent(FWake);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.SetState(Job: TJob; const State, Name, Message: string; Progress: Integer);
begin
  EnterCriticalSection(FLock);
  try
    if Name <> '' then Job.Name := Name;
    Job.Progress := Progress;
    Job.Message := Message;
    if (State = 'done') and (FMutation = Job) then
    begin
      Job.State := 'refreshing';
      if Job.Kind = 'trash' then Job.Message := 'Moved to trash. Waiting for the game to refresh its library.'
      else Job.Message := 'Files installed. Waiting for the game to refresh its library.';
    end
    else if State = 'done' then
    begin
      Job.State := 'error';
      Job.Message := 'The song helper did not wait for permission to install.';
    end
    else if (State = 'error') or (State = 'cancelled') then
    begin
      Job.State := State;
      if FMutation = Job then FMutation := nil;
    end
    else if Job.CancelRequested then Job.State := 'cancelling'
    else
      Job.State := State;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalSongJobs.RunJob(Job: TJob);
var
  Directory, Upload, CancelPath, InstallPermit, Buffer, Chunk, FinalState, FinalName, FinalMessage: string;
  Child: TProcess;
  FileStream: TFileStream;
  AvailableBytes, Count, LineEndAt, FinalProgress: Integer;
  CancelTick: QWord;
  Cancelling, ReadyToInstall, Granted: Boolean;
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
      else if (State = 'connecting') or (State = 'downloading') or (State = 'installing') or
        (State = 'waiting_to_install') then
      begin
        if State = 'waiting_to_install' then ReadyToInstall := True;
        SetState(Job, State, ObjectData.Get('name', ''), ObjectData.Get('message', ''), ObjectData.Get('progress', 0));
      end;
    finally
      Data.Free;
    end;
  end;

begin
  Buffer := '';
  ReadyToInstall := False;
  Directory := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'usce-song-' + Job.Id;
  {$IFDEF UNIX}
  if fpMkdir(PAnsiChar(Directory), &700) <> 0 then
  {$ELSE}
  if not CreateDir(Directory) then
  {$ENDIF}
    raise EInOutError.Create('Cannot create the download workspace');
  Upload := IncludeTrailingPathDelimiter(Directory) + 'song.torrent';
  CancelPath := IncludeTrailingPathDelimiter(Directory) + 'cancel';
  InstallPermit := IncludeTrailingPathDelimiter(Directory) + 'install';
  try
    if Job.Kind = 'download' then
    begin
      FileStream := TFileStream.Create(Upload, fmCreate);
      try
        FileStream.WriteBuffer(Job.Torrent[1], Length(Job.Torrent));
        Job.Torrent := '';
      finally
        FileStream.Free;
      end;
    end;
    Child := TProcess.Create(nil);
    try
      Child.Executable := FHelper;
      if Job.Kind = 'download' then
      begin
        Child.Parameters.Add('--folder');
        Child.Parameters.Add(FDestination);
        Child.Parameters.Add('--torrent');
        Child.Parameters.Add(Upload);
        Child.Parameters.Add('--install-permit');
        Child.Parameters.Add(InstallPermit);
      end
      else
      begin
        Child.Parameters.Add('--trash');
        Child.Parameters.Add(Job.Chart);
        Child.Parameters.Add('--revision');
        Child.Parameters.Add(Job.Revision);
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
          Cancelling := Job.CancelRequested or Terminated;
          Granted := ReadyToInstall and not Cancelling and not Assigned(FMutation);
          if Granted then
          begin
            FMutation := Job;
            ReadyToInstall := False;
          end;
        finally
          LeaveCriticalSection(FLock);
        end;
        if Granted then TFileStream.Create(InstallPermit, fmCreate).Free;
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
    DeleteFile(InstallPermit);
    DeleteFile(Upload);
    RemoveDir(Directory);
  end;
  SetState(Job, FinalState, FinalName, FinalMessage, FinalProgress);
end;

procedure TLocalSongJobs.Execute;
var
  I, RunningDownloads: Integer;
  Job: TJob;
begin
  while not Terminated do
  begin
    RTLEventWaitFor(FWake);
    if Terminated then Break;
    EnterCriticalSection(FLock);
    try
      RunningDownloads := 0;
      for I := FActive.Count - 1 downto 0 do
      begin
        Job := TJob(FActive[I]);
        if Job.WorkerDone then
        begin
          FreeAndNil(Job.Worker);
          if Job.State <> 'refreshing' then
          begin
            FRecent.Insert(0, Job.Snapshot);
            if FRecent.Count > 20 then FRecent.Delete(FRecent.Count - 1);
            FActive.Delete(I);
          end;
        end
        else if Job.Kind = 'download' then Inc(RunningDownloads);
      end;
      while not Terminated and (RunningDownloads < MaxDownloads) and (FWaiting.Count > 0) do
      begin
        Job := TJob(FWaiting.Extract(FWaiting[0]));
        FActive.Add(Job);
        StartWorker(Job);
        Inc(RunningDownloads);
      end;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;
  // Workers observe Terminated and stop their helpers. Do not hold FLock while joining.
  for I := 0 to FActive.Count - 1 do FreeAndNil(TJob(FActive[I]).Worker);
end;

end.

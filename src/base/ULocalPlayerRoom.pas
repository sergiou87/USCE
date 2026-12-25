unit ULocalPlayerRoom;

{$MODE Delphi}
{$H+}

interface

uses Classes, SysUtils, fpjson, ULocalHTTP, ULocalSongRequests, URemoteSongSnapshot;

type
  TLocalPlayerRoom = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FStopEvent: PRTLEvent;
    FHTTP: TLocalHTTP;
    FSongs: TRemoteSongSnapshot;
    FSongTitles, FPlayerTokens: TStringList;
    FRequests: TLocalSongRequests;
    FLibraryPath, FAddress, FPage, FScript, FStyles: string;
    FRoomCode, FError: string;
    FRequestedPort, FPort: Word;
    procedure Route(Request, Response: Pointer);
    procedure Reply(Response: Pointer; Status: Integer; const ContentType, Text: string);
    procedure ReplyJSON(Response: Pointer; Status: Integer; Data: TJSONData);
    procedure Fail(Response: Pointer; Status: Integer; const Reason: string);
    procedure SetError(const Value: string);
    function RoomSnapshot: TJSONObject;
  protected
    procedure Execute; override;
  public
    constructor Create(const LibraryPath, Address: string; Port: Word;
      const Page, Script, Styles: string);
    destructor Destroy; override;
    procedure PublishSongs(Songs: TJSONArray);
    procedure Status(out Port: Word; out RoomCode, Error: string);
  end;

implementation

uses jsonparser;

const
  APIRoot = '/api/v1/';
  RoomCapacity = 64;

procedure HandleLocalHTTP(User, Request, Response: Pointer); cdecl;
begin
  try
    TLocalPlayerRoom(User).Route(Request, Response);
  except
    TLocalPlayerRoom(User).Fail(Response, 500, 'internal_error');
  end;
end;

constructor TLocalPlayerRoom.Create(const LibraryPath, Address: string; Port: Word;
  const Page, Script, Styles: string);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FStopEvent := RTLEventCreate;
  FHTTP := TLocalHTTP.Create;
  FSongs := TRemoteSongSnapshot.Create;
  FSongTitles := TStringList.Create;
  FSongTitles.CaseSensitive := True;
  FSongTitles.Sorted := True;
  FPlayerTokens := TStringList.Create;
  FPlayerTokens.CaseSensitive := True;
  FPlayerTokens.Sorted := True;
  FRequests := TLocalSongRequests.Create;
  FLibraryPath := LibraryPath;
  FAddress := Address;
  FRequestedPort := Port;
  FPage := Page;
  FScript := Script;
  FStyles := Styles;
  Start;
end;

destructor TLocalPlayerRoom.Destroy;
begin
  Terminate;
  RTLEventSetEvent(FStopEvent);
  WaitFor;
  FRequests.Free;
  FPlayerTokens.Free;
  FSongTitles.Free;
  FSongs.Free;
  FHTTP.Free;
  RTLEventDestroy(FStopEvent);
  DoneCriticalSection(FLock);
  inherited;
end;

procedure TLocalPlayerRoom.Execute;
var
  Server: Pointer;
begin
  if not FHTTP.Load(FLibraryPath) then
  begin
    SetError('transport_unavailable');
    Exit;
  end;

  FRoomCode := FHTTP.RandomToken(12);
  if FRoomCode = '' then
  begin
    SetError('random_unavailable');
    Exit;
  end;
  if Terminated then Exit;
  Server := FHTTP.Start(PAnsiChar(FAddress), FRequestedPort, nil, nil, HandleLocalHTTP, Self);
  if Server = nil then
  begin
    SetError('bind_failed');
    Exit;
  end;
  try
    EnterCriticalSection(FLock);
    try
      FPort := FHTTP.Port(Server);
    finally
      LeaveCriticalSection(FLock);
    end;
    RTLEventWaitFor(FStopEvent);
  finally
    FHTTP.Stop(Server);
  end;
end;

procedure TLocalPlayerRoom.SetError(const Value: string);
begin
  EnterCriticalSection(FLock);
  try
    FError := Value;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.Status(out Port: Word; out RoomCode, Error: string);
begin
  EnterCriticalSection(FLock);
  try
    Port := FPort;
    RoomCode := '';
    if Port <> 0 then RoomCode := FRoomCode;
    Error := FError;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.PublishSongs(Songs: TJSONArray);
var
  Song: TJSONObject;
  I: Integer;
begin
  EnterCriticalSection(FLock);
  try
    FSongs.Replace(Songs);
    FSongTitles.Clear;
    for I := 0 to Songs.Count - 1 do
    begin
      Song := Songs.Objects[I];
      FSongTitles.Add(Song.Get('catalogKey', '') + '=' + Song.Get('title', ''));
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.Reply(Response: Pointer; Status: Integer;
  const ContentType, Text: string);
begin
  FHTTP.Reply(Response, Status, PAnsiChar(ContentType), PAnsiChar(Text), Length(Text));
end;

procedure TLocalPlayerRoom.ReplyJSON(Response: Pointer; Status: Integer; Data: TJSONData);
begin
  try
    Reply(Response, Status, 'application/json; charset=utf-8', Data.AsJSON);
  finally
    Data.Free;
  end;
end;

procedure TLocalPlayerRoom.Fail(Response: Pointer; Status: Integer; const Reason: string);
begin
  ReplyJSON(Response, Status, TJSONObject.Create(['error', Reason]));
end;

function TLocalPlayerRoom.RoomSnapshot: TJSONObject;
var
  Requests: TJSONArray;
  Item: TLocalSongRequest;
  Index: Integer;
  Title: string;
begin
  Result := TJSONObject.Create;
  Requests := TJSONArray.Create;
  Result.Add('requests', Requests);
  for Item in FRequests.Snapshot do
  begin
    Index := FSongTitles.IndexOfName(Item.CatalogKey);
    Title := '';
    if Index >= 0 then Title := FSongTitles.ValueFromIndex[Index];
    Requests.Add(TJSONObject.Create(['id', Int64(Item.Id), 'catalogKey', string(Item.CatalogKey),
      'title', Title, 'votes', Item.Votes, 'approved', Item.Approved, 'available', Index >= 0]));
  end;
end;

procedure TLocalPlayerRoom.Route(Request, Response: Pointer);
var
  Path, Method, Origin, Token, CatalogKey, Text: string;
  Bytes: PAnsiChar;
  Length: Cardinal;
  Data, Value: TJSONData;
  Args: TJSONObject;
  Id: Cardinal;
  Outcome: TLocalSongRequestResult;
begin
  Path := FHTTP.Path(Request);
  Method := FHTTP.Method(Request);
  if Method = 'GET' then
  begin
    if Path = '/' then begin Reply(Response, 200, 'text/html; charset=utf-8', FPage); Exit; end;
    if Path = '/room.js' then begin Reply(Response, 200, 'text/javascript; charset=utf-8', FScript); Exit; end;
    if Path = '/room.css' then begin Reply(Response, 200, 'text/css; charset=utf-8', FStyles); Exit; end;
  end;
  if (Method <> 'POST') or (Copy(Path, 1, System.Length(APIRoot)) <> APIRoot) then
  begin
    Fail(Response, 404, 'not_found');
    Exit;
  end;
  // The browser never sends a cookie for API authority. No cross-origin client
  // can read the room or make a privileged request using a user's session.
  Origin := FHTTP.Header(Request, 'Origin');
  if (Origin <> '') and (Origin <> 'http://' + FHTTP.Header(Request, 'Host')) then
  begin
    Fail(Response, 403, 'invalid_origin');
    Exit;
  end;
  if string(FHTTP.Header(Request, 'Content-Type')) <> 'application/json' then
  begin
    Fail(Response, 415, 'json_required');
    Exit;
  end;
  Bytes := FHTTP.Body(Request, Length);
  if (Length = 0) or (Length > 512) then
  begin
    Fail(Response, 400, 'invalid_body');
    Exit;
  end;
  SetString(Text, Bytes, Length);
  try
    Data := GetJSON(Text);
  except
    Fail(Response, 400, 'invalid_json');
    Exit;
  end;
  try
    if not (Data is TJSONObject) then
    begin
      Fail(Response, 400, 'object_required');
      Exit;
    end;
    Args := TJSONObject(Data);
    EnterCriticalSection(FLock);
    try
      if Path = APIRoot + 'join' then
      begin
        if Args.Get('code', '') <> FRoomCode then Fail(Response, 403, 'room_code_invalid')
        else if FPlayerTokens.Count >= RoomCapacity then Fail(Response, 409, 'room_full')
        else
        begin
          Token := FHTTP.RandomToken(24);
          if Token = '' then Fail(Response, 503, 'random_unavailable')
          else
          begin
            FPlayerTokens.Add(Token);
            ReplyJSON(Response, 201, TJSONObject.Create(['token', Token]));
          end;
        end;
        Exit;
      end;

      Token := FHTTP.Header(Request, 'Authorization');
      if (System.Length(Token) <> 55) or (Copy(Token, 1, 7) <> 'Bearer ') or
        (FPlayerTokens.IndexOf(Copy(Token, 8, 48)) < 0) then
      begin
        Fail(Response, 401, 'join_required');
        Exit;
      end;

      if Path = APIRoot + 'catalog' then
        ReplyJSON(Response, 200, FSongs.Query(Args))
      else if Path = APIRoot + 'room' then
        ReplyJSON(Response, 200, RoomSnapshot)
      else if Path = APIRoot + 'request' then
      begin
        CatalogKey := Args.Get('catalogKey', '');
        if FSongTitles.IndexOfName(CatalogKey) < 0 then
        begin
          Fail(Response, 404, 'song_unavailable');
          Exit;
        end;
        Outcome := FRequests.RequestSong(CatalogKey, Token, Id);
        if Outcome in [lsrOk, lsrAlreadyRequested] then
          ReplyJSON(Response, 200, TJSONObject.Create(['id', Int64(Id)]))
        else Fail(Response, 409, 'request_limit');
      end
      else if Path = APIRoot + 'vote' then
      begin
        Value := Args.Find('id');
        if (Value = nil) or (Value.JSONType <> jtNumber) or (Value.AsFloat < 1) or
          (Value.AsFloat > High(Cardinal)) or (Frac(Value.AsFloat) <> 0) then
        begin
          Fail(Response, 400, 'invalid_request_id');
          Exit;
        end;
        Id := Value.AsInt64;
        Value := Args.Find('active');
        if (Value = nil) or (Value.JSONType <> jtBoolean) then
          Fail(Response, 400, 'invalid_vote')
        else
          case FRequests.SetVote(Id, Token, Value.AsBoolean) of
            lsrOk: ReplyJSON(Response, 200, RoomSnapshot);
            lsrNotFound: Fail(Response, 404, 'request_unavailable');
          else
            Fail(Response, 409, 'vote_limit');
          end;
      end
      else Fail(Response, 404, 'not_found');
    finally
      LeaveCriticalSection(FLock);
    end;
  finally
    Data.Free;
  end;
end;

end.

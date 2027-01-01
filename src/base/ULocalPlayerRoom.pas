unit ULocalPlayerRoom;

{$MODE Delphi}
{$H+}

interface

uses Classes, SysUtils, fpjson, ULocalHTTP, ULocalOwnerAccess, ULocalSongRequests,
  ULocalSongJobs, ULocalCatalogAccount, URemoteControl, URemoteSongSnapshot;

type
  TLocalGuestPermission = (lgpController, lgpPlaySong, lgpRandom, lgpPresent);
  TLocalGuestPermissions = set of TLocalGuestPermission;

  TLocalGuest = class
  public
    Id: Integer;
    Permissions: TLocalGuestPermissions;
    CommandId: Cardinal;
    CommandState: string;
  end;

  TLocalOwnerCommand = record
    Id, RequestId: Cardinal;
    Command: TRemoteControlCommand;
    CatalogKey: UTF8String;
    Volume: Integer;
    DeleteRevision: string;
    InvitePlayers: Boolean;
    Guest: TLocalGuest;
    GuestCanPlay: Boolean;
  end;

  TLocalPlayerRoom = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FStopEvent: PRTLEvent;
    FHTTP: TLocalHTTP;
    FOwner: TLocalOwnerAccess;
    FJobs: TLocalSongJobs;
    FCatalogAccount: TLocalCatalogAccount;
    FSongs, FPublicSongs: TRemoteSongSnapshot;
    FSongTitles, FSongArtists, FPlayerTokens, FCoverPaths: TStringList;
    FRequests: TLocalSongRequests;
    FLibraryPath, FAddress, FRequestedAddress, FPage, FScript, FStyles: string;
    FRoomCode, FError: string;
    FPlayingTitle, FPlayingArtist: UTF8String;
    FScreen: string;
    FVolume: Integer;
    FRequestedPort, FPort, FOwnerPort: Word;
    FOwnerCommand: TLocalOwnerCommand;
    FCommandId: Cardinal;
    FLastOwnerCommandId: Cardinal;
    FLastOwnerCommandState: string;
    FCommandState: string;
    FCommandDeadline: QWord;
    FWaitingForScreen: Boolean;
    FFinishedOwnerCommand: TLocalOwnerCommand;
    FFinishedOwnerReason: string;
    FRevokeRequested, FRevoking: Boolean;
    FNextGuestCatalogSearch: QWord;
    procedure SetCommandState(const State: string);
    function QueueCommand(const Command: TLocalOwnerCommand): Cardinal;
    procedure ClearGuestPermissions;
    function FindGuest(const Player: string): TLocalGuest;
    function Guests: TJSONArray;
    procedure RouteGuestCommand(const Path, Player: string; Args: TJSONObject; Response: Pointer);
    procedure Route(Request, Response: Pointer; Owner: Boolean);
    procedure RouteOwner(const Path, Bearer: string; Args: TJSONObject; Response: Pointer);
    procedure UploadTorrent(Request, Response: Pointer);
    procedure ReplyCover(Response: Pointer; const FileName: string; Owner: Boolean);
    procedure Reply(Response: Pointer; Status: Integer; const ContentType, Text: string);
    procedure ReplyJSON(Response: Pointer; Status: Integer; Data: TJSONData);
    procedure Fail(Response: Pointer; Status: Integer; const Reason: string);
    procedure SetError(const Value: string);
    function RoomSnapshot(const Player: string = ''): TJSONObject;
  protected
    procedure Execute; override;
  public
    constructor Create(const LibraryPath, Address: string; Port: Word;
      const Page, Script, Styles: string; const OwnerStatePath: string = '';
      const HelperPath: string = ''; const SongFolder: string = ''; const SongRoots: TStringArray = nil;
      const CatalogHelper: string = '');
    destructor Destroy; override;
    procedure RequestStop;
    function PublishSongs(Songs: TJSONArray): Boolean;
    function PublishGameState(const Screen: string; const Title, Artist: UTF8String): Boolean;
    procedure PublishVolume(Volume: Integer);
    function Status(out Port: Word; out RoomCode, Error: string): Boolean;
    function PlayerLink: string;
    function BuildQR(const Text: string; out Modules: TBytes): Integer;
    function BeginOwnerPairing: string;
    function TakeOwnerPairingPrompt: Boolean;
    procedure ConfirmOwnerPairing(Approved: Boolean);
    procedure RevokeOwner;
    function TakeOwnerCommand(out Command: TLocalOwnerCommand; SongSelectorReady: Boolean = False;
      DesktopReady: Boolean = True; OwnerRouteReady: Boolean = False): Boolean;
    function DeferGameCommand(const Command: TLocalOwnerCommand): Boolean;
    procedure FinishOwnerCommand(const Command: TLocalOwnerCommand; const Reason: string);
    procedure FlushOwnerCommand;
    function NeedsLibraryRefresh: Boolean;
    procedure CatalogRefreshed;
    procedure CatalogRefreshFailed;
    function MoveChartToTrash(const Chart, Revision: string; out Error: string): Boolean;
    procedure StartTrash;
    function LibraryMutationActive: Boolean;
  end;

implementation

uses jsonparser, Sockets, base64, ULocalRemoteDiscovery, URemoteMediaStream;

const
  APIRoot = '/api/v1/';
  RoomCapacity = 64;

function GuestPermission(Command: TRemoteControlCommand): TLocalGuestPermission;
begin
  if Command = rccSongRandom then Result := lgpRandom
  else if Command = rccSongStart then Result := lgpPlaySong
  else if Command = rccSongSelect then Result := lgpPresent
  else Result := lgpController;
end;

function GuestMayRun(Guest: TLocalGuest; Command: TRemoteControlCommand): Boolean;
begin
  Result := (GuestPermission(Command) in Guest.Permissions) and
    ((Command <> rccContinuousSkip) or (lgpPlaySong in Guest.Permissions));
end;

function GuestInfo(Guest: TLocalGuest): TJSONObject;
begin
  Result := TJSONObject.Create(['id', Guest.Id, 'controller', lgpController in Guest.Permissions,
    'playSong', lgpPlaySong in Guest.Permissions, 'random', lgpRandom in Guest.Permissions,
    'present', lgpPresent in Guest.Permissions]);
end;

function ReadGuestPermissions(Args: TJSONObject; out Permissions: TLocalGuestPermissions): Boolean;
var Controller, PlaySong, Random, Present: TJSONData;
begin
  Controller := Args.Find('controller');
  PlaySong := Args.Find('playSong');
  Random := Args.Find('random');
  Present := Args.Find('present');
  Result := Assigned(Controller) and (Controller.JSONType = jtBoolean) and
    Assigned(PlaySong) and (PlaySong.JSONType = jtBoolean) and
    Assigned(Random) and (Random.JSONType = jtBoolean) and ((Present = nil) or (Present.JSONType = jtBoolean));
  Permissions := [];
  if not Result then Exit;
  if Controller.AsBoolean then Include(Permissions, lgpController);
  if PlaySong.AsBoolean then Include(Permissions, lgpPlaySong);
  if Random.AsBoolean then Include(Permissions, lgpRandom);
  if Assigned(Present) and Present.AsBoolean then Include(Permissions, lgpPresent);
end;

function DefaultLocalAddress: string;
var
  Socket: LongInt;
  Target, Local: TInetSockAddr;
  AddressLength: TSockLen;
begin
  Result := '127.0.0.1';
  Socket := fpSocket(AF_INET, SOCK_DGRAM, 0);
  if Socket = -1 then Exit;
  try
    FillChar(Target, SizeOf(Target), 0);
    Target.sin_family := AF_INET;
    Target.sin_port := htons(5353);
    // A UDP connect chooses the interface for link-local multicast. It does
    // not send a packet or require that an Internet service be reachable.
    Target.sin_addr := StrToNetAddr('224.0.0.251');
    if fpConnect(Socket, @Target, SizeOf(Target)) <> 0 then Exit;
    AddressLength := SizeOf(Local);
    if fpGetSockName(Socket, @Local, @AddressLength) = 0 then
      Result := NetAddrToStr(Local.sin_addr);
  finally
    CloseSocket(Socket);
  end;
end;

procedure HandleLocalHTTP(User, Request, Response: Pointer); cdecl;
begin
  try
    TLocalPlayerRoom(User).Route(Request, Response, False);
  except
    TLocalPlayerRoom(User).Fail(Response, 500, 'internal_error');
  end;
end;

procedure HandleOwnerHTTP(User, Request, Response: Pointer); cdecl;
begin
  try
    TLocalPlayerRoom(User).Route(Request, Response, True);
  except
    TLocalPlayerRoom(User).Fail(Response, 500, 'internal_error');
  end;
end;

constructor TLocalPlayerRoom.Create(const LibraryPath, Address: string; Port: Word;
  const Page, Script, Styles, OwnerStatePath, HelperPath, SongFolder: string; const SongRoots: TStringArray;
  const CatalogHelper: string);
begin
  inherited Create(True);
  InitCriticalSection(FLock);
  FStopEvent := RTLEventCreate;
  FHTTP := TLocalHTTP.Create;
  if OwnerStatePath <> '' then FOwner := TLocalOwnerAccess.Create(FHTTP, OwnerStatePath);
  if HelperPath <> '' then FJobs := TLocalSongJobs.Create(HelperPath, SongFolder, SongRoots);
  if (CatalogHelper <> '') and FileExists(CatalogHelper) then
    FCatalogAccount := TLocalCatalogAccount.Create(CatalogHelper, FJobs);
  FSongs := TRemoteSongSnapshot.Create;
  FPublicSongs := TRemoteSongSnapshot.Create;
  FSongTitles := TStringList.Create;
  FSongArtists := TStringList.Create;
  FCoverPaths := TStringList.Create;
  FCoverPaths.CaseSensitive := True;
  FSongTitles.CaseSensitive := True;
  FSongTitles.Sorted := True;
  FPlayerTokens := TStringList.Create;
  FPlayerTokens.OwnsObjects := True;
  FPlayerTokens.CaseSensitive := True;
  FPlayerTokens.Sorted := True;
  FRequests := TLocalSongRequests.Create;
  FLibraryPath := LibraryPath;
  FRequestedAddress := Address;
  FRequestedPort := Port;
  FPage := Page;
  FScript := Script;
  FStyles := Styles;
  Start;
end;

destructor TLocalPlayerRoom.Destroy;
begin
  RequestStop;
  WaitFor;
  FCatalogAccount.Free;
  FJobs.Free;
  FRequests.Free;
  FPlayerTokens.Free;
  FSongTitles.Free;
  FSongArtists.Free;
  FCoverPaths.Free;
  FSongs.Free;
  FPublicSongs.Free;
  FOwner.Free;
  FHTTP.Free;
  RTLEventDestroy(FStopEvent);
  DoneCriticalSection(FLock);
  inherited;
end;

function TLocalPlayerRoom.NeedsLibraryRefresh: Boolean;
begin
  Result := Assigned(FJobs) and FJobs.NeedsRefresh;
end;

procedure TLocalPlayerRoom.CatalogRefreshed;
begin
  if Assigned(FJobs) then FJobs.CatalogRefreshed;
end;

procedure TLocalPlayerRoom.CatalogRefreshFailed;
begin
  if Assigned(FJobs) then FJobs.CatalogRefreshFailed;
end;

function TLocalPlayerRoom.MoveChartToTrash(const Chart, Revision: string; out Error: string): Boolean;
begin
  Error := 'download_helper_unavailable';
  Result := Assigned(FJobs) and FJobs.EnqueueTrash(Chart, Revision, Error);
end;

procedure TLocalPlayerRoom.StartTrash;
begin
  if Assigned(FJobs) then FJobs.StartTrash;
end;

function TLocalPlayerRoom.LibraryMutationActive: Boolean;
begin
  Result := Assigned(FJobs) and FJobs.LibraryMutationActive;
end;

procedure TLocalPlayerRoom.RequestStop;
begin
  Terminate;
  RTLEventSetEvent(FStopEvent);
end;

procedure TLocalPlayerRoom.Execute;
var
  Server, OwnerServer: Pointer;
  Port: Word;
  Pem, Address, NewAddress, OwnerError: string;

  procedure CloseListeners;
  begin
    EnterCriticalSection(FLock);
    try
      FOwnerPort := 0;
      FPort := 0;
    finally
      LeaveCriticalSection(FLock);
    end;
    if OwnerServer <> nil then FHTTP.Stop(OwnerServer);
    if Server <> nil then FHTTP.Stop(Server);
    OwnerServer := nil;
    Server := nil;
  end;

  procedure OpenListeners;
  var
    Error: string;
  begin
    Error := OwnerError;
    Server := FHTTP.Start(PAnsiChar(Address), FRequestedPort, nil, nil, HandleLocalHTTP, Self);
    if Server = nil then Error := 'bind_failed'
    else if Pem <> '' then
    begin
      Port := FRequestedPort;
      if (Port > 0) and (Port < High(Word)) then Inc(Port);
      OwnerServer := FHTTP.Start(PAnsiChar(Address), Port, PAnsiChar(Pem), PAnsiChar(Pem), HandleOwnerHTTP, Self);
      if OwnerServer = nil then Error := 'owner_bind_failed';
    end;
    EnterCriticalSection(FLock);
    try
      FAddress := Address;
      FPort := FHTTP.Port(Server);
      FOwnerPort := FHTTP.Port(OwnerServer);
      FError := Error;
    finally
      LeaveCriticalSection(FLock);
    end;
  end;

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
  if Assigned(FOwner) then
  begin
    try
      if FOwner.Load then Pem := FOwner.Pem
      else OwnerError := 'owner_state_unavailable';
    except
      OwnerError := 'owner_state_unavailable';
    end;
  end;
  Address := FRequestedAddress;
  if Address = '' then Address := DefaultLocalAddress;
  Server := nil;
  OwnerServer := nil;
  try
    if not Terminated then OpenListeners;
    while not Terminated do
    begin
      if OwnerServer <> nil then AnnounceLocalOwner(Address, FHTTP.Port(OwnerServer), FOwner.Fingerprint);
      RTLEventWaitFor(FStopEvent, 4000);
      if Terminated then Break;
      EnterCriticalSection(FLock);
      try
        if FRevokeRequested then
        begin
          FRevokeRequested := False;
          try
            if not FOwner.Revoke then FError := 'owner_state_unavailable';
          except
            FError := 'owner_state_unavailable';
          end;
          FRevoking := False;
        end;
      finally
        LeaveCriticalSection(FLock);
      end;
      NewAddress := FRequestedAddress;
      if NewAddress = '' then NewAddress := DefaultLocalAddress;
      if (Address <> NewAddress) or (Server = nil) or (FHTTP.Running(Server) = 0) or
        ((Pem <> '') and ((OwnerServer = nil) or (FHTTP.Running(OwnerServer) = 0))) then
      begin
        CloseListeners;
        Address := NewAddress;
        if not Terminated then OpenListeners;
      end;
    end;
  finally
    CloseListeners;
    if Assigned(FJobs) then
    begin
      FJobs.RequestStop;
      FJobs.WaitFor;
    end;
  end;
end;

function TLocalPlayerRoom.PlayerLink: string;
begin
  Result := '';
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    if FPort <> 0 then
      Result := 'http://' + FAddress + ':' + IntToStr(FPort) + '/#room=' + FRoomCode;
  finally
    LeaveCriticalSection(FLock);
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

function TLocalPlayerRoom.BeginOwnerPairing: string;
var
  Code: string;
begin
  Result := '';
  EnterCriticalSection(FLock);
  try
    if (FOwnerPort = 0) or FRevoking then Exit;
    Code := FOwner.BeginPairing;
    if Code <> '' then
      Result := 'https://' + FAddress + ':' + IntToStr(FOwnerPort) + '/#pin=' + FOwner.Fingerprint +
        '&code=' + Code;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalPlayerRoom.TakeOwnerPairingPrompt: Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    Result := (FOwnerPort <> 0) and FOwner.TakePrompt;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.ConfirmOwnerPairing(Approved: Boolean);
begin
  EnterCriticalSection(FLock);
  try
    if FOwnerPort <> 0 then FOwner.Confirm(Approved);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.RevokeOwner;
begin
  EnterCriticalSection(FLock);
  try
    if (FOwnerPort = 0) or FRevoking then Exit;
    FRevoking := True;
    FRevokeRequested := True;
    ClearGuestPermissions;
    if FCommandState = 'queued' then SetCommandState('revoked');
    RTLEventSetEvent(FStopEvent);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.SetCommandState(const State: string);
begin
  FCommandState := State;
  if Assigned(FOwnerCommand.Guest) then FOwnerCommand.Guest.CommandState := State
  else FLastOwnerCommandState := State;
end;

function TLocalPlayerRoom.QueueCommand(const Command: TLocalOwnerCommand): Cardinal;
begin
  Result := 0;
  if (FCommandState = 'queued') and (GetTickCount64 >= FCommandDeadline) then SetCommandState('expired');
  if (FCommandState = 'queued') or (FCommandState = 'executing') or
    (FCommandId = High(Cardinal)) then Exit;
  Inc(FCommandId);
  FOwnerCommand := Command;
  FWaitingForScreen := False;
  FOwnerCommand.Id := FCommandId;
  if Assigned(Command.Guest) then Command.Guest.CommandId := FCommandId
  else FLastOwnerCommandId := FCommandId;
  FCommandDeadline := GetTickCount64 + 1000;
  if not Assigned(Command.Guest) and ((Command.DeleteRevision <> '') or
    (Command.Command in [rccSongSelect, rccSongStart])) then
    FCommandDeadline := GetTickCount64 + 20000;
  SetCommandState('queued');
  Result := FCommandId;
end;

procedure TLocalPlayerRoom.ClearGuestPermissions;
var I: Integer;
begin
  for I := 0 to FPlayerTokens.Count - 1 do TLocalGuest(FPlayerTokens.Objects[I]).Permissions := [];
end;

function TLocalPlayerRoom.FindGuest(const Player: string): TLocalGuest;
var I: Integer;
begin
  Result := nil;
  I := FPlayerTokens.IndexOf(Copy(Player, 8, 48));
  if I >= 0 then Result := TLocalGuest(FPlayerTokens.Objects[I]);
end;

function TLocalPlayerRoom.Guests: TJSONArray;
var I: Integer;
begin
  Result := TJSONArray.Create;
  for I := 0 to FPlayerTokens.Count - 1 do Result.Add(GuestInfo(TLocalGuest(FPlayerTokens.Objects[I])));
end;

function TLocalPlayerRoom.TakeOwnerCommand(out Command: TLocalOwnerCommand; SongSelectorReady,
  DesktopReady, OwnerRouteReady: Boolean): Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    if FCommandState <> 'queued' then Exit;
    if GetTickCount64 >= FCommandDeadline then
    begin
      SetCommandState('expired');
      Exit;
    end;
    if Assigned(FOwnerCommand.Guest) and
      not GuestMayRun(FOwnerCommand.Guest, FOwnerCommand.Command) then
    begin
      SetCommandState('permission_required');
      Exit;
    end;
    if not Assigned(FOwnerCommand.Guest) and ((FOwnerCommand.DeleteRevision <> '') or
      (FOwnerCommand.Command in [rccSongSelect, rccSongStart])) then
    begin
      if not DesktopReady or (FWaitingForScreen and not OwnerRouteReady) then Exit;
    end
    else if FWaitingForScreen and not SongSelectorReady then Exit;
    FWaitingForScreen := False;
    Command := FOwnerCommand;
    if Assigned(Command.Guest) then Command.GuestCanPlay := lgpPlaySong in Command.Guest.Permissions;
    SetCommandState('executing');
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalPlayerRoom.DeferGameCommand(const Command: TLocalOwnerCommand): Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    if (FCommandId <> Command.Id) or (FCommandState <> 'executing') then Exit;
    if Assigned(Command.Guest) and not GuestMayRun(Command.Guest, Command.Command) then Exit;
    FWaitingForScreen := True;
    if Assigned(Command.Guest) or (Command.Command = rccSongRandom) then
      FCommandDeadline := GetTickCount64 + 3000;
    SetCommandState('queued');
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.FinishOwnerCommand(const Command: TLocalOwnerCommand; const Reason: string);
begin
  FFinishedOwnerCommand := Command;
  FFinishedOwnerReason := Reason;
  FlushOwnerCommand;
end;

procedure TLocalPlayerRoom.FlushOwnerCommand;
var
  Command: TLocalOwnerCommand;
  Reason: string;
begin
  if (FFinishedOwnerCommand.Id = 0) or (TryEnterCriticalSection(FLock) = 0) then Exit;
  try
    Command := FFinishedOwnerCommand;
    Reason := FFinishedOwnerReason;
    FFinishedOwnerCommand := Default(TLocalOwnerCommand);
    FFinishedOwnerReason := '';
    if (Command.Id <> FCommandId) or (FCommandState <> 'executing') then Exit;
    if Reason = '' then
    begin
      if Command.RequestId <> 0 then FRequests.Remove(Command.RequestId);
      SetCommandState('accepted');
    end
    else SetCommandState(Reason);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalPlayerRoom.Status(out Port: Word; out RoomCode, Error: string): Boolean;
begin
  Port := 0;
  RoomCode := '';
  Error := '';
  Result := TryEnterCriticalSection(FLock) <> 0;
  if not Result then Exit;
  try
    Port := FPort;
    if Port <> 0 then RoomCode := FRoomCode;
    Error := FError;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TLocalPlayerRoom.BuildQR(const Text: string; out Modules: TBytes): Integer;
begin
  SetLength(Modules, 177 * 177);
  Result := FHTTP.QR(PAnsiChar(Text), @Modules[0], Length(Modules));
  SetLength(Modules, Result * Result);
end;

function TLocalPlayerRoom.PublishSongs(Songs: TJSONArray): Boolean;
var
  Song: TJSONObject;
  PublicSongs, OwnerSongs: TJSONArray;
  OwnerSnapshot, GuestSnapshot: TRemoteSongSnapshot;
  Titles, Artists, Covers: TStringList;
  Metadata, OwnerMetadata: TJSONObject;
  Key, CoverPath: string;
  I: Integer;
begin
  Result := False;
  PublicSongs := TJSONArray.Create;
  OwnerSongs := TJSONArray.Create;
  OwnerSnapshot := TRemoteSongSnapshot.Create;
  GuestSnapshot := TRemoteSongSnapshot.Create;
  Titles := TStringList.Create;
  Artists := TStringList.Create;
  Covers := TStringList.Create;
  try
    Titles.CaseSensitive := True;
    Artists.CaseSensitive := True;
    Covers.CaseSensitive := True;
    for I := 0 to Songs.Count - 1 do
    begin
      Song := Songs.Objects[I];
      Key := Song.Get('catalogKey', '');
      CoverPath := Song.Get('coverPath', '');
      Metadata := TJSONObject.Create(['catalogKey', Key, 'title', Song.Get('title', ''),
        'artist', Song.Get('artist', '')]);
      if CoverPath <> '' then
      begin
        Covers.Add(Key + '=' + CoverPath);
        Metadata.Add('hasCover', True);
      end;
      PublicSongs.Add(Metadata);
      OwnerMetadata := TJSONObject(Metadata.Clone);
      OwnerMetadata.Add('revision', Song.Get('revision', ''));
      OwnerSongs.Add(OwnerMetadata);
      Titles.Add(Key + '=' + Song.Get('title', ''));
      Artists.Add(Key + '=' + Song.Get('artist', ''));
    end;
    OwnerSnapshot.Replace(OwnerSongs);
    GuestSnapshot.Replace(PublicSongs);
    if TryEnterCriticalSection(FLock) = 0 then Exit;
    try
      FSongs.Free;
      FSongs := OwnerSnapshot;
      OwnerSnapshot := nil;
      FPublicSongs.Free;
      FPublicSongs := GuestSnapshot;
      GuestSnapshot := nil;
      FSongTitles.Free;
      FSongTitles := Titles;
      Titles := nil;
      FSongArtists.Free;
      FSongArtists := Artists;
      Artists := nil;
      FCoverPaths.Free;
      FCoverPaths := Covers;
      Covers := nil;
      Result := True;
    finally
      LeaveCriticalSection(FLock);
    end;
  finally
    Titles.Free;
    Artists.Free;
    Covers.Free;
    OwnerSnapshot.Free;
    GuestSnapshot.Free;
    PublicSongs.Free;
    OwnerSongs.Free;
  end;
end;

function TLocalPlayerRoom.PublishGameState(const Screen: string; const Title, Artist: UTF8String): Boolean;
begin
  Result := False;
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    FPlayingTitle := Title;
    FPlayingArtist := Artist;
    FScreen := Screen;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.PublishVolume(Volume: Integer);
begin
  if TryEnterCriticalSection(FLock) = 0 then Exit;
  try
    FVolume := Volume;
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

procedure TLocalPlayerRoom.ReplyCover(Response: Pointer; const FileName: string; Owner: Boolean);
var
  Stream: TRemoteMediaStream;
  Bytes: RawByteString;
  Mime: string;
begin
  if FileName <> '' then
    try
      Stream := TRemoteMediaStream.Create(FileName);
      try
        if Stream.Total >= 8 then
        begin
          Bytes := '';
          while Stream.Remaining > 0 do Bytes := Bytes + Stream.ReadChunk;
          Mime := '';
          if Copy(Bytes, 1, 8) = #137'PNG'#13#10#26#10 then Mime := 'image/png'
          else if Copy(Bytes, 1, 3) = #255#216#255 then Mime := 'image/jpeg'
          else if (Copy(Bytes, 1, 4) = 'RIFF') and (Copy(Bytes, 9, 4) = 'WEBP') then Mime := 'image/webp';
          if Mime <> '' then
          begin
            if Owner then ReplyJSON(Response, 200, TJSONObject.Create(['cover', EncodeStringBase64(Bytes)]))
            else Reply(Response, 200, Mime, Bytes);
            Exit;
          end;
        end;
      finally
        Stream.Free;
      end;
    except
      // Covers may disappear while the library refreshes.
    end;
  Fail(Response, 404, 'cover_unavailable');
end;

function TLocalPlayerRoom.RoomSnapshot(const Player: string): TJSONObject;
var
  Requests: TJSONArray;
  Item: TLocalSongRequest;
  Index: Integer;
  Title: string;
  Guest: TLocalGuest;
begin
  Result := TJSONObject.Create(['screen', FScreen]);
  Guest := FindGuest(Player);
  if Assigned(Guest) then Result.Add('guest', GuestInfo(Guest));
  if FPlayingTitle <> '' then
    Result.Add('playing', TJSONObject.Create(['title', string(FPlayingTitle), 'artist', string(FPlayingArtist)]));
  Requests := TJSONArray.Create;
  Result.Add('requests', Requests);
  for Item in FRequests.Snapshot do
  begin
    Index := FSongTitles.IndexOfName(Item.CatalogKey);
    Title := '';
    if Index >= 0 then Title := FSongTitles.ValueFromIndex[Index];
    Requests.Add(TJSONObject.Create(['id', Int64(Item.Id), 'catalogKey', string(Item.CatalogKey),
      'title', Title, 'artist', FSongArtists.Values[Item.CatalogKey], 'votes', Item.Votes,
      'approved', Item.Approved, 'available', Index >= 0,
      'voted', (Player <> '') and FRequests.HasVote(Item.Id, Player)]));
  end;
end;

procedure TLocalPlayerRoom.RouteOwner(const Path, Bearer: string; Args: TJSONObject; Response: Pointer);
var
  Token, Reason, Action, Username, Password, Query, Field, CatalogId: string;
  ChartRevision: string;
  Value: TJSONData;
  Id: Cardinal;
  Song: TLocalSongRequest;
  Command: TRemoteControlCommand;
  AccountRequest: TJSONObject;
  Direction, Volume, Page: Integer;
  I: Integer;
  Guest: TLocalGuest;
  GuestPermissions: TLocalGuestPermissions;
  Queued: TLocalOwnerCommand;
begin
  if FRevoking then
  begin
    Fail(Response, 503, 'owner_revoking');
    Exit;
  end;
  if Path = APIRoot + 'owner/pair' then
  begin
    Token := FOwner.Claim(Args.Get('code', ''));
    if Token = '' then Fail(Response, 403, 'pair_code_invalid')
    else ReplyJSON(Response, 202, TJSONObject.Create(['claim', Token]));
    Exit;
  end;
  if Path = APIRoot + 'owner/complete' then
  begin
    Reason := FOwner.Complete(Args.Get('claim', ''), Token);
    if Reason = '' then
    begin
      ClearGuestPermissions;
      if FCommandState = 'queued' then SetCommandState('revoked');
      ReplyJSON(Response, 200, TJSONObject.Create(['token', Token]));
    end
    else if Reason = 'awaiting_confirmation' then
      ReplyJSON(Response, 202, TJSONObject.Create(['status', Reason]))
    else Fail(Response, 403, Reason);
    Exit;
  end;
  if (Copy(Bearer, 1, 7) <> 'Bearer ') or not FOwner.Authorized(Copy(Bearer, 8, MaxInt)) then
  begin
    Fail(Response, 401, 'owner_pairing_required');
    Exit;
  end;
  if Path = APIRoot + 'owner/catalogAccount' then
  begin
    if FCatalogAccount = nil then Reason := 'unavailable' else Reason := FCatalogAccount.State;
    ReplyJSON(Response, 200, TJSONObject.Create(['state', Reason]));
    Exit;
  end;
  if Path = APIRoot + 'owner/espanaCatalog' then
  begin
    if FCatalogAccount = nil then Fail(Response, 503, 'catalog_account_unavailable')
    else ReplyJSON(Response, 200, FCatalogAccount.Catalog);
    Exit;
  end;
  if Path = APIRoot + 'owner/downloadRequests' then
  begin
    if FCatalogAccount = nil then ReplyJSON(Response, 200, TJSONObject.Create(['requests', TJSONArray.Create]))
    else ReplyJSON(Response, 200, TJSONObject.Create(['requests', FCatalogAccount.DownloadRequests]));
    Exit;
  end;
  if Path = APIRoot + 'owner/dismissDownloadRequest' then
  begin
    if Assigned(FCatalogAccount) and FCatalogAccount.DismissDownload(Args.Get('id', '')) then
      ReplyJSON(Response, 200, TJSONObject.Create(['state', 'dismissed']))
    else Fail(Response, 409, 'catalog_song_unavailable');
    Exit;
  end;
  if Path = APIRoot + 'owner/catalogAccountAction' then
  begin
    if FCatalogAccount = nil then
    begin
      Fail(Response, 503, 'catalog_account_unavailable');
      Exit;
    end;
    Action := Args.Get('action', '');
    AccountRequest := TJSONObject.Create(['action', Action]);
    try
      if Action = 'sign_in' then
      begin
        Value := Args.Find('username');
        if (Value = nil) or (Value.JSONType <> jtString) then
        begin
          Fail(Response, 400, 'invalid_credentials');
          Exit;
        end;
        Value := Args.Find('password');
        if (Value = nil) or (Value.JSONType <> jtString) then
        begin
          Fail(Response, 400, 'invalid_credentials');
          Exit;
        end;
        Username := Args.Get('username', '');
        Password := Args.Get('password', '');
        if (Trim(Username) = '') or (Password = '') then
        begin
          Fail(Response, 400, 'invalid_credentials');
          Exit;
        end;
        AccountRequest.Add('username', Username);
        AccountRequest.Add('password', Password);
      end
      else if Action = 'search' then
      begin
        Query := Trim(Args.Get('query', ''));
        Field := Args.Get('field', 'title');
        Page := Args.Get('page', 1);
        if (Length(Query) > 384) or ((Field <> 'title') and (Field <> 'artist') and (Field <> 'all')) or
          (Page < 1) or (Page > 10000) then
        begin
          Fail(Response, 400, 'invalid_catalog_search');
          Exit;
        end;
        AccountRequest.Add('query', Query);
        AccountRequest.Add('field', Field);
        AccountRequest.Add('page', Page);
      end
      else if (Action = 'install') or (Action = 'install_request') then
      begin
        CatalogId := Args.Get('id', '');
        Reason := FCatalogAccount.Install(CatalogId, Action = 'install_request');
        if Reason = '' then ReplyJSON(Response, 202, TJSONObject.Create(['state', 'working']))
        else Fail(Response, 409, Reason);
        Exit;
      end
      else if (Action <> 'status') and (Action <> 'sign_out') then
      begin
        Fail(Response, 400, 'invalid_catalog_action');
        Exit;
      end;
      if FCatalogAccount.Enqueue(AccountRequest.AsJSON) then
        ReplyJSON(Response, 202, TJSONObject.Create(['state', 'working']))
      else Fail(Response, 409, 'catalog_account_busy');
    finally
      AccountRequest.Free;
    end;
    Exit;
  end;
  if Path = APIRoot + 'owner/downloads' then
  begin
    if FJobs <> nil then
      ReplyJSON(Response, 200, TJSONObject.Create(['available', FJobs.Available, 'jobs', FJobs.Snapshot]))
    else
      ReplyJSON(Response, 200, TJSONObject.Create(['available', False, 'jobs', TJSONArray.Create]));
    Exit;
  end;
  if Path = APIRoot + 'owner/cancelDownload' then
  begin
    if Assigned(FJobs) and FJobs.Cancel(Args.Get('id', '')) then
      ReplyJSON(Response, 200, TJSONObject.Create(['state', 'cancelling']))
    else Fail(Response, 409, 'download_unavailable');
    Exit;
  end;
  if Path = APIRoot + 'owner/room' then
  begin
    ReplyJSON(Response, 200, RoomSnapshot);
    Exit;
  end;
  if Path = APIRoot + 'owner/guests' then
  begin
    ReplyJSON(Response, 200, TJSONObject.Create(['guests', Guests]));
    Exit;
  end;
  if Path = APIRoot + 'owner/guestPermissions' then
  begin
    Guest := nil;
    for I := 0 to FPlayerTokens.Count - 1 do
      if TLocalGuest(FPlayerTokens.Objects[I]).Id = Args.Get('id', 0) then
      begin
        Guest := TLocalGuest(FPlayerTokens.Objects[I]);
        Break;
      end;
    if Guest = nil then Fail(Response, 404, 'guest_unavailable')
    else if not ReadGuestPermissions(Args, GuestPermissions) then Fail(Response, 400, 'invalid_permissions')
    else
    begin
      Guest.Permissions := GuestPermissions;
      if (FCommandState = 'queued') and (FOwnerCommand.Guest = Guest) and
        not GuestMayRun(Guest, FOwnerCommand.Command) then
        SetCommandState('permission_required');
      ReplyJSON(Response, 200, GuestInfo(Guest));
    end;
    Exit;
  end;
  if Path = APIRoot + 'owner/settings' then
  begin
    ReplyJSON(Response, 200, TJSONObject.Create(['musicVolume', FVolume]));
    Exit;
  end;
  if Path = APIRoot + 'owner/library' then
  begin
    ReplyJSON(Response, 200, FSongs.Query(Args, Trim(Args.Get('query', ''))));
    Exit;
  end;
  if Path = APIRoot + 'owner/command' then
  begin
    if (FLastOwnerCommandId <> 0) and (Args.Get('id', Int64(-1)) = FLastOwnerCommandId) then
      ReplyJSON(Response, 200, TJSONObject.Create(['status', FLastOwnerCommandState]))
    else Fail(Response, 404, 'command_unavailable');
    Exit;
  end;
  if (Path = APIRoot + 'owner/approve') or (Path = APIRoot + 'owner/dismiss') or
    (Path = APIRoot + 'owner/move') then
  begin
    Value := Args.Find('id');
    if (Value = nil) or (Value.JSONType <> jtNumber) or (Value.AsFloat < 1) or
      (Value.AsFloat > High(Cardinal)) or (Frac(Value.AsFloat) <> 0) then
    begin
      Fail(Response, 400, 'invalid_request_id');
      Exit;
    end;
    Id := Value.AsInt64;
    if (FOwnerCommand.RequestId = Id) and (FCommandState = 'executing') then
      Fail(Response, 409, 'command_busy')
    else if Path = APIRoot + 'owner/approve' then
    begin
      if FRequests.Approve(Id) then ReplyJSON(Response, 200, RoomSnapshot)
      else Fail(Response, 404, 'request_unavailable');
    end
    else if Path = APIRoot + 'owner/move' then
    begin
      Direction := Args.Get('direction', 0);
      if FCommandState = 'queued' then Fail(Response, 409, 'command_busy')
      else if FRequests.MoveApproved(Id, Direction) then ReplyJSON(Response, 200, RoomSnapshot)
      else Fail(Response, 409, 'queue_changed');
    end
    else if FRequests.Remove(Id) then
    begin
      if (FOwnerCommand.RequestId = Id) and (FCommandState = 'queued') then
        SetCommandState('cancelled');
      ReplyJSON(Response, 200, RoomSnapshot);
    end
    else Fail(Response, 404, 'request_unavailable');
    Exit;
  end;
  Song := Default(TLocalSongRequest);
  Volume := -1;
  ChartRevision := '';
  if Path = APIRoot + 'owner/start' then
  begin
    if not FRequests.NextApproved(Song) or (FSongTitles.IndexOfName(Song.CatalogKey) < 0) then
    begin
      Fail(Response, 409, 'no_available_approved_song');
      Exit;
    end;
    if Args.Get('id', Int64(-1)) <> Song.Id then
    begin
      Fail(Response, 409, 'queue_changed');
      Exit;
    end;
    Command := rccContinuousStart;
  end
  else if (Path = APIRoot + 'owner/presentSong') or (Path = APIRoot + 'owner/playSong') then
  begin
    Song.CatalogKey := Args.Get('catalogKey', '');
    if FSongTitles.IndexOfName(Song.CatalogKey) < 0 then
    begin
      Fail(Response, 404, 'song_unavailable');
      Exit;
    end;
    if Path = APIRoot + 'owner/playSong' then Command := rccSongStart
    else Command := rccSongSelect;
  end
  else if Path = APIRoot + 'owner/control' then
  begin
    if not TryParseRemoteControlCommand(Args.Get('command', ''), Command) or
      not (IsMenuRemoteControlCommand(Command) or
         (Command in [rccGamePause, rccGameResume, rccContinuousSkip, rccSongRandom])) then
    begin
      Fail(Response, 400, 'invalid_command');
      Exit;
    end;
  end
  else if Path = APIRoot + 'owner/invitePlayers' then
    Command := rccUnknown
  else if Path = APIRoot + 'owner/musicVolume' then
  begin
    Value := Args.Find('volume');
    if (Value = nil) or (Value.JSONType <> jtNumber) or (Value.AsFloat < 0) or
      (Value.AsFloat > 100) or (Frac(Value.AsFloat) <> 0) then
    begin
      Fail(Response, 400, 'invalid_volume');
      Exit;
    end;
    Volume := Value.AsInteger;
    Command := rccUnknown;
  end
  else if Path = APIRoot + 'owner/trash' then
  begin
    if not Assigned(FJobs) or not FJobs.TrashAvailable then
    begin
      Fail(Response, 503, 'download_helper_unavailable');
      Exit;
    end;
    Song.CatalogKey := Args.Get('catalogKey', '');
    ChartRevision := Args.Get('revision', '');
    if (Length(ChartRevision) <> 40) or (FSongTitles.IndexOfName(Song.CatalogKey) < 0) then
    begin
      Fail(Response, 404, 'song_unavailable');
      Exit;
    end;
    Command := rccUnknown;
  end
  else
  begin
    Fail(Response, 404, 'not_found');
    Exit;
  end;
  Queued := Default(TLocalOwnerCommand);
  Queued.RequestId := Song.Id;
  Queued.CatalogKey := Song.CatalogKey;
  Queued.Command := Command;
  Queued.Volume := Volume;
  Queued.DeleteRevision := ChartRevision;
  Queued.InvitePlayers := Path = APIRoot + 'owner/invitePlayers';
  Id := QueueCommand(Queued);
  if Id = 0 then Fail(Response, 409, 'command_busy')
  else ReplyJSON(Response, 202, TJSONObject.Create(['id', Int64(Id)]));
end;

procedure TLocalPlayerRoom.RouteGuestCommand(const Path, Player: string; Args: TJSONObject; Response: Pointer);
var Guest: TLocalGuest; Request: TLocalOwnerCommand; Id: Cardinal;
begin
  Guest := FindGuest(Player);
  if Guest = nil then begin Fail(Response, 401, 'join_required'); Exit; end;
  if Path = APIRoot + 'guestCommand' then
  begin
    if (Guest.CommandId <> 0) and (Args.Get('id', Int64(-1)) = Guest.CommandId) then
      ReplyJSON(Response, 200, TJSONObject.Create(['status', Guest.CommandState]))
    else Fail(Response, 404, 'command_unavailable');
    Exit;
  end;

  Request := Default(TLocalOwnerCommand);
  Request.Guest := Guest;
  Request.Volume := -1;
  if (Path = APIRoot + 'guestPlaySong') or (Path = APIRoot + 'guestPresentSong') then
  begin
    if Path = APIRoot + 'guestPresentSong' then Request.Command := rccSongSelect
    else Request.Command := rccSongStart;
    Request.CatalogKey := Args.Get('catalogKey', '');
  end
  else if not TryParseRemoteControlCommand(Args.Get('command', ''), Request.Command) or
    not (IsMenuRemoteControlCommand(Request.Command) or
      (Request.Command in [rccGamePause, rccGameResume, rccContinuousSkip, rccSongRandom])) then
  begin
    Fail(Response, 400, 'invalid_command');
    Exit;
  end;
  if not GuestMayRun(Guest, Request.Command) then Fail(Response, 403, 'permission_required')
  else if (Request.Command in [rccSongStart, rccSongSelect]) and (FSongTitles.IndexOfName(Request.CatalogKey) < 0) then
    Fail(Response, 404, 'song_unavailable')
  else
  begin
    Id := QueueCommand(Request);
    if Id = 0 then Fail(Response, 409, 'command_busy')
    else ReplyJSON(Response, 202, TJSONObject.Create(['id', Int64(Id)]));
  end;
end;

procedure TLocalPlayerRoom.UploadTorrent(Request, Response: Pointer);
var
  Bearer, Error: string;
  Torrent: RawByteString;
  Data: PAnsiChar;
  Size: Cardinal;
begin
  if string(FHTTP.Header(Request, 'Content-Type')) <> 'application/x-bittorrent' then
  begin
    Fail(Response, 415, 'torrent_required');
    Exit;
  end;
  Data := FHTTP.Body(Request, Size);
  if (Size = 0) or (Size > 2 * 1024 * 1024) then
  begin
    Fail(Response, 400, 'invalid_torrent_size');
    Exit;
  end;
  Bearer := FHTTP.Header(Request, 'Authorization');
  SetString(Torrent, Data, Size);
  EnterCriticalSection(FLock);
  try
    if FRevoking or (Copy(Bearer, 1, 7) <> 'Bearer ') or not FOwner.Authorized(Copy(Bearer, 8, MaxInt)) then
    begin
      Fail(Response, 401, 'owner_pairing_required');
      Exit;
    end;
    if not Assigned(FJobs) then Fail(Response, 503, 'download_helper_unavailable')
    else if FJobs.Enqueue(Torrent, Error) then
      ReplyJSON(Response, 202, TJSONObject.Create(['jobs', FJobs.Snapshot]))
    else Fail(Response, 409, Error);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TLocalPlayerRoom.Route(Request, Response: Pointer; Owner: Boolean);
var
  Path, Method, Origin, Token, CatalogKey, Text, CoverPath, Query, Field: string;
  Bytes: PAnsiChar;
  Length: Cardinal;
  Data, Value: TJSONData;
  Args: TJSONObject;
  Id: Cardinal;
  Outcome: TLocalSongRequestResult;
  Page: Integer;
  Search: TJSONObject;
  Guest: TLocalGuest;
begin
  Path := FHTTP.Path(Request);
  Method := FHTTP.Method(Request);
  if not Owner and (Method = 'GET') then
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
  if (Origin <> '') and (Owner or (Origin <> 'http://' + FHTTP.Header(Request, 'Host'))) then
  begin
    Fail(Response, 403, 'invalid_origin');
    Exit;
  end;
  if Owner and (Path = APIRoot + 'owner/download') then
  begin
    UploadTorrent(Request, Response);
    Exit;
  end;
  if string(FHTTP.Header(Request, 'Content-Type')) <> 'application/json' then
  begin
    Fail(Response, 415, 'json_required');
    Exit;
  end;
  Bytes := FHTTP.Body(Request, Length);
  if (Length = 0) or ((Length > 512) and
    (not Owner or (Path <> APIRoot + 'owner/catalogAccountAction') or (Length > 1024))) then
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
      if Owner then
      begin
        if (Path = APIRoot + 'owner/songCover') and not FRevoking and
          FOwner.Authorized(Copy(FHTTP.Header(Request, 'Authorization'), 8, MaxInt)) and
          (Copy(FHTTP.Header(Request, 'Authorization'), 1, 7) = 'Bearer ') then
        begin
          CoverPath := FCoverPaths.Values[Args.Get('catalogKey', '')];
          // Cover reads run on an HTTP worker without holding the room lock.
          LeaveCriticalSection(FLock);
          try
            ReplyCover(Response, CoverPath, True);
          finally
            EnterCriticalSection(FLock);
          end;
          Exit;
        end;
        RouteOwner(Path, FHTTP.Header(Request, 'Authorization'), Args, Response);
        Exit;
      end;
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
            Guest := TLocalGuest.Create;
            Guest.Id := FPlayerTokens.Count + 1;
            FPlayerTokens.AddObject(Token, Guest);
            ReplyJSON(Response, 201, TJSONObject.Create(['token', Token, 'guest', GuestInfo(Guest)]));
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
        ReplyJSON(Response, 200, FPublicSongs.Query(Args, Trim(Args.Get('query', ''))))
      else if (Path = APIRoot + 'guestControl') or (Path = APIRoot + 'guestPlaySong') or
        (Path = APIRoot + 'guestPresentSong') or (Path = APIRoot + 'guestCommand') then
        RouteGuestCommand(Path, Token, Args, Response)
      else if Path = APIRoot + 'songCover' then
      begin
        CoverPath := FCoverPaths.Values[Args.Get('catalogKey', '')];
        LeaveCriticalSection(FLock);
        try
          ReplyCover(Response, CoverPath, False);
        finally
          EnterCriticalSection(FLock);
        end;
      end
      else if Path = APIRoot + 'espanaSearch' then
      begin
        Query := Trim(Args.Get('query', ''));
        Field := Args.Get('field', 'title');
        Page := Args.Get('page', 1);
        if FCatalogAccount = nil then Fail(Response, 503, 'catalog_account_unavailable')
        else if (System.Length(Query) > 384) or ((Field <> 'title') and (Field <> 'artist') and (Field <> 'all')) or
          (Page < 1) or (Page > 10000) then Fail(Response, 400, 'invalid_catalog_search')
        else if GetTickCount64 < FNextGuestCatalogSearch then Fail(Response, 429, 'catalog_account_busy')
        else
        begin
          Search := TJSONObject.Create(['action', 'search', 'query', Query, 'field', Field, 'page', Page]);
          try
            if FCatalogAccount.Enqueue(Search.AsJSON, Token) then
            begin
              FNextGuestCatalogSearch := GetTickCount64 + 1000;
              ReplyJSON(Response, 202, TJSONObject.Create(['state', 'working']));
            end
            else Fail(Response, 409, 'catalog_account_busy');
          finally
            Search.Free;
          end;
        end;
      end
      else if Path = APIRoot + 'espanaResults' then
      begin
        if FCatalogAccount = nil then Fail(Response, 503, 'catalog_account_unavailable')
        else ReplyJSON(Response, 200, FCatalogAccount.Catalog(Token));
      end
      else if Path = APIRoot + 'requestDownload' then
      begin
        if Assigned(FCatalogAccount) and FCatalogAccount.RequestDownload(Token, Args.Get('id', '')) then
          ReplyJSON(Response, 200, TJSONObject.Create(['state', 'requested']))
        else Fail(Response, 409, 'catalog_song_unavailable');
      end
      else if Path = APIRoot + 'room' then
        ReplyJSON(Response, 200, RoomSnapshot(Token))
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
            lsrOk: ReplyJSON(Response, 200, RoomSnapshot(Token));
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

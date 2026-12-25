unit ULocalSongRequests;

{$MODE Delphi}
{$H+}

interface

const
  LocalSongRequestLimit = 64;
  LocalSongRequestsPerPlayer = 4;
  LocalSongVotesPerRequest = 64;

type
  TLocalSongRequest = record
    Id: Cardinal;
    CatalogKey: UTF8String;
    Votes: Integer;
    Approved: Boolean;
  end;

  TLocalSongRequestsView = array of TLocalSongRequest;

  TLocalSongRequestResult = (lsrOk, lsrNotFound, lsrInvalid,
    lsrAlreadyRequested, lsrLimitReached);

  // Owned by the room. Callers serialize access and supply server-issued player
  // identities. Approval is deliberately separate from starting playback.
  TLocalSongRequests = class
  private type
    TEntry = record
      Request: TLocalSongRequest;
      RequestedBy: UTF8String;
      Voters: array of UTF8String;
    end;
  private
    FEntries: array of TEntry;
    FLastId: Cardinal;
    function Find(Id: Cardinal): Integer;
  public
    function RequestSong(const CatalogKey, Player: UTF8String;
      out Id: Cardinal): TLocalSongRequestResult;
    function SetVote(Id: Cardinal; const Player: UTF8String;
      Active: Boolean): TLocalSongRequestResult;
    function HasVote(Id: Cardinal; const Player: UTF8String): Boolean;
    function Approve(Id: Cardinal): Boolean;
    function MoveApproved(Id: Cardinal; Direction: Integer): Boolean;
    function Remove(Id: Cardinal): Boolean;
    function NextApproved(out Request: TLocalSongRequest): Boolean;
    function Snapshot: TLocalSongRequestsView;
  end;

implementation

function TLocalSongRequests.Find(Id: Cardinal): Integer;
begin
  for Result := 0 to High(FEntries) do
    if FEntries[Result].Request.Id = Id then Exit;
  Result := -1;
end;

function TLocalSongRequests.RequestSong(const CatalogKey, Player: UTF8String;
  out Id: Cardinal): TLocalSongRequestResult;
var
  I, PlayerRequests: Integer;
begin
  Id := 0;
  if (CatalogKey = '') or (Player = '') then Exit(lsrInvalid);

  PlayerRequests := 0;
  for I := 0 to High(FEntries) do
  begin
    if FEntries[I].Request.CatalogKey = CatalogKey then
    begin
      Id := FEntries[I].Request.Id;
      Exit(lsrAlreadyRequested);
    end;
    if FEntries[I].RequestedBy = Player then Inc(PlayerRequests);
  end;

  I := Length(FEntries);
  if (I >= LocalSongRequestLimit) or (PlayerRequests >= LocalSongRequestsPerPlayer) or
    (FLastId = High(Cardinal)) then Exit(lsrLimitReached);

  Inc(FLastId);
  Id := FLastId;
  SetLength(FEntries, I + 1);
  FEntries[I].Request.Id := Id;
  FEntries[I].Request.CatalogKey := CatalogKey;
  FEntries[I].RequestedBy := Player;
  Result := lsrOk;
end;

function TLocalSongRequests.SetVote(Id: Cardinal; const Player: UTF8String;
  Active: Boolean): TLocalSongRequestResult;
var
  Index, I, J, Count: Integer;
begin
  if Player = '' then Exit(lsrInvalid);
  Index := Find(Id);
  if (Index < 0) or FEntries[Index].Request.Approved then Exit(lsrNotFound);

  Count := Length(FEntries[Index].Voters);
  for I := 0 to Count - 1 do
    if FEntries[Index].Voters[I] = Player then
    begin
      if not Active then
      begin
        for J := I to Count - 2 do
          FEntries[Index].Voters[J] := FEntries[Index].Voters[J + 1];
        SetLength(FEntries[Index].Voters, Count - 1);
        Dec(FEntries[Index].Request.Votes);
      end;
      Exit(lsrOk);
    end;

  if Active then
  begin
    if Count >= LocalSongVotesPerRequest then Exit(lsrLimitReached);
    SetLength(FEntries[Index].Voters, Count + 1);
    FEntries[Index].Voters[Count] := Player;
    Inc(FEntries[Index].Request.Votes);
  end;
  Result := lsrOk;
end;

function TLocalSongRequests.Approve(Id: Cardinal): Boolean;
var
  I, Index: Integer;
  Approved: TEntry;
begin
  Index := Find(Id);
  if Index < 0 then Exit(False);
  if FEntries[Index].Request.Approved then Exit(True);

  // Move to the tail so the playback order follows approval, not submission.
  Approved := FEntries[Index];
  Approved.Request.Approved := True;
  Approved.Voters := nil;
  for I := Index to High(FEntries) - 1 do
    FEntries[I] := FEntries[I + 1];
  FEntries[High(FEntries)] := Approved;
  Result := True;
end;

function TLocalSongRequests.HasVote(Id: Cardinal; const Player: UTF8String): Boolean;
var
  Index: Integer;
  Voter: UTF8String;
begin
  Index := Find(Id);
  if Index >= 0 then
    for Voter in FEntries[Index].Voters do
      if Voter = Player then Exit(True);
  Result := False;
end;

function TLocalSongRequests.MoveApproved(Id: Cardinal; Direction: Integer): Boolean;
var
  Index, Target: Integer;
  Entry: TEntry;
begin
  Result := False;
  if (Direction <> -1) and (Direction <> 1) then Exit;
  Index := Find(Id);
  if (Index < 0) or not FEntries[Index].Request.Approved then Exit;
  Target := Index + Direction;
  while (Target >= 0) and (Target < Length(FEntries)) do
  begin
    if FEntries[Target].Request.Approved then
    begin
      Entry := FEntries[Index];
      FEntries[Index] := FEntries[Target];
      FEntries[Target] := Entry;
      Exit(True);
    end;
    Inc(Target, Direction);
  end;
end;

function TLocalSongRequests.Remove(Id: Cardinal): Boolean;
var
  I, Index: Integer;
begin
  Index := Find(Id);
  if Index < 0 then Exit(False);
  for I := Index to High(FEntries) - 1 do
    FEntries[I] := FEntries[I + 1];
  SetLength(FEntries, Length(FEntries) - 1);
  Result := True;
end;

function TLocalSongRequests.NextApproved(out Request: TLocalSongRequest): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FEntries) do
    if FEntries[I].Request.Approved then
    begin
      Request := FEntries[I].Request;
      Exit(True);
    end;
  Request := Default(TLocalSongRequest);
  Result := False;
end;

function TLocalSongRequests.Snapshot: TLocalSongRequestsView;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FEntries));
  for I := 0 to High(FEntries) do
    Result[I] := FEntries[I].Request;
end;

end.

program LocalSongRequestsTest;

{$MODE Delphi}
{$H+}

uses
  SysUtils, ULocalSongRequests;

procedure Check(Condition: Boolean; const Description: string);
begin
  if not Condition then raise Exception.Create(Description);
end;

var
  Room: TLocalSongRequests;
  FirstId, SecondId, Id: Cardinal;
  Request: TLocalSongRequest;
  View: TLocalSongRequestsView;
  I: Integer;
begin
  Room := TLocalSongRequests.Create;
  try
    Check(Room.RequestSong('first-song', 'first-player', FirstId) = lsrOk, 'first request');
    Check(Room.RequestSong('second-song', 'second-player', SecondId) = lsrOk, 'second request');
    Check(Room.RequestSong('first-song', 'second-player', Id) = lsrAlreadyRequested,
      'duplicate request');
    Check(Id = FirstId, 'duplicate returns original request ID');
    Check(not Room.NextApproved(Request), 'requests cannot enter playback without approval');

    Check(Room.SetVote(FirstId, 'second-player', True) = lsrOk, 'vote');
    Check(Room.SetVote(FirstId, 'second-player', True) = lsrOk, 'retry vote');
    Check(Room.SetVote(FirstId, 'third-player', True) = lsrOk, 'second voter');
    View := Room.Snapshot;
    Check(View[0].Votes = 2, 'one vote per player');
    Check(Room.SetVote(FirstId, 'second-player', False) = lsrOk, 'withdraw vote');
    Check(Room.SetVote(FirstId, 'second-player', False) = lsrOk, 'retry withdrawal');
    Check(Room.Snapshot[0].Votes = 1, 'only requested vote withdrawn');
    Check(View[0].Votes = 2, 'room snapshots do not share mutable state');

    Check(Room.Approve(SecondId), 'approve second request');
    Check(Room.Approve(FirstId), 'approve first request');
    Check(Room.Approve(SecondId), 'retry approval');
    Check(Room.SetVote(FirstId, 'first-player', True) = lsrNotFound, 'cannot vote after approval');
    Check(Room.NextApproved(Request) and (Request.Id = SecondId), 'queue follows approval order');
    Check(Room.MoveApproved(SecondId, 1), 'move approved request later');
    Check(Room.NextApproved(Request) and (Request.Id = FirstId), 'owner determines playback order');
    Check(Room.MoveApproved(SecondId, -1), 'move approved request earlier');
    Check(Room.Remove(SecondId), 'consume started request');
    Check(Room.NextApproved(Request) and (Request.Id = FirstId), 'next approval');
    Check(not Room.Approve(SecondId), 'cannot reapprove a removed ID');
    Check(Room.Remove(FirstId), 'remove last approval');

    for I := 1 to LocalSongRequestLimit do
      Check(Room.RequestSong('song-' + IntToStr(I), 'player-' + IntToStr(I), Id) = lsrOk,
        'fill room');
    Check(Room.RequestSong('overflow', 'new-player', Id) = lsrLimitReached, 'room capacity');
    Check(Id = 0, 'failed request has no ID');
  finally
    Room.Free;
  end;
  WriteLn('Local song requests: passed');
end.

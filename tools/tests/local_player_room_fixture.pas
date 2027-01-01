program LocalPlayerRoomFixture;

{$MODE Delphi}
{$H+}

uses
  {$IFDEF UNIX}cthreads, cwstring,{$ENDIF}
  SysUtils, fpjson, ULocalPlayerRoom, URemoteControl;

var
  Room: TLocalPlayerRoom;
  Songs: TJSONArray;
  Port: Word;
  Code, Error, Line: string;
  Deadline: QWord;
  Command: TLocalOwnerCommand;
  HelperError: string;
begin
  Room := TLocalPlayerRoom.Create(ParamStr(1), '127.0.0.1', 0, 'room HTML', 'room JS', 'room CSS',
    ParamStr(2), ParamStr(3), ParamStr(4), [ParamStr(4)], ParamStr(3));
  try
    Songs := TJSONArray.Create;
    try
      Songs.Add(TJSONObject.Create(['catalogKey', 'first', 'title', 'First title', 'artist', 'Artist',
        'revision', StringOfChar('a', 40), 'coverPath', IncludeTrailingPathDelimiter(ParamStr(4)) + 'cover.png']));
      Room.PublishSongs(Songs);
    finally
      Songs.Free;
    end;
    Deadline := GetTickCount64 + 5000;
    repeat
      Room.Status(Port, Code, Error);
      if (Port <> 0) or (Error <> '') then Break;
      Sleep(10);
    until GetTickCount64 >= Deadline;
    if Port = 0 then raise Exception.Create('Could not start local room: ' + Error);
    WriteLn(Port, ' ', Code);
    Flush(Output);
    while not EOF do
    begin
      ReadLn(Line);
      if Line = 'pair' then WriteLn(Room.BeginOwnerPairing)
      else if Line = 'refresh' then
      begin
        if not Room.NeedsLibraryRefresh then raise Exception.Create('No install to refresh');
        Room.CatalogRefreshed;
        WriteLn('refreshed');
      end
      else if Line = 'confirm' then
      begin
        if not Room.TakeOwnerPairingPrompt then raise Exception.Create('No pairing prompt');
        Room.ConfirmOwnerPairing(True);
        WriteLn('confirmed');
      end
      else if Line = 'trash' then
      begin
        if not Room.TakeOwnerCommand(Command) or (Command.CatalogKey <> 'first') or
          (Command.DeleteRevision <> StringOfChar('a', 40)) then raise Exception.Create('Invalid delete command');
        if not Room.MoveChartToTrash(IncludeTrailingPathDelimiter(ParamStr(4)) + 'song.txt',
          Command.DeleteRevision, HelperError) then raise Exception.Create(HelperError);
        Room.StartTrash;
        Room.FinishOwnerCommand(Command, '');
        Command := Default(TLocalOwnerCommand);
        WriteLn('accepted');
      end
      else if (Line = 'start') or (Line = 'start-if-ready') then
      begin
        Deadline := GetTickCount64 + 100;
        repeat
          if Room.TakeOwnerCommand(Command) then Break;
          Sleep(5);
        until GetTickCount64 >= Deadline;
        if Command.Id = 0 then
        begin
          if Line = 'start' then raise Exception.Create('Missing start command');
          WriteLn('waiting');
        end
        else
        begin
          if Command.CatalogKey <> 'first' then raise Exception.Create('Wrong song identity');
          Room.FinishOwnerCommand(Command, '');
          Command := Default(TLocalOwnerCommand);
          WriteLn('accepted');
        end;
      end
      else if Line = 'clear' then
      begin
        Songs := TJSONArray.Create;
        try
          Room.PublishSongs(Songs);
        finally
          Songs.Free;
        end;
        WriteLn('cleared');
      end;
      if Line = 'command' then
      begin
        if Room.TakeOwnerCommand(Command) then
        begin
          WriteLn(RemoteControlCommandToString(Command.Command));
          Room.FinishOwnerCommand(Command, '');
        end
        else WriteLn('waiting');
      end;
      if Line = 'defer-present' then
      begin
        if not Room.TakeOwnerCommand(Command) or not (Command.Command in [rccSongSelect, rccSongStart, rccSongRandom]) or
          not Room.DeferGameCommand(Command) then raise Exception.Create('Could not defer song selection');
        WriteLn('deferred');
      end;
      if Line = 'selector-ready' then
      begin
        if not Room.TakeOwnerCommand(Command, True, True, True) then WriteLn('waiting')
        else
        begin
          WriteLn(RemoteControlCommandToString(Command.Command));
          Room.FinishOwnerCommand(Command, '');
        end;
      end;
      Flush(Output);
    end;
  finally
    Room.Free;
  end;
end.

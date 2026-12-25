program LocalPlayerRoomFixture;

{$MODE Delphi}
{$H+}

uses
  {$IFDEF UNIX}cthreads,{$ENDIF}
  SysUtils, fpjson, ULocalPlayerRoom;

var
  Room: TLocalPlayerRoom;
  Songs: TJSONArray;
  Port: Word;
  Code, Error, Line: string;
  Deadline: QWord;
begin
  Room := TLocalPlayerRoom.Create(ParamStr(1), '127.0.0.1', 0, 'room HTML', 'room JS', 'room CSS');
  try
    Songs := TJSONArray.Create;
    try
      Songs.Add(TJSONObject.Create(['catalogKey', 'first', 'title', 'First title', 'artist', 'Artist']));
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
      if Line = 'clear' then
      begin
        Songs := TJSONArray.Create;
        try
          Room.PublishSongs(Songs);
        finally
          Songs.Free;
        end;
        WriteLn('cleared');
        Flush(Output);
      end;
    end;
  finally
    Room.Free;
  end;
end.

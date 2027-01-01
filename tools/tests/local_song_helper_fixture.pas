program LocalSongHelperFixture;

{$MODE Delphi}
{$H+}

uses Classes, SysUtils, fpjson, jsonparser;

var
  Upload: TStringList;
  Deadline: QWord;
  Line, Action: string;
  Request: TJSONData;
  SignedIn: Boolean;
begin
  if ParamCount = 0 then
  begin
    SignedIn := False;
    while not EOF do
    begin
      ReadLn(Line);
      Request := GetJSON(Line);
      try
        Action := TJSONObject(Request).Get('action', '');
        if Action = 'sign_in' then
        begin
          if (TJSONObject(Request).Get('username', '') <> 'fixture user') or
            (TJSONObject(Request).Get('password', '') <> 'fixture-"password"/with symbols') then Halt(1);
          SignedIn := True;
        end
        else if Action = 'sign_out' then SignedIn := False
        else if Action = 'install' then
        begin
          if not SignedIn or (TJSONObject(Request).Get('id', '') <> '00000000-0000-0000-0000-000000000001') then Halt(1);
          WriteLn('torrent:ZDE6YWIxOmNl');
          WriteLn('torrent_ready');
        end
        else if (Action <> 'status') and (Action <> 'search') then Halt(1);
        if (Action = 'search') and (TJSONObject(Request).Get('query', '') = 'Fixture comment') and
          (TJSONObject(Request).Get('field', '') <> 'all') then Halt(1);
        if Action = 'install' then
        begin
          Flush(Output);
          Continue;
        end;
        if SignedIn then
        begin
          WriteLn('catalog:{"songs":[{"title":"Fixture catalog song","artist":"Fixture artist",',
            '"id":"00000000-0000-0000-0000-000000000001","cover":"Y292ZXI=",',
            '"download":"https://ultrastar-es.org/es/canciones/descargar/torrent/a"}],"page":',
            TJSONObject(Request).Get('page', 1), ',"next":true}');
          WriteLn('signed_in');
        end
        else WriteLn('signed_out');
        Flush(Output);
      finally
        Request.Free;
      end;
    end;
    Halt(0);
  end;
  if ParamStr(1) = '--trash' then
  begin
    if (ParamStr(3) <> '--revision') or (ParamStr(4) <> StringOfChar('a', 40)) or
      (ParamStr(5) <> '--root') or not DirectoryExists(ParamStr(6)) or
      (ParamStr(7) <> '--cancel') then Halt(1);
    WriteLn('{"state":"done","progress":100}');
    Halt(0);
  end;
  if (ParamCount <> 8) or (ParamStr(1) <> '--folder') or not DirectoryExists(ParamStr(2)) or
    (ParamStr(3) <> '--torrent') or (ParamStr(5) <> '--install-permit') or
    (ParamStr(7) <> '--cancel') then Halt(1);
  Upload := TStringList.Create;
  try
    Upload.LoadFromFile(ParamStr(4));
    if Upload.Count <> 1 then Halt(1);
    WriteLn('{"state":"downloading","progress":25,"name":"Fixture"}');
    Flush(Output);
    if (Upload[0] = 'install') or (Upload[0] = 'd1:ab1:ce') then
    begin
      WriteLn('{"state":"waiting_to_install","progress":100}');
      Flush(Output);
      Deadline := GetTickCount64 + 8000;
      while not FileExists(ParamStr(6)) and not FileExists(ParamStr(8)) do
      begin
        if GetTickCount64 >= Deadline then Halt(1);
        Sleep(10);
      end;
      if FileExists(ParamStr(8)) then WriteLn('{"state":"cancelled"}')
      else WriteLn('{"state":"done","progress":100}');
    end
    else if Upload[0] = 'cancel' then
    begin
      Deadline := GetTickCount64 + 12000;
      while not FileExists(ParamStr(8)) do
      begin
        if GetTickCount64 >= Deadline then Halt(1);
        Sleep(10);
      end;
      WriteLn('{"state":"cancelled"}');
    end
    else Halt(1);
  finally
    Upload.Free;
  end;
end.

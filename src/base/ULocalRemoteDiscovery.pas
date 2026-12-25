unit ULocalRemoteDiscovery;

{$MODE Delphi}
{$H+}

interface

procedure AnnounceLocalOwner(const Address: string; Port: Word; const Fingerprint: string);

implementation

uses SysUtils, Sockets;

procedure AnnounceLocalOwner(const Address: string; Port: Word; const Fingerprint: string);
var
  Packet: RawByteString;
  Socket: TSocket;
  Local, Group: TInetSockAddr;
  IPAddress: in_addr;
  InstanceName, HostName, ServiceName, Identity: RawByteString;
  I: Integer;

  function LabelBytes(const Text: RawByteString): RawByteString;
  begin
    Result := AnsiChar(Length(Text)) + Text;
  end;

  function WordBytes(Value: Word): RawByteString;
  begin
    Result := AnsiChar(Value shr 8) + AnsiChar(Value and $ff);
  end;

  procedure RecordBytes(const Name: RawByteString; Kind, RecordClass: Word; const Data: RawByteString);
  begin
    Packet := Packet + Name + WordBytes(Kind) + WordBytes(RecordClass) + #0#0#0#12 +
      WordBytes(Length(Data)) + Data;
  end;

begin
  if (Port = 0) or (Length(Fingerprint) <> 64) or (Copy(Address, 1, 4) = '127.') or
    not TryStrToHostAddr(Address, IPAddress) then Exit;

  ServiceName := LabelBytes('_usce-owner') + LabelBytes('_tcp') + LabelBytes('local') + #0;
  Identity := 'USCE-' + Copy(Fingerprint, 1, 10);
  InstanceName := LabelBytes(Identity) + ServiceName;
  HostName := LabelBytes(LowerCase(Identity)) + LabelBytes('local') + #0;
  Packet := #0#0#$84#0#0#0#0#4#0#0#0#0;
  RecordBytes(ServiceName, 12, 1, InstanceName);
  RecordBytes(InstanceName, 33, $8001, #0#0#0#0 + WordBytes(Port) + HostName);
  RecordBytes(InstanceName, 16, $8001, LabelBytes('id=' + Copy(Fingerprint, 1, 10)));
  SetLength(Identity, 4);
  IPAddress := StrToNetAddr(Address);
  Move(IPAddress, Identity[1], 4);
  RecordBytes(HostName, 1, $8001, Identity);

  Socket := fpSocket(AF_INET, SOCK_DGRAM, 0);
  if Socket = TSocket(-1) then Exit;
  try
    FillChar(Local, SizeOf(Local), 0);
    Local.sin_family := AF_INET;
    Local.sin_addr := IPAddress;
    Local.sin_port := htons(5353);
    I := 1;
    fpSetSockOpt(Socket, SOL_SOCKET, SO_REUSEADDR, @I, SizeOf(I));
    {$IFDEF DARWIN}fpSetSockOpt(Socket, SOL_SOCKET, SO_REUSEPORT, @I, SizeOf(I));{$ENDIF}
    if fpBind(Socket, @Local, SizeOf(Local)) <> 0 then Exit;
    fpSetSockOpt(Socket, IPPROTO_IP, IP_MULTICAST_IF, @IPAddress, SizeOf(IPAddress));
    I := 255;
    fpSetSockOpt(Socket, IPPROTO_IP, IP_MULTICAST_TTL, @I, SizeOf(I));
    FillChar(Group, SizeOf(Group), 0);
    Group.sin_family := AF_INET;
    Group.sin_addr := StrToNetAddr('224.0.0.251');
    Group.sin_port := htons(5353);
    fpSendTo(Socket, @Packet[1], Length(Packet), 0, @Group, SizeOf(Group));
  finally
    CloseSocket(Socket);
  end;
end;

end.

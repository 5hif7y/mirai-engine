package remote

import "core:crypto"
import "mirai:kai"

// Account replies, including their strings, live in the caller's temp allocator.
@(private)
account_read :: proc(l:^Session,kind:kai.Msg,w:=kai.Writer{}) -> (r:kai.Reader,e:kai.Error) {
    request:=w
    body:=send(l,kind,&request) or_return
    data,me:=make([]u8,len(body),context.temp_allocator)
    if me!=nil {return {},.Out_Of_Memory}
    copy(data,body)
    if kind==.Account_Register {crypto.zero_explicit(raw_data(body),len(body))}
    return {data=data},.None
}

@(private)
account_write :: proc(l:^Session,kind:kai.Msg,w:^kai.Writer) -> kai.Error {
    body:=send(l,kind,w) or_return
    if len(body)!=0 {return session_fail(l,.Corrupt)}
    return .None
}

@(private)
account_text :: proc(texts:..string) -> kai.Writer {
    w:=kai.writer_make(context.temp_allocator)
    for text in texts {kai.write_sized(&w,text)}
    return w
}

@(private)
account_done :: proc(r:^kai.Reader) -> bool {return !r.short && r.at==len(r.data)}

// The caller must show the codes once and get confirmation that they were saved.
account_register :: proc(l:^Session,handle,display_name,device_name:string) -> (
    result:kai.Registration,e:kai.Error,
) {
    r:=account_read(l,.Account_Register,account_text(handle,display_name,device_name)) or_return
    result.user=kai.read_value(&r,kai.Principal_Id)
    result.confirmation_required=true
    for &code in result.recovery_codes {
        code=kai.read_sized(&r)
        bytes:[16]u8
        if !kai.hex_parse(code,bytes[:]) {return {},session_fail(l,.Corrupt)}
    }
    if !account_done(&r) || result.user=={} {return {},session_fail(l,.Corrupt)}
    return
}

// Call only after the user confirms saving the one-time display.
account_codes_saved :: proc(reg:^kai.Registration) {
    if reg==nil || !reg.confirmation_required {return}
    reg.recovery_codes={}
    reg.confirmation_required=false
}

account_profile_set :: proc(l:^Session,display_name:string,presence_opt_in:bool) -> kai.Error {
    w:=account_text(display_name)
    kai.write_value(&w,u8(presence_opt_in))
    return account_write(l,.Account_Profile_Set,&w)
}

account_pair_request :: proc(l:^Session,handle,device_name:string) -> (
    result:kai.Pair_Request,e:kai.Error,
) {
    r:=account_read(l,.Account_Pair_Request,account_text(handle,device_name)) or_return
    result.request_id=kai.read_value(&r,kai.Pair_Request_Id)
    result.short_code=kai.read_sized(&r)
    result.expires_at=i64(kai.read_value(&r,i64le))
    bytes:[4]u8
    if !account_done(&r) || result.request_id=={} || result.expires_at<=0 ||
       !kai.hex_parse(result.short_code,bytes[:]) {return {},session_fail(l,.Corrupt)}
    return
}

account_pair_approve :: proc(l:^Session,request_id:kai.Pair_Request_Id,public_key:kai.Key,
                             short_code:string,approve:bool) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,request_id)
    kai.write_value(&w,public_key)
    kai.write_sized(&w,short_code)
    kai.write_value(&w,u8(approve))
    return account_write(l,.Account_Pair_Approve,&w)
}

account_device_revoke :: proc(l:^Session,public_key:kai.Key,force:=false) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,public_key)
    kai.write_value(&w,u8(force))
    return account_write(l,.Account_Device_Revoke,&w)
}

account_recover :: proc(l:^Session,handle,recovery_code,device_name:string) -> kai.Error {
    w:=account_text(handle,recovery_code,device_name)
    return account_write(l,.Account_Recover,&w)
}

@(private)
read_account :: proc(r:^kai.Reader) -> (a:kai.Account,e:kai.Error) {
    a.user=kai.read_value(r,kai.Principal_Id)
    a.handle=kai.read_sized(r)
    a.display_name=kai.read_sized(r)
    flag:=kai.read_value(r,u8)
    canonical,valid:=kai.account_handle(a.handle)
    if !valid || canonical!=a.handle || !kai.name_valid(a.display_name) ||
        a.user=={} || flag>1 {return {},.Corrupt}
    a.presence_opt_in=flag!=0
    n:=int(kai.read_value(r,u16le))
    if n==0 || !kai.count_fits(r,u64(n),50) {return {},.Corrupt}
    devices,me:=make([]kai.Account_Device,n,context.temp_allocator)
    if me!=nil {return {},.Out_Of_Memory}
    for &d in devices {
        d.public_key=kai.read_value(r,kai.Key)
        d.device_name=kai.read_sized(r)
        d.created_at=i64(kai.read_value(r,i64le))
        d.revoked_at=i64(kai.read_value(r,i64le))
        if !kai.name_valid(d.device_name) || d.public_key=={} || d.created_at<=0 ||
           d.revoked_at<0 {return {},.Corrupt}
    }
    count:=int(kai.read_value(r,u16le))
    if !kai.count_fits(r,u64(count),58) {return {},.Corrupt}
    pending,pe:=make([]kai.Pending_Device,count,context.temp_allocator)
    if pe!=nil {return {},.Out_Of_Memory}
    for &d in pending {
        d.public_key=kai.read_value(r,kai.Key)
        d.device_name=kai.read_sized(r)
        d.expires_at=i64(kai.read_value(r,i64le))
        d.request_id=kai.read_value(r,kai.Pair_Request_Id)
        if !kai.name_valid(d.device_name) || d.public_key=={} ||
           d.request_id=={} || d.expires_at<=0 {return {},.Corrupt}
    }
    if !account_done(r) {return {},.Corrupt}
    a.devices,a.pending=devices,pending
    return
}

account_me :: proc(l:^Session) -> (a:kai.Account,e:kai.Error) {
    r:=account_read(l,.Account_Me) or_return
    a,e=read_account(&r)
    if e==.Corrupt {return {},session_fail(l,e)}
    return
}

friend_request :: proc(l:^Session,target_handle:string) -> kai.Error {
    w:=account_text(target_handle)
    return account_write(l,.Friend_Request,&w)
}

friend_respond :: proc(l:^Session,user:kai.Principal_Id,accept:bool) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,user)
    kai.write_value(&w,u8(accept))
    return account_write(l,.Friend_Respond,&w)
}

friend_remove :: proc(l:^Session,user:kai.Principal_Id) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,user)
    return account_write(l,.Friend_Remove,&w)
}

friend_block :: proc(l:^Session,target:union{string,kai.Principal_Id},block:bool) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    switch v in target {
    case string:
        kai.write_value(&w,kai.Principal_Id{})
        kai.write_sized(&w,v)
    case kai.Principal_Id: kai.write_value(&w,v)
    }
    kai.write_value(&w,u8(block))
    return account_write(l,.Friend_Block,&w)
}

friend_list :: proc(l:^Session) -> (friends:[]kai.Friend,e:kai.Error) {
    r:=account_read(l,.Friend_List) or_return
    rows:=make([dynamic]kai.Friend,context.temp_allocator)
    for r.at<len(r.data) {
        f:kai.Friend
        f.user=kai.read_value(&r,kai.Principal_Id)
        f.handle=kai.read_sized(&r)
        f.display_name=kai.read_sized(&r)
        f.status=kai.read_value(&r,kai.Friend_Status)
        online:=kai.read_value(&r,u8)
        canonical,valid:=kai.account_handle(f.handle)
        if r.short || f.user=={} || !valid || canonical!=f.handle ||
           !kai.name_valid(f.display_name) || f.status>max(kai.Friend_Status) ||
           online>1 || online!=0 && f.status!=.Accepted {return nil,session_fail(l,.Corrupt)}
        f.online=online!=0
        if _,me:=append(&rows,f);me!=nil {return nil,.Out_Of_Memory}
    }
    return rows[:],.None
}

friend_match_invite :: proc(l:^Session,to_user:kai.Principal_Id,game:kai.Game_Id,
                            release:kai.Release_Id,match:kai.Match_Id,token:string,
                            expires_at:i64) -> kai.Error {
    w:=kai.writer_make(context.temp_allocator)
    kai.write_value(&w,to_user)
    kai.write_value(&w,game)
    kai.write_value(&w,release)
    kai.write_value(&w,match)
    kai.write_sized(&w,token)
    kai.write_value(&w,i64le(expires_at))
    return account_write(l,.Friend_Match_Invite,&w)
}

friend_invites_poll :: proc(l:^Session) -> (invites:[]kai.Friend_Invite,e:kai.Error) {
    r:=account_read(l,.Friend_Invites_Poll) or_return
    rows:=make([dynamic]kai.Friend_Invite,context.temp_allocator)
    for r.at<len(r.data) {
        x:kai.Friend_Invite
        x.invite_id=kai.read_value(&r,[16]u8)
        x.from_user=kai.read_value(&r,kai.Principal_Id)
        x.game_id=kai.read_value(&r,kai.Game_Id)
        x.release_id=kai.read_value(&r,kai.Release_Id)
        x.match_id=kai.read_value(&r,kai.Match_Id)
        x.invite_token=kai.read_sized(&r)
        x.expires_at=i64(kai.read_value(&r,i64le))
        if r.short || x.invite_id=={} || x.from_user=={} || x.game_id=={} || x.release_id=={} ||
           x.match_id=={} || !kai.name_valid(x.invite_token) || x.expires_at<=0 {
            return nil,session_fail(l,.Corrupt)
        }
        if _,me:=append(&rows,x);me!=nil {return nil,.Out_Of_Memory}
    }
    return rows[:],.None
}

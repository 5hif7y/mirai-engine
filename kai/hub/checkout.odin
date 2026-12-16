package hub

import "core:crypto/hmac"
import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"
import "mirai:kai"
import "mirai:kai/authority"
import "mirai:std/subprocess"

@(private)
billing_config_valid :: proc(cfg:Billing_Config,http_addr:string) -> bool {
    if cfg.pro_product_id=="" && cfg.organization_id=="" && cfg.access_token=="" &&
       cfg.webhook_secret=="" && !cfg.sandbox {return true}
    if cfg.sandbox && len(cfg.webhook_secret)==32 {
        ep,ok:=net.parse_endpoint(http_addr)
        if !ok || ep.address!=net.Address(net.IP4_Loopback) &&
           ep.address!=net.Address(net.IP6_Loopback) {return false}
    }
    if http_addr=="" || len(billing_webhook_key(cfg.webhook_secret,cfg.sandbox))==0 ||
       len(cfg.access_token)<8 || len(cfg.access_token)>512 {return false}
    for c in cfg.access_token {
        if !(c>='A' && c<='Z' || c>='a' && c<='z' || c>='0' && c<='9' ||
             c=='_' || c=='-') {return false}
    }
    for v in ([2]string{cfg.pro_product_id,cfg.organization_id}) {
        if !billing_uuid(v) {return false}
    }
    return true
}

@(private)
billing_uuid :: proc(v:string) -> bool {
    if len(v)!=36 {return false}
    for c,i in transmute([]u8)v {
        if i==8 || i==13 || i==18 || i==23 {
            if c!='-' {return false}
        } else if !(c>='0' && c<='9' || c>='a' && c<='f') {return false}
    }
    return true
}

// Stable across access token and webhook key rotations. Never trust metadata from a link alone.
@(private)
billing_binding :: proc(sv:^Server,org:kai.Org_Id) -> string {
    cfg:=sv.options.billing
    message:=fmt.tprintf("kai/polar/v1/%v/%s/%s/%s",cfg.sandbox,cfg.organization_id,
                         cfg.pro_product_id,id_text(org))
    mac:[32]u8
    hmac.sum(.SHA256,mac[:],transmute([]u8)message,sv.operator[:])
    return id_text(mac)
}

@(private)
billing_embed_allowed :: proc(cfg:Billing_Config,origin:string) -> bool {
    if !strings.has_prefix(origin,"https://") || len(origin)<=8 || len(origin)>263 {return false}
    for c in origin[8:] {
        if !(c>='a' && c<='z' || c>='0' && c<='9' || c=='.' || c=='-' || c==':') {return false}
    }
    allowed:=cfg.embed_origins
    for site in strings.split_iterator(&allowed,",") {
        if site==origin {return true}
    }
    return false
}

@(private)
billing_checkout_url :: proc(sv:^Server,key:kai.Key,org:kai.Org_Id,origin:="") ->
    (link:string,error:authority.Error) {
    o:=authority.org_read(sv.backing,org) or_return
    if role,_:=authority.org_role(&o,key);role!=.Admin {return "",.Unauthorized}
    cfg:=sv.options.billing
    if cfg.access_token=="" {return "",.Missing}
    plan:=billing_effective_plan(sv,&o,time.to_unix_seconds(time.now())) or_return
    if plan==.Pro {return "",.Exists}

    embed:string
    if origin!="" {
        if !billing_embed_allowed(cfg,origin) {return "",.Unauthorized}
        embed=fmt.tprintf(`"embed_origin":"%s",`,origin)
    }
    body:=fmt.tprintf(`{{%s"products":["%s"],"allow_discount_codes":false,"allow_trial":false,`+
        `"metadata":{{"kai_org":"%s","kai_binding":"%s"}}}}`,embed,cfg.pro_product_id,
        id_text(org),billing_binding(sv,org))
    obj:=billing_api(cfg,"POST","checkouts/",body) or_return
    url,_:=obj["url"].(string)
    if !kai.checkout_url_valid(url) ||
       strings.has_prefix(url,"https://sandbox.polar.sh/")!=cfg.sandbox {return "",.Io}
    return url,.None
}

@(private)
billing_api :: proc(cfg:Billing_Config,method,path,body:string) ->
    (json.Object,authority.Error) {
    origin:=cfg.sandbox?"https://sandbox-api.polar.sh":"https://api.polar.sh"
    api:=fmt.tprintf("%s/v1/%s",origin,path)
    // The authorization header goes over stdin, never in the command or inherited environment.
    args:=[]string{"curl","-q","--silent","--fail","--connect-timeout","5","--max-time","15",
        "--max-filesize","65536","--header","@-","--header","Content-Type: application/json",
        "--request",method,"--data-raw",body,api}
    env,ee:=subprocess.inherited_environment()
    if ee!=nil {return nil,.Io}
    child:=hub_curl_env(env[:])
    if len(child)==0 {return nil,.Io}
    p,pe:=subprocess.start({command=args,env=child},pipes=.Separate)
    if pe!=nil {return nil,.Io}
    defer subprocess.release(&p)
    auth:=fmt.tprintf("Authorization: Bearer %s\n",cfg.access_token)
    if subprocess.write(&p,transmute([]u8)auth)!=len(auth) {return nil,.Io}
    subprocess.stdin_close(&p)
    buf,me:=make([]u8,65537,context.temp_allocator)
    if me!=nil {return nil,.Out_Of_Memory}
    n:=0
    for n<len(buf) {
        count,_:=os.read(p.stdout,buf[n:])
        if count<=0 {break}
        n+=count
    }
    state,we:=subprocess.wait(&p,5*time.Second)
    if we!=nil || state.exit_code!=0 || n>=len(buf) {return nil,.Io}
    data,je:=json.parse(buf[:n],.JSON,true,context.temp_allocator)
    if je!=nil {return nil,.Io}
    obj,_:=data.(json.Object)
    if obj==nil {return nil,.Io}
    return obj,.None
}

package hub

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import "mirai:kai"
import wire "mirai:net"
import "mirai:std/base"

SERVE_USAGE :: "kai serve [--root <folder>] [--key <file>] [--host <address>] [--port N] "+
               "[--public host:port] [--open [--open-quota <bytes>]] [--max-orgs N] "+
               "[--play-port N] [--http-addr <host:port>] [--web-root <dir>] "+
               "[--public-play <host:port>] [--trusted-proxy <ip>] [--release-open] "+
               "[--r2-endpoint URL --r2-bucket NAME [--r2-region REGION] [--r2-prefix PATH]] "+
               "[--quota <bytes>] [--free-quota N] [--pro-quota N] [--cache-ttl <days>] "+
               "[--pro-cache-quota N] [--pro-relay-quota N] [--relay-enable] "+
               "[--polar-sandbox] [--billing-grace-days N] "+
               "[--release-allow <key_hex>] [--release-max-bytes <bytes>] "+
               "[--release-quota <bytes>] [--reclaim] | kai serve --verify [--root <folder>]"

// Runs the server until the process is asked to stop (kai.Stop), then stops
// it clean (server_stop) and ends with 0: what `mirai kai serve` and the
// headless mirai-kai run. Its key and its operator's secret are in the file
// --key names, <root>/key with none. It prints the name clients reach it by
// (host:port#key, with --public for the address they dial) and the operator's
// secret, which `mirai kai org new --operator` takes while the server is not
// --open. With --verify it starts no server: it checks what one left under
// the root (server_verify), a line for each problem, and ends with 1 when
// there is any. It takes --root and the same storage options as the server.
// With --reclaim its sweeps take the bytes of what
// nothing names off the disk at once, but what an earlier process wrote
// within store.GRACE, and it sweeps as it starts: what whoever runs it asks
// once something big is reached by no ref. Without it a sweep rewrites only
// the packs under half live.
serve_command :: proc(program:string,args:[]string,store_root:="") -> int {
    options:Server_Options
    billing:=&options.billing
    billing.webhook_secret,_=os.lookup_env("MIRAI_POLAR_WEBHOOK_SECRET",context.temp_allocator)
    billing.pro_product_id,_=os.lookup_env("MIRAI_POLAR_PRODUCT_ID",context.temp_allocator)
    billing.organization_id,_=os.lookup_env("MIRAI_POLAR_ORGANIZATION_ID",context.temp_allocator)
    billing.access_token,_=os.lookup_env("MIRAI_POLAR_ACCESS_TOKEN",context.temp_allocator)
    billing.embed_origins,_=os.lookup_env("MIRAI_BILLING_ORIGINS",context.temp_allocator)
    cfg:=&options.s3
    cfg.endpoint,_=os.lookup_env("MIRAI_R2_ENDPOINT",context.temp_allocator)
    cfg.bucket,_=os.lookup_env("MIRAI_R2_BUCKET",context.temp_allocator)
    cfg.region,_=os.lookup_env("MIRAI_R2_REGION",context.temp_allocator)
    cfg.prefix,_=os.lookup_env("MIRAI_R2_PREFIX",context.temp_allocator)
    publishers:=make([dynamic]kai.Key,context.allocator)
    defer delete(publishers)
    public:string
    verify,served:=false,false // served: an argument only a running server reads was given
    usage :: proc(program:string) -> int {
        fmt.eprintfln("Usage: %s %s",program,SERVE_USAGE)
        return 2
    }
    for k:=0;k<len(args);k+=1 {
        if args[k]=="--polar-sandbox" {
            billing.sandbox,served=true,true
            continue
        }
        if args[k]=="--relay-enable" {
            options.relay_enabled,served=true,true
            continue
        }
        if args[k]=="--open" {
            options.open,served=true,true
            continue
        }
        if args[k]=="--release-open" {
            options.release_open,served=true,true
            continue
        }
        if args[k]=="--verify" {
            verify=true
            continue
        }
        if args[k]=="--reclaim" {
            options.sweep_reclaim,served=true,true
            continue
        }
        if k+1>=len(args) {return usage(program)}
        value:=args[k+1]
        k+=1
        ok:=true
        if strings.has_prefix(args[k-1],"--r2-") && value=="" {return usage(program)}
        served||=args[k-1]!="--root" && !strings.has_prefix(args[k-1],"--r2-")
        switch args[k-1] {
        case "--r2-endpoint": cfg.endpoint=value
        case "--r2-bucket": cfg.bucket=value
        case "--r2-region": cfg.region=value
        case "--r2-prefix": cfg.prefix=value
        case "--root": options.root=value
        case "--key": options.key=value
        case "--host": options.host=value
        case "--public": public=value
        case "--public-play": options.public_play=value;ok=wire.play_service_valid(value)
        case "--trusted-proxy":
            options.trusted_proxy=kai.ip_of(net.parse_address(value))
            ok=options.trusted_proxy!={}
        case "--http-addr": options.http_addr=value;ok=value!=""
        case "--web-root": options.web_root=value;ok=value!=""
        case "--play-port":
            options.play_port,ok=strconv.parse_int(value)
            ok&&=options.play_port>=-1 && options.play_port<65536
        case "--port":
            options.port,ok=strconv.parse_int(value)
            ok&&=options.port>0 && options.port<65536
        case "--max-orgs":
            options.max_orgs,ok=strconv.parse_int(value)
            ok&&=options.max_orgs>0
        case "--release-allow":
            key:kai.Key
            ok=kai.hex_parse(value,key[:]) && key!={}
            if _,e:=append(&publishers,key);e!=nil {return 1}
            options.release_allow=publishers[:]
        case "--release-max-bytes":
            options.release_max_bytes,ok=strconv.parse_i64(value)
            ok&&=options.release_max_bytes>0 && options.release_max_bytes<=kai.RELEASE_BYTES_MAX
        case "--release-quota":
            options.release_quota,ok=strconv.parse_i64(value)
            ok&&=options.release_quota>0
        case "--quota":
            options.quota,ok=strconv.parse_i64(value)
            ok&&=options.quota>0
        case "--open-quota":
            options.open_quota,ok=strconv.parse_i64(value)
            ok&&=options.open_quota>0
        case "--billing-grace-days":
            days,valid:=strconv.parse_i64(value)
            ok=valid && days>0 && days<=36500
            if ok {billing.grace_seconds=days*86400}
        case "--free-quota","--pro-quota","--pro-cache-quota","--pro-relay-quota":
            limit,valid:=strconv.parse_i64(value)
            ok=valid && limit>0
            switch args[k-1] {
            case "--free-quota": options.free_quota=limit
            case "--pro-quota": options.pro_quota=limit
            case "--pro-cache-quota": options.pro_cache_quota=limit
            case "--pro-relay-quota": options.pro_relay_quota=limit
            }
        case "--cache-ttl":
            days:int
            days,ok=strconv.parse_int(value)
            ok&&=days>0 && days<=36500
            options.cache_ttl=time.Duration(days)*24*time.Hour
        case: ok=false
        }
        if !ok {return usage(program)}
    }
    if !verify && !billing_config_valid(billing^,options.http_addr) {
        fmt.eprintln("Polar requires --http-addr and valid MIRAI_POLAR settings")
        return 2
    }
    if cfg^!={} {
        cfg.access_key,_=os.lookup_env("MIRAI_R2_ACCESS_KEY_ID",context.temp_allocator)
        cfg.secret_key,_=os.lookup_env("MIRAI_R2_SECRET_ACCESS_KEY",context.temp_allocator)
        client:S3_Client
        if !s3_init(&client,cfg^) {
            fmt.eprintln("Invalid R2 endpoint, bucket, region, prefix or missing "+
                         "MIRAI_R2_ACCESS_KEY_ID / MIRAI_R2_SECRET_ACCESS_KEY")
            return 2
        }
    }
    if options.open_quota>0 && !options.open {return usage(program)}
    if options.root=="" {options.root=store_root!=""?store_root:"kai-server"}
    if verify {
        if served {return usage(program)}
        problems:=server_verify(options.root,os.to_writer(os.stdout),cfg^)
        fmt.printfln("%s kai serve --verify: %d problem%s under %s",program,problems,problems==1?"":"s",options.root)
        return problems>0?1:0
    }
    options.sweeps=true
    // Before any thread starts, so each leaves the stop to the one that waits for it.
    stop:kai.Stop
    if !kai.stop_listen(&stop) {
        fmt.eprintfln("%s kai serve: the system gives no way to hear a stop: nothing was started",program)
        return 1
    }
    sv:=new(Server)
    why,ok:=server_start(sv,options)
    if !ok {
        fmt.eprintfln("%s kai serve: %s",program,why)
        return 1
    }
    defer server_stop(sv)
    if public=="" {public=fmt.tprintf("%s:%d",options.host!=""?options.host:"<this machine's address>",sv.port)}
    secret:[64]u8
    fmt.printfln("Kai server on TCP %d, its state under %s",sv.port,options.root)
    fmt.printfln("server: %s",server_name(sv,public))
    if sv.play.accept!=nil {
        fmt.printfln("Play Noise on TCP %d, echo on UDP %d",sv.play.port,sv.port)
    }
    if sv.http.accept!=nil {fmt.printfln("Play HTTP on TCP %d",sv.http.port)}
    if options.open {
        limit:=options.open_quota>0?options.open_quota:sv.options.free_quota
        fmt.printfln("Open registration allows one org per device and %d per address daily. "+
                     "Free storage is %s.",OPEN_PER_ADDRESS_DAY,base.bytes_text(limit))
    }
    fmt.printfln("operator: %s",kai.hex_text(sv.operator[:],secret[:]))
    if !options.open {
        fmt.println("mirai kai org new <name> --server <server> --operator <operator>")
    }
    for !kai.stop_asked(&stop,time.Hour) {}
    fmt.println("stopping: nobody more is admitted, and what is in flight ends first")
    return 0
}

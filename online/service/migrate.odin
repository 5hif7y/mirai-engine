package service

import "core:fmt"
import "core:os"
import "core:strings"
import "mirai:third_party/sqlite"

// accounts.db of version 2, which kept plans and payments, held exclusive while
// the server's own documents migrate (hub.server_migrate).
@(private)
Migration :: struct {db:^sqlite.Db,version:i64}

@(private)
migrate_begin :: proc(data:rawptr,root:string) -> (why:string) {
    m:=&(^Service)(data).migration
    file:=strings.concatenate({root,"/accounts.db"},context.temp_allocator)
    if !os.is_file(file) {return "the folder holds no accounts.db of a Kai server"}
    defer if why!="" {migration_close(m)}
    // The lock is refused while another process has the database open. What is
    // dropped is overwritten, not left in free pages.
    if sqlite.open_v2(strings.clone_to_cstring(file,context.temp_allocator),&m.db,sqlite.OPEN_READWRITE,nil)!=sqlite.OK ||
       sqlite.exec(m.db,"PRAGMA locking_mode=EXCLUSIVE; PRAGMA secure_delete=ON; BEGIN EXCLUSIVE",nil,nil,nil)!=sqlite.OK {
        return "accounts.db is in use or does not open: stop the server first"
    }
    version,ve:=sql_scalar(m.db,"PRAGMA user_version")
    if ve!=.None {return "accounts.db does not read: restore it from a backup of the server"}
    if version!=2 && version!=ACCOUNT_VERSION {
        return fmt.tprintf("accounts.db is of version %d and this step takes 2 to %d: nothing was changed",version,ACCOUNT_VERSION)
    }
    m.version=version
    return ""
}

@(private)
migrate_end :: proc(data:rawptr,done:bool) -> (why:string) {
    m:=&(^Service)(data).migration
    defer migration_close(m)
    if !done {return ""}
    if m.version==2 && sqlite.exec(m.db,"DROP TABLE org_entitlements; DROP TABLE org_subscriptions; "+
       "DROP TABLE billing_events; PRAGMA user_version=3",nil,nil,nil)!=sqlite.OK ||
       sql_run(m.db,"COMMIT")!=.None {return "accounts.db could not be written: check the disk, then run it again"}
    return ""
}

@(private)
migration_close :: proc(m:^Migration) {
    sqlite.close_v2(m.db)
    m^={}
}

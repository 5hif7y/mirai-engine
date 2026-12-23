package main

import "mirai:cook/cache"
import ka "mirai:cook/kai"
import "mirai:kai/cli"

// mirai kai: the command line of Kai (kai/cli) over the projects of Mirai:
// assets merge field by field, and serve has the services of its games.
cmd_kai :: proc(engine_root:string,args:[]string) -> int {
    return cli.run(args,{host=ka.host(),cache=cache.machine_policy(engine_root),serve=kai_serve})
}

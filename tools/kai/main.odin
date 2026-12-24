package main

import "core:os"
import "mirai:kai/cli"

// kai: Kai by itself, client and server, over any folder (kai/cli). It links
// no SDL, GPU, audio or editor code, so it also builds as one static file for
// a small Linux server: `mirai build kai --target linux_arm64`.
main :: proc() {os.exit(cli.run(os.args[1:]))}

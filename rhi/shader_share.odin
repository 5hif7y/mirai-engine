package rhi

import "core:sync"
import "mirai:std/base"

// How far an entry of a pool of shared shaders is. The thread that adds an
// entry compiles it outside the lock; the threads that ask for the same code
// meanwhile wait for it instead of compiling it again.
Shader_State :: enum u8 {Compiling, Ready, Failed}

Shader_Claim :: enum u8 {
	Shared,  // a ready entry, which counts this caller among its users
	Compile, // a new entry the caller compiles and then settles with shader_settle
	Failed,  // the thread that compiled the same code failed while this one waited
	Full,    // no room for a new entry
}

// The entry of a pool of shared shaders for code (its fingerprint) and the
// constants it is specialized with; lock is held, and released only while the
// caller waits for another thread that compiles the same code. A new entry has
// as sibling a ready entry of the same code with other constants, whose library
// it can take; while only a compiling one exists, the caller waits for it.
// T has fingerprint, constants, state, users and waiters.
@(private)
shader_claim :: proc(pool: ^Pool($T), compiled: ^sync.Cond, lock: ^sync.Mutex, fingerprint: [32]u8, constants: Shader_Constants) -> (claim: Shader_Claim, handle, sibling: base.Handle) {
	for {
		same, other := -1, -1
		other_compiling := false
		for &entry, i in pool.items[:pool.used] {
			if !pool.alive[i] || entry.fingerprint != fingerprint {continue}
			if entry.constants == constants {same = i; break}
			if entry.state == .Ready {other = i}
			if entry.state == .Compiling {other_compiling = true}
		}
		if same >= 0 {
			entry := &pool.items[same]
			handle = pool_handle(pool, same)
			switch entry.state {
			case .Ready:
				entry.users += 1
				return .Shared, handle, 0
			case .Failed:
				return .Failed, 0, 0
			case .Compiling:
				// shader_settle counts every waiter among the users of a ready entry,
				// and keeps a failed one until its last waiter leaves.
				entry.waiters += 1
				for entry.state == .Compiling {sync.cond_wait(compiled, lock)}
				if entry.state == .Ready {return .Shared, handle, 0}
				entry.waiters -= 1
				if entry.waiters == 0 {pool_remove(pool, handle)}
				return .Failed, 0, 0
			}
		}
		if other < 0 && other_compiling {
			sync.cond_wait(compiled, lock)
			continue
		}
		if !pool_has_room(pool) {return .Full, 0, 0}
		if other >= 0 {sibling = pool_handle(pool, other)}
		added: T
		added.fingerprint, added.constants, added.state = fingerprint, constants, .Compiling
		return .Compile, pool_add(pool, added), sibling
	}
}

// Ends the compilation of an entry shader_claim gave to compile, under its lock:
// ready, with its compiler and each thread that waited for it as users, or
// failed, which every waiter returns. A failed entry nobody waits for leaves.
@(private)
shader_settle :: proc(pool: ^Pool($T), compiled: ^sync.Cond, handle: base.Handle, ready: bool) {
	entry := pool_get(pool, handle)
	if entry == nil || entry.state != .Compiling {return}
	if ready {
		entry.state = .Ready
		entry.users = 1 + entry.waiters
		entry.waiters = 0
	} else {
		entry.state = .Failed
		if entry.waiters == 0 {pool_remove(pool, handle)}
	}
	sync.cond_broadcast(compiled)
}

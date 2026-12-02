package rhi

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "mirai:std/base"

@(private="file")
Test_Shader :: struct {
	fingerprint: [32]u8,
	constants:   Shader_Constants,
	state:       Shader_State,
	users:       u32,
	waiters:     u32,
	library:     int, // which compilation made its library
}

@(private="file")
Test_Shares :: struct {
	pool:      Grow_Pool(Test_Shader),
	allocator: runtime.Allocator,
	lock:      sync.Mutex,
	compiled:  sync.Cond,
	start:     sync.Barrier,
	compiles:  int, // libraries compiled
	ready:     bool, // what each compilation ends as
	claims:    [Shader_Claim]int,
}

// The claim of one pipeline that asks for a shader: compiles it when it is the
// first, else waits for the thread that compiles it.
@(private="file")
test_share_ask :: proc(s: ^Test_Shares, fingerprint: [32]u8, constants: Shader_Constants) -> (claim: Shader_Claim, handle, sibling: base.Handle) {
	sync.lock(&s.lock)
	claim, handle, sibling = shader_claim(&s.pool, &s.compiled, &s.lock, fingerprint, constants, s.allocator)
	s.claims[claim] += 1
	sync.unlock(&s.lock)
	if claim != .Compile {return}
	library := 0
	if sibling == 0 {
		library = sync.atomic_add(&s.compiles, 1) + 1
		time.sleep(50 * time.Millisecond) // the others ask while it compiles
	}
	sync.guard(&s.lock)
	if sibling != 0 {library = grow_pool_get(&s.pool, sibling).library}
	grow_pool_get(&s.pool, handle).library = library
	shader_settle(&s.pool, &s.compiled, handle, s.ready)
	return
}

// Pipelines that ask for the same code at the same time compile it once: the
// others share the entry when it compiles, and all fail with it when it does
// not, which leaves no entry behind for the next request to retry.
@(test)
shader_claims_at_the_same_time_compile_once_and_share_its_failure :: proc(t: ^testing.T) {
	THREADS :: 8
	for ready in ([]bool{true, false}) {
		s := new(Test_Shares)
		defer free(s)
		s.ready = ready
		s.allocator = context.allocator
		testing.expect(t, grow_pool_init(&s.pool, 4, context.allocator))
		defer grow_pool_destroy(&s.pool, context.allocator)
		sync.barrier_init(&s.start, THREADS)
		fingerprint := [32]u8{0 = 7}
		ask :: proc(s: ^Test_Shares) {
			sync.barrier_wait(&s.start)
			test_share_ask(s, [32]u8{0 = 7}, {})
		}
		threads: [THREADS]^thread.Thread
		for &worker in threads {worker = thread.create_and_start_with_poly_data(s, ask)}
		for worker in threads {thread.join(worker); thread.destroy(worker)}
		testing.expectf(t, s.compiles == 1, "ready %v: %d compilations of the same code", ready, s.compiles)
		testing.expect_value(t, s.claims[.Compile], 1)
		if ready {
			testing.expect_value(t, s.claims[.Shared], THREADS - 1)
			testing.expect_value(t, s.pool.count, 1)
			for c in 0 ..< s.pool.chunk_count {
				chunk := s.pool.chunks[c]
				for entry, i in chunk.items {if chunk.alive[i] {testing.expect_value(t, entry.users, u32(THREADS)); testing.expect_value(t, entry.waiters, u32(0))}}
			}
		} else {
			testing.expect_value(t, s.claims[.Failed], THREADS - 1)
			testing.expect_value(t, s.pool.count, 0)
			claim, _, _ := test_share_ask(s, fingerprint, {})
			testing.expect_value(t, claim, Shader_Claim.Compile)
			testing.expect_value(t, s.compiles, 2)
		}
	}
}

// Code asked for with other constants while it compiles waits for its library
// instead of compiling it again, grows past its initial chunk, and returns Full
// when growth cannot allocate.
@(test)
shader_claim_with_other_constants_takes_the_library_being_compiled :: proc(t: ^testing.T) {
	s := new(Test_Shares)
	defer free(s)
	s.ready = true
	s.allocator = context.allocator
	testing.expect(t, grow_pool_init(&s.pool, 2, context.allocator))
	defer grow_pool_destroy(&s.pool, context.allocator)
	fingerprint := [32]u8{0 = 3}
	sync.lock(&s.lock)
	claim, first, _ := shader_claim(&s.pool, &s.compiled, &s.lock, fingerprint, {}, s.allocator)
	sync.unlock(&s.lock)
	testing.expect_value(t, claim, Shader_Claim.Compile)
	Other :: struct {s: ^Test_Shares, claim: Shader_Claim, sibling: base.Handle}
	other := Other{s = s}
	worker := thread.create_and_start_with_poly_data(&other, proc(o: ^Other) {
		o.claim, _, o.sibling = test_share_ask(o.s, [32]u8{0 = 3}, {0})
	})
	time.sleep(30 * time.Millisecond)
	sync.lock(&s.lock)
	grow_pool_get(&s.pool, first).library = 1
	s.compiles = 1
	shader_settle(&s.pool, &s.compiled, first, true)
	sync.unlock(&s.lock)
	thread.join(worker); thread.destroy(worker)
	testing.expect_value(t, other.claim, Shader_Claim.Compile)
	testing.expect_value(t, other.sibling, first)
	testing.expect_value(t, s.compiles, 1)
	testing.expect_value(t, s.pool.count, 2)
	for c in 0 ..< s.pool.chunk_count {
		chunk := s.pool.chunks[c]
		for entry, i in chunk.items {if chunk.alive[i] {testing.expect_value(t, entry.library, 1)}}
	}
	// Growing past the initial chunk succeeds with a working allocator.
	sync.lock(&s.lock)
	claim, _, _ = shader_claim(&s.pool, &s.compiled, &s.lock, [32]u8{0 = 4}, {}, s.allocator)
	sync.unlock(&s.lock)
	testing.expect_value(t, claim, Shader_Claim.Compile)
	testing.expect_value(t, s.pool.chunk_count, 2)
	// When growth cannot allocate, shader_claim returns Full cleanly.
	sync.lock(&s.lock)
	_, _, _ = shader_claim(&s.pool, &s.compiled, &s.lock, [32]u8{0 = 5}, {}, s.allocator)
	claim, _, _ = shader_claim(&s.pool, &s.compiled, &s.lock, [32]u8{0 = 6}, {}, runtime.nil_allocator())
	sync.unlock(&s.lock)
	testing.expect_value(t, claim, Shader_Claim.Full)
}

#+build linux, windows
package rhi

import "core:testing"
import "mirai:std/base"
import vk "vendor:vulkan"

@(test)
vk_compaction_queries_group_recycled_slots_without_resetting_pending_sizes :: proc(t: ^testing.T) {
	// Two scratch batches. Unused query indices still belong to an earlier submission.
	Trace :: struct {
		builds, barriers: int,
		reset, written: [8]u32,
		handles: [8]vk.AccelerationStructureKHR,
	}
	trace: Trace
	d := new(Device)
	defer free(d)
	d.allocator = context.allocator
	d.compact_pool = 1
	d.frame_number = 17
	d.compact_free = make([dynamic]u32, 0, 6, d.allocator)
	defer delete(d.compact_free)
	for slot in ([6]i32{2, 8, 3, 4, 6, 7}) {compact_slot_give(d, slot)}
	if !testing.expect(t, pool_init(&d.buffers, 12, d.allocator)) {return}
	defer pool_destroy(&d.buffers, d.allocator)
	if !testing.expect(t, pool_init(&d.accels, 8, d.allocator)) {return}
	defer pool_destroy(&d.accels, d.allocator)
	d.scratch = Buffer(pool_add(&d.buffers, Vk_Buffer{address = 256}))
	d.scratch_alignment = 256
	d.scratch_size = ACCEL_BATCH_SCRATCH_MAX + d.scratch_alignment
	vb := Buffer(pool_add(&d.buffers, Vk_Buffer{address = 512}))
	ib := Buffer(pool_add(&d.buffers, Vk_Buffer{address = 768}))
	builds: [8]Blas_Build
	for &b, i in builds {
		b.accel = Accel(pool_add(&d.accels, Vk_Accel{
			handle = vk.AccelerationStructureKHR(i + 1),
			buffer = Buffer(pool_add(&d.buffers, Vk_Buffer{})),
			scratch_size = ACCEL_BATCH_SCRATCH_MAX / 4,
			blas = {vertex_buffer = vb, index_buffer = ib, triangle_count = 1,
			        compact = true, deformable = i == 4},
		}))
	}
	d.dvk.CmdBuildAccelerationStructuresKHR = proc "system" (
		cmd: vk.CommandBuffer, n: u32, _: [^]vk.AccelerationStructureBuildGeometryInfoKHR,
		_: ^[^]vk.AccelerationStructureBuildRangeInfoKHR,
	) {
		(cast(^Trace)cmd).builds += 1
	}
	d.dvk.CmdPipelineBarrier2 = proc "system" (cmd: vk.CommandBuffer, _: ^vk.DependencyInfo) {
		(cast(^Trace)cmd).barriers += 1
	}
	d.dvk.CmdResetQueryPool = proc "system" (cmd: vk.CommandBuffer, _: vk.QueryPool, at, n: u32) {
		(cast(^Trace)cmd).reset[at] += n
	}
	d.dvk.CmdWriteAccelerationStructuresPropertiesKHR = proc "system" (
		cmd: vk.CommandBuffer, n: u32, handles: [^]vk.AccelerationStructureKHR,
		_: vk.QueryType, _: vk.QueryPool, at: u32,
	) {
		calls := cast(^Trace)cmd
		calls.written[at] += n
		for i in 0 ..< n {calls.handles[at+i] = handles[i]}
	}
	c := new(Command_List)
	defer free(c)
	c.device, c.cmd, c.immediate = d, cast(vk.CommandBuffer)&trace, true
	cmd_build_blases(c, builds[:])
	for b, i in builds {
		a := pool_get(&d.accels, base.Handle(b.accel))
		testing.expect(t, a.built)
		if i == 4 || i == 7 { // deformable, then no slot left
			testing.expect_value(t, a.compact_slot, 0)
			continue
		}
		testing.expect_value(t, a.compact_frame, d.frame_number)
		testing.expect(t, a.compact_immediate)
		if !testing.expect(t, a.compact_slot > 0) {continue}
		testing.expect_value(t, trace.handles[a.compact_slot-1], a.handle)
	}
	testing.expect_value(t, trace.builds, 2)
	testing.expect_value(t, trace.barriers, 3) // two batches of size queries and one scratch reuse
	spans := [8]u32{0, 1, 2, 0, 0, 2, 0, 1}
	testing.expect_value(t, trace.reset, spans)
	testing.expect_value(t, trace.written, spans)
	testing.expect_value(t, trace.handles, [8]vk.AccelerationStructureKHR{0, 7, 4, 3, 0, 2, 1, 6})
}

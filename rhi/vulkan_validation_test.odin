#+build linux, windows
package rhi

import "core:fmt"
import "core:testing"
import "mirai:std/base"
import vk "vendor:vulkan"

// Count calls as well as barriers so an empty dependency cannot pass for
// an independent dispatch. No driver or installed validation layer needed.
@(test)
vk_independent_dispatches_order_first_uses_and_consumers :: proc(t: ^testing.T) {
	Trace :: struct {calls, images, memory: u32}
	d := new(Device)
	defer free(d)
	d.dvk.CmdPipelineBarrier2 = proc "system" (cmd: vk.CommandBuffer, info: ^vk.DependencyInfo) {
		trace := cast(^Trace)cmd
		trace.calls += 1
		trace.images += info.imageMemoryBarrierCount
		trace.memory += info.memoryBarrierCount
	}
	d.dvk.CmdDispatchIndirect = proc "system" (_: vk.CommandBuffer, _: vk.Buffer, _: vk.DeviceSize) {}
	a := context.allocator
	if !testing.expect(t, pool_init(&d.buffers, 2, a)) {return}
	defer pool_destroy(&d.buffers, a)
	if !testing.expect(t, pool_init(&d.textures, 1, a)) {return}
	defer pool_destroy(&d.textures, a)
	if !testing.expect(t, grow_pool_init(&d.pipelines, 1, a)) {return}
	defer grow_pool_destroy(&d.pipelines, a)
	args := pool_add(&d.buffers, Vk_Buffer{})
	buffer := pool_add(&d.buffers, Vk_Buffer{})
	image := pool_add(&d.textures, Vk_Texture{desc = {usage = {.Storage, .Sampled}, mip_levels = 2}})
	pipeline := grow_pool_add(&d.pipelines, Vk_Pipeline{bind_point = .COMPUTE, used_count = 1}, a)
	p := grow_pool_get(&d.pipelines, pipeline)
	c := &d.frames[0].list
	trace: Trace
	c.device, c.cmd, c.pipeline = d, cast(vk.CommandBuffer)&trace, Pipeline(pipeline)
	write := Hazard{write = .Shader_Write, write_stages = {.Compute}}
	for validation in ([2]bool{false, true}) {
		d.validation_layer = validation
		pool_get(&d.buffers, args).hazard = {write = .Transfer_Write, write_stages = {.Transfer}}
		b := pool_get(&d.buffers, buffer)
		b.hazard = write
		levels := pool_get(&d.textures, image).levels[:]
		levels[0], levels[1] = {layout = .General, hazard = write}, {}
		waw := u32(validation)
		tex := Slot_Binding{set = true, texture = Texture(image)}
		mip := Slot_Binding{set = true, texture = Texture(image), mip = 1}
		buf := Slot_Binding{set = true, buffer = Buffer(buffer)}
		atomic := Slot_Binding{set = true, buffer = Buffer(buffer), atomic = true}
		steps := []struct {kind: Binding_Kind, slot: Slot_Binding, want: Trace} {
			{.Storage_Texture, tex, {1, 1, 1}}, // previous compute write and indirect args
			{.Storage_Texture, tex, {waw, waw, 0}},
			{.Storage_Texture, mip, {1, 1, 0}}, // first layout transition
			{.Storage_Texture, tex, {waw, waw, 0}},
			{.Sampled_Texture, tex, {1, 1, 0}},
			{.Storage_Texture, tex, {1, 1, 0}}, // write after read
			{.Storage_Buffer_RW, buf, {1, 0, 1}},
			{.Storage_Buffer_RW, buf, {waw, 0, waw}},
			{.Storage_Buffer, buf, {1, 0, 1}},
			{.Storage_Buffer_RW, buf, {1, 0, 1}},
			{.Storage_Buffer_RW, atomic, {1, 0, 1}},
			{.Storage_Buffer_RW, atomic, {}},
			{.Storage_Buffer_RW, buf, {1, 0, 1}},
		}
		cmd_independent_dispatches(c, true)
		for step, i in steps {
			trace = {}
			p.slots[0].kind, c.slots[0] = step.kind, step.slot
			cmd_dispatch_indirect(c, Buffer(args), 0)
			testing.expectf(t, trace == step.want, "validation %v step %d: got %v, want %v",
			                validation, i, trace, step.want)
		}
		// The same mip is now also sampled. Order both sides of that dispatch.
		p.slots[0].kind, c.slots[0] = .Storage_Texture, tex
		p.used_count, p.used_slots[1] = 2, 1
		p.slots[1].kind, c.slots[1] = .Sampled_Texture, tex
		trace = {}
		cmd_dispatch_indirect(c, Buffer(args), 0)
		testing.expect_value(t, trace, Trace{1, 1, 0})
		p.used_count = 1
		trace = {}
		before := d.frames[0].recorded.total.barriers
		for _ in 0 ..< 22 {cmd_dispatch_indirect(c, Buffer(args), 0)}
		want := 1 + 21 * waw
		testing.expect_value(t, trace, Trace{want, want, 0})
		testing.expect_value(t, d.frames[0].recorded.total.barriers - before, want)
		cmd_independent_dispatches(c, false)
		testing.expect_value(t, levels[0].hazard, write)
		testing.expect_value(t, levels[1].hazard, write)
		testing.expect_value(t, b.hazard, write)
		trace = {}
		hazard_texture(c, Texture(image), .Shader_Read, -1, {.Fragment})
		hazard_buffer(c, Buffer(buffer), .Shader_Read, {.Compute})
		vk_flush_barriers(c)
		testing.expect_value(t, trace, Trace{1, 1, 1})
	}
}

@(test)
rhi_loader_errors_are_not_validation_errors :: proc(t: ^testing.T) {
	d := new(Device)
	defer free(d)
	loaded_count := 0
	d.message_user = &loaded_count
	d.on_message = proc(kind: Message_Kind, text: string, user: rawptr) {
		n := cast(^int)user
		n^ += 1
	}
	data := vk.DebugUtilsMessengerCallbackDataEXT{pMessage = "loader: broken implicit layer"}
	vk_debug_callback({.ERROR}, {.GENERAL}, &data, d)
	testing.expect_value(t, device_validation_errors(d), 0)
	testing.expect_value(t, device_loader_errors(d), 1)
	testing.expect_value(t, device_validation_message(d), "")
	for i in 0 ..< VALIDATION_HISTORY + 3 {
		text := fmt.ctprintf("hazard %d", i)
		data.pMessage = text
		vk_debug_callback({.ERROR}, {.VALIDATION}, &data, d)
	}
	testing.expect_value(t, device_validation_errors(d), VALIDATION_HISTORY + 3)
	testing.expect_value(t, device_loader_errors(d), 1)
	testing.expect_value(t, loaded_count, VALIDATION_HISTORY + 4)
	testing.expect_value(t, device_validation_message(d), fmt.tprintf("hazard %d", VALIDATION_HISTORY + 2))
	history: [VALIDATION_HISTORY + 4]string
	n := device_validation_messages(d, history[:])
	testing.expect_value(t, n, VALIDATION_HISTORY)
	testing.expect_value(t, history[0], "hazard 3")
	testing.expect_value(t, history[n - 1], fmt.tprintf("hazard %d", VALIDATION_HISTORY + 2))
}

package rhi

import "core:testing"

@(test)
present_frame_uses_the_pair_wait_once_and_keeps_the_slot_wait :: proc(t: ^testing.T) {
	d := new(Device)
	defer free(d)
	d.presenter.wanted, d.presenter.active = true, true
	waits := Frame_Waits{submitted = true, submission = 7, slot_ns = 900, image_ns = -1}
	paced, ok := present_frame_begin(d, &waits)
	testing.expect(t, paced && ok)
	testing.expect_value(t, waits, Frame_Waits{
		submitted = true, submission = 7, slot_ns = 900, image_ns = d.presenter.waited_ns,
	})
}

@(test)
frame_waits_sum_slot_and_image_once :: proc(t: ^testing.T) {
	cases := []struct {waits: Frame_Waits, ms: f32}{
		{{}, 0},
		{{image_ns = 250_000}, 0.25},
		{{submitted = true, slot_ns = 1_500_000}, 1.5},
		{{submitted = true, slot_ns = 1_500_000, image_ns = 250_000}, 1.75},
	}
	for c in cases {
		testing.expect_value(t, waits_ms(c.waits), c.ms)
	}
}

// Frames that wait for their pairs go at the pace of the thread: counted, the
// interval would grow each frame by what the thread adds to it.
@(test)
present_interval_follows_the_frames_and_not_the_thread :: proc(t: ^testing.T) {
	FRAME :: 4_000_000
	OVERHEAD :: 200_000 // what the thread takes past the interval for each frame
	interval: f64
	ended: i64
	for _ in 0 ..< 300 {
		waited := max(i64(interval) + OVERHEAD - FRAME, 0)
		job := Present_Job{ended_ns = ended + FRAME + waited, waited_ns = waited}
		interval = present_interval(interval, ended, job)
		ended = job.ended_ns
	}
	testing.expectf(t, abs(interval - FRAME) < FRAME * 0.01, "interval %v ns for frames of %v ns", interval, FRAME)
	testing.expect_value(t, present_interval(interval, ended, {ended_ns = ended + PRESENT_INTERVAL_MAX_NS}), interval)
}

// Display times come on the clock of the system and late: on the clock of the
// frames they time the intervals of images counted when given. One never shown
// or out of order adds no interval.
@(test)
present_times_intervals_when_the_display_showed_the_images :: proc(t: ^testing.T) {
	testing.expect_value(t, present_shown_ns(10.0, 10.004, 1_000_000_000), 996_000_000)
	testing.expect_value(t, present_shown_ns(0, 10.004, 1_000_000_000), 0)
	testing.expect_value(t, present_shown_ns(10.0, 0, 1_000_000_000), 0)
	d := new(Device)
	defer free(d)
	p := &d.presenter
	for shown in ([]i64{100_000_000, 0, 113_900_000, 141_700_000, 130_000_000, 155_600_000}) {
		before := p.stats.intervals
		present_count_direct(d, timed = true)
		testing.expect_value(t, p.stats.intervals, before)
		present_count_shown(p, shown)
	}
	testing.expect_value(t, p.stats.presented, 6)
	testing.expect_value(t, p.stats.intervals, 3)
	testing.expectf(t, abs(p.stats.interval_total_ms - 55.6) < 1e-6, "total %v ms", p.stats.interval_total_ms)
	testing.expectf(t, abs(p.stats.interval_square - (13.9 * 13.9 + 27.8 * 27.8 + 13.9 * 13.9)) < 1e-6, "square %v", p.stats.interval_square)
}

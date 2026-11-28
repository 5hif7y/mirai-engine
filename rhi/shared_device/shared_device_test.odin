package shared_device

import "core:os"
import "core:strings"
import "core:testing"
import "mirai:project"
import "mirai:std/base"

// The devices of the GPU tests and the applications they create keep their
// pipelines in the store `mirai test` names, else in the shared tests cache of
// the repository (across worktrees) or beside the executable outside one; one
// without hardware ray tracing keeps its own beside it.
@(test)
the_pipelines_of_gpu_tests_go_to_one_store :: proc(t: ^testing.T) {
	Case :: struct {named, executable: string, hardware_rt: bool, path: string}
	cases := []Case{
		{"/w/.mirai/cache/tests/" + project.TEST_PIPELINES_FILE, "/w/bin/tests/rhi", true, "/w/.mirai/cache/tests/" + project.TEST_PIPELINES_FILE},
		{"/w/.mirai/cache/tests/" + project.TEST_PIPELINES_FILE, "/w/bin/tests/rhi", false, "/w/.mirai/cache/tests/gpu-test-pipelines-software.bin"},
		{"", "/w/bin/tests/render", true, "/w/bin/tests/" + project.TEST_PIPELINES_FILE},
		{"", "/w/bin/tests/render", false, "/w/bin/tests/gpu-test-pipelines-software.bin"},
		{"/s/kept", "/w/bin/tests/render", false, "/s/kept-software"},
		{"", "", true, ""},
	}
	for c in cases {
		path := pipeline_store_path(c.named, c.executable, c.hardware_rt, context.temp_allocator)
		testing.expectf(t, path == c.path, "%s, %s, %v: %s, not %s", c.named, c.executable, c.hardware_rt, path, c.path)
	}

	folder := base.test_folder(t, "shared-pipelines")
	if folder == "" {return}
	main, _ := strings.replace_all(project.path(folder, "main", allocator = context.temp_allocator), "\\", "/", context.temp_allocator)
	tree := project.path(main, ".git", "worktrees", "side", allocator = context.temp_allocator)
	other := project.path(folder, "side", allocator = context.temp_allocator)
	testing.expect(t, os.make_directory_all(tree) == nil && os.make_directory_all(project.path(main, "bin", "tests", allocator = context.temp_allocator)) == nil && os.make_directory_all(project.path(other, "bin", "tests", allocator = context.temp_allocator)) == nil)
	testing.expect(t, os.write_entire_file(project.path(tree, "commondir", allocator = context.temp_allocator), "../..\n") == nil)
	testing.expect(t, os.write_entire_file(project.path(other, ".git", allocator = context.temp_allocator), strings.concatenate({"gitdir: ", tree, "\n"}, context.temp_allocator)) == nil)
	expected := project.path(main, ".mirai", "cache", "tests", project.TEST_PIPELINES_FILE, allocator = context.temp_allocator)
	expected_sw := project.path(main, ".mirai", "cache", "tests", "gpu-test-pipelines-software.bin", allocator = context.temp_allocator)
	testing.expect_value(t, pipeline_store_path("", project.path(main, "bin", "tests", "render", allocator = context.temp_allocator), true, context.temp_allocator), expected)
	testing.expect_value(t, pipeline_store_path("", project.path(other, "bin", "tests", "render", allocator = context.temp_allocator), true, context.temp_allocator), expected)
	testing.expect_value(t, pipeline_store_path("", project.path(other, "bin", "tests", "render", allocator = context.temp_allocator), false, context.temp_allocator), expected_sw)
	testing.expect_value(t, pipeline_store_path("/custom/p.bin", project.path(other, "bin", "tests", "render", allocator = context.temp_allocator), true, context.temp_allocator), "/custom/p.bin")
}

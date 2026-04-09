const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const brozig_mod = b.addModule("brozig", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lib = b.addLibrary(.{
        .name = "brozig",
        .root_module = brozig_mod,
    });
    b.installArtifact(lib);

    const cli_mod = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    cli_mod.addImport("brozig", brozig_mod);

    const cli_exe = b.addExecutable(.{
        .name = "brozig",
        .root_module = cli_mod,
    });
    b.installArtifact(cli_exe);

    const tests = b.addTest(.{
        .root_module = brozig_mod,
    });
    const run_tests = b.addRunArtifact(tests);

    const tests_step = b.step("test", "Run brozig tests");
    tests_step.dependOn(&run_tests.step);

    const example_mod = b.createModule(.{
        .root_source_file = b.path("examples/simple_browser/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    example_mod.addImport("brozig", brozig_mod);

    const example_exe = b.addExecutable(.{
        .name = "brozig-example",
        .root_module = example_mod,
    });
    b.installArtifact(example_exe);

    const run_example = b.addRunArtifact(example_exe);
    if (b.args) |args| {
        run_example.addArgs(args);
    }
    const example_step = b.step("example", "Run the brozig example");
    example_step.dependOn(&run_example.step);

    const cdp_example_mod = b.createModule(.{
        .root_source_file = b.path("examples/cdp_server/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    cdp_example_mod.addImport("brozig", brozig_mod);

    const cdp_example_exe = b.addExecutable(.{
        .name = "brozig-cdp-server",
        .root_module = cdp_example_mod,
    });
    b.installArtifact(cdp_example_exe);

    const run_cdp = b.addRunArtifact(cdp_example_exe);
    if (b.args) |args| {
        run_cdp.addArgs(args);
    }
    const cdp_step = b.step("cdp-server", "Run the brozig CDP server example");
    cdp_step.dependOn(&run_cdp.step);

    const smoke_mod = b.createModule(.{
        .root_source_file = b.path("examples/backend_smoke/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    smoke_mod.addImport("brozig", brozig_mod);

    const smoke_exe = b.addExecutable(.{
        .name = "brozig-backend-smoke",
        .root_module = smoke_mod,
    });
    b.installArtifact(smoke_exe);

    const run_smoke = b.addRunArtifact(smoke_exe);
    if (b.args) |args| {
        run_smoke.addArgs(args);
    }
    const smoke_step = b.step("backend-smoke", "Run the brozig backend smoke example");
    smoke_step.dependOn(&run_smoke.step);

    const probe_mod = b.createModule(.{
        .root_source_file = b.path("examples/website_probe/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    probe_mod.addImport("brozig", brozig_mod);

    const probe_exe = b.addExecutable(.{
        .name = "brozig-website-probe",
        .root_module = probe_mod,
    });
    b.installArtifact(probe_exe);

    const run_probe = b.addRunArtifact(probe_exe);
    if (b.args) |args| {
        run_probe.addArgs(args);
    }
    const probe_step = b.step("website-probe", "Run the brozig website probe example");
    probe_step.dependOn(&run_probe.step);

    const batch_mod = b.createModule(.{
        .root_source_file = b.path("examples/website_batch/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    batch_mod.addImport("brozig", brozig_mod);

    const batch_exe = b.addExecutable(.{
        .name = "brozig-website-batch",
        .root_module = batch_mod,
    });
    b.installArtifact(batch_exe);

    const run_batch = b.addRunArtifact(batch_exe);
    if (b.args) |args| {
        run_batch.addArgs(args);
    }
    const batch_step = b.step("website-batch", "Run the brozig website batch example");
    batch_step.dependOn(&run_batch.step);

    const fetch_mod = b.createModule(.{
        .root_source_file = b.path("examples/website_fetch/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    fetch_mod.addImport("brozig", brozig_mod);

    const fetch_exe = b.addExecutable(.{
        .name = "brozig-website-fetch",
        .root_module = fetch_mod,
    });
    b.installArtifact(fetch_exe);

    const run_fetch = b.addRunArtifact(fetch_exe);
    if (b.args) |args| {
        run_fetch.addArgs(args);
    }
    const fetch_step = b.step("website-fetch", "Run the brozig website fetch example");
    fetch_step.dependOn(&run_fetch.step);

    const nytimes_mod = b.createModule(.{
        .root_source_file = b.path("examples/nytimes_extract/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    nytimes_mod.addImport("brozig", brozig_mod);

    const nytimes_exe = b.addExecutable(.{
        .name = "brozig-nytimes-extract",
        .root_module = nytimes_mod,
    });
    b.installArtifact(nytimes_exe);

    const run_nytimes = b.addRunArtifact(nytimes_exe);
    if (b.args) |args| {
        run_nytimes.addArgs(args);
    }
    const nytimes_step = b.step("nytimes-extract", "Extract article links from the NYTimes homepage");
    nytimes_step.dependOn(&run_nytimes.step);

    const article_mod = b.createModule(.{
        .root_source_file = b.path("examples/article_extract/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    article_mod.addImport("brozig", brozig_mod);

    const article_exe = b.addExecutable(.{
        .name = "brozig-article-extract",
        .root_module = article_mod,
    });
    b.installArtifact(article_exe);

    const run_article = b.addRunArtifact(article_exe);
    if (b.args) |args| {
        run_article.addArgs(args);
    }
    const article_step = b.step("article-extract", "Extract article links from a site homepage");
    article_step.dependOn(&run_article.step);

    const report_mod = b.createModule(.{
        .root_source_file = b.path("examples/completion_report/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    report_mod.addImport("brozig", brozig_mod);

    const report_exe = b.addExecutable(.{
        .name = "brozig-completion-report",
        .root_module = report_mod,
    });
    b.installArtifact(report_exe);

    const run_report = b.addRunArtifact(report_exe);
    if (b.args) |args| {
        run_report.addArgs(args);
    }
    const report_step = b.step("completion-report", "Run the brozig backend completion report");
    report_step.dependOn(&run_report.step);

    const serve_mod = b.createModule(.{
        .root_source_file = b.path("examples/serve/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    serve_mod.addImport("brozig", brozig_mod);

    const serve_exe = b.addExecutable(.{
        .name = "brozig-serve",
        .root_module = serve_mod,
    });
    b.installArtifact(serve_exe);

    const run_serve = b.addRunArtifact(serve_exe);
    if (b.args) |args| {
        run_serve.addArgs(args);
    }
    const serve_step = b.step("serve", "Run the brozig CDP serve entrypoint");
    serve_step.dependOn(&run_serve.step);
}

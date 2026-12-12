// SPDX-License-Identifier: MPL-2.0
// Copyright (c) Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk>
// Gossamer launcher — Build configuration
//
// Builds the `gossamer-launcher` binary: a thin Zig host that embeds
// wasmtime (via libwasmtime, dynamic linkage) and runs a precompiled
// cli.wasm produced by the Ephapax compiler.
//
// External system dependencies:
//   • wasmtime C API >= v44.0.1 — install from
//     https://github.com/bytecodealliance/wasmtime/releases as the
//     `wasmtime-vX.Y.Z-<arch>-c-api.tar.xz` bundle, extracting
//     include/ and lib/ into /usr/local. Verify with:
//       pkg-config --cflags --libs wasmtime
//     or:
//       test -f /usr/local/include/wasmtime.h && \
//       test -f /usr/local/lib/libwasmtime.so
//
// Phase 14a.5a (MVP) of the gossamer CLI port to typed-wasm Ephapax.
// At this stage the launcher only bridges the 5 baseline `env::*`
// imports (print_i32, print_string, argv_count, argv_arg_len,
// argv_arg_get). Phase 14a.5b adds the ~80 libgossamer imports;
// Phase 14a.5c wires the Ephapax compile step.
//

const std = @import("std");

/// Configure the launcher and cli.wasm installation plus the run step.
/// Uses EPHAPAX (or ephapax on PATH) to compile the CLI and links the launcher
/// against static Wasmtime, system unwind, and the previously built Gossamer library.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const frame_session = b.option(bool, "frame-session", "Build the Ephapax GTK lifecycle qualification host") orelse false;
    const wasmtime_prefix = b.option([]const u8, "wasmtime-prefix", "Wasmtime C API installation prefix") orelse "/usr/local";

    const exe_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    const options = b.addOptions();
    options.addOption(bool, "frame_session", frame_session);
    exe_module.addOptions("build_options", options);
    if (frame_session) {
        exe_module.linkSystemLibrary("gtk+-3.0", .{});
        exe_module.linkSystemLibrary("webkit2gtk-4.1", .{});
    }

    exe_module.addImport("desktop_cli", b.createModule(.{
        .root_source_file = b.path("../src/main.zig"),
        .target = target,
        .optimize = optimize,
    }));

    // libwasmtime ships as a shared library at /usr/local/lib by default
    // when installed from the c-api release tarball. addIncludePath is
    // not strictly needed because /usr/local/include is on Zig's default
    // header search path on most systems, but include it explicitly so
    // non-default install prefixes still work.
    exe_module.addIncludePath(.{ .cwd_relative = b.pathJoin(&.{ wasmtime_prefix, "include" }) });
    exe_module.addLibraryPath(.{ .cwd_relative = b.pathJoin(&.{ wasmtime_prefix, "lib" }) });
    // Embed Wasmtime in the launcher. The C-API bundle provides both shared
    // and static libraries; choosing the archive makes the .deb/.rpm usable
    // without an undeclared out-of-tree libwasmtime.so installation.
    exe_module.linkSystemLibrary("wasmtime", .{
        .preferred_link_mode = .static,
        .search_strategy = .no_fallback,
    });
    exe_module.linkSystemLibrary("unwind", .{});

    // libgossamer — built from ../../src/interface/ffi by `zig build` in
    // that directory. The bridges in src/bridges.zig declare the
    // libgossamer symbols as `extern fn` and trampoline guest calls into
    // them.
    {
        exe_module.addLibraryPath(b.path("../../src/interface/ffi/zig-out/lib"));
        exe_module.addRPath(b.path("../../src/interface/ffi/zig-out/lib"));
        exe_module.linkSystemLibrary("gossamer", .{});
    }

    const exe = b.addExecutable(.{
        .name = if (frame_session) "gossamer-frame-session" else "gossamer-launcher",
        // Zig 0.15.2's x86 Debug linker leaves Wasmtime's archive symbols unresolved.
        .use_llvm = if (optimize == .Debug and target.result.cpu.arch == .x86_64 and
            target.result.os.tag == .linux and target.result.abi == .gnu) true else null,
        .root_module = exe_module,
    });

    b.installArtifact(exe);

    //--- Compile cli.wasm from ../src/Main.eph via the ephapax toolchain.
    //
    // The path to the ephapax binary defaults to `ephapax` on PATH but
    // can be overridden via the EPHAPAX env var for dev work where the
    // compiler lives in a sibling repo checkout (typical workflow:
    //   EPHAPAX=$HOME/dev/repos/ephapax/target/debug/ephapax zig build
    // ). Output lands at zig-out/share/gossamer/cli.wasm so the install
    // step picks it up under the standard prefix layout.
    const ephapax_bin = std.process.getEnvVarOwned(b.allocator, "EPHAPAX") catch
        b.allocator.dupe(u8, "ephapax") catch unreachable;
    const compile_wasm = b.addSystemCommand(&.{ ephapax_bin, "compile" });
    compile_wasm.addFileArg(b.path(if (frame_session) "../../ephapax/frames/FrameSession.eph" else "../src/Main.eph"));
    if (frame_session) compile_wasm.addArg("--verify-ownership");
    const guest_name = if (frame_session) "frame-session.wasm" else "cli.wasm";
    compile_wasm.addArg("-o");
    const wasm_out = compile_wasm.addOutputFileArg(guest_name);
    const install_wasm = b.addInstallFileWithDir(wasm_out, .{ .custom = "share/gossamer" }, guest_name);
    b.getInstallStep().dependOn(&install_wasm.step);

    // Run step — passes args through after `--`. With no args it falls
    // back to discovering cli.wasm via the launcher's search order:
    //   zig build run                 # runs the installed cli.wasm
    //   zig build run -- one two      # passes args to the discovered wasm
    //   zig build run -- /path.wasm   # explicit wasm path (override)
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    // Make the run step see the freshly-built cli.wasm by setting
    // GOSSAMER_WASM to the install location. The launcher's discovery
    // logic checks this env var first.
    const guest_path = b.getInstallPath(.{ .custom = "share/gossamer" }, guest_name);
    if (frame_session) {
        run_cmd.addArg(guest_path);
    } else {
        run_cmd.setEnvironmentVariable("GOSSAMER_WASM", guest_path);
    }
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run gossamer-launcher against the installed cli.wasm");
    run_step.dependOn(&run_cmd.step);
}

# SPDX-License-Identifier: MPL-2.0
# Copyright (c) 2026 Jonathan D.A. Jewell (hyperpolymath) <j.d.a.jewell@open.ac.uk>
#
# RPM spec file for the Gossamer webview shell framework.
# Build with: rpmbuild -bb packaging/rpm/gossamer.spec
# (run from the repository root after adjusting _sourcedir/_builddir if needed)

%global debug_package %{nil}
%global _build_id_links none
%global __arch_install_post %{nil}
%global __os_install_post /usr/lib/rpm/brp-compress

Name:           gossamer
Version:        0.3.0
Release:        1%{?dist}
Summary:        Linearly-typed webview shell framework with provable resource safety

License:        MPL-2.0
URL:            https://github.com/metadatastician/gossamer

# The source tree is the repository itself; rpmbuild is expected to be run
# from a checkout rather than a tarball-based workflow.
Source0:        %{name}-%{version}.tar.gz

BuildRequires:  zig >= 0.14.0
BuildRequires:  webkit2gtk4-devel >= 2.40
BuildRequires:  gtk3-devel >= 3.22
BuildRequires:  just
BuildRequires:  pkg-config
BuildRequires:  patchelf
# wasmtime C API >= v44.0.1 — install its C-API bundle under /usr/local
# before building. The launcher links its static archive, so the resulting
# package has no undeclared libwasmtime.so runtime dependency.
# ephapax — compiles cli/src/Main.eph → cli.wasm during the launcher
# build. Set EPHAPAX=/path/to/ephapax if not on PATH.

Requires:       webkit2gtk4 >= 2.40
Requires:       gtk3 >= 3.22
Suggests:       vale

%description
Gossamer is a webview shell framework that uses linear types to guarantee
no resource leaks at compile time. It provides a C-ABI shared library
(libgossamer.so), a command-line tool, and a public C header for embedding
into any language with a C FFI.

The ABI layer is formally specified in Idris2 with dependent-type proofs,
and the implementation is in Zig for zero-overhead C compatibility.

Key guarantees:
- WebviewHandle, Channel, and Cap are linear resources
- Every resource creation has a paired destruction
- No double-free or use-after-free possible in correctly-typed code

%package devel
Summary:        Development headers for Gossamer
Requires:       %{name} = %{version}-%{release}

%description devel
Development headers (gossamer.h) and static library (libgossamer.a) for
building applications that embed the Gossamer webview shell framework.

%prep
%setup -q

%build
if [ -n "%{?repo_root}" ] && [ -f "%{repo_root}/cli/launcher/zig-out/bin/gossamer-frame-session" ] && [ -f "%{repo_root}/cli/launcher/zig-out/share/gossamer/frame-session.wasm" ]; then
    mkdir -p src/interface/ffi/zig-out/lib cli/launcher/zig-out/bin cli/launcher/zig-out/share/gossamer cli/zig-out/bin
    cp -a "%{repo_root}/src/interface/ffi/zig-out/lib/"libgossamer.* src/interface/ffi/zig-out/lib/
    cp "%{repo_root}/cli/launcher/zig-out/bin/"gossamer-* cli/launcher/zig-out/bin/
    cp "%{repo_root}/cli/launcher/zig-out/share/gossamer/"*.wasm cli/launcher/zig-out/share/gossamer/
    cp "%{repo_root}/cli/zig-out/bin/gossamer" cli/zig-out/bin/
else
    just build-cli-release
    just build-launcher-release
    just build-frame-session-release
fi

%install
sh scripts/install-text-lint.sh "%{buildroot}"
install -d %{buildroot}%{_libdir}
cp -a src/interface/ffi/zig-out/lib/libgossamer.so* %{buildroot}%{_libdir}/
install -Dm644 src/interface/ffi/zig-out/lib/libgossamer.a %{buildroot}%{_libdir}/libgossamer.a

install -Dm755 packaging/debian/gossamer.sh %{buildroot}%{_bindir}/gossamer
install -Dm755 cli/zig-out/bin/gossamer %{buildroot}%{_bindir}/gossamer-desktop
for launcher in gossamer-launcher gossamer-frame-session; do
    install -Dm755 "cli/launcher/zig-out/bin/$launcher" "%{buildroot}%{_bindir}/$launcher"
done
for executable in gossamer-launcher gossamer-desktop gossamer-frame-session; do
    patchelf --remove-rpath "%{buildroot}%{_bindir}/$executable"
done
install -Dm644 -t %{buildroot}%{_datadir}/gossamer cli/launcher/zig-out/share/gossamer/*.wasm

sh scripts/install-desktop-examples.sh "%{buildroot}%{_datadir}/gossamer/examples"

# Install the public C header.
install -Dm644 generated/abi/gossamer.h \
    %{buildroot}%{_includedir}/gossamer/gossamer.h

%files
%{_bindir}/gossamer-lint
%{_datadir}/gossamer/lint/
%{_datadir}/gossamer/examples/
%{_datadir}/applications/gossamer-lint.desktop
%license LICENSE
%doc README.md
%{_libdir}/libgossamer.so*
%{_bindir}/gossamer
%{_bindir}/gossamer-desktop
%{_bindir}/gossamer-launcher
%{_bindir}/gossamer-frame-session
%{_datadir}/gossamer/cli.wasm
%{_datadir}/gossamer/frame-session.wasm

%files devel
%{_libdir}/libgossamer.a
%{_includedir}/gossamer/

%changelog
* Thu Apr 03 2026 Jonathan D.A. Jewell <j.d.a.jewell@open.ac.uk> - 0.3.0-1
- Initial RPM packaging for Gossamer v0.3.0
- Ships libgossamer.so, gossamer CLI, and gossamer.h
- Formal ABI layer specified in Idris2; Zig FFI implementation

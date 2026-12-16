Helicord is licensed under the GNU GPL, version 3 or later: see LICENSE.txt.
Its source is at https://github.com/centuryofimage/helicord.

It includes these libraries. Each is under its own license, in the file named.

In libhelicord.so:
  frida-gum 17.31.1     frida-gum.txt      https://github.com/frida/frida-gum
  and what its library file bundles, as built by Frida
  (sources: https://github.com/frida, the repository of each name):
    GLib, GObject, GIO, JSON-GLib, TinyCC, gnulib, libintl, libcharset
                        lgpl-2.1.txt
    libdwarf            lgpl-2.1.txt
    libunwind           libunwind.txt
    Capstone            capstone.txt, capstone-llvm.txt
    PCRE2               pcre2.txt
    libffi              libffi.txt
    zlib                zlib.txt
    liblzma             xz.txt
  microui               microui.txt        https://github.com/rxi/microui
  Oniguruma 6.9.10      oniguruma.txt      https://github.com/kkos/oniguruma
  ProFont               profont.txt

In helicord-setup:
  wxWidgets 3.4.0       wxwidgets.txt      https://www.wxwidgets.org
  LLVM libc++ and others llvm.txt          https://libcxx.llvm.org

In helicord-launcher and helicord-install:
  musl                  musl.txt           https://musl.libc.org

In all of them:
  Zig standard library  zig.txt            https://ziglang.org

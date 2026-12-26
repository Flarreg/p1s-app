#!/usr/bin/env python3
"""Makes UniFFI's Kotlin output compile; the Swift side is left as it is.

Two clashes with Kotlin that Swift doesn't have:
- Error variants with a field called `message` collide with
  Throwable.message. In the Kotlin errors that field becomes `reason`, and
  the exception's message is that text alone.
- PrinterSession's async `close()` collides with AutoCloseable.close(), which
  frees the Rust object. The async one becomes `closeSession()`.

Usage: android-patch-bindings.py path/to/p1s_ffi.kt
"""
import re
import sys

ERROR_BLOCKS = ("P1sException", "P1sError", "TransportException", "TransportError")

path = sys.argv[1]
lines = open(path, encoding="utf-8").read().split("\n")
out = []
block = ""
changed = 0
for line in lines:
    m = re.match(r"^(?:public |internal )?(?:sealed class|object|class|open class|interface|enum class|data class) +(\w+)", line)
    if m:
        block = m.group(1)
    if any(name in block for name in ERROR_BLOCKS) and "`message`" in line:
        line = line.replace("`message`", "`reason`")
        changed += 1
    if any(name in block for name in ERROR_BLOCKS):
        new = re.sub(r'get\(\) = "message=\$\{ `reason` \}(, \w+=\$\{ `\w+` \})*"', "get() = `reason`", line)
        if new != line:
            line = new
            changed += 1
    if "suspend fun `close`()" in line:
        line = line.replace("suspend fun `close`()", "suspend fun `closeSession`()")
        changed += 1
    out.append(line)

open(path, "w", encoding="utf-8").write("\n".join(out))
print(f"patched {changed} lines in {path}")
if changed == 0:
    sys.exit("nothing to patch: UniFFI's output changed, check this script")

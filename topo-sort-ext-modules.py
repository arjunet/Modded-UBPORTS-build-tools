#!/usr/bin/env python3
# Order external kernel module trees by their cross-tree references.
#
# Each module dir carries a Kbuild Makefile that points at other trees'
# Module.symvers (KBUILD_EXTRA_SYMBOLS) or includes their Makefile fragments.
# Those references encode the build-order dependencies, so scan for them and
# topologically sort instead of asking ports to maintain an ordered list.
#
# usage: topo-sort-ext-modules.py <root dir> <module dir>...
# Prints the module dirs (relative to the root dir, as given), one per line,
# in a valid build order.

import re
import sys
from pathlib import Path

# <path>/Module.symvers or <path>/Makefile[.suffix]: the two ways one module
# tree references another in its Makefiles. Paths may contain unexpanded make
# variables like $(OUT_DIR) or $(EDGETPU_CHIP).
REF_RE = re.compile(r'([A-Za-z0-9_$()./-]+)/(?:\w*[Mm]odule\.symvers|Makefile[\w.]*)')
VAR_RE = re.compile(r'\$\([^)]+\)')


def refs_in(module_path):
    text = ""
    for mk in sorted(module_path.glob("Makefile*")) + sorted(module_path.glob("Kbuild*")):
        if mk.is_file():
            text += mk.read_text(errors="replace")
    return {m.group(1) for m in REF_RE.finditer(text)}


def literal_parts(ref):
    # Split around make variables and normalize each literal piece to a
    # clean segment path ("/../private/google-modules/bms" -> "private/...").
    parts = []
    for part in VAR_RE.split(ref):
        segments = [s for s in part.split("/") if s not in ("", ".", "..")]
        if segments:
            parts.append("/".join(segments))
    return parts


def best_match(ref, modules):
    # A literal piece of the ref names a module when it contains a
    # segment-aligned suffix of the module dir, optionally followed by a
    # subpath (e.g. "soc/gs/drivers/soc/google/gsa" -> soc/gs). Score by
    # matched suffix length, prefer the most specific module.
    best = None  # (matched segments, module dir length, module)
    for m in modules:
        segs = m.split("/")
        for k in range(len(segs), 0, -1):
            suffix = "/".join(segs[-k:])
            hit = any(
                part == suffix
                or part.startswith(suffix + "/")
                or part.endswith("/" + suffix)
                or ("/" + suffix + "/") in ("/" + part + "/")
                for part in literal_parts(ref)
            )
            if hit:
                cand = (k, len(m), m)
                if best is None or cand[:2] > best[:2]:
                    best = cand
                break
    return best[2] if best else None


def main():
    if len(sys.argv) < 3:
        sys.exit(f"usage: {sys.argv[0]} <root dir> <module dir>...")
    root = Path(sys.argv[1])
    modules = sys.argv[2:]

    deps = {m: set() for m in modules}
    for m in modules:
        for ref in refs_in(root / m):
            dep = best_match(ref, modules)
            if dep and dep != m:
                deps[m].add(dep)

    # Kahn's algorithm, preserving the input order among ready nodes so the
    # result is deterministic.
    ordered = []
    remaining = list(modules)
    while remaining:
        ready = [m for m in remaining if not (deps[m] - set(ordered))]
        if not ready:
            cycle = ", ".join(remaining)
            sys.exit(f"dependency cycle among external modules: {cycle}")
        ordered.extend(ready)
        remaining = [m for m in remaining if m not in ready]

    print("\n".join(ordered))


if __name__ == "__main__":
    main()

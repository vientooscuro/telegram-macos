import os
from pathlib import Path
import subprocess
import tempfile

products = Path(os.environ["LOOM_PRODUCTS_DIR"])
module_map = Path(os.environ["LOOM_ATOMIC_MODULE_MAP"])
objects = [products / (name + ".o") for name in ("LoomCore", "LoomCompiler", "LoomUI", "LoomAtomic", "LoomGame", "LoomTiledImport", "LoomWireBytes")]
with tempfile.TemporaryDirectory() as directory:
    binary = Path(directory) / "test"
    subprocess.run(["xcrun", "swiftc", "-target", "arm64-apple-macos12", "-I", str(products), "-Xcc", "-fmodule-map-file=" + str(module_map), str(Path(__file__).with_name("main.swift")), *(str(x) for x in objects), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)

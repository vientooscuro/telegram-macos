from pathlib import Path
import subprocess
import sys

here = Path(__file__).resolve().parent
subprocess.run([sys.executable, str(here.parent / "glass-bubble-native/run.py"), str(here / "main.swift")], check=True)
